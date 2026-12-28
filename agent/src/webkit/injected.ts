import { pageSource } from "#edge";

// WebKit has no CDP, so a page runs Playwright's own injected script in Hush's world and gets its selectors,
// actionability checks and ai snapshots.
let made: { script: string; hook: string } | undefined;

// The elements a document gave refs for. An element's name can stand in for a global, so they sit under a symbol.
export const givenRefs = `globalThis[Symbol.for("hush.refs")]`;

export function pageScripts(): { script: string; hook: string } {
  made ??= build();
  return made;
}

function build(): { script: string; hook: string } {
  let source = pageSource();
  // Chromium's UA sheet gives a link cursor: pointer while WebKit draws the hand without it, so links read as pointer here too.
  const cursorRead = "const cursor = style.cursor;";
  if (!source.includes(cursorRead)) throw new Error("the injected script no longer reads style.cursor the way the WebKit driver patches it");
  source = source.replace(cursorRead, `const cursor = style.cursor === "auto" && element.matches("a[href], area[href]") ? "pointer" : style.cursor;`);
  // An element keeps its ref for as long as it lives, so one that an earlier run of this script marked needs a new ref here.
  const refRead = "if (!ariaRef || ariaRef.role !== ariaNode.role || ariaRef.name !== ariaNode.name) {";
  if (!source.includes(refRead)) throw new Error("the injected script no longer gives an element its ref the way the WebKit driver patches it");
  source = source.replace(refRead, "if (!ariaRef || !ariaRef.ref.startsWith(options.refPrefix) || ariaRef.role !== ariaNode.role || ariaRef.name !== ariaNode.name) {");
  // The options are the ones Playwright passes for its WebKit utility world.
  const options = {
    isUnderTest: false, sdkLanguage: "javascript", testIdAttributeName: "data-testid", stableRafCount: 1,
    browserName: "webkit", shouldPrependErrorPrefix: true, isUtilityWorld: true, customEngines: [],
  };
  // A lent tab must go back with none of this world's listeners or observers, so the world notes each one for __hushOff.
  // A document that came back can still be asked about a ref it gave, so it keeps those.
  const script = `(() => {
  if (Object.hasOwn(globalThis, "__hush")) return;
  const added = [], observers = [];
  const listen = EventTarget.prototype.addEventListener;
  EventTarget.prototype.addEventListener = function (type, listener, options) {
    added.push([this, type, listener, options]);
    return listen.call(this, type, listener, options);
  };
  const Observer = MutationObserver;
  globalThis.MutationObserver = class extends Observer { constructor(callback) { super(callback); observers.push(this); } };
  globalThis.__hushOff = cameBack => {
    for (const [target, type, listener, options] of added) target.removeEventListener(type, listener, options);
    for (const observer of observers) observer.disconnect();
    EventTarget.prototype.addEventListener = listen;
    globalThis.MutationObserver = Observer;
    delete globalThis.__hush;
    delete globalThis.__hushInput;
    delete globalThis.__hushListen;
    delete globalThis.__hushOff;
    if (!cameBack) delete ${givenRefs};
  };
  const module = {};
${source}
  const Injected = module.exports.InjectedScript();
  let made;
  globalThis.__hush = () => made ??= new Injected(globalThis, ${JSON.stringify(options)});
  // A document the back-forward cache kept from a lend comes back after Hush took the handler away, so it cleans up itself.
  window.addEventListener("pageshow", event => {
    if (event.persisted && !(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.hush)) globalThis.__hushOff?.(true);
  });
  // WebKit hands a click or key to the page after Hush's call returns, so the driver waits on when each kind was last heard.
  // A press can replace this document before the driver looks, so each kind starts at the load time and the new document counts as an answer.
  const born = Date.now();
  const input = globalThis.__hushInput = { mouseup: born, click: born, keyup: born, input: born, contextmenu: born };
  // Two presses can land in one millisecond and the clock can step back, so each one counts as later than the one before.
  const heard = event => { if (event.isTrusted) input[event.type] = Math.max(Date.now(), input[event.type] + 1); };
  // A disabled control, or a page that prevents its pointerdown, gets no mouseup, so the pointer coming up counts as one.
  const lifted = event => { if (event.isTrusted) input.mouseup = Math.max(Date.now(), input.mouseup + 1); };
  // The keydown listener runs before the page's own, so the driver reads later whether the page took the key.
  const hears = [...Object.keys(input).map(type => [type, heard]), ["pointerup", lifted], ["keydown", event => { if (event.isTrusted) input.keydown = event; }]];
  for (const [type, listener] of hears) window.addEventListener(type, listener, true);
  // A page that writes its own frame takes every listener off it, so the driver puts these back before each press.
  globalThis.__hushListen = () => { for (const [type, listener] of hears) listen.call(window, type, listener, true); };
  const post = body => { try { window.webkit.messageHandlers.hush.postMessage(body); } catch {} };
  const cut = value => typeof value === "string" ? value.slice(0, 4000) : value;
  // A capturing listener also hears an image or script that failed to load, which targets its own element.
  window.addEventListener("error", event => { if (event.target === window) post({ type: "pageerror", world: "hush", message: cut(event.message),
    stack: cut(event.error && event.error.stack || null) }); }, true);
  window.addEventListener("unhandledrejection", event => post({ type: "pageerror", world: "hush", rejection: true,
    message: cut(String(event.reason && event.reason.message || event.reason)) }), true);
})();`;
  // console is per world, so only a page world hook hears a page's console.error. The page can post to it too, so
  // page errors come only from Hush's world.
  const hook = `(() => {
  if (Object.hasOwn(window, "__hushHooked")) return;
  window.__hushHooked = true;
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.hushConsole;
  if (!handler) return;
  const text = value => { try { return typeof value === "string" ? value : value instanceof Error ? (value.stack || String(value)) : JSON.stringify(value); } catch { return String(value); } };
  const original = console.error;
  console.error = function (...values) {
    try { handler.postMessage({ type: "console", level: "error", text: values.map(text).join(" ") }); } catch {}
    return original.apply(this, values);
  };
})();`;
  return { script, hook };
}
