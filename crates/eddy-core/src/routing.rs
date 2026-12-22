//! Execution policy for stored articles. The probe never starts a model.
//! Once execution has been requested, failures must not silently incur a
//! second charge at a different provider.
use crate::ai::artifact_key;
use crate::{
    AiRole, AiSettings, BatchCallback, Engine, EngineError, Result, SummaryResult,
    TranslationResult,
};
use eddy_ai::PROMPT_VERSION;
use eddy_model::{Entity, fields};
use eddy_sync::{AiAction, AiReply, AiRequest, SyncClient};

#[derive(Default, Clone, Copy)]
pub struct RunOptions {
    pub force: bool,
    pub automatic: bool,
    pub server: Option<bool>,
    pub accept_change: bool,
}

#[derive(Clone)]
pub struct AiPlan {
    pub item: String,
    pub hash: String,
    pub key: String,
    pub provider: String,
    pub language: String,
    pub summary: bool,
    pub ready: bool,
    pub limited: bool,
    pub sync: bool,
    pub cached: bool,
    pub partial: bool,
}

pub(crate) fn result_key(id: &str, hash: &str, a: &AiSettings, summary: bool) -> String {
    if summary {
        artifact_key(&["summary-v4", id, hash, &a.summary_language, PROMPT_VERSION])
    } else {
        artifact_key(&[
            "translation-v4",
            id,
            hash,
            &a.target_language,
            &a.glossary,
            PROMPT_VERSION,
        ])
    }
}

fn priority(role: AiRole) -> &'static str {
    match role {
        AiRole::Translation => "executor.translation",
        AiRole::Summary => "executor.summary",
    }
}

impl Engine {
    pub fn server_first(&self, role: AiRole) -> bool {
        self.inner
            .store
            .meta_get(priority(role))
            .ok()
            .flatten()
            .as_deref()
            == Some("server")
    }

    pub fn set_server_first(&self, role: AiRole, enabled: bool) -> Result<()> {
        Ok(self
            .inner
            .store
            .meta_set(priority(role), if enabled { "server" } else { "local" })?)
    }

    pub fn reader_rules(&self, id: &str) -> Result<(bool, bool)> {
        let jobs = self.inner.auto_jobs(&self.ai_settings()?, vec![id.into()]);
        let asks = |action| jobs.iter().any(|(_, a)| *a == action);
        Ok((
            asks(eddy_ai::AutoAction::Translate),
            asks(eddy_ai::AutoAction::Summarize),
        ))
    }

    pub fn ai_plan(&self, id: &str, summary: bool) -> Result<AiPlan> {
        let a = self.ai_settings()?;
        let doc = self
            .inner
            .current_document(id)?
            .ok_or(EngineError::NotFound)?;
        let hash = doc.version.hash;
        let key = result_key(id, &hash, &a, summary);
        let (role, p, lang, limit, sync) = if summary {
            (
                AiRole::Summary,
                a.summary_provider,
                a.summary_language,
                a.summary_daily_limit,
                a.sync_summaries,
            )
        } else {
            (
                AiRole::Translation,
                a.translation_provider,
                a.target_language,
                a.translation_daily_limit,
                a.sync_translations,
            )
        };
        let ready = p.is_some() && self.has_ai_role_key(role);
        let provider = p
            .map(|p| artifact_key(&[&format!("{:?}", p.protocol), &p.base_url, &p.model]))
            .unwrap_or_default();
        let limited = self.ai_role_usage_today(role)? >= limit;
        let cached = self.inner.store.ai_artifact(&key)?.is_some();
        let partial = !cached
            && !summary
            && self
                .inner
                .store
                .ai_artifact(&format!("{key}.partial"))?
                .is_some();
        Ok(AiPlan {
            item: id.to_owned(),
            hash,
            key,
            provider,
            language: lang,
            summary,
            ready,
            limited,
            sync,
            cached,
            partial,
        })
    }

    pub fn reading_mode(&self, id: &str, hash: &str) -> Option<String> {
        self.inner
            .store
            .meta_get(&format!("reading.mode.{id}.{hash}"))
            .ok()
            .flatten()
    }

    pub fn remember_mode(&self, id: &str, hash: &str, mode: &str) -> Result<()> {
        self.inner
            .store
            .meta_set(&format!("reading.mode.{id}.{hash}"), mode)?;
        Ok(())
    }

    pub fn manual_translation(&self, id: &str, hash: &str) -> bool {
        self.reading_mode(id, hash).is_some()
    }

    /// Server background ingestion and requests from paired devices compete
    /// for the same result. Only the winner can dispatch a paid request.
    pub fn reserve_ai(&self, key: &str) -> Option<tokio::sync::OwnedMutexGuard<()>> {
        self.inner
            .ai_request(&format!("job.{key}"))
            .try_lock_owned()
            .ok()
    }

    pub fn confirm_provider(&self, plan: &AiPlan, provider: &str, opts: RunOptions) -> Result<()> {
        if plan.summary || plan.cached && !opts.force {
            return Ok(());
        }
        let key = format!("{}.source", plan.key);
        if plan.partial
            && !opts.force
            && !opts.accept_change
            && self
                .inner
                .store
                .meta_get(&key)?
                .is_some_and(|prev| prev != provider)
        {
            return Err(EngineError::ProviderChanged {
                target_server: self.inner.options.server_role || provider.starts_with("server."),
                message:
                    "Translation provider changed. Choose Continue with New Model or Retranslate."
                        .into(),
            });
        }
        self.inner.store.meta_set(&key, provider)?;
        Ok(())
    }

    /// Results made by the server itself do not pass through the hub
    /// uploader. Publish only this generation, never replay private history.
    pub fn publish_ai(&self, plan: &AiPlan) -> Result<()> {
        if !plan.sync || !self.inner.options.server_role {
            return Ok(());
        }
        if let Some(payload) = self.inner.store.ai_artifact(&plan.key)? {
            self.inner.record(Entity::Artifact,&plan.key,fields::CREATE,serde_json::json!({
                "item_id":plan.item,"kind":if plan.summary{"summary"}else{"translation"},
                "content_hash":plan.hash,"lang":plan.language,"model":plan.provider,"payload":payload
            }),false)?;
        }
        Ok(())
    }

    /// The remote participant has part of this article locally. Return the
    /// remaining segments only, leaving assembly and publication to it.
    pub async fn remaining_translation(
        &self,
        plan: &AiPlan,
        completed: Vec<String>,
        cb: BatchCallback,
    ) -> Result<TranslationResult> {
        self.inner
            .translate(&plan.item, false, Some(cb), &completed)
            .await
    }

    pub async fn translate_routed(
        &self,
        id: &str,
        opts: RunOptions,
        cb: Option<BatchCallback>,
    ) -> Result<TranslationResult> {
        let plan = self.ai_plan(id, false)?;
        if opts.automatic && self.manual_translation(id, &plan.hash) {
            return Err(EngineError::Invalid(
                "Translation paused on this device.".into(),
            ));
        }
        if !opts.force
            && plan.cached
            && let Some(result) = self.cached_translation(id)?
        {
            if let Some(callback) = cb {
                callback(&result.segments)
            }
            return Ok(result);
        }
        let reply = self.run_ai(&plan, opts, cb).await?;
        Ok(TranslationResult {
            content_hash: plan.hash,
            target_language: plan.language,
            segments: reply.segments,
            complete: reply.complete,
            cached: reply.cached,
        })
    }

    pub async fn summarize_routed(&self, id: &str, opts: RunOptions) -> Result<SummaryResult> {
        let plan = self.ai_plan(id, true)?;
        if !opts.force
            && let Some(summary) = self.cached_summary(id)?
        {
            return Ok(SummaryResult {
                summary,
                cached: true,
            });
        }
        let reply = self.run_ai(&plan, opts, None).await?;
        Ok(SummaryResult {
            summary: serde_json::from_value(reply.summary.ok_or(EngineError::NotFound)?)?,
            cached: reply.cached,
        })
    }

    async fn run_ai(
        &self,
        p: &AiPlan,
        opts: RunOptions,
        cb: Option<BatchCallback>,
    ) -> Result<AiReply> {
        let role = if p.summary {
            AiRole::Summary
        } else {
            AiRole::Translation
        };
        let _reservation =
            if self.inner.options.server_role && opts.server.is_none() {
                Some(self.reserve_ai(&p.key).ok_or_else(|| {
                    EngineError::Invalid("Already generating this result.".into())
                })?)
            } else {
                None
            };
        let hub = self.inner.reachable_hub_client();
        let mut coordinated = false;
        let mut req = AiRequest {
            item_id: p.item.clone(),
            version: p.hash.clone(),
            key: p.key.clone(),
            summary: p.summary,
            automatic: opts.automatic,
            force: opts.force,
            accept_change: opts.accept_change,
            action: AiAction::Probe,
            job: String::new(),
            revision: 0,
            completed: Vec::new(),
        };
        if !p.summary {
            self.inner.translation_cancels.lock().remove(&p.item);
        }
        let prior = self.inner.store.meta_get(&format!("{}.source", p.key))?;
        let prefer_remote = opts.server.unwrap_or_else(|| {
            if p.partial && !opts.force {
                prior
                    .as_deref()
                    .map_or(!p.ready, |source| source.starts_with("server.") || !p.ready)
            } else {
                self.server_first(role) || !p.ready
            }
        });
        if let Some(client) = &hub
            && (opts.automatic || prefer_remote || !opts.force)
        {
            let probe = client.reader_ai(&req).await;
            coordinated = probe.as_ref().is_ok_and(|r| r.matched);
            match probe {
                Ok(r)
                    if r.ready
                        && (prefer_remote || r.cached && !opts.force && opts.server.is_none()) =>
                {
                    if r.limited && opts.automatic && !r.cached {
                        return Err(budget());
                    }
                    if !r.cached {
                        self.confirm_provider(p, &format!("server.{}", r.provider), opts)?;
                    }
                    return self.remote_ai(client, p, req, cb).await;
                }
                Err(e) if opts.server == Some(true) => return Err(e.into()),
                Ok(r) if opts.automatic && r.matched && r.error.is_some() => {
                    return Err(EngineError::Invalid(r.error.unwrap()));
                }
                Err(eddy_sync::SyncError::Upgrade(m)) if opts.automatic => {
                    return Err(EngineError::UpgradeRequired(m));
                }
                _ => {}
            }
        }
        if opts.server == Some(true) || !p.ready {
            return Err(EngineError::Invalid("No available provider. Configure Local or sync this article with a configured server.".into()));
        }
        if opts.automatic && p.limited {
            return Err(budget());
        }
        self.confirm_provider(p, &p.provider, opts)?;
        let mut lease = None;
        if opts.automatic
            && coordinated
            && let Some(client) = &hub
        {
            req.action = AiAction::Claim;
            match client.reader_ai(&req).await {
                Ok(r) if r.ready => lease = Some((client, r.job)),
                Ok(_) => {
                    return Err(EngineError::Invalid(
                        "Another device is generating this result.".into(),
                    ));
                }
                Err(eddy_sync::SyncError::Network(_)) => {}
                Err(e) => return Err(e.into()),
            }
        }
        let result = self.local_ai(p, opts, cb).await;
        if let Some((client, job)) = lease {
            req.action = AiAction::Release;
            req.job = job;
            req.revision = usize::from(result.as_ref().is_ok_and(|r| r.complete));
            let _ = client.reader_ai(&req).await;
        }
        result
    }

    async fn local_ai(
        &self,
        p: &AiPlan,
        opts: RunOptions,
        cb: Option<BatchCallback>,
    ) -> Result<AiReply> {
        let mut reply = AiReply {
            finished: true,
            complete: true,
            ..Default::default()
        };
        if p.summary {
            let r = self.inner.summarize(&p.item, opts.force).await?;
            reply.summary = Some(serde_json::to_value(r.summary)?);
            reply.cached = r.cached;
        } else {
            let r = self.inner.translate(&p.item, opts.force, cb, &[]).await?;
            reply.segments = r.segments;
            reply.cached = r.cached;
            reply.complete = r.complete;
        }
        if (!p.cached || opts.force) && reply.complete {
            self.publish_ai(p)?;
            if p.sync && !self.inner.options.server_role {
                self.inner.schedule_push();
            }
        }
        Ok(reply)
    }

    async fn remote_ai(
        &self,
        client: &SyncClient,
        p: &AiPlan,
        mut req: AiRequest,
        cb: Option<BatchCallback>,
    ) -> Result<AiReply> {
        if !p.summary && self.inner.translation_cancels.lock().remove(&p.item) {
            return Ok(AiReply::default());
        }
        req.action = AiAction::Start;
        let mut all = if p.partial && !req.force {
            self.cached_translation(&p.item)?
                .map(|t| t.segments)
                .unwrap_or_default()
        } else {
            std::collections::HashMap::new()
        };
        // Only send digests of previously translated segment IDs. Neither
        // original text nor private Local translations enter a model request.
        // A second pause must not cause the server to translate the original
        // Local batches again. Remember that only this device has those.
        let remainder_key = format!("{}.remainder", p.key);
        if !all.is_empty()
            && (req.accept_change || self.inner.store.meta_get(&remainder_key)?.is_some())
        {
            req.completed = all.keys().map(|id| artifact_key(&[id])).collect();
            self.inner.store.meta_set(&remainder_key, "1")?;
        }
        let mixed = !req.completed.is_empty();
        let mut reset = req.force && !p.summary;
        // A paired server can still be running an older reply parser.
        let mut source = None;
        loop {
            let mut r = client.reader_ai(&req).await?;
            if reset && r.error.is_none() && !r.job.is_empty() {
                self.inner.store.meta_delete(&remainder_key)?;
                self.inner
                    .store
                    .delete_translation(&p.item, &p.hash, &p.language, &p.key)?;
                reset = false;
            }
            if mixed {
                r.segments.retain(|id, _| !all.contains_key(id));
            }
            if !r.segments.is_empty() {
                let segments = source.get_or_insert_with(|| {
                    // Don't compare a reply with a newer edition that arrived
                    // during the request, or fail the job if it was evicted.
                    self.inner
                        .ai_document(&p.item)
                        .ok()
                        .filter(|(doc, _)| doc.version.hash == p.hash)
                        .map(|(doc, title)| crate::ai::article_segments(&doc.document, title))
                        .unwrap_or_default()
                });
                eddy_ai::remove_source_echoes(segments, &mut r.segments);
                if let Some(callback) = &cb {
                    callback(&r.segments)
                }
                all.extend(std::mem::take(&mut r.segments));
            }
            if r.finished || !all.is_empty() && r.revision > req.revision {
                let (kind, key, payload) = if p.summary {
                    (
                        "summary",
                        p.key.clone(),
                        r.summary.as_ref().map(serde_json::to_string).transpose()?,
                    )
                } else {
                    let (kind, key) = if r.complete {
                        ("translation", p.key.clone())
                    } else {
                        ("translation_partial", format!("{}.partial", p.key))
                    };
                    (
                        kind,
                        key,
                        if all.is_empty() {
                            None
                        } else {
                            Some(serde_json::to_string(&all)?)
                        },
                    )
                };
                if let Some(payload) = payload {
                    // Server owns publication. A private client copy must not
                    // get uploaded by the next sync, including after re-pair.
                    self.inner.store.put_ai_artifact(
                        &key,
                        &p.item,
                        kind,
                        &p.hash,
                        Some(&p.language),
                        Some(&r.provider),
                        &payload,
                        mixed && r.complete && p.sync,
                    )?;
                }
            }
            if let Some(e) = r.error {
                if r.provider_changed {
                    return Err(EngineError::ProviderChanged {
                        target_server: true,
                        message: e,
                    });
                }
                return Err(EngineError::Invalid(e));
            }
            if r.finished {
                if mixed && r.complete {
                    self.inner.store.meta_delete(&remainder_key)?;
                    if p.sync {
                        self.inner.schedule_push();
                    }
                }
                r.segments = all;
                return Ok(r);
            }
            req.completed.clear();
            req.job = r.job;
            req.revision = r.revision;
            tokio::time::sleep(std::time::Duration::from_millis(300)).await;
            req.action = if !p.summary && self.inner.translation_cancels.lock().remove(&p.item) {
                AiAction::Stop
            } else {
                AiAction::Poll
            };
        }
    }
}

fn budget() -> EngineError {
    EngineError::Invalid("Automatic AI daily limit reached.".into())
}
