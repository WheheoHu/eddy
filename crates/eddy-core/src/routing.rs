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

use parking_lot::Mutex;
use std::collections::HashMap;
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

#[derive(Default, Clone, Copy, PartialEq)]
enum Phase {
    #[default]
    Probing,
    Local,
    Server,
    Stopped,
    Detached,
}

#[derive(Default)]
struct RunState {
    phase: Mutex<Phase>,
    claim: OnceLock<Claim>,
}

/// One generation. Server jobs hold their own handle before spawning, so
/// even a Stop arriving before the first poll cancels exactly that job.
#[derive(Default, Clone)]
pub struct TranslationRun(Arc<RunState>);

impl TranslationRun {
    fn enter(&self, phase: Phase) -> bool {
        let mut current = self.0.phase.lock();
        if *current != Phase::Probing {
            return false;
        }
        *current = phase;
        true
    }

    pub fn cancel(&self) {
        self.stop(false);
    }

    fn stop(&self, leaving: bool) {
        let mut phase = self.0.phase.lock();
        *phase = match *phase {
            Phase::Server if leaving => Phase::Detached,
            Phase::Detached => Phase::Detached,
            _ => Phase::Stopped,
        }
    }

    pub(crate) fn stopped(&self) -> bool {
        matches!(*self.0.phase.lock(), Phase::Stopped | Phase::Detached)
    }

    pub(crate) fn local(&self) -> bool {
        self.enter(Phase::Local)
    }

    pub(crate) async fn may_dispatch(&self) -> bool {
        if !self.stopped()
            && let Some(claim) = self.0.claim.get()
            && !claim.renew().await
        {
            self.cancel();
        }
        !self.stopped()
    }
}

#[derive(Default)]
pub(crate) struct ActiveTranslations(Mutex<HashMap<String, Vec<TranslationRun>>>);

pub(crate) struct ActiveRun<'a> {
    registry: &'a ActiveTranslations,
    id: &'a str,
    pub token: TranslationRun,
}

impl ActiveTranslations {
    pub(crate) fn begin<'a>(&'a self, id: &'a str) -> ActiveRun<'a> {
        self.register(id, TranslationRun::default())
    }

    fn register<'a>(&'a self, id: &'a str, token: TranslationRun) -> ActiveRun<'a> {
        self.0
            .lock()
            .entry(id.to_owned())
            .or_default()
            .push(token.clone());
        ActiveRun {
            registry: self,
            id,
            token,
        }
    }

    pub(crate) fn stop(&self, id: &str, leaving: bool) {
        if let Some(runs) = self.0.lock().get(id) {
            for run in runs {
                run.stop(leaving);
            }
        }
    }
}

impl Drop for ActiveRun<'_> {
    fn drop(&mut self) {
        let mut registry = self.registry.0.lock();
        if let Some(runs) = registry.get_mut(self.id) {
            runs.retain(|r| !Arc::ptr_eq(&r.0, &self.token.0));
            if runs.is_empty() {
                registry.remove(self.id);
            }
        }
    }
}

const HEARTBEAT: Duration = Duration::from_secs(30);

struct Claim {
    client: SyncClient,
    poll: AiRequest,
    renewed: tokio::sync::Mutex<Instant>,
}

impl Claim {
    // Serialize heartbeat checks at dispatch, including after a long
    // semaphore wait or system sleep. A stale owner cannot launch more work.
    async fn renew(&self) -> bool {
        let mut renewed = self.renewed.lock().await;
        if renewed.elapsed() < HEARTBEAT {
            return true;
        }
        let sent = Instant::now();
        if self
            .client
            .reader_ai(&self.poll)
            .await
            .is_ok_and(|r| r.job == self.poll.job && !r.finished && r.error.is_none())
        {
            *renewed = sent;
            true
        } else {
            false
        }
    }
}

fn paused() -> AiReply {
    AiReply {
        finished: true,
        ..Default::default()
    }
}

fn provider_key(p: &crate::ProviderSettings) -> String {
    artifact_key(&[&format!("{:?}", p.protocol), &p.base_url, &p.model])
}

impl AiPlan {
    /// Check the exact document and provider snapshot used by the batch loop.
    pub(crate) fn validate(
        &self,
        hash: &str,
        settings: &AiSettings,
        server_role: bool,
    ) -> Result<()> {
        let role = if self.summary {
            AiRole::Summary
        } else {
            AiRole::Translation
        };
        if !role.local_enabled(settings, server_role) {
            return Err(role.disabled());
        }
        if self.hash != hash
            || self.key != result_key(&self.item, hash, settings, self.summary)
            || role.provider(settings).map(provider_key).as_ref() != Some(&self.provider)
        {
            return Err(EngineError::Invalid(
                "Article or AI settings changed.".into(),
            ));
        }
        Ok(())
    }
}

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
        let role = if summary {
            AiRole::Summary
        } else {
            AiRole::Translation
        };
        let p = role.provider(&a);
        let ready = role.local_enabled(&a, self.inner.options.server_role)
            && p.is_some()
            && self.has_ai_role_key(role);
        let provider = p.map(provider_key).unwrap_or_default();
        let (lang, limit, sync) = if summary {
            (a.summary_language, a.summary_daily_limit, a.sync_summaries)
        } else {
            (
                a.target_language,
                a.translation_daily_limit,
                a.sync_translations,
            )
        };
        let limited = match limit {
            Some(cap) => self.ai_role_usage_today(role)? >= cap,
            None => false,
        };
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

    pub async fn translate_routed(
        &self,
        id: &str,
        opts: RunOptions,
        cb: Option<BatchCallback>,
    ) -> Result<TranslationResult> {
        let active = self.inner.translations.begin(id);
        self.translate_run(id, opts, cb, &active.token).await
    }

    pub(crate) async fn translate_run(
        &self,
        id: &str,
        opts: RunOptions,
        cb: Option<BatchCallback>,
        run: &TranslationRun,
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
        let reply = self.run_ai(&plan, opts, cb, run).await?;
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
        let reply = self
            .run_ai(&plan, opts, None, &TranslationRun::default())
            .await?;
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
        run: &TranslationRun,
    ) -> Result<AiReply> {
        if run.stopped() {
            return Ok(paused());
        }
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
            if run.stopped() {
                return Ok(paused());
            }
            coordinated = probe.as_ref().is_ok_and(|r| r.matched);
            match probe {
                Ok(r) if r.matched && r.error.is_some() => {
                    return Err(remote_error(r.provider_changed, r.error.unwrap()));
                }
                Ok(r) if r.ready => {
                    let remote_limited = opts.automatic && r.limited && !r.cached;
                    let local_limited = opts.automatic && p.limited;
                    let remote_first = prefer_remote
                        || opts.server.is_none() && (r.cached && !opts.force || local_limited);
                    if remote_first && !remote_limited {
                        if !r.cached {
                            self.confirm_provider(p, &format!("server.{}", r.provider), opts)?;
                        }
                        return self.remote_ai(client, p, req, cb, run).await;
                    }
                    if remote_limited && (opts.server == Some(true) || !p.ready || local_limited) {
                        return Err(budget());
                    }
                }
                Err(e) if opts.server == Some(true) => return Err(e.into()),
                Err(eddy_sync::SyncError::Upgrade(m)) if opts.automatic => {
                    return Err(EngineError::UpgradeRequired(m));
                }
                _ => {}
            }
        }
        if !p.ready
            && opts.server != Some(true)
            && !role.local_enabled(&self.ai_settings()?, self.inner.options.server_role)
        {
            return Err(role.disabled());
        }
        if opts.server == Some(true) || !p.ready {
            return Err(EngineError::Invalid("No available provider. Configure Local or sync this article with a configured server.".into()));
        }
        if opts.automatic && p.limited {
            return Err(budget());
        }
        if run.stopped() {
            return Ok(paused());
        }
        if opts.automatic
            && coordinated
            && let Some(client) = &hub
        {
            req.action = AiAction::Claim;
            let sent = Instant::now();
            match client.reader_ai(&req).await {
                Ok(r) if r.ready => {
                    req.job = r.job;
                    req.action = AiAction::Poll;
                    let _ = run.0.claim.set(Claim {
                        client: client.clone(),
                        poll: req.clone(),
                        renewed: tokio::sync::Mutex::new(sent),
                    });
                }
                _ if run.stopped() => return Ok(paused()),
                Ok(r) => {
                    return Err(remote_error(
                        r.provider_changed,
                        r.error
                            .unwrap_or_else(|| "Another device is generating this result.".into()),
                    ));
                }
                Err(eddy_sync::SyncError::Network(_)) => {}
                Err(e) => return Err(e.into()),
            }
        }
        // All exits after a successful Claim, including a cancellation
        // during the RPC, go through Release.
        let work = self.execute_ai_plan(p, opts, cb, run, &[]);
        let Some(claim) = run.0.claim.get() else {
            return work.await;
        };
        let heartbeat = async {
            loop {
                tokio::time::sleep(HEARTBEAT).await;
                if !claim.renew().await {
                    run.cancel();
                    return;
                }
            }
        };
        tokio::pin!(work);
        let result = tokio::select! {
            result = &mut work => result,
            _ = heartbeat => work.await,
        };
        req.action = AiAction::Release;
        req.revision = usize::from(result.as_ref().is_ok_and(|r| r.complete));
        let _ = claim.client.reader_ai(&req).await;
        result
    }

    /// Execute the immutable plan on this executor. A server participant
    /// with local segments requests only the remainder and owns publication.
    pub async fn execute_ai_plan(
        &self,
        p: &AiPlan,
        opts: RunOptions,
        cb: Option<BatchCallback>,
        run: &TranslationRun,
        completed: &[String],
    ) -> Result<AiReply> {
        if !run.local() {
            return Ok(paused());
        }
        // Server jobs enter here directly, with their own pre-created
        // handle. Keep engine-level cancellation available to the host.
        let _registered =
            (self.inner.options.server_role && opts.server == Some(false) && !p.summary)
                .then(|| self.inner.translations.register(&p.item, run.clone()));
        self.confirm_provider(p, &p.provider, opts)?;
        let mut reply = AiReply {
            finished: true,
            complete: true,
            ..Default::default()
        };
        if p.summary {
            let r = self.inner.summarize(p, opts, run).await?;
            reply.summary = Some(serde_json::to_value(r.summary)?);
            reply.cached = r.cached;
        } else {
            let r = self.inner.translate(p, opts, cb, completed, run).await?;
            reply.segments = r.segments;
            reply.cached = r.cached;
            reply.complete = r.complete;
        }
        if completed.is_empty() && (!p.cached || opts.force) && reply.complete {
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
        run: &TranslationRun,
    ) -> Result<AiReply> {
        if run.stopped() {
            return Ok(paused());
        }
        req.action = AiAction::Start;
        let mut all = if p.partial && !req.force {
            let current = self.ai_plan(&p.item, false)?;
            if current.key != p.key {
                return Err(EngineError::Invalid(
                    "Article or AI settings changed.".into(),
                ));
            }
            self.cached_translation(&p.item)?
                .filter(|t| t.content_hash == p.hash && t.target_language == p.language)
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
        if !run.enter(Phase::Server) {
            return Ok(paused());
        }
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
                return Err(remote_error(r.provider_changed, e));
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
            if !run.stopped() {
                tokio::time::sleep(Duration::from_millis(300)).await;
            }
            req.action = match *run.0.phase.lock() {
                Phase::Stopped => AiAction::Stop,
                Phase::Detached => {
                    return Ok(AiReply {
                        segments: all,
                        ..paused()
                    });
                }
                _ => AiAction::Poll,
            };
        }
    }
}

fn remote_error(provider_changed: bool, message: String) -> EngineError {
    if provider_changed {
        EngineError::ProviderChanged {
            target_server: true,
            message,
        }
    } else {
        EngineError::Invalid(message)
    }
}

fn budget() -> EngineError {
    EngineError::Invalid("Automatic AI daily limit reached.".into())
}
