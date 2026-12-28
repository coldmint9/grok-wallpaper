// X Pet Bridge service worker: relays events to the local desktop pet app.
// host_permissions for http://127.0.0.1:4789 lets this worker fetch localhost
// without mixed-content or Private Network Access blocking.
const ENDPOINT = "http://127.0.0.1:4789/x-interaction";

async function postInteraction(payload) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 1000);
  try {
    await fetch(ENDPOINT, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload),
      signal: controller.signal,
      cache: "no-store",
    });
  } catch (_) {
    // App offline, timed out, or endpoint missing: ignore silently.
  } finally {
    clearTimeout(timer);
  }
}

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (!message || message.type !== "x-interaction" || !message.payload) return false;
  postInteraction(message.payload).then(() => sendResponse({ ok: true }));
  return true;
});
