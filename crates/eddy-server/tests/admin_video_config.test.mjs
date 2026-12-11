// node crates/eddy-server/tests/admin_video_config.test.mjs
// Verifies the server admin Video-to-Book form model: active values displayed
// directly inside inputs without freezing untouched ENV/inherited values into
// database overrides.

import assert from "node:assert/strict";
import {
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
} from "../assets/admin/video-config.mjs";
import { ago, bytes, span } from "../assets/admin/format.mjs";

function field(env, override_value, effective, source) {
  return { env, override_value, effective, source };
}

function keyInfo({
  has_env = false,
  env_mask = null,
  has_override = false,
  override_mask = null,
  effective_mask = null,
  source = "unset",
} = {}) {
  return { has_env, env_mask, has_override, override_mask, effective_mask, source };
}

function sampleConfig() {
  return {
    capable: true,
    has_asr: false,
    toolchain: { ffmpeg_version: "7.1", yt_dlp_version: "2026.01.01" },
    target_language: field(null, null, "简体中文", "default"),
    pipeline: field("auto", null, "auto", "env"),
    transcript_policy: field(null, "always_asr", "always_asr", "override"),
    chapter_concurrency: field("3", null, "3", "env"),
    default_url: field("https://default.env/v1", null, "https://default.env/v1", "env"),
    default_key: keyInfo({
      has_env: true,
      env_mask: "sk-d…1111",
      effective_mask: "sk-d…1111",
      source: "env",
    }),
    stage2: {
      protocol: field("openai", null, "openai", "env"),
      url: field(null, null, "https://default.env/v1", "inherited"),
      model: field("claude-env", "claude-override", "claude-override", "override"),
      key: keyInfo({
        has_env: true,
        env_mask: "sk-e…2222",
        has_override: true,
        override_mask: "sk-o…9999",
        effective_mask: "sk-o…9999",
        source: "override",
      }),
      configured: true,
      inherited_from_stage2: false,
    },
    stage1: {
      protocol: field(null, null, "openai", "inherited"),
      url: field(null, null, "https://default.env/v1", "inherited"),
      model: field(null, null, "claude-override", "inherited"),
      key: keyInfo({
        effective_mask: "sk-o…9999",
        source: "inherited",
      }),
      configured: true,
      inherited_from_stage2: true,
    },
    vlm: {
      protocol: field(null, null, "openai", "inherited"),
      url: field(null, null, "https://default.env/v1", "inherited"),
      model: field(null, null, "claude-override", "inherited"),
      key: keyInfo({
        effective_mask: "sk-o…9999",
        source: "inherited",
      }),
      configured: true,
      inherited_from_stage2: true,
    },
    asr: {
      protocol: field(null, null, "auto", "default"),
      url: field(null, null, "https://default.env/v1", "inherited"),
      model: field(null, null, "", "unset"),
      key: keyInfo({
        effective_mask: "sk-d…1111",
        source: "inherited",
      }),
      configured: false,
      inherited_from_stage2: false,
    },
  };
}

// 1. Active values populate directly inside inputs; minimal source badges match source.
{
  const vc = sampleConfig();
  const draft = createDraft();

  assert.equal(displayField(vc, draft, "target_language").value, "简体中文");
  assert.equal(displayField(vc, draft, "target_language").badgeKind, "none");

  assert.equal(displayField(vc, draft, "default_url").value, "https://default.env/v1");
  assert.equal(displayField(vc, draft, "default_url").badgeKind, "env");
  assert.equal(displayField(vc, draft, "default_url").canReset, false);

  assert.equal(displayField(vc, draft, "stage2.model").value, "claude-override");
  assert.equal(displayField(vc, draft, "stage2.model").badgeKind, "override");
  assert.equal(displayField(vc, draft, "stage2.model").canReset, true);

  assert.equal(displayField(vc, draft, "stage1.url").value, "https://default.env/v1");
  assert.equal(displayField(vc, draft, "stage1.url").badgeKind, "inherited");

  assert.equal(displayField(vc, draft, "asr.model").value, "");
  assert.equal(displayField(vc, draft, "asr.model").badgeKind, "none");

  // API key masks show directly inside the input box (never in inputValue).
  const defKey = displayKey(vc, draft, "default");
  assert.equal(defKey.inputValue, "");
  assert.equal(defKey.placeholder, "sk-d…1111");
  assert.equal(defKey.maskTone, "active");
  assert.equal(defKey.badgeKind, "env");

  const s2Key = displayKey(vc, draft, "stage2");
  assert.equal(s2Key.inputValue, "");
  assert.equal(s2Key.placeholder, "sk-o…9999");
  assert.equal(s2Key.badgeKind, "override");
  assert.equal(s2Key.canReset, true);

  const s1Key = displayKey(vc, draft, "stage1");
  assert.equal(s1Key.placeholder, "sk-o…9999");
  assert.equal(s1Key.maskTone, "inherited");
  assert.equal(s1Key.badgeKind, "inherited");

  assert.equal(isDraftDirty(draft), false);
  assert.equal(hasAnyPersistedOverride(vc), true);
}

// 2. Editing one field does NOT freeze untouched ENV, default, or inherited fields.
{
  const vc = sampleConfig();
  const draft = createDraft();

  setFieldValue(vc, draft, "target_language", "English");
  assert.equal(isDraftDirty(draft), true);

  const payload = buildOverrideUpdate(vc, draft);
  assert.equal(payload.overrides.target_language, "English");
  // Existing overrides preserved:
  assert.equal(payload.overrides.transcript_policy, "always_asr");
  assert.equal(payload.overrides.stage2.model, "claude-override");
  // Untouched ENV / default / inherited fields stay null:
  assert.equal(payload.overrides.pipeline, null);
  assert.equal(payload.overrides.chapter_concurrency, null);
  assert.equal(payload.overrides.default_url, null);
  assert.equal(payload.overrides.stage2.protocol, null);
  assert.equal(payload.overrides.stage2.url, null);
  assert.equal(payload.overrides.stage1.protocol, null);
  assert.equal(payload.overrides.stage1.url, null);
  assert.equal(payload.overrides.stage1.model, null);
  // Untouched keys send keep (never submitting the displayed mask string!):
  assert.deepEqual(payload.default_key, { action: "keep" });
  assert.deepEqual(payload.stage2_key, { action: "keep" });
  assert.deepEqual(payload.stage1_key, { action: "keep" });

  // Reverting the edit back to default clears dirty state.
  setFieldValue(vc, draft, "target_language", "简体中文");
  assert.equal(isDraftDirty(draft), false);
}

// 3. Inherited fields live-preview edits to Default URL / Stage 2 without turning dirty.
{
  const vc = sampleConfig();
  const draft = createDraft();

  setFieldValue(vc, draft, "default_url", "https://new-default.example/v1");
  assert.equal(displayField(vc, draft, "stage2.url").value, "https://new-default.example/v1");
  assert.equal(displayField(vc, draft, "stage1.url").value, "https://new-default.example/v1");
  assert.equal(displayField(vc, draft, "asr.url").value, "https://new-default.example/v1");

  const payload = buildOverrideUpdate(vc, draft);
  assert.equal(payload.overrides.default_url, "https://new-default.example/v1");
  assert.equal(payload.overrides.stage2.url, null);
  assert.equal(payload.overrides.stage1.url, null);
  assert.equal(payload.overrides.asr.url, null);
}

// 4. Editing only Stage 1 model keeps Stage 1 URL, protocol, and key inherited from Stage 2.
{
  const vc = sampleConfig();
  const draft = createDraft();

  setFieldValue(vc, draft, "stage1.model", "gemini-3.8-flash");
  const payload = buildOverrideUpdate(vc, draft);
  assert.deepEqual(payload.overrides.stage1, {
    protocol: null,
    url: null,
    model: "gemini-3.8-flash",
  });
  assert.deepEqual(payload.stage1_key, { action: "keep" });
}

// 5. Resetting an overridden field previews ENV fallback and sends null; Undo restores.
{
  const vc = sampleConfig();
  const draft = createDraft();

  resetField(vc, draft, "stage2.model");
  assert.equal(isDraftDirty(draft), true);
  const view = displayField(vc, draft, "stage2.model");
  assert.equal(view.value, "claude-env");
  assert.equal(view.badgeKind, "reset");
  assert.equal(view.canUndo, true);
  assert.equal(buildOverrideUpdate(vc, draft).overrides.stage2.model, null);

  undoField(draft, "stage2.model");
  assert.equal(isDraftDirty(draft), false);
  assert.equal(displayField(vc, draft, "stage2.model").value, "claude-override");
}

// 6. Typing the ENV value into an overridden field schedules override removal (null).
{
  const vc = sampleConfig();
  const draft = createDraft();

  setFieldValue(vc, draft, "stage2.model", "claude-env");
  assert.equal(isDraftDirty(draft), true);
  assert.equal(buildOverrideUpdate(vc, draft).overrides.stage2.model, null);
}

// 7. Temporarily clearing an ENV-only field stays editable while typing, restores on blur.
{
  const vc = sampleConfig();
  const draft = createDraft();

  setFieldValue(vc, draft, "default_url", "");
  assert.equal(displayField(vc, draft, "default_url").value, "");
  assert.equal(isDraftDirty(draft), false);
  assert.equal(buildOverrideUpdate(vc, draft).overrides.default_url, null);

  blurField(vc, draft, "default_url");
  assert.equal(displayField(vc, draft, "default_url").value, "https://default.env/v1");
}

// 8. Clearing an overridden field by emptying it and blurring previews fallback & clears on save.
{
  const vc = sampleConfig();
  const draft = createDraft();

  setFieldValue(vc, draft, "stage2.model", "");
  assert.equal(displayField(vc, draft, "stage2.model").value, "");
  assert.equal(isDraftDirty(draft), true);
  blurField(vc, draft, "stage2.model");
  assert.equal(displayField(vc, draft, "stage2.model").value, "claude-env");
  assert.equal(buildOverrideUpdate(vc, draft).overrides.stage2.model, null);
}

// 9. API key set, clear, undo, and stage reset.
{
  const vc = sampleConfig();
  const draft = createDraft();

  setKeyValue(vc, draft, "asr", "sk-new-asr-key");
  assert.equal(isDraftDirty(draft), true);
  assert.deepEqual(buildOverrideUpdate(vc, draft).asr_key, {
    action: "set",
    value: "sk-new-asr-key",
  });
  setKeyValue(vc, draft, "asr", "   ");
  assert.equal(isDraftDirty(draft), false);
  assert.deepEqual(buildOverrideUpdate(vc, draft).asr_key, { action: "keep" });

  resetKey(vc, draft, "stage2");
  assert.equal(displayKey(vc, draft, "stage2").placeholder, "sk-e…2222");
  assert.equal(displayKey(vc, draft, "stage2").badgeKind, "reset");
  assert.deepEqual(buildOverrideUpdate(vc, draft).stage2_key, { action: "clear" });
  undoKey(draft, "stage2");
  assert.equal(isDraftDirty(draft), false);

  assert.equal(stageHasResettable(vc, draft, "stage2"), true);
  assert.equal(stageHasResettable(vc, draft, "stage1"), false);
  resetStage(vc, draft, "stage2");
  assert.equal(stageHasResettable(vc, draft, "stage2"), false);
  const p = buildOverrideUpdate(vc, draft);
  assert.equal(p.overrides.stage2.model, null);
  assert.deepEqual(p.stage2_key, { action: "clear" });
}

// 10. Formatting sanity checks.
{
  assert.equal(ago(0, 10000), "Never");
  assert.equal(ago(10000, 12000), "Just now");
  assert.equal(span(45), "45 seconds");
  assert.equal(span(3600), "60 minutes");
  assert.equal(bytes(512), "512 B");
  assert.equal(bytes(1536), "1.5 KB");
}

console.log("admin_video_config.test.mjs: all assertions passed");
