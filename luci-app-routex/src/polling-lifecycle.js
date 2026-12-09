/**
 * Centralized page visibility and teardown lifecycle controller for RouteX LuCI polling loops.
 *
 * Guarantees:
 * - Every polling loop pauses/clears its timers when the tab becomes hidden (`visibilitychange`).
 * - Every polling loop tears down completely when leaving the page (`pagehide` / `beforeunload`).
 * - A monotonic `generation` counter invalidates any in-flight slow RPC that resolves after
 *   hiding or leaving the page, so late RPC responses can never resume or duplicate polling.
 * - Resuming after returning to the tab (`visibilitychange` -> visible or bfcache `pageshow`)
 *   always enforces a single timer per active polling loop.
 */
const RouteXPollingLifecycle = (() => {
  let pageLeft = false;
  let generation = 0;
  const hooks = new Set();

  function isPageActive() {
    if (pageLeft) return false;
    if (typeof document === "undefined") return true;
    if (document.hidden) return false;
    return !document.visibilityState || document.visibilityState === "visible";
  }

  function getGeneration() {
    return generation;
  }

  function notifyPause(reason) {
    generation += 1;
    for (const hook of hooks) {
      try {
        if (reason === "leave" && typeof hook.onLeave === "function") {
          hook.onLeave(reason);
        } else if (typeof hook.onPause === "function") {
          hook.onPause(reason);
        }
      } catch (err) {
        if (typeof console !== "undefined" && console.error) {
          console.error("[RouteXPollingLifecycle] pause hook failed", err);
        }
      }
    }
  }

  function notifyResume(reason) {
    if (!isPageActive()) return;
    generation += 1;
    for (const hook of hooks) {
      try {
        if (typeof hook.onResume === "function") {
          hook.onResume(reason);
        }
      } catch (err) {
        if (typeof console !== "undefined" && console.error) {
          console.error("[RouteXPollingLifecycle] resume hook failed", err);
        }
      }
    }
  }

  function register(hook) {
    hooks.add(hook);
    return () => {
      hooks.delete(hook);
    };
  }

  if (typeof window !== "undefined" && typeof document !== "undefined") {
    document.addEventListener("visibilitychange", () => {
      if (isPageActive()) {
        notifyResume("visibilitychange");
      } else {
        notifyPause("hidden");
      }
    });

    const handleLeave = () => {
      if (pageLeft) return;
      pageLeft = true;
      notifyPause("leave");
    };

    window.addEventListener("pagehide", handleLeave);
    window.addEventListener("beforeunload", handleLeave);
    window.addEventListener("pageshow", (event) => {
      const wasLeft = pageLeft;
      pageLeft = false;
      if ((wasLeft || event?.persisted) && isPageActive()) {
        notifyResume("pageshow");
      }
    });
  }

  return {
    isPageActive,
    getGeneration,
    register,
    pauseAll: (reason = "manual") => notifyPause(reason),
    resumeAll: (reason = "manual") => notifyResume(reason),
  };
})();
