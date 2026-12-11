// Pure Video-to-Book configuration state & diff module (no DOM dependencies).
//
// Design rule:
//   Inputs display the server's active (`effective`) value directly — no separate
//   "Active: ..." hint lines underneath. Untouched ENV / inherited / default
//   fields MUST stay `null` in the override payload so saving one field never
//   freezes unrelated ENV or inherited values into the database.

export const VIDEO_STAGES = [
  {
    key: "stage2",
    title: "Stage 2 — Chapter Writer",
    roleTag: "Required",
    required: true,
    subtitle: "Writes reflowable chapters from transcripts and captured slides. Blank URL or key inherits Default.",
    urlPlaceholder: "https://api.openai.com/v1",
    modelPlaceholder: "claude-opus-5-5",
    keyPlaceholder: "Inherits Default Key",
  },
  {
    key: "stage1",
    title: "Stage 1A — Gemini Video Planner",
    roleTag: "Optional",
    required: false,
    subtitle: "Scans the full video stream for slide timestamps. Inherits Stage 2 when unset.",
    urlPlaceholder: "Inherits Stage 2",
    modelPlaceholder: "Inherits Stage 2",
    keyPlaceholder: "Inherits Stage 2",
  },
  {
    key: "vlm",
    title: "Stage 1B — Vision Model / VLM",
    roleTag: "Optional",
    required: false,
    subtitle: "Inspects candidate frames during local scene detection. Inherits Stage 2 when unset.",
    urlPlaceholder: "Inherits Stage 2",
    modelPlaceholder: "Inherits Stage 2",
    keyPlaceholder: "Inherits Stage 2",
  },
  {
    key: "asr",
    title: "Speech Recognition (ASR)",
    roleTag: "Optional",
    required: false,
    subtitle: "Transcribes speech when subtitles are unavailable. Blank URL or key inherits Default.",
    urlPlaceholder: "https://dashscope.aliyuncs.com/compatible-mode/v1",
    modelPlaceholder: "qwen3-asr-flash",
    keyPlaceholder: "Inherits Default Key",
  },
];

export const DEFAULT_FIELD_IDS = [
  "target_language",
  "pipeline",
  "transcript_policy",
  "chapter_concurrency",
  "default_url",
];

export const STAGE_FIELD_PROPS = ["protocol", "url", "model"];

export const ALL_FIELD_IDS = [
  ...DEFAULT_FIELD_IDS,
  ...VIDEO_STAGES.flatMap((s) => STAGE_FIELD_PROPS.map((p) => `${s.key}.${p}`)),
];

export const KEY_SLOTS = ["default", "stage2", "stage1", "vlm", "asr"];

const BUILTIN_DEFAULTS = {
  target_language: "简体中文",
  pipeline: "auto",
  transcript_policy: "prefer_any_subtitles",
  chapter_concurrency: "2",
};

export function createDraft() {
  return { fields: {}, keys: {} };
}

export function getFieldInspection(vc, id) {
  if (!id.includes(".")) return vc[id];
  const [stage, prop] = id.split(".");
  return vc[stage][prop];
}

export function getKeyInspection(vc, slot) {
  return slot === "default" ? vc.default_key : vc[slot].key;
}

function effectiveInDraft(vc, draft, id) {
  const change = draft.fields[id];
  if (change && change.kind === "set") return change.value;
  if (change && change.kind === "clear") return previewFallback(vc, draft, id);
  const info = getFieldInspection(vc, id);
  if (info.source === "inherited") {
    return previewFallback(vc, draft, id) || info.effective || "";
  }
  return info.effective || "";
}

/**
 * Predicts what value a field will resolve to if its override is cleared.
 */
export function previewFallback(vc, draft, id) {
  const info = getFieldInspection(vc, id);
  if (info.env != null && info.env !== "") return info.env;
  if (Object.prototype.hasOwnProperty.call(BUILTIN_DEFAULTS, id)) {
    return BUILTIN_DEFAULTS[id];
  }
  if (!id.includes(".")) return "";
  const [stage, prop] = id.split(".");
  if (prop === "protocol") {
    if ((stage === "stage1" || stage === "vlm") && vc[stage].inherited_from_stage2) {
      return effectiveInDraft(vc, draft, "stage2.protocol") || "auto";
    }
    return "auto";
  }
  if (prop === "url") {
    if (stage === "stage2" || stage === "asr") {
      return effectiveInDraft(vc, draft, "default_url");
    }
    if (stage === "stage1" || stage === "vlm") {
      return effectiveInDraft(vc, draft, "stage2.url");
    }
  }
  if (prop === "model" && (stage === "stage1" || stage === "vlm")) {
    return effectiveInDraft(vc, draft, "stage2.model");
  }
  return "";
}

/**
 * Predicts what key mask a slot will fall back to if its override is cleared.
 */
export function previewKeyFallback(vc, draft, slot) {
  const info = getKeyInspection(vc, slot);
  if (info.has_env) return info.env_mask || "ENV key set";
  if (slot === "stage2" || slot === "asr") {
    return effectiveKeyMaskInDraft(vc, draft, "default");
  }
  if (slot === "stage1" || slot === "vlm") {
    return effectiveKeyMaskInDraft(vc, draft, "stage2");
  }
  return null;
}

function effectiveKeyMaskInDraft(vc, draft, slot) {
  const change = draft.keys[slot];
  if (change && change.kind === "set") return "New key (unsaved)";
  if (change && change.kind === "clear") return previewKeyFallback(vc, draft, slot);
  const info = getKeyInspection(vc, slot);
  if (info.source === "inherited") {
    return previewKeyFallback(vc, draft, slot) || info.effective_mask || null;
  }
  return info.effective_mask || null;
}

function resetLabelForField(vc, draft, id) {
  const info = getFieldInspection(vc, id);
  if (info.env != null && info.env !== "") return `Reset to ENV (${info.env})`;
  const fb = previewFallback(vc, draft, id);
  if (fb) return `Reset to fallback (${fb})`;
  return "Clear override";
}

function resetLabelForKey(vc, draft, slot) {
  const info = getKeyInspection(vc, slot);
  if (info.has_env) return `Reset to ENV (${info.env_mask || "set"})`;
  const fb = previewKeyFallback(vc, draft, slot);
  if (fb) return `Reset to inherited (${fb})`;
  return "Clear override";
}

/**
 * Computes how a non-secret field should be displayed (value + minimal label badge).
 */
export function displayField(vc, draft, id) {
  const info = getFieldInspection(vc, id);
  const change = draft.fields[id];

  if (!change) {
    if (info.source === "override") {
      return {
        value: info.effective || "",
        badgeKind: "override",
        badgeText: "Override",
        canReset: true,
        canUndo: false,
        resetTitle: resetLabelForField(vc, draft, id),
        isModified: false,
      };
    }
    if (info.source === "env") {
      return {
        value: info.effective || "",
        badgeKind: "env",
        badgeText: "ENV",
        canReset: false,
        canUndo: false,
        resetTitle: "",
        isModified: false,
      };
    }
    if (info.source === "inherited") {
      return {
        value: previewFallback(vc, draft, id) || info.effective || "",
        badgeKind: "inherited",
        badgeText: "Inherited",
        canReset: false,
        canUndo: false,
        resetTitle: "",
        isModified: false,
      };
    }
    return {
      value: info.effective || "",
      badgeKind: "none",
      badgeText: "",
      canReset: false,
      canUndo: false,
      resetTitle: "",
      isModified: false,
    };
  }

  if (change.kind === "set") {
    return {
      value: change.rawInput !== undefined ? change.rawInput : change.value,
      badgeKind: "modified",
      badgeText: "Modified",
      canReset: false,
      canUndo: true,
      resetTitle: "",
      isModified: true,
    };
  }

  if (change.kind === "clear") {
    const val = change.rawInput !== undefined
      ? change.rawInput
      : previewFallback(vc, draft, id);
    return {
      value: val,
      badgeKind: "reset",
      badgeText: "Will reset",
      canReset: false,
      canUndo: true,
      resetTitle: "",
      isModified: true,
    };
  }

  // empty_noop: user temporarily cleared a non-overridden field while editing
  return {
    value: "",
    badgeKind: info.source === "env" ? "env" : info.source === "inherited" ? "inherited" : "none",
    badgeText: info.source === "env" ? "ENV" : info.source === "inherited" ? "Inherited" : "",
    canReset: false,
    canUndo: false,
    resetTitle: "",
    isModified: false,
  };
}

/**
 * Computes how an API key slot should be displayed inside the password box.
 */
export function displayKey(vc, draft, slot, emptyPlaceholder = "Enter API key") {
  const info = getKeyInspection(vc, slot);
  const change = draft.keys[slot];

  if (!change) {
    const mask = info.effective_mask || null;
    const maskTone = !mask ? "empty" : info.source === "inherited" ? "inherited" : "active";
    if (info.has_override) {
      return {
        inputValue: "",
        placeholder: mask || "Override set",
        maskTone,
        badgeKind: "override",
        badgeText: "Override",
        canReset: true,
        canUndo: false,
        resetTitle: resetLabelForKey(vc, draft, slot),
        isModified: false,
      };
    }
    if (info.source === "env") {
      return {
        inputValue: "",
        placeholder: mask || "ENV key set",
        maskTone,
        badgeKind: "env",
        badgeText: "ENV",
        canReset: false,
        canUndo: false,
        resetTitle: "",
        isModified: false,
      };
    }
    if (info.source === "inherited") {
      return {
        inputValue: "",
        placeholder: mask || emptyPlaceholder,
        maskTone,
        badgeKind: "inherited",
        badgeText: "Inherited",
        canReset: false,
        canUndo: false,
        resetTitle: "",
        isModified: false,
      };
    }
    return {
      inputValue: "",
      placeholder: emptyPlaceholder,
      maskTone: "empty",
      badgeKind: "none",
      badgeText: "",
      canReset: false,
      canUndo: false,
      resetTitle: "",
      isModified: false,
    };
  }

  if (change.kind === "set") {
    return {
      inputValue: change.value,
      placeholder: emptyPlaceholder,
      maskTone: "empty",
      badgeKind: "modified",
      badgeText: "Modified",
      canReset: false,
      canUndo: true,
      resetTitle: "",
      isModified: true,
    };
  }

  // kind === "clear"
  const fallbackMask = previewKeyFallback(vc, draft, slot);
  return {
    inputValue: "",
    placeholder: fallbackMask || emptyPlaceholder,
    maskTone: fallbackMask ? "inherited" : "empty",
    badgeKind: "reset",
    badgeText: "Will reset",
    canReset: false,
    canUndo: true,
    resetTitle: "",
    isModified: true,
  };
}

/**
 * Records a user edit on a non-secret field.
 */
export function setFieldValue(vc, draft, id, rawValue) {
  const info = getFieldInspection(vc, id);
  const raw = String(rawValue ?? "");
  const trimmed = raw.trim();

  if (trimmed === "") {
    if (info.override_value != null) {
      draft.fields[id] = { kind: "clear", rawInput: "" };
    } else if (info.effective) {
      draft.fields[id] = { kind: "empty_noop", rawInput: "" };
    } else {
      delete draft.fields[id];
    }
    return;
  }

  if (info.override_value != null) {
    if (trimmed === info.override_value) {
      delete draft.fields[id];
    } else if (info.env != null && trimmed === info.env) {
      draft.fields[id] = { kind: "clear", rawInput: raw };
    } else {
      draft.fields[id] = { kind: "set", value: trimmed, rawInput: raw };
    }
    return;
  }

  // No persisted override currently exists.
  const baseline = info.source === "inherited"
    ? previewFallback(vc, draft, id)
    : (info.effective || "");
  if (trimmed === baseline) {
    delete draft.fields[id];
  } else {
    draft.fields[id] = { kind: "set", value: trimmed, rawInput: raw };
  }
}

/**
 * Finalizes transient input state on blur (e.g. restores ENV/default display
 * if the user left a non-overridden field blank, or previews fallback on clear).
 */
export function blurField(vc, draft, id) {
  const change = draft.fields[id];
  if (!change) return;
  if (change.kind === "empty_noop") {
    delete draft.fields[id];
  } else if (change.kind === "clear" && change.rawInput === "") {
    delete change.rawInput;
  } else if (change.kind === "set") {
    change.rawInput = change.value;
  }
}

export function resetField(vc, draft, id) {
  const info = getFieldInspection(vc, id);
  if (info.override_value != null) {
    draft.fields[id] = { kind: "clear" };
  } else {
    delete draft.fields[id];
  }
}

export function undoField(draft, id) {
  delete draft.fields[id];
}

export function setKeyValue(vc, draft, slot, rawValue) {
  const trimmed = String(rawValue ?? "").trim();
  if (trimmed) {
    draft.keys[slot] = { kind: "set", value: trimmed };
  } else {
    delete draft.keys[slot];
  }
}

export function resetKey(vc, draft, slot) {
  const info = getKeyInspection(vc, slot);
  if (info.has_override) {
    draft.keys[slot] = { kind: "clear" };
  } else {
    delete draft.keys[slot];
  }
}

export function undoKey(draft, slot) {
  delete draft.keys[slot];
}

export function resetStage(vc, draft, stageKey) {
  for (const prop of STAGE_FIELD_PROPS) {
    resetField(vc, draft, `${stageKey}.${prop}`);
  }
  resetKey(vc, draft, stageKey);
}

export function stageHasResettable(vc, draft, stageKey) {
  for (const prop of STAGE_FIELD_PROPS) {
    const id = `${stageKey}.${prop}`;
    const info = getFieldInspection(vc, id);
    const change = draft.fields[id];
    if (change && change.kind === "set") return true;
    if (info.override_value != null && (!change || change.kind !== "clear")) return true;
  }
  const kInfo = getKeyInspection(vc, stageKey);
  const kChange = draft.keys[stageKey];
  if (kChange && kChange.kind === "set") return true;
  if (kInfo.has_override && (!kChange || kChange.kind !== "clear")) return true;
  return false;
}

export function hasAnyPersistedOverride(vc) {
  for (const id of ALL_FIELD_IDS) {
    if (getFieldInspection(vc, id).override_value != null) return true;
  }
  for (const slot of KEY_SLOTS) {
    if (getKeyInspection(vc, slot).has_override) return true;
  }
  return false;
}

export function isDraftDirty(draft) {
  for (const change of Object.values(draft.fields)) {
    if (change.kind === "set" || change.kind === "clear") return true;
  }
  for (const change of Object.values(draft.keys)) {
    if (change.kind === "set" || change.kind === "clear") return true;
  }
  return false;
}

/**
 * Builds the `ServerVideoOverrideUpdate` payload for saving or live draft testing.
 * Untouched ENV / inherited / default fields emit `null` so they remain inherited.
 */
export function buildOverrideUpdate(vc, draft) {
  const resolveField = (id) => {
    const info = getFieldInspection(vc, id);
    const change = draft.fields[id];
    if (!change || change.kind === "empty_noop") {
      return info.override_value ?? null;
    }
    if (change.kind === "clear") return null;
    if (change.kind === "set") return change.value;
    return info.override_value ?? null;
  };

  const resolveConcurrency = () => {
    const raw = resolveField("chapter_concurrency");
    if (raw == null) return null;
    const n = Number(raw);
    if (!Number.isFinite(n)) return null;
    return Math.min(6, Math.max(1, Math.round(n)));
  };

  const resolveStage = (key) => ({
    protocol: resolveField(`${key}.protocol`),
    url: resolveField(`${key}.url`),
    model: resolveField(`${key}.model`),
  });

  const resolveKey = (slot) => {
    const change = draft.keys[slot];
    if (!change) return { action: "keep" };
    if (change.kind === "set") return { action: "set", value: change.value };
    if (change.kind === "clear") return { action: "clear" };
    return { action: "keep" };
  };

  return {
    overrides: {
      target_language: resolveField("target_language"),
      pipeline: resolveField("pipeline"),
      transcript_policy: resolveField("transcript_policy"),
      chapter_concurrency: resolveConcurrency(),
      default_url: resolveField("default_url"),
      stage1: resolveStage("stage1"),
      vlm: resolveStage("vlm"),
      stage2: resolveStage("stage2"),
      asr: resolveStage("asr"),
    },
    default_key: resolveKey("default"),
    stage1_key: resolveKey("stage1"),
    vlm_key: resolveKey("vlm"),
    stage2_key: resolveKey("stage2"),
    asr_key: resolveKey("asr"),
  };
}
