// The page asks its worker as it loads, the way an options page asks whether its extension is ready, and ?keep=<ms> asks it to keep busy that long.
const keep = Number(new URLSearchParams(location.search).get("keep")) || 0;
chrome.runtime.sendMessage(keep ? { keep } : { wake: true }).then(
  answer => { document.title = "Woke " + JSON.stringify(answer ?? null); },
  error => { document.title = "Wake failed " + error.message; });
