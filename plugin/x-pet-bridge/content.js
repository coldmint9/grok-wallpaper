// X Pet Bridge content script: observes X.com interactions and forwards them
// to the extension service worker. It never talks to localhost directly, so
// HTTPS mixed-content / Private Network Access rules do not apply here.
(() => {
  "use strict";

  const LIKE = '[data-testid="like"]';
  const UNLIKE = '[data-testid="unlike"]';
  const REPOST = '[data-testid="retweet"], [data-testid="retweetConfirm"]';
  const BOOKMARK = '[data-testid="bookmark"]';
  const POST = '[data-testid="tweetButton"], [data-testid="tweetButtonInline"]';
  const COMPOSE = '[data-testid="tweetTextarea_0"]';

  function clamp(v, lo, hi) {
    return Math.min(hi, Math.max(lo, v));
  }

  function coordsFor(el) {
    const rect = el.getBoundingClientRect();
    const screenX = window.screenX + rect.left + rect.width / 2;
    const screenY = window.screenY + rect.top + rect.height / 2;
    const availLeft = typeof screen.availLeft === "number" ? screen.availLeft : 0;
    const availWidth = screen.availWidth || screen.width || 1;
    const normalizedX = clamp((screenX - availLeft) / availWidth, 0.05, 0.95);
    return { screenX, screenY, normalizedX };
  }

  function send(payload) {
    try {
      const p = chrome.runtime.sendMessage({ type: "x-interaction", payload });
      if (p && typeof p.catch === "function") p.catch(() => {});
    } catch (_) {
      // Extension reloaded or unavailable: stay silent.
    }
  }

  document.addEventListener(
    "click",
    (ev) => {
      const t = ev.target;
      if (!(t instanceof Element)) return;
      // Clicking an already-liked post removes the like: not a celebration.
      if (t.closest(UNLIKE)) return;
      const like = t.closest(LIKE);
      if (like) {
        send({ event: "like", ...coordsFor(like) });
        return;
      }
      const repost = t.closest(REPOST);
      if (repost) {
        send({ event: "retweet", ...coordsFor(repost) });
        return;
      }
      const bookmark = t.closest(BOOKMARK);
      if (bookmark) {
        send({ event: "bookmark", ...coordsFor(bookmark) });
        return;
      }
      const post = t.closest(POST);
      if (post) {
        send({ event: "post", ...coordsFor(post) });
      }
    },
    true
  );

  // Compose: focus or typing inside the tweet textarea, debounced.
  let composeTimer = null;
  function scheduleCompose() {
    if (composeTimer) clearTimeout(composeTimer);
    composeTimer = setTimeout(() => {
      composeTimer = null;
      send({ event: "compose" });
    }, 600);
  }
  function inCompose(target) {
    return target instanceof Element && !!target.closest(COMPOSE);
  }
  document.addEventListener("focusin", (ev) => {
    if (inCompose(ev.target)) scheduleCompose();
  }, true);
  document.addEventListener("input", (ev) => {
    if (inCompose(ev.target)) scheduleCompose();
  }, true);

  // Timeline scroll: at most one event every 2s while actively scrolling.
  let lastScrollSent = 0;
  function onScroll() {
    const now = Date.now();
    if (now - lastScrollSent >= 2000) {
      lastScrollSent = now;
      send({ event: "scroll" });
    }
  }
  window.addEventListener("scroll", onScroll, { passive: true, capture: true });
  document.addEventListener("scroll", onScroll, { passive: true, capture: true });

  // Opening or focusing an X tab starts browsing right away (no scroll needed).
  function onArrive() {
    if (document.visibilityState === "hidden") return;
    lastScrollSent = Date.now();
    send({ event: "browse" });
  }
  onArrive();
  window.addEventListener("focus", onArrive);
  window.addEventListener("pageshow", onArrive);
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") onArrive();
  });

  // Keep browsing alive while the tab stays visible, even without scrolling.
  setInterval(() => {
    if (document.visibilityState === "visible") send({ event: "browse" });
  }, 4000);

  // Leaving the page: only when the tab is actually hidden or closed. A plain
  // window blur (e.g. clicking the desktop pet) keeps X on screen.
  let lastLeaveSent = 0;
  function onLeave() {
    const now = Date.now();
    if (now - lastLeaveSent < 500) return;
    lastLeaveSent = now;
    send({ event: "leave" });
  }
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") onLeave();
  });
  window.addEventListener("pagehide", onLeave);
})();
