// The extension's hidden page copies a line for the worker and reads it back, the way a Chrome build's offscreen clipboard does.
chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (!message || message.to !== "offscreen") return false;
  navigator.clipboard.writeText(message.copy).then(() => navigator.clipboard.readText())
    .then(value => reply({ value }), error => reply({ error: String(error && error.message || error) }));
  return true;
});
// A held document keeps a socket of its own, so the server sees the document go.
const holdOn = new URLSearchParams(location.search).get("hold");
if (holdOn) globalThis.heldSocket = new WebSocket(`ws://127.0.0.1:${holdOn}/held-document`);
