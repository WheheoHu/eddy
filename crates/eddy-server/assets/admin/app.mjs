import { api, UnauthorizedError } from "./api.mjs";
import { ago, bytes, day, span } from "./format.mjs";
import {
  ALL_FIELD_IDS,
  DEFAULT_FIELD_IDS,
  KEY_SLOTS,
  VIDEO_STAGES,
  blurField,
  buildOverrideUpdate,
  createDraft,
  displayField,
  displayKey,
  hasAnyPersistedOverride,
  isDraftDirty,
  resetField,
  resetKey,
  resetStage,
  setFieldValue,
  setKeyValue,
  stageHasResettable,
  undoField,
  undoKey,
} from "./video-config.mjs";

const $ = (id) => document.getElementById(id);

const JOB_STATUS = {
  queued: ["", "Queued"],
  running: ["busy", "Running"],
  succeeded: ["good", "Done"],
  failed: ["bad", "Failed"],
  canceled: ["warn", "Canceled"],
};

const VALID_VIEWS = new Set(["overview", "devices", "freshrss", "video"]);

let state = null;
let pollTimer = null;
let lastOk = 0;
let codeExpires = 0;
let codeTimer = null;
let pairingLink = "";

let activeView = "overview";
let activeVideoTab = "jobs";
let accountPrefilledFor = null;

let videoDraft = createDraft();
let lastConfigSnapshot = "";
let stagesBuilt = false;

function el(tag, props, ...children) {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (k === "class") node.className = v;
    else if (k === "onclick") node.addEventListener("click", v);
    else if (v !== false && v != null) node.setAttribute(k, v === true ? "" : String(v));
  }
  for (const c of children) {
    if (c != null) node.append(c);
  }
  return node;
}

function setStatusTag(node, kind, text) {
  node.replaceChildren(
    el("span", { class: "dot" + (kind ? " " + kind : ""), "aria-hidden": "true" }),
    el("span", null, text),
  );
}

function setDot(node, kind) {
  node.className = "dot" + (kind ? " " + kind : "");
}

function renderFacts(target, pairs) {
  target.replaceChildren(
    ...pairs.map(([k, v, title, wide]) =>
      el(
        "div",
        wide ? { class: "wide" } : null,
        el("dt", null, k),
        el("dd", title ? { title } : null, v),
      ),
    ),
  );
}

let toastTimer = null;
function toast(text) {
  const t = $("toast");
  t.textContent = text;
  t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => {
    t.hidden = true;
  }, 4500);
}

function confirmAction({ title, message, okLabel = "Confirm", danger = true }) {
  const dialog = $("confirm-dialog");
  if (!dialog || typeof dialog.showModal !== "function") {
    return Promise.resolve(window.confirm(message));
  }
  $("confirm-title").textContent = title;
  $("confirm-message").textContent = message;
  const okBtn = $("confirm-ok");
  okBtn.textContent = okLabel;
  okBtn.className = danger ? "btn danger" : "btn primary";
  return new Promise((resolve) => {
    const onClose = () => {
      dialog.removeEventListener("close", onClose);
      resolve(dialog.returnValue === "ok");
    };
    dialog.addEventListener("close", onClose);
    dialog.showModal();
  });
}

/* ---------- Navigation & Hash Routing ---------- */

function parseHash() {
  const raw = (window.location.hash || "").replace(/^#\/?/, "");
  if (!raw) return { view: "overview", videoTab: activeVideoTab };
  const [section, sub] = raw.split("/");
  if (!VALID_VIEWS.has(section)) return { view: "overview", videoTab: activeVideoTab };
  if (section === "video") {
    return {
      view: "video",
      videoTab: sub === "config" ? "config" : sub === "jobs" ? "jobs" : activeVideoTab,
    };
  }
  return { view: section, videoTab: activeVideoTab };
}

function setRoute(view, videoTab, updateHash = true) {
  activeView = VALID_VIEWS.has(view) ? view : "overview";
  if (videoTab === "jobs" || videoTab === "config") {
    activeVideoTab = videoTab;
  }

  for (const btn of document.querySelectorAll(".nav-item[data-nav]")) {
    const isCurrent = btn.dataset.nav === activeView;
    if (isCurrent) {
      btn.setAttribute("aria-current", "page");
      btn.scrollIntoView({ block: "nearest", inline: "nearest" });
    } else {
      btn.removeAttribute("aria-current");
    }
  }

  for (const v of VALID_VIEWS) {
    const panel = $("view-" + v);
    if (panel) panel.hidden = v !== activeView;
  }

  const jobsPanel = $("video-panel-jobs");
  const configPanel = $("video-panel-config");
  const tabJobs = $("tab-video-jobs");
  const tabConfig = $("tab-video-config");
  if (jobsPanel && configPanel && tabJobs && tabConfig) {
    const showConfig = activeVideoTab === "config";
    jobsPanel.hidden = showConfig;
    configPanel.hidden = !showConfig;
    tabJobs.setAttribute("aria-selected", String(!showConfig));
    tabConfig.setAttribute("aria-selected", String(showConfig));
  }

  if (updateHash) {
    const nextHash = activeView === "video"
      ? (activeVideoTab === "config" ? "#video/config" : "#video")
      : "#" + activeView;
    if (window.location.hash !== nextHash) {
      history.replaceState(null, "", nextHash);
    }
  }
}

/* ---------- Renderers ---------- */

function freshStatusDescriptor(f) {
  if (!f.account) return ["warn", "No account"];
  if (f.refreshing) return ["busy", "Refreshing"];
  if (f.last_error) return ["bad", "Last refresh failed"];
  if (f.loading_history) return ["busy", "Loading older articles"];
  return ["good", "Up to date"];
}

function renderSidebarAndOverview(s) {
  const now = s.service.now;
  $("version").textContent = "Core " + s.service.version;

  // Sidebar indicators
  setDot($("nav-dot-overview"), s.service.healthy ? "good" : "bad");
  $("nav-count-devices").textContent = String(s.devices.length);

  const [freshKind, freshText] = freshStatusDescriptor(s.freshrss);
  setDot($("nav-dot-freshrss"), freshKind);

  const activeJobs = s.video.jobs.filter(
    (j) => j.status === "queued" || j.status === "running",
  ).length;
  const videoCount = $("nav-badge-video");
  const videoDot = $("nav-dot-video");
  if (activeJobs > 0) {
    videoCount.textContent = String(activeJobs);
    videoCount.hidden = false;
    videoDot.hidden = true;
  } else {
    videoCount.hidden = true;
    videoDot.hidden = false;
    setDot(videoDot, s.video.capable ? "good" : "");
  }

  // Overview header & summary tiles
  setStatusTag(
    $("service-status"),
    s.service.healthy ? "good" : "bad",
    s.service.healthy ? "Running" : "Database unavailable",
  );

  $("sum-devices-count").textContent = String(s.devices.length);
  $("sum-devices-sub").textContent = s.service.live_connections === 1
    ? "1 connected now"
    : s.service.live_connections + " connected now";

  setStatusTag($("sum-fresh-status"), freshKind, freshText);
  $("sum-fresh-sub").textContent = s.freshrss.account
    ? s.freshrss.feeds.toLocaleString() + " feeds · " + s.freshrss.articles.toLocaleString() + " articles"
    : "No FreshRSS account configured";

  setStatusTag(
    $("sum-video-status"),
    activeJobs > 0 ? "busy" : s.video.capable ? "good" : "",
    activeJobs > 0
      ? activeJobs + " active"
      : s.video.capable
        ? "Ready"
        : "Not set up",
  );
  const vc = s.video.config;
  $("sum-video-sub").textContent = s.video.capable
    ? (vc.stage2.model.effective || "Stage 2 ready") + " · " + vc.target_language.effective
    : "Configure Stage 2 to enable server jobs";

  renderFacts($("service-facts"), [
    ["Uptime", span((now - s.service.started_at) / 1000)],
    [
      "Sync protocol",
      s.service.min_protocol === s.service.protocol
        ? String(s.service.protocol)
        : s.service.protocol + " (accepts " + s.service.min_protocol + "+)",
    ],
    ["Document schema", "v" + s.service.doc_schema],
    ["Changes stored", s.service.ops_count.toLocaleString(), "Cursor " + s.service.cursor.toLocaleString()],
    [
      "Connected now",
      s.service.live_connections + (s.service.live_connections === 1 ? " device" : " devices"),
    ],
    ["Database", bytes(s.service.database_bytes)],
    ["Content", bytes(s.service.content_bytes)],
    ["Search index", bytes(s.service.index_bytes)],
    ["Server ID", el("span", { class: "mono" }, s.service.server_id.slice(0, 8)), s.service.server_id],
    ["Server URL", s.service.server_url || "Auto (IP / request host)", null, true],
  ]);
}

function deviceProtocol(d) {
  const kind = d.client_kind === "web" ? "Web / PWA" : "Native";
  const subtitle = el("div", { class: "muted small" }, kind + " · Protocol ");
  if (d.last_protocol == null) {
    subtitle.append("unknown");
  } else {
    subtitle.append("v" + d.last_protocol + " · ");
    subtitle.append(d.protocol_status === "upgrade_required"
      ? el("strong", { class: "error-text" }, "Upgrade required")
      : "Compatible");
  }
  return subtitle;
}

function renderDevices(s) {
  const now = s.service.now;
  $("devices-meta").textContent = s.devices.length
    ? s.devices.length + (s.devices.length === 1 ? " device" : " devices")
    : "";

  const tbody = $("devices");
  if (!s.devices.length) {
    tbody.replaceChildren(
      el(
        "tr",
        null,
        el("td", { colspan: "5", class: "empty" }, "No devices paired yet. Create a pairing code above to add one."),
      ),
    );
    return;
  }

  tbody.replaceChildren(
    ...s.devices.map((d) =>
      el(
        "tr",
        null,
        el(
          "td",
          { class: "wrap" },
          d.name || "Unnamed",
          deviceProtocol(d),
          el("div", { class: "muted small mono", title: d.id }, d.id.slice(0, 8)),
        ),
        el("td", null, day(d.created_at)),
        el("td", null, ago(d.last_seen, now)),
        el(
          "td",
          {
            title: d.synced_at == null
              ? "This device has not synced since the server started."
              : "Last synced " + ago(d.synced_at, now),
          },
          d.behind == null
            ? "—"
            : d.behind === 0
              ? "Up to date"
              : d.behind.toLocaleString() + " behind",
        ),
        el(
          "td",
          null,
          el("button", { type: "button", class: "btn small danger", onclick: () => revokeDevice(d) }, "Revoke"),
        ),
      ),
    ),
  );
}

function renderFreshRss(s) {
  const now = s.service.now;
  const f = s.freshrss;
  const [kind, text] = freshStatusDescriptor(f);
  setStatusTag($("fresh-status"), kind, text);

  renderFacts($("fresh-facts"), [
    ["Account", f.account ? f.account.username + " · " + f.account.base_url : "Not set", null, true],
    ["Last refresh", ago(f.last_refresh, now)],
    ["Refreshes every", f.interval ? span(f.interval) : "Not scheduled"],
    ["Feeds", f.feeds.toLocaleString()],
    ["Articles", f.articles.toLocaleString()],
  ]);

  const errBox = $("fresh-error");
  errBox.hidden = !f.last_error;
  errBox.textContent = f.last_error || "";

  $("refresh").disabled = !f.account || f.refreshing;
  $("account-mode-hint").textContent = f.account ? "Update credentials" : "Not connected";

  // Prefill active FreshRSS address and username once per account change
  // without clobbering what the user is typing.
  const acctKey = f.account ? f.account.base_url + "\0" + f.account.username : "";
  const formFocused = $("account-form").contains(document.activeElement);
  if (acctKey !== accountPrefilledFor && !formFocused) {
    $("acct-url").value = f.account ? f.account.base_url : "";
    $("acct-user").value = f.account ? f.account.username : "";
    $("acct-pass").placeholder = f.account ? "Enter API password to update" : "API password";
    accountPrefilledFor = acctKey;
  }
}

function jobRow(j, now) {
  const [kind, label] = JOB_STATUS[j.status] || ["", j.status];
  const active = j.status === "queued" || j.status === "running";
  const statusTd = el("td", { class: "wrap" });
  const tag = el("span", { class: "status-tag compact" });
  setStatusTag(tag, kind, label);
  statusTd.append(tag);

  if (j.status === "running") {
    const text = j.total_chapters
      ? j.phase + " · " + j.completed_chapters + " of " + j.total_chapters + " chapters"
      : j.phase;
    statusTd.append(el("div", { class: "muted small job-meta" }, text));
    if (j.total_chapters) {
      statusTd.append(
        el("progress", {
          class: "job-progress",
          value: String(j.completed_chapters),
          max: String(j.total_chapters),
        }),
      );
    }
  }
  if (j.detail && active) {
    statusTd.append(el("div", { class: "muted small job-meta" }, j.detail));
  }
  if (j.error) {
    statusTd.append(el("div", { class: "error-text small job-meta" }, j.error));
  }

  const actions = el("div", { class: "row-actions" });
  if (active) {
    actions.append(
      el("button", { type: "button", class: "btn small", onclick: () => jobAction(j, "cancel") }, "Cancel"),
    );
  } else {
    if (j.status !== "succeeded") {
      actions.append(
        el("button", { type: "button", class: "btn small", onclick: () => jobAction(j, "retry") }, "Retry"),
      );
    } else if (j.can_rewrite_chapters) {
      actions.append(
        el(
          "button",
          {
            type: "button",
            class: "btn small",
            onclick: () => jobAction(j, "retry", { from_stage: "write_chapters" }),
          },
          "Rewrite",
        ),
      );
    }
    actions.append(
      el("button", { type: "button", class: "btn small", onclick: () => jobAction(j, "dismiss") }, "Clear"),
    );
  }

  return el(
    "tr",
    null,
    el("td", { class: "wrap" }, j.title || "Untitled", el("div", { class: "muted small" }, j.source)),
    statusTd,
    el("td", null, ago(j.updated_at, now)),
    el("td", null, actions),
  );
}

function renderVideoJobs(s) {
  const now = s.service.now;
  const v = s.video;
  const vc = v.config;

  setStatusTag($("video-status"), v.capable ? "good" : "", v.capable ? "Ready" : "Not set up");
  $("video-setup-callout").hidden = v.capable;
  $("video-submit-panel").hidden = !v.capable;
  $("video-quick-meta").textContent = v.capable
    ? (vc.stage2.model.effective || "Stage 2") + " · " + vc.target_language.effective
    : "";

  renderFacts($("video-facts"), [
    ["ffmpeg", vc.toolchain.ffmpeg_version || vc.toolchain.ffmpeg_path || "Not found"],
    ["yt-dlp", vc.toolchain.yt_dlp_version || vc.toolchain.yt_dlp_path || "Not found"],
    ["ASR", vc.has_asr ? "Configured" : "Not set"],
    ["Stage 2", vc.stage2.configured ? (vc.stage2.model.effective || "Ready") : "Not set"],
  ]);

  $("jobs-meta").textContent = v.jobs.length
    ? v.jobs.length + (v.jobs.length === 1 ? " job" : " jobs")
    : "";

  const jobs = $("jobs");
  if (!v.jobs.length) {
    jobs.replaceChildren(
      el("tr", null, el("td", { colspan: "4", class: "empty" }, "No video jobs yet.")),
    );
    return;
  }
  jobs.replaceChildren(...v.jobs.map((j) => jobRow(j, now)));
}

/* ---------- Video Configuration Form ---------- */

function fieldElementId(id) {
  return "vc-" + id;
}

function keyElementId(slot) {
  return "vc-key-" + slot;
}

function ensureStageCards() {
  if (stagesBuilt) return;
  const host = $("vc-stages");
  host.replaceChildren();

  for (const st of VIDEO_STAGES) {
    const k = st.key;
    const card = el(
      "section",
      { class: "stage-card", id: "vc-card-" + k },
      el(
        "div",
        { class: "stage-head" },
        el(
          "div",
          null,
          el(
            "div",
            { class: "stage-title-row" },
            el("h3", null, st.title),
            el(
              "span",
              { class: "stage-role-tag" + (st.required ? " required" : "") },
              st.roleTag,
            ),
            el("span", { class: "status-tag compact", id: "vc-status-" + k }),
          ),
          el("p", { class: "muted small stage-sub" }, st.subtitle),
        ),
        el(
          "div",
          { class: "stage-actions" },
          el(
            "button",
            { type: "button", class: "btn small", id: "vc-test-" + k, onclick: () => testStage(k) },
            "Test",
          ),
          el(
            "button",
            {
              type: "button",
              class: "btn small",
              id: "vc-reset-stage-" + k,
              onclick: () => {
                if (!state) return;
                resetStage(state.video.config, videoDraft, k);
                syncVideoConfigUI(state.video.config, true, true);
              },
            },
            "Reset to ENV",
          ),
        ),
      ),
      el(
        "div",
        { class: "field-grid cols-2" },
        el(
          "div",
          { class: "field" },
          el(
            "div",
            { class: "field-top" },
            el("label", { class: "field-label", for: fieldElementId(k + ".protocol") }, "Protocol"),
            el("span", { class: "field-badge", id: "badge-" + k + ".protocol" }),
          ),
          el(
            "select",
            { id: fieldElementId(k + ".protocol"), "data-vc-field": k + ".protocol" },
            el("option", { value: "auto" }, "Automatic"),
            el("option", { value: "openai" }, "OpenAI (/v1)"),
            el("option", { value: "gemini" }, "Gemini (/v1beta)"),
          ),
        ),
        el(
          "div",
          { class: "field" },
          el(
            "div",
            { class: "field-top" },
            el("label", { class: "field-label", for: fieldElementId(k + ".url") }, "API URL"),
            el("span", { class: "field-badge", id: "badge-" + k + ".url" }),
          ),
          el("input", {
            id: fieldElementId(k + ".url"),
            type: "url",
            placeholder: st.urlPlaceholder,
            autocomplete: "off",
            "data-vc-field": k + ".url",
          }),
        ),
        el(
          "div",
          { class: "field" },
          el(
            "div",
            { class: "field-top" },
            el("label", { class: "field-label", for: fieldElementId(k + ".model") }, "Model"),
            el("span", { class: "field-badge", id: "badge-" + k + ".model" }),
          ),
          el("input", {
            id: fieldElementId(k + ".model"),
            type: "text",
            placeholder: st.modelPlaceholder,
            autocomplete: "off",
            "data-vc-field": k + ".model",
          }),
        ),
        el(
          "div",
          { class: "field" },
          el(
            "div",
            { class: "field-top" },
            el("label", { class: "field-label", for: keyElementId(k) }, "API Key"),
            el("span", { class: "field-badge", id: "badge-key-" + k }),
          ),
          el("input", {
            id: keyElementId(k),
            type: "password",
            placeholder: st.keyPlaceholder,
            autocomplete: "new-password",
            "data-vc-key": k,
          }),
        ),
      ),
      el("div", { class: "test-note muted", id: "vc-note-" + k, hidden: true, "aria-live": "polite" }),
    );
    host.append(card);
  }

  // Attach data attributes to static default inputs as well
  for (const id of DEFAULT_FIELD_IDS) {
    const node = $(fieldElementId(id));
    if (node) node.dataset.vcField = id;
  }
  $("vc-key-default").dataset.vcKey = "default";

  stagesBuilt = true;
}

function renderFieldBadge(target, view, onReset, onUndo) {
  const nodes = [];
  if (view.badgeKind === "override" || view.badgeKind === "modified" || view.badgeKind === "reset") {
    nodes.push(el("span", { class: "badge-chip " + view.badgeKind }, view.badgeText));
  } else if (view.badgeKind === "env" || view.badgeKind === "inherited") {
    nodes.push(el("span", { class: "badge-muted" }, view.badgeText));
  }

  if (view.canReset) {
    nodes.push(
      el(
        "button",
        {
          type: "button",
          class: "field-action",
          title: view.resetTitle || "Reset to ENV",
          onclick: onReset,
        },
        "Reset",
      ),
    );
  } else if (view.canUndo) {
    nodes.push(
      el(
        "button",
        {
          type: "button",
          class: "field-action",
          title: "Undo unsaved change",
          onclick: onUndo,
        },
        "Undo",
      ),
    );
  }

  target.replaceChildren(...nodes);
}

function syncVideoConfigUI(vc, syncInputValues, forceAll = false) {
  ensureStageCards();

  for (const id of ALL_FIELD_IDS) {
    const view = displayField(vc, videoDraft, id);
    const input = $(fieldElementId(id));
    if (
      syncInputValues &&
      input &&
      (forceAll || input !== document.activeElement) &&
      input.value !== view.value
    ) {
      input.value = view.value;
    }
    const badge = $("badge-" + id);
    if (badge) {
      renderFieldBadge(
        badge,
        view,
        () => {
          resetField(vc, videoDraft, id);
          syncVideoConfigUI(vc, true, true);
        },
        () => {
          undoField(videoDraft, id);
          syncVideoConfigUI(vc, true, true);
        },
      );
    }
  }

  const stageMap = Object.fromEntries(VIDEO_STAGES.map((s) => [s.key, s]));
  for (const slot of KEY_SLOTS) {
    const emptyPh = slot === "default" ? "Enter API key" : stageMap[slot].keyPlaceholder;
    const view = displayKey(vc, videoDraft, slot, emptyPh);
    const input = $(keyElementId(slot));
    if (input) {
      if (
        syncInputValues &&
        (forceAll || input !== document.activeElement) &&
        input.value !== view.inputValue
      ) {
        input.value = view.inputValue;
      }
      input.placeholder = view.placeholder;
      input.classList.toggle("has-active-mask", view.maskTone === "active");
      input.classList.toggle("has-inherited-mask", view.maskTone === "inherited");
    }
    const badge = $("badge-key-" + slot);
    if (badge) {
      renderFieldBadge(
        badge,
        view,
        () => {
          resetKey(vc, videoDraft, slot);
          syncVideoConfigUI(vc, true, true);
        },
        () => {
          undoKey(videoDraft, slot);
          syncVideoConfigUI(vc, true, true);
        },
      );
    }
  }

  for (const st of VIDEO_STAGES) {
    const k = st.key;
    const info = vc[k];
    const hasOverride =
      info.protocol.override_value != null ||
      info.url.override_value != null ||
      info.model.override_value != null ||
      info.key.has_override;
    const statusNode = $("vc-status-" + k);
    if (!info.configured) setStatusTag(statusNode, "", "Not set");
    else if (hasOverride) setStatusTag(statusNode, "good", "Override");
    else if (info.inherited_from_stage2) setStatusTag(statusNode, "good", "Inherited from Stage 2");
    else setStatusTag(statusNode, "good", "ENV");

    const resetBtn = $("vc-reset-stage-" + k);
    if (resetBtn) {
      const canResetStage = stageHasResettable(vc, videoDraft, k);
      resetBtn.hidden = !canResetStage;
      resetBtn.disabled = !canResetStage;
    }
  }

  const dirty = isDraftDirty(videoDraft);
  $("vc-dirty-badge").hidden = !dirty;
  $("vc-save").disabled = !dirty;
  $("vc-discard").disabled = !dirty;
  $("vc-action-bar").classList.toggle("is-dirty", dirty);
  $("vc-reset-all").disabled = !hasAnyPersistedOverride(vc);
}

function renderVideoConfigOnPoll(vc) {
  ensureStageCards();
  const snap = JSON.stringify(vc);
  const dirty = isDraftDirty(videoDraft);
  const editingConfig = $("video-config-form").contains(document.activeElement);

  if (!lastConfigSnapshot) {
    lastConfigSnapshot = snap;
    videoDraft = createDraft();
    syncVideoConfigUI(vc, true);
    return;
  }

  if (snap !== lastConfigSnapshot) {
    lastConfigSnapshot = snap;
    if (!dirty && !editingConfig) {
      videoDraft = createDraft();
      syncVideoConfigUI(vc, true);
    } else {
      syncVideoConfigUI(vc, false);
    }
  }
}

async function testStage(role) {
  if (!state) return;
  const btn = $("vc-test-" + role);
  const note = $("vc-note-" + role);
  btn.disabled = true;
  note.hidden = false;
  note.className = "test-note muted";
  note.textContent = "Testing…";
  try {
    const draftPayload = buildOverrideUpdate(state.video.config, videoDraft);
    const res = await api("POST", "video-config/test", { role, draft: draftPayload });
    note.className = "test-note good";
    note.textContent = "Connected (" + res.latency_ms + " ms)";
  } catch (e) {
    if (e instanceof UnauthorizedError) {
      showLogin();
      return;
    }
    note.className = "test-note bad";
    note.textContent = e.message;
  } finally {
    btn.disabled = false;
  }
}

/* ---------- Master Render & Lifecycle ---------- */

function render() {
  if (!state) return;
  renderSidebarAndOverview(state);
  renderDevices(state);
  renderFreshRss(state);
  renderVideoJobs(state);
  renderVideoConfigOnPoll(state.video.config);
}

async function load() {
  try {
    state = await api("GET", "state");
    lastOk = Date.now();
    $("stale-banner").hidden = true;
    $("login-view").hidden = true;
    $("app-shell").hidden = false;
    render();
  } catch (e) {
    if (e instanceof UnauthorizedError) {
      showLogin();
      return;
    }
    if (!$("app-shell").hidden && Date.now() - lastOk > 15000) {
      $("stale-banner").hidden = false;
      $("stale-banner").title = e.message;
    }
  }
  schedule();
}

function schedule() {
  clearTimeout(pollTimer);
  if ($("app-shell").hidden) return;
  const busy =
    state &&
    (state.freshrss.refreshing ||
      state.freshrss.loading_history ||
      state.video.jobs.some((j) => j.status === "queued" || j.status === "running"));
  pollTimer = setTimeout(load, document.hidden ? 30000 : busy ? 2000 : 6000);
}

function showLogin() {
  clearTimeout(pollTimer);
  clearCode();
  state = null;
  accountPrefilledFor = null;
  lastConfigSnapshot = "";
  videoDraft = createDraft();
  $("app-shell").hidden = true;
  $("login-view").hidden = false;
  $("password").focus();
}

async function act(run, doneMessage) {
  try {
    await run();
    if (doneMessage) toast(doneMessage);
    await load();
  } catch (e) {
    if (e instanceof UnauthorizedError) {
      showLogin();
      return;
    }
    toast(e.message);
  }
}

async function revokeDevice(d) {
  const ok = await confirmAction({
    title: "Revoke device?",
    message:
      "Revoke “" +
      (d.name || d.id) +
      "”? It stops syncing until paired again. Nothing on the device is deleted.",
    okLabel: "Revoke",
    danger: true,
  });
  if (!ok) return;
  act(() => api("DELETE", "devices/" + encodeURIComponent(d.id)), "Device revoked.");
}

function jobAction(j, action, body) {
  if (action === "dismiss") {
    return act(() => api("DELETE", "video-jobs/" + encodeURIComponent(j.id)));
  }
  act(() => api("POST", "video-jobs/" + encodeURIComponent(j.id) + "/" + action, body));
}

function clearCode() {
  clearTimeout(codeTimer);
  $("code-box").hidden = true;
  $("code-qr").replaceChildren();
  $("code").textContent = "";
  $("code-copy").hidden = true;
  $("code-copy").value = "";
  pairingLink = "";
}

function showCode(made) {
  clearCode();
  const svg = $("code-qr");
  svg.setAttribute("viewBox", `0 0 ${made.qr_size} ${made.qr_size}`);
  const background = document.createElementNS("http://www.w3.org/2000/svg", "rect");
  background.setAttribute("width", "100%");
  background.setAttribute("height", "100%");
  background.setAttribute("fill", "#ffffff");
  const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
  path.setAttribute("fill", "#111111");
  path.setAttribute("d", made.qr_path);
  svg.append(background, path);

  $("code").textContent = made.code;
  pairingLink = made.pairing_uri;
  $("code-url").textContent = made.server_url;
  $("code-source").textContent = {
    configured: "Configured",
    request: "Current host",
    lan_ip: "Detected LAN IP",
    loopback: "Local only",
  }[made.server_url_source];
  const local = made.server_url_source === "loopback";
  $("code-box").classList.toggle("local-only", local);
  $("code-help").textContent = local
    ? "Other devices cannot connect to localhost or 127.0.0.1. Set EDDY_SERVER_URL or open /admin using the server’s LAN IP, then create a new code."
    : "Scan with Eddy on iPhone or iPad (Settings → Servers & Libraries) or with your camera.";
  codeExpires = made.expires_at + (lastOk - state.service.now);
  $("code-box").hidden = false;
  tickCode();
}

function tickCode() {
  clearTimeout(codeTimer);
  if ($("code-box").hidden) return;
  const left = Math.round((codeExpires - Date.now()) / 1000);
  if (left <= 0) {
    clearCode();
    return;
  }
  $("code-note").textContent = "Expires in " + span(left) + ".";
  codeTimer = setTimeout(tickCode, 1000);
}

/* ---------- Event Listeners ---------- */

for (const btn of document.querySelectorAll(".nav-item[data-nav]")) {
  btn.addEventListener("click", () => setRoute(btn.dataset.nav));
}

for (const tile of document.querySelectorAll(".summary-tile[data-jump]")) {
  tile.addEventListener("click", () => setRoute(tile.dataset.jump));
}

for (const tab of document.querySelectorAll(".switch-opt[data-video-tab]")) {
  tab.addEventListener("click", () => setRoute("video", tab.dataset.videoTab));
}

$("goto-video-config").addEventListener("click", () => setRoute("video", "config"));

window.addEventListener("hashchange", () => {
  const { view, videoTab } = parseHash();
  setRoute(view, videoTab, false);
});

$("login-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  $("login-error").textContent = "";
  try {
    await api("POST", "login", { password: $("password").value });
    $("password").value = "";
    const { view, videoTab } = parseHash();
    setRoute(view, videoTab, false);
    await load();
  } catch (err) {
    $("login-error").textContent = err.message;
  }
});

async function handleLogout() {
  try {
    await api("POST", "logout");
  } catch (_) {}
  showLogin();
}
$("logout").addEventListener("click", handleLogout);
$("logout-mobile").addEventListener("click", handleLogout);

$("new-code").addEventListener("click", () =>
  act(async () => {
    const made = await api("POST", "pairing-codes", {
      minutes: Number($("code-minutes").value),
    });
    if (state) showCode(made);
  }),
);

async function copyPairing(value, label) {
  const field = $("code-copy");
  field.hidden = true;
  try {
    await navigator.clipboard.writeText(value);
  } catch (_) {
    // The Clipboard API is unavailable on plain HTTP LAN origins.
    if (!pairingLink || (value !== pairingLink && value !== $("code").textContent)) return;
    field.value = value;
    field.hidden = false;
    field.focus();
    field.select();
    let copied = false;
    try {
      copied = document.execCommand?.("copy");
    } catch (_) {}
    if (!copied) {
      toast("Copy the selected text manually.");
      return;
    }
    field.hidden = true;
    field.value = "";
  }
  toast(label + " copied.");
}

$("copy-code").addEventListener("click", () => copyPairing($("code").textContent, "Pairing code"));
$("copy-link").addEventListener("click", () => copyPairing(pairingLink, "Pairing link"));

$("refresh").addEventListener("click", () => act(() => api("POST", "refresh")));

$("account-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const current = state && state.freshrss.account;
  if (current) {
    const ok = await confirmAction({
      title: "Update FreshRSS account?",
      message:
        "Replace " +
        current.username +
        " · " +
        current.base_url +
        "? Every paired device follows the server's account.",
      okLabel: "Save Account",
      danger: false,
    });
    if (!ok) return;
  }
  act(async () => {
    await api("POST", "account", {
      base_url: $("acct-url").value.trim(),
      username: $("acct-user").value.trim(),
      password: $("acct-pass").value,
    });
    $("acct-pass").value = "";
    accountPrefilledFor = null;
  }, "Account saved. Loading articles…");
});

$("video-form").addEventListener("submit", (e) => {
  e.preventDefault();
  act(async () => {
    await api("POST", "video-jobs", { source: $("video-url").value.trim() });
    $("video-url").value = "";
  }, "Video queued.");
});

// Video configuration field/key live input handling
const vcForm = $("video-config-form");

vcForm.addEventListener("input", (e) => {
  if (!state) return;
  const target = e.target;
  if (target.dataset.vcField) {
    setFieldValue(state.video.config, videoDraft, target.dataset.vcField, target.value);
    syncVideoConfigUI(state.video.config, true, false);
  } else if (target.dataset.vcKey) {
    setKeyValue(state.video.config, videoDraft, target.dataset.vcKey, target.value);
    syncVideoConfigUI(state.video.config, true, false);
  }
});

vcForm.addEventListener("change", (e) => {
  if (!state) return;
  const target = e.target;
  if (target.dataset.vcField) {
    setFieldValue(state.video.config, videoDraft, target.dataset.vcField, target.value);
    syncVideoConfigUI(state.video.config, true, false);
  }
});

vcForm.addEventListener(
  "blur",
  (e) => {
    if (!state) return;
    const target = e.target;
    if (target.dataset.vcField) {
      const id = target.dataset.vcField;
      blurField(state.video.config, videoDraft, id);
      const view = displayField(state.video.config, videoDraft, id);
      if (target.value !== view.value) target.value = view.value;
      syncVideoConfigUI(state.video.config, true, false);
    }
  },
  true,
);

vcForm.addEventListener("submit", (e) => {
  e.preventDefault();
  if (!state || !isDraftDirty(videoDraft)) return;
  act(async () => {
    const payload = buildOverrideUpdate(state.video.config, videoDraft);
    const updated = await api("POST", "video-config", payload);
    state.video.config = updated;
    lastConfigSnapshot = JSON.stringify(updated);
    videoDraft = createDraft();
    syncVideoConfigUI(updated, true, true);
  }, "Video configuration saved.");
});

$("vc-discard").addEventListener("click", () => {
  if (!state) return;
  videoDraft = createDraft();
  syncVideoConfigUI(state.video.config, true, true);
});

$("vc-reset-all").addEventListener("click", async () => {
  const ok = await confirmAction({
    title: "Reset all Video-to-Book overrides?",
    message:
      "All saved server overrides and encrypted override API keys will be removed, falling back to container EDDY_VIDEO_* environment variables.",
    okLabel: "Reset All to ENV",
    danger: true,
  });
  if (!ok) return;
  act(async () => {
    const updated = await api("POST", "video-config/reset");
    if (state) state.video.config = updated;
    lastConfigSnapshot = JSON.stringify(updated);
    videoDraft = createDraft();
    syncVideoConfigUI(updated, true, true);
  }, "Video configuration reset to ENV.");
});

document.addEventListener("keydown", (e) => {
  if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "s") {
    if (activeView === "video" && activeVideoTab === "config" && state && isDraftDirty(videoDraft)) {
      e.preventDefault();
      vcForm.requestSubmit();
    }
  }
});

document.addEventListener("visibilitychange", () => {
  if (!document.hidden && !$("app-shell").hidden) load();
});

/* ---------- Boot ---------- */

(async () => {
  const initial = parseHash();
  setRoute(initial.view, initial.videoTab, false);
  try {
    state = await api("GET", "state");
    lastOk = Date.now();
    $("app-shell").hidden = false;
    render();
    schedule();
  } catch (_) {
    showLogin();
  }
})();
