// The page's title is all a test reads, so the frame tells the page once it has drawn and what the worker said to a click.
addEventListener("load", () => requestAnimationFrame(() => requestAnimationFrame(() => parent.postMessage("drawn", "*"))));
addEventListener("click", () => chrome.runtime.sendMessage({ frame: "click" })
  .then(reply => parent.postMessage(`clicked ${reply}`, "*"), error => parent.postMessage(`failed ${error.message}`, "*")));
