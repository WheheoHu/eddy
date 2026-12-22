//! In-flight AI work is shared by matching article versions. Responses are
//! read only by participating devices. Completed artifacts live in the store.
use super::{ApiError, AppState, Device};
use axum::{Json, extract::State};
use eddy_core::{AiPlan, BatchCallback, RunOptions};
use eddy_sync::{AiAction, AiReply, AiRequest};
use parking_lot::Mutex;
use std::{
    collections::{HashMap, HashSet},
    sync::Arc,
    time::{Duration, Instant},
};

#[derive(Default)]
pub(crate) struct Jobs(Mutex<HashMap<String, Job>>);

struct Job {
    item: String,
    started: Instant,
    readers: HashSet<String>,
    reservation: Option<tokio::sync::OwnedMutexGuard<()>>,
    remainder: bool,
    local: bool,
    reply: AiReply,
}

pub(crate) async fn endpoint(
    State(s): State<Arc<AppState>>,
    Device(device): Device,
    Json(req): Json<AiRequest>,
) -> Result<Json<AiReply>, ApiError> {
    Ok(Json(handle(&s, &device, &req)?))
}

fn fail(error: &str) -> AiReply {
    AiReply {
        error: Some(error.into()),
        finished: true,
        ..Default::default()
    }
}

pub(crate) fn request(p: &AiPlan, force: bool, accept_change: bool) -> AiRequest {
    AiRequest {
        item_id: p.item.clone(),
        version: p.hash.clone(),
        key: p.key.clone(),
        summary: p.summary,
        automatic: false,
        force,
        accept_change,
        action: AiAction::Start,
        job: String::new(),
        revision: 0,
        completed: Vec::new(),
    }
}

fn audience(s: &AppState, p: &AiPlan) -> Result<String, ApiError> {
    Ok(s.store
        .meta_get(&format!("reader-ai.generation.{}", p.key))
        .map_err(ApiError::internal)?
        .unwrap_or_default())
}

fn allow(s: &AppState, device: &str, p: &AiPlan) -> Result<(), ApiError> {
    s.store
        .meta_set(&format!("reader-ai.{}.{}", device, p.key), &audience(s, p)?)
        .map_err(ApiError::internal)
}

fn permitted(s: &AppState, device: &str, p: &AiPlan) -> bool {
    s.store.shared_artifact(&p.key).unwrap_or(false)
        || s.store
            .meta_get(&format!("reader-ai.{}.{}", device, p.key))
            .ok()
            .flatten()
            .is_some_and(|v| audience(s, p).is_ok_and(|current| v == current))
}

pub(crate) fn visible(s: &AppState, device: &str, id: &str, summary: bool) -> bool {
    s.engine
        .ai_plan(id, summary)
        .is_ok_and(|p| permitted(s, device, &p))
}

fn handle(s: &Arc<AppState>, device: &str, req: &AiRequest) -> Result<AiReply, ApiError> {
    let key = &req.key;
    if !req.completed.is_empty()
        && (req.action != AiAction::Start
            || req.force
            || req.summary
            || req.completed.iter().any(|digest| {
                !digest
                    .strip_prefix("ai")
                    .is_some_and(|id| id.len() == 40 && id.bytes().all(|b| b.is_ascii_hexdigit()))
            }))
    {
        return Ok(fail("Invalid completed segment identifiers."));
    }
    if matches!(
        req.action,
        AiAction::Poll | AiAction::Stop | AiAction::Release
    ) {
        let mut jobs = s.jobs.0.lock();
        let Some(job) = jobs.get_mut(key).filter(|j| {
            j.item == req.item_id && j.reply.job == req.job && j.readers.contains(device)
        }) else {
            return Ok(fail(
                "The previous task is no longer available. Check the cached result before retrying.",
            ));
        };
        if job.local {
            if req.action != AiAction::Release {
                return Ok(fail("Local task"));
            }
            if req.revision == 0 {
                jobs.remove(key);
            } else {
                job.reservation = None;
                job.reply.finished = true;
                job.started = Instant::now();
            }
            return Ok(AiReply {
                finished: true,
                ..Default::default()
            });
        }
        if req.action == AiAction::Stop && !job.reply.finished {
            job.readers.remove(device);
            if job.readers.is_empty() {
                s.engine.cancel_translation(&req.item_id);
            }
            let mut current = job.reply.clone();
            current.finished = true;
            return Ok(current);
        }
        if req.revision == job.reply.revision && !job.reply.finished {
            return Ok(AiReply {
                revision: req.revision,
                job: req.job.clone(),
                ..Default::default()
            });
        }
        return Ok(job.reply.clone());
    }
    // Do not trigger downloads or extraction from a paired client's request.
    let Ok(p) = s.engine.ai_plan(&req.item_id, req.summary) else {
        return Ok(fail("Article unavailable on server."));
    };
    if p.hash != req.version || p.key != *key {
        return Ok(fail("Article or language settings differ on server."));
    }
    let cached = p.cached && !req.force;
    let mut status = AiReply {
        matched: true,
        ready: p.ready || cached,
        cached,
        limited: p.limited,
        provider: p.provider.clone(),
        ..Default::default()
    };
    let mut jobs = s.jobs.0.lock();
    jobs.retain(|_, job| {
        job.started.elapsed() < Duration::from_secs(if job.reply.finished { 120 } else { 3600 })
    });
    let active = jobs.get_mut(key).filter(|j| !j.reply.finished);
    if req.automatic
        && (cached || p.partial || active.is_some() && !p.sync)
        && !permitted(s, device, &p)
    {
        status.error = Some("Automatic sharing is disabled for this result.".into());
        status.finished = true;
        status.ready = false;
        return Ok(status);
    }
    if req.action == AiAction::Probe {
        if active.is_some_and(|j| !j.local) {
            status.ready = true;
        }
        return Ok(status);
    }
    // A fast cache hit must not replace the previous job while its last
    // participants are still polling for completion.
    if cached && active.is_none() && req.action == AiAction::Start {
        allow(s, device, &p)?;
        status.finished = true;
        status.complete = true;
        if p.summary {
            let summary = s
                .engine
                .cached_summary(&p.item)
                .map_err(ApiError::internal)?;
            status.summary = summary
                .map(serde_json::to_value)
                .transpose()
                .map_err(ApiError::internal)?;
        } else if let Some(result) = s
            .engine
            .cached_translation(&p.item)
            .map_err(ApiError::internal)?
        {
            status.segments = result.segments;
        }
        return Ok(status);
    }
    if let Some(job) = active {
        if job.local || job.remainder || req.action == AiAction::Claim {
            return Ok(fail("Already running on another device."));
        }
        allow(s, device, &p)?;
        job.readers.insert(device.to_owned());
        return Ok(job.reply.clone());
    }
    if req.automatic && jobs.get(key).is_some_and(|j| j.local && j.reply.finished) {
        return Ok(fail("Another device has already generated this result."));
    }
    let Some(reservation) = s.engine.reserve_ai(key) else {
        return Ok(fail("Another device is generating this result."));
    };
    if req.action == AiAction::Claim {
        if cached {
            return Ok(fail("Another device has already generated this result."));
        }
        status.ready = true;
    } else {
        if !status.ready {
            return Ok(fail("Configure this provider on the server."));
        }
        if !cached && req.automatic && p.limited {
            return Ok(fail("Automatic AI daily limit reached."));
        }
        let opts = RunOptions {
            force: req.force,
            automatic: req.automatic,
            accept_change: req.accept_change,
            server: Some(false),
        };
        if let Err(e) = s.engine.confirm_provider(&p, &p.provider, opts) {
            return Ok(AiReply {
                provider_changed: matches!(e, eddy_core::EngineError::ProviderChanged { .. }),
                ..fail(&e.to_string())
            });
        }
        if !cached && (req.force || !p.partial) {
            s.store
                .meta_set(
                    &format!("reader-ai.generation.{}", p.key),
                    &eddy_model::ids::new_local_id(),
                )
                .map_err(ApiError::internal)?;
        }
        allow(s, device, &p)?;
    }
    // A participant can stop and resume the same mixed translation again.
    // Provider confirmation is checked separately for every model change.
    let remainder = !cached && !req.completed.is_empty();
    status.job = eddy_model::ids::new_local_id();
    jobs.insert(
        key.clone(),
        Job {
            item: p.item.clone(),
            reservation: Some(reservation),
            remainder,
            started: Instant::now(),
            readers: HashSet::from([device.to_owned()]),
            local: req.action == AiAction::Claim,
            reply: status.clone(),
        },
    );
    if req.action == AiAction::Start {
        tokio::spawn(run(
            s.clone(),
            p,
            status.job.clone(),
            if remainder {
                req.completed.clone()
            } else {
                Vec::new()
            },
            RunOptions {
                force: req.force,
                automatic: req.automatic,
                accept_change: req.accept_change,
                server: Some(false),
            },
        ));
    }
    Ok(status)
}

async fn run(s: Arc<AppState>, p: AiPlan, token: String, completed: Vec<String>, opts: RunOptions) {
    let key = p.key.clone();
    let state = s.clone();
    let run_id = token.clone();
    let callback: BatchCallback = Arc::new(move |batch| {
        if let Some(job) = state
            .jobs
            .0
            .lock()
            .get_mut(&key)
            .filter(|j| j.reply.job == run_id)
        {
            job.reply.segments.extend(batch.clone());
            job.reply.revision += 1;
        }
    });
    let result = async {
        if s.jobs
            .0
            .lock()
            .get(&p.key)
            .is_none_or(|j| j.reply.job != token || j.readers.is_empty())
        {
            return Ok(AiReply::default());
        }
        let current = s.engine.ai_plan(&p.item, p.summary)?;
        if current.key != p.key || current.provider != p.provider {
            return Err(eddy_core::EngineError::Invalid(
                "Article or AI settings changed.".into(),
            ));
        }
        let mut out = AiReply {
            complete: true,
            ..Default::default()
        };
        if p.summary {
            let r = s.engine.summarize_routed(&p.item, opts).await?;
            out.summary = Some(serde_json::to_value(r.summary)?);
            out.cached = r.cached;
        } else {
            let r = if completed.is_empty() {
                s.engine
                    .translate_routed(&p.item, opts, Some(callback))
                    .await?
            } else {
                s.engine
                    .remaining_translation(&p, completed, callback)
                    .await?
            };
            out.complete = r.complete;
            out.segments = r.segments;
            out.cached = r.cached;
        }
        Ok::<_, eddy_core::EngineError>(out)
    }
    .await;
    if let Some(job) = s
        .jobs
        .0
        .lock()
        .get_mut(&p.key)
        .filter(|j| j.reply.job == token)
    {
        match result {
            Ok(r) => {
                job.reply.summary = r.summary;
                job.reply.segments = r.segments;
                job.reply.complete = r.complete;
                job.reply.cached = r.cached;
            }
            Err(e) => {
                job.reply.provider_changed =
                    matches!(e, eddy_core::EngineError::ProviderChanged { .. });
                job.reply.error = Some(e.to_string());
            }
        }
        job.reservation = None;
        job.reply.finished = true;
        job.reply.revision += 1;
        job.started = Instant::now();
    }
    s.announce();
}

pub(crate) fn stop_web(s: &AppState, id: &str, device: &str) {
    if let Ok(p) = s.engine.ai_plan(id, false)
        && let Some(j) = s.jobs.0.lock().get_mut(&p.key)
        && !j.local
        && !j.reply.finished
        && j.readers.remove(device)
        && j.readers.is_empty()
    {
        s.engine.cancel_translation(id);
    }
}

pub(crate) async fn web(
    s: &Arc<AppState>,
    device: &str,
    mut req: AiRequest,
    cb: Option<BatchCallback>,
) -> Result<AiReply, ApiError> {
    loop {
        let reply = handle(s, device, &req)?;
        if let Some(e) = reply.error {
            return Err(ApiError::bad(&e));
        }
        if let Some(ref callback) = cb
            && !reply.segments.is_empty()
        {
            callback(&reply.segments)
        }
        if reply.finished {
            return Ok(reply);
        }
        if reply.job.is_empty() {
            return Err(ApiError::bad("Article or AI settings changed."));
        }
        req.job = reply.job;
        req.revision = reply.revision;
        req.action = AiAction::Poll;
        tokio::time::sleep(Duration::from_millis(180)).await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use eddy_core::{AiRole, ProviderSettings, TextFormat};

    #[tokio::test]
    async fn shared_stop_claims_and_budgets() {
        let dir = tempfile::tempdir().unwrap();
        let s = AppState::open(&crate::ServerConfig {
            data_dir: dir.path().into(),
            master_key: [7; 32],
            admin_password: None,
        })
        .unwrap();
        let item = s
            .engine
            .save_text(
                None,
                "An example article for the shared reader.",
                TextFormat::Markdown,
                None,
            )
            .await
            .unwrap();
        let mut settings = s.engine.ai_settings().unwrap();
        settings.translation_provider = Some(ProviderSettings {
            base_url: "http://127.0.0.1:1/v1".into(),
            model: "example".into(),
            ..Default::default()
        });
        settings.translation_daily_limit = 0;
        s.engine.set_ai_settings(settings).unwrap();
        s.engine
            .set_ai_role_key(AiRole::Translation, Some("test"))
            .unwrap();
        let plan = s.engine.ai_plan(&item.item.id, false).unwrap();
        let mut req = request(&plan, false, false);
        req.automatic = true;
        assert!(
            handle(&s, "a", &req)
                .unwrap()
                .error
                .unwrap()
                .contains("limit")
        );
        assert!(s.jobs.0.lock().is_empty());

        req.automatic = false;
        req.version = "another version".into();
        assert!(!handle(&s, "a", &req).unwrap().matched);
        req.version = plan.hash.clone();
        let mut extra = serde_json::to_value(&req).unwrap();
        extra["html"] = "arbitrary web page".into();
        assert!(serde_json::from_value::<AiRequest>(extra).is_err());
        req.completed = vec!["arbitrary web page".into()];
        assert!(handle(&s, "a", &req).unwrap().error.is_some());
        assert!(s.jobs.0.lock().is_empty());
        req.completed.clear();

        req.action = AiAction::Claim;
        let lease = handle(&s, "a", &req).unwrap();
        assert!(lease.ready);
        assert!(handle(&s, "b", &req).unwrap().error.is_some());
        req.action = AiAction::Release;
        req.job = lease.job;
        handle(&s, "a", &req).unwrap();
        req.action = AiAction::Start;
        let first = handle(&s, "a", &req).unwrap();
        let second = handle(&s, "b", &req).unwrap();
        assert!(!first.job.is_empty());
        assert_eq!(first.job, second.job);
        req.action = AiAction::Stop;
        req.job = first.job;
        assert!(handle(&s, "a", &req).unwrap().finished);
        assert_eq!(s.jobs.0.lock()[&plan.key].readers.len(), 1);
        req.action = AiAction::Poll;
        assert!(!handle(&s, "b", &req).unwrap().finished);
        assert!(handle(&s, "a", &req).unwrap().error.is_some());
        req.action = AiAction::Stop;
        assert!(handle(&s, "b", &req).unwrap().finished);
        tokio::task::yield_now().await;
        let jobs = s.jobs.0.lock();
        let job = &jobs[&plan.key];
        assert!(job.reply.finished && !job.reply.complete && job.reply.error.is_none());
        assert_eq!(
            s.engine.ai_role_usage_today(AiRole::Translation).unwrap(),
            0
        );
    }
}
