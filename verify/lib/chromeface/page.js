// The scenario's hands inside the extension: it asks the worker, and reads what an extension page sees.
globalThis.ask = (command, arg) => new Promise((done, fail) => chrome.runtime.sendMessage({ to: "bg", command, arg }, reply => {
  const error = chrome.runtime.lastError;
  if (error) return fail(new Error(error.message));
  if (reply && reply.error) return fail(new Error(reply.error));
  done(reply && reply.value);
}));
class Disposable { [Symbol.dispose]() {} }
globalThis.looks = () => ({
  dispose: [typeof Symbol.dispose, typeof Symbol.asyncDispose, Object.getOwnPropertySymbols(Disposable.prototype).includes(Symbol.dispose)],
  agent: navigator.userAgent,
  browser: typeof browser,
  version: chrome.runtime.getManifest().version,
  notifications: typeof (chrome.notifications && chrome.notifications.create),
  idle: typeof (chrome.idle && chrome.idle.queryState),
  offscreen: typeof (chrome.offscreen && chrome.offscreen.createDocument),
});
// A page of the build that listens beside its worker, as Bitwarden's popup does.
globalThis.pageHeard = [];
globalThis.listenClicks = () => chrome.notifications.onClicked.addListener(id => globalThis.pageHeard.push(["clicked", id]));
document.title = "Face Ready";
