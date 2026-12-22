/* PWA Service Worker registration & install prompt controller. */

const INSTALL_DISMISSED_KEY = "eddy.web.installDismissed";

export function isStandalonePwa() {
  if (typeof window === "undefined") return false;
  return Boolean(
    window.matchMedia?.("(display-mode: standalone)").matches ||
      window.matchMedia?.("(display-mode: window-controls-overlay)").matches ||
      window.navigator?.standalone === true
  );
}

export function createPwaController({ onStateChange, onInstalled, onUpdate } = {}) {
  let deferredPrompt = null;
  let installed = isStandalonePwa();
  let dismissed = false;
  try {
    dismissed = localStorage.getItem(INSTALL_DISMISSED_KEY) === "true";
  } catch (_) {}

  function snapshot() {
    return {
      installed,
      canInstall: Boolean(deferredPrompt) && !installed,
      showBanner: Boolean(deferredPrompt) && !installed && !dismissed,
    };
  }

  function emit() {
    onStateChange?.(snapshot());
  }

  function init() {
    if (typeof window === "undefined") return;

    if ("serviceWorker" in navigator) {
      let controlled = Boolean(navigator.serviceWorker.controller);
      navigator.serviceWorker.addEventListener("controllerchange", () => {
        if (controlled && navigator.serviceWorker.controller) onUpdate?.();
        controlled = Boolean(navigator.serviceWorker.controller);
      });
      navigator.serviceWorker
        .register("/sw.js", { scope: "/" })
        .then((reg) => {
          reg.update().catch(() => {});
        })
        .catch(() => {});
    }

    window.addEventListener("beforeinstallprompt", (event) => {
      event.preventDefault();
      deferredPrompt = event;
      emit();
    });

    window.addEventListener("appinstalled", () => {
      deferredPrompt = null;
      installed = true;
      emit();
      onInstalled?.();
    });

    const mql = window.matchMedia?.("(display-mode: standalone)");
    if (mql && typeof mql.addEventListener === "function") {
      mql.addEventListener("change", (ev) => {
        if (ev.matches) {
          installed = true;
          deferredPrompt = null;
          emit();
        }
      });
    }

    emit();
  }

  async function promptInstall() {
    if (!deferredPrompt) return "unavailable";
    const prompt = deferredPrompt;
    deferredPrompt = null;
    try {
      await prompt.prompt();
      const choice = await prompt.userChoice;
      const outcome = choice?.outcome === "accepted" ? "accepted" : "dismissed";
      if (outcome === "accepted") {
        installed = true;
      }
      emit();
      return outcome;
    } catch (_) {
      emit();
      return "dismissed";
    }
  }

  function dismissBanner() {
    dismissed = true;
    try {
      localStorage.setItem(INSTALL_DISMISSED_KEY, "true");
    } catch (_) {}
    emit();
  }

  return {
    init,
    promptInstall,
    dismissBanner,
    getState: snapshot,
  };
}
