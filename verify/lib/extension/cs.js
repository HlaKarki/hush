document.documentElement.dataset.hushExt = "ran";
// A password manager's inline menu is a frame of its own page over the site, so the frame page gets one the same way.
if (location.pathname === "/framed") {
  const frame = document.createElement("iframe");
  frame.src = chrome.runtime.getURL("frame.html");
  frame.style.cssText = "position: fixed; left: 40px; top: 40px; width: 200px; height: 120px; border: 0";
  document.body.appendChild(frame);
}
// A password manager reads the sender tab's address from its content script's message, so the page's dataset shows what the worker saw.
chrome.runtime.sendMessage({ sender: true }).then(r => { document.documentElement.dataset.hushSender = JSON.stringify(r); });
