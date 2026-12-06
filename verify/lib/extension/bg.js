// A page's ask names the load that answered, so a check tells an answer from a worker that loaded again.
const started = Date.now();
let keeping = 0;
chrome.action.setBadgeText({ text: "7" });
chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (message.frame === "click") reply("pong");
  if (message.sender) reply({ tab: sender.tab && { id: sender.tab.id, windowId: sender.tab.windowId, url: sender.tab.url } });
  // Bitwarden keeps its desktop app's port in its worker, so the worker holds one open until the extension goes.
  if (message.native) {
    const port = chrome.runtime.connectNative("dev.hla.hushverify");
    port.onMessage.addListener(m => reply({ started, m }));
    port.postMessage({ w: 1 });
    globalThis.held = port;
    // A second port that opens and closes while the held one stays, as Bitwarden's worker does with its page ports.
    if (message.brief) chrome.runtime.connectNative("dev.hla.hushverify").disconnect();
    return true;
  }
});
// AdGuard adds its handlers once its rules compile, seconds after a wake, so a woken worker misses the ask that woke it.
setTimeout(() => chrome.runtime.onMessage.addListener((message, sender, reply) => {
  // AdGuard calls getPlatformInfo every 20 s to keep its worker, which holds in Chrome since every call counts as the worker's work.
  if (message.keep && !keeping) {
    keeping = setInterval(() => chrome.runtime.getPlatformInfo(), 1000);
    setTimeout(() => clearInterval(keeping), message.keep);
  }
  if (message.keep || message.wake) reply({ started });
}), 500);
