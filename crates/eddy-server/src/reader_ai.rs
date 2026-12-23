//! In-flight AI work is shared by matching article versions. Responses are
//! read only by participating devices. Completed artifacts live in the store.
use super::{ApiError, AppState, Device};
use axum::{Json, extract::State};
use eddy_core::{AiPlan, BatchCallback, RunOptions, TranslationRun};
use eddy_sync::{AiAction, AiReply, AiRequest};
use parking_lot::Mutex;
use std::{
    collections::{HashMap, HashSet},
    sync::Arc,
    time::{Duration, Instant},
};

#[derive(Default)]
pub(crate) struct Jobs(Mutex<HashMap<String, Job>>);

const CLAIM_TTL: Duration = Duration::from_secs(90);
const FINISHED_TTL: Duration = Duration::from_secs(120);

struct Job {
    item: String,
    last_heartbeat: Instant,
    finished: Option<Instant>,
    summary: bool,
    sync: bool,
    cancelling: bool,
    run: TranslationRun,
    readers: HashSet<String>,
    segment_order: Vec<String>,
    reservation: Option<tokio::sync::OwnedMutexGuard<()>>,
    remainder: bool,
    local: bool,
    reply: AiReply,
}

impl Job {
    fn expired(&self) -> bool {
        match self.finished {
            Some(at) => at.elapsed() >= FINISHED_TTL,
            None => self.local && self.last_heartbeat.elapsed() >= CLAIM_TTL,
        }
    }

    fn finish(&mut self) {
        self.reservation = None;
        self.cancelling = false;
        self.finished = Some(Instant::now());
        self.reply.finished = true;
    }

    fn stop(&mut self, device: &str) {
        if !self.local
            && !self.summary
            && !self.reply.finished
            && self.readers.remove(device)
            && self.readers.is_empty()
        {
            self.cancelling = true;
            self.run.cancel();
        }
    }
}

// Release abandoned reservations even if the next model request comes
// from server ingestion rather than a paired reader.
async fn expire_claim(state: std::sync::Weak<AppState>, key: String, generation: String) {
    let mut delay = CLAIM_TTL;
    loop {
        tokio::time::sleep(delay).await;
        let Some(s) = state.upgrade() else { return };
        let mut jobs = s.jobs.0.lock();
        let Some(job) = jobs
            .get(&key)
            .filter(|j| j.reply.job == generation && !j.reply.finished)
        else {
            return;
        };
        delay = CLAIM_TTL.saturating_sub(job.last_heartbeat.elapsed());
        if delay.is_zero() {
            jobs.remove(&key);
            return;
        }
    }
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
    handle_as(s, device, device, req)
}

// Sharing permissions belong to the paired device. Participation and stop
// belong to an individual request (tabs can share a device cookie).
fn handle_as(
    s: &Arc<AppState>,
    device: &str,
    reader: &str,
    req: &AiRequest,
) -> Result<AiReply, ApiError> {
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
        if jobs.get(key).is_some_and(Job::expired) {
            jobs.remove(key);
        }
        let released = || AiReply {
            finished: true,
            ..Default::default()
        };
        let Some(job) = jobs.get_mut(key).filter(|j| j.reply.job == req.job) else {
            // An old release must never remove a replacement generation.
            if req.action == AiAction::Release {
                return Ok(released());
            }
            return Ok(fail(
                "The previous task is no longer available. Check the cached result before retrying.",
            ));
        };
        if job.item != req.item_id || job.summary != req.summary || !job.readers.contains(reader) {
            return Ok(fail("Not a participant in this task."));
        }
        if job.local {
            match req.action {
                AiAction::Poll if !job.reply.finished => {
                    job.last_heartbeat = Instant::now();
                    return Ok(job.reply.clone());
                }
                AiAction::Release => {
                    if !job.reply.finished {
                        if req.revision == 0 {
                            jobs.remove(key);
                        } else {
                            job.finish();
                        }
                    }
                    return Ok(released());
                }
                _ => return Ok(fail("Local claim unavailable.")),
            }
        }
        if req.action == AiAction::Release || (req.action == AiAction::Stop && job.summary) {
            return Ok(fail("Invalid action for this task."));
        }
        if req.action == AiAction::Stop && !job.reply.finished {
            job.stop(reader);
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
    jobs.retain(|_, job| !job.expired());
    let active = jobs.get_mut(key).filter(|j| !j.reply.finished);
    if active.as_ref().is_some_and(|j| j.cancelling) {
        return Ok(AiReply {
            matched: true,
            ..fail("Translation is stopping. Retry after it finishes.")
        });
    }
    let private_job = active
        .as_ref()
        .is_some_and(|j| !j.sync && !j.readers.contains(reader));
    if req.automatic && (private_job || (cached || p.partial) && !permitted(s, device, &p)) {
        status.error = Some("Automatic sharing is disabled for this result.".into());
        status.finished = true;
        status.ready = false;
        return Ok(status);
    }
    if req.action == AiAction::Probe {
        if let Some(job) = active.filter(|j| !j.local) {
            status.ready = true;
            status.provider.clone_from(&job.reply.provider);
            status.limited = false;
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
        job.readers.insert(reader.to_owned());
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
    let token = TranslationRun::default();
    jobs.insert(
        key.clone(),
        Job {
            item: p.item.clone(),
            reservation: Some(reservation),
            remainder,
            last_heartbeat: Instant::now(),
            finished: None,
            summary: p.summary,
            sync: p.sync,
            cancelling: false,
            run: token.clone(),
            readers: HashSet::from([reader.to_owned()]),
            segment_order: Vec::new(),
            local: req.action == AiAction::Claim,
            reply: status.clone(),
        },
    );
    if req.action == AiAction::Claim {
        tokio::spawn(expire_claim(
            Arc::downgrade(s),
            key.clone(),
            status.job.clone(),
        ));
    } else {
        tokio::spawn(run(
            s.clone(),
            p,
            status.job.clone(),
            token,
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

async fn run(
    s: Arc<AppState>,
    p: AiPlan,
    token: String,
    handle: TranslationRun,
    completed: Vec<String>,
    opts: RunOptions,
) {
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
            for (id, text) in batch {
                if job
                    .reply
                    .segments
                    .insert(id.clone(), text.clone())
                    .is_none()
                {
                    job.segment_order.push(id.clone());
                }
            }
            job.reply.revision += 1;
        }
    });
    let result = s
        .engine
        .execute_ai_plan(&p, opts, Some(callback), &handle, &completed)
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
        job.finish();
        job.reply.revision += 1;
    }
    s.announce();
}

pub(crate) fn stop_web(s: &AppState, plan: &AiPlan, device: &str, request_id: &str) {
    if let Some(j) = s.jobs.0.lock().get_mut(&plan.key) {
        j.stop(&format!("{device}:{request_id}"));
    }
}

pub(crate) struct WebJob {
    state: Arc<AppState>,
    key: String,
    generation: String,
    reader: String,
    first: Option<AiReply>,
    offset: usize,
}

pub(crate) fn start_web(
    s: &Arc<AppState>,
    device: &str,
    request_id: &str,
    req: AiRequest,
) -> Result<WebJob, ApiError> {
    let reader = format!("{device}:{request_id}");
    let first = handle_as(s, device, &reader, &req)?;
    Ok(WebJob {
        state: s.clone(),
        key: req.key,
        generation: first.job.clone(),
        reader,
        offset: first.segments.len(),
        first: Some(first),
    })
}

impl WebJob {
    pub(crate) async fn next(&mut self) -> AiReply {
        if let Some(first) = self.first.take() {
            return first;
        }
        loop {
            tokio::time::sleep(Duration::from_millis(180)).await;
            let jobs = self.state.jobs.0.lock();
            let Some(job) = jobs
                .get(&self.key)
                .filter(|j| j.reply.job == self.generation)
            else {
                return fail("The reader task is no longer available.");
            };
            if !job.readers.contains(&self.reader) {
                return fail("Translation stopped.");
            }
            if job.reply.finished {
                // One final snapshot includes prior cached work on resume.
                return job.reply.clone();
            }
            if self.offset < job.segment_order.len() {
                let segments = job.segment_order[self.offset..]
                    .iter()
                    .map(|id| (id.clone(), job.reply.segments[id].clone()))
                    .collect();
                self.offset = job.segment_order.len();
                return AiReply {
                    segments,
                    ..Default::default()
                };
            }
        }
    }
}

impl Drop for WebJob {
    fn drop(&mut self) {
        // Leaving detaches without cancelling the server's work.
        if let Some(job) = self
            .state
            .jobs
            .0
            .lock()
            .get_mut(&self.key)
            .filter(|j| j.reply.job == self.generation)
        {
            job.readers.remove(&self.reader);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use eddy_core::{AiRole, ProviderSettings, TextFormat};

    async fn fixture() -> (tempfile::TempDir, Arc<AppState>, AiPlan) {
        let dir = tempfile::tempdir().unwrap();
        let s = AppState::open(&crate::ServerConfig {
            data_dir: dir.path().into(),
            master_key: [7; 32],
            admin_password: None,
            server_url: None,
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
        settings.summary_provider = settings.translation_provider.clone();
        settings.translation_daily_limit = Some(0);
        s.engine.set_ai_settings(settings).unwrap();
        s.engine
            .set_ai_role_key(AiRole::Translation, Some("test"))
            .unwrap();
        let plan = s.engine.ai_plan(&item.item.id, false).unwrap();
        s.engine
            .set_ai_role_key(AiRole::Summary, Some("test"))
            .unwrap();
        (dir, s, plan)
    }

    #[tokio::test]
    async fn shared_stop_claims_and_budgets() {
        let (_dir, s, plan) = fixture().await;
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
        assert!(s.jobs.0.lock()[&plan.key].cancelling);
        assert!(s.engine.reserve_ai(&plan.key).is_none());
        for action in [AiAction::Start, AiAction::Claim] {
            req.action = action;
            assert!(
                handle(&s, "c", &req)
                    .unwrap()
                    .error
                    .unwrap()
                    .contains("stopping")
            );
        }
        tokio::task::yield_now().await;
        assert!(s.engine.reserve_ai(&plan.key).is_some());
        let jobs = s.jobs.0.lock();
        let job = &jobs[&plan.key];
        assert!(job.reply.finished && !job.reply.complete && job.reply.error.is_none());
        assert_eq!(
            s.engine.ai_role_usage_today(AiRole::Translation).unwrap(),
            0
        );
    }

    #[tokio::test]
    async fn heartbeat_belongs_to_one_claim_generation_and_release_is_idempotent() {
        let (_dir, s, plan) = fixture().await;
        let mut claim = request(&plan, false, false);
        claim.action = AiAction::Claim;
        let first = handle(&s, "a", &claim).unwrap();
        assert!(first.ready);
        let mut poll = claim.clone();
        poll.job = first.job;
        poll.action = AiAction::Poll;
        let age =
            |d| s.jobs.0.lock().get_mut(&plan.key).unwrap().last_heartbeat = Instant::now() - d;
        age(CLAIM_TTL - Duration::from_secs(5));
        assert!(handle(&s, "b", &poll).unwrap().error.is_some());
        assert!(handle(&s, "a", &poll).unwrap().ready);
        assert!(s.jobs.0.lock()[&plan.key].last_heartbeat.elapsed() < Duration::from_secs(5));
        assert!(handle(&s, "b", &claim).unwrap().error.is_some());
        age(CLAIM_TTL);
        assert!(handle(&s, "a", &poll).unwrap().error.is_some());
        let second = handle(&s, "a", &claim).unwrap();
        assert!(second.ready);
        assert_ne!(poll.job, second.job);
        assert!(handle(&s, "a", &poll).unwrap().error.is_some());
        poll.action = AiAction::Release;
        assert!(handle(&s, "a", &poll).unwrap().error.is_none());
        assert_eq!(s.jobs.0.lock()[&plan.key].reply.job, second.job);
        poll.job = second.job;
        assert!(handle(&s, "b", &poll).unwrap().error.is_some());
        for _ in 0..2 {
            let released = handle(&s, "a", &poll).unwrap();
            assert!(released.finished && released.error.is_none());
        }
        assert!(s.engine.reserve_ai(&plan.key).is_some());
    }

    #[tokio::test]
    async fn summary_stop_cannot_cancel_translation_or_leak_private_run_after_sync_toggle() {
        let (_dir, s, plan) = fixture().await;
        let mut settings = s.engine.ai_settings().unwrap();
        settings.sync_translations = false;
        s.engine.set_ai_settings(settings.clone()).unwrap();
        let mut translation = request(&plan, false, false);
        let start = handle(&s, "a", &translation).unwrap();
        assert!(!start.job.is_empty());
        let summary = s.engine.ai_plan(&plan.item, true).unwrap();
        let mut stop = request(&summary, false, false);
        stop.job = handle(&s, "a", &stop).unwrap().job;
        assert!(!stop.job.is_empty());
        stop.action = AiAction::Stop;
        assert!(handle(&s, "a", &stop).unwrap().error.is_some());
        stop.summary = false;
        assert!(handle(&s, "a", &stop).unwrap().error.is_some());
        assert!(!s.jobs.0.lock()[&plan.key].cancelling);
        settings.sync_translations = true;
        s.engine.set_ai_settings(settings).unwrap();
        s.jobs.0.lock().get_mut(&plan.key).unwrap().last_heartbeat =
            Instant::now() - Duration::from_secs(4000);
        translation.automatic = true;
        assert!(
            handle(&s, "b", &translation)
                .unwrap()
                .error
                .unwrap()
                .contains("sharing")
        );
        translation.automatic = false;
        assert_eq!(handle(&s, "b", &translation).unwrap().job, start.job);
        assert!(!s.jobs.0.lock()[&plan.key].sync);
        assert!(!s.jobs.0.lock()[&summary.key].cancelling);
    }

    #[tokio::test]
    async fn provider_confirmation_is_typed_in_the_server_reply() {
        let (_dir, s, plan) = fixture().await;
        s.store
            .put_ai_artifact(
                &format!("{}.partial", plan.key),
                &plan.item,
                "translation_partial",
                &plan.hash,
                Some(&plan.language),
                None,
                "{}",
                false,
            )
            .unwrap();
        s.store
            .meta_set(&format!("{}.source", plan.key), "previous")
            .unwrap();
        let reply = handle(&s, "a", &request(&plan, false, false)).unwrap();
        assert!(reply.finished && reply.provider_changed && reply.error.is_some());
        assert!(s.jobs.0.lock().is_empty());
    }

    #[tokio::test]
    async fn paired_client_with_no_local_budget_leaves_server_to_finish_its_own_batch() {
        use eddy_core::{AiKeyAction, Engine, MemoryPlatform};
        use wiremock::{Mock, MockServer, ResponseTemplate, matchers::method};

        let (_dir, s, _) = fixture().await;
        let local_dir = tempfile::tempdir().unwrap();
        let local = Engine::open(
            local_dir.path(),
            Arc::new(MemoryPlatform::default()),
            Default::default(),
        )
        .unwrap();
        let body = (0..24)
            .map(|i| format!("A walk through the mountains, paragraph {i}."))
            .collect::<Vec<_>>()
            .join("\n\n");
        let id = s
            .engine
            .save_text(None, &body, TextFormat::Markdown, None)
            .await
            .unwrap()
            .item
            .id;
        let model = MockServer::start().await;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let router = crate::router(s.clone());
        let server = tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
        let code = crate::create_pairing_code(&s.store, Duration::from_secs(60)).unwrap();
        local.connect_server(&url, &code, "test").await.unwrap();
        local.document(&id).await.unwrap().unwrap();
        for (engine, limit) in [(&s.engine, 1), (&local, 0)] {
            let mut settings = engine.ai_settings().unwrap();
            settings.translation_provider = Some(ProviderSettings {
                base_url: model.uri(),
                model: "translator".into(),
                max_concurrency: 1,
                ..Default::default()
            });
            settings.local_translation_enabled = true;
            settings.translation_daily_limit = Some(limit);
            engine
                .commit_ai_settings(settings, AiKeyAction::Set("test".into()), AiKeyAction::Keep)
                .unwrap();
        }
        let reader = local.clone();
        let item = id.clone();
        Mock::given(method("POST"))
            .respond_with(move |req: &wiremock::Request| {
                reader.leave_translation(&item);
                let payload: serde_json::Value = serde_json::from_slice(&req.body).unwrap();
                let content = payload["messages"][1]["content"]
                    .as_str()
                    .unwrap()
                    .lines()
                    .filter(|line| line.starts_with("<<<"))
                    .map(|line| format!("{line}\nTranslated paragraph\n"))
                    .collect::<String>();
                ResponseTemplate::new(200)
                    .set_body_json(serde_json::json!({"choices":[{"message":{"content":content}}]}))
            })
            .mount(&model)
            .await;
        let result = local
            .translate_routed(
                &id,
                RunOptions {
                    automatic: true,
                    ..Default::default()
                },
                None,
            )
            .await
            .unwrap();
        assert!(!result.complete);
        let key = s.engine.ai_plan(&id, false).unwrap().key;
        tokio::time::timeout(Duration::from_secs(5), async {
            while !s.jobs.0.lock()[&key].reply.finished {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();
        assert_eq!(s.jobs.0.lock()[&key].readers.len(), 1);
        let saved = s.engine.cached_translation(&id).unwrap().unwrap();
        assert!(!saved.complete && !saved.segments.is_empty());
        assert_eq!(local.ai_role_usage_today(AiRole::Translation).unwrap(), 0);
        assert_eq!(
            s.engine.ai_role_usage_today(AiRole::Translation).unwrap(),
            1
        );
        server.abort();
    }
}
