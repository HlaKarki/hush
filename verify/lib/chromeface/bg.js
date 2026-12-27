// The worker of a Chrome build the face scenario drives: each command answers what the build would read in Chrome.
const started = Date.now();
const heard = [];
const held = [];
// A namespace the face lost fails its own check, so the worker still starts without it.
chrome.notifications?.onClicked.addListener(id => heard.push(["clicked", id]));
chrome.notifications?.onButtonClicked.addListener((id, button) => heard.push(["button", id, button]));
chrome.notifications?.onClosed.addListener((id, byUser) => heard.push(["closed", id, byUser]));
const onIdle = state => heard.push(["idle", state]);
chrome.idle?.onStateChanged.addListener(onIdle);
const onCommand = name => heard.push(["command", name]);
chrome.commands?.onCommand.addListener(onCommand);
// Only a build that asked for webRequest has it, and reading a name the build lacks would log it, so the check goes through in.
const requests = [];
if ("webRequest" in chrome) {
  const seen = kind => details => requests.push({ kind, url: details.url, tabId: details.tabId, type: details.type, requestId: details.requestId,
    initiator: details.initiator, frameId: details.frameId, error: details.error ?? null });
  chrome.webRequest.onBeforeRequest.addListener(seen("before"), { urls: ["http://127.0.0.1/*"], types: ["script"] });
  chrome.webRequest.onBeforeRequest.addListener(seen("image"), { urls: ["<all_urls>"], types: ["image"] });
  chrome.webRequest.onErrorOccurred.addListener(seen("error"), { urls: ["*://127.0.0.1/blocked-*"] });
}

const failed = promise => Promise.resolve(promise).then(() => null, error => String((error && error.message) || error));
const pairRule = id => ({ id, priority: 1, action: { type: "block" }, condition: { urlFilter: `/paired-${id}.js`, resourceTypes: ["script"] } });
// A build keys its classes' dispose methods as its first lines run, so Symbol.dispose must be there before them.
class Disposable { [Symbol.dispose]() {} }

const commands = {
  ping: () => ({ pong: true, started }),
  heard: () => heard,
  async areas() {
    await chrome.storage.local.set({ area: "local" });
    await chrome.storage.session.set({ area: "session" });
    const local = (await chrome.storage.local.get("area")).area;
    const session = (await chrome.storage.session.get("area")).area;
    return { local, session, same: chrome.storage.local.get === chrome.storage.session.get };
  },
  unwake: () => {
    chrome.commands.onCommand.removeListener(onCommand);
    globalThis.__hushFaceUnwake();
    return true;
  },

  async facts() {
    const manifest = chrome.runtime.getManifest();
    return {
      id: chrome.runtime.id,
      started,
      agent: navigator.userAgent,
      vendor: navigator.vendor,
      browser: typeof browser,
      version: manifest.version,
      worker: manifest.background.service_worker,
      permissions: manifest.permissions,
      worlds: chrome.scripting.ExecutionWorld,
      styles: chrome.scripting.StyleOrigin,
      contextTypes: chrome.runtime.ContextType,
      holdsNative: await chrome.permissions.contains({ permissions: ["nativeMessaging"] }),
      holdsOwn: await chrome.permissions.contains({ permissions: ["notifications", "idle", "offscreen", "storage"] }),
      all: (await chrome.permissions.getAll()).permissions.sort(),
      contexts: await chrome.runtime.getContexts({}),
      background: await chrome.runtime.getContexts({ contextTypes: ["BACKGROUND"] }),
      panels: await chrome.runtime.getContexts({ contextTypes: ["SIDE_PANEL"] }),
      managed: await chrome.storage.managed.get(null),
      managedSet: await failed(chrome.storage.managed.set({ kept: 1 })),
      panel: await chrome.sidePanel.getOptions({}),
      behavior: await chrome.sidePanel.getPanelBehavior(),
      self: await chrome.management.getSelf(),
      everyone: (await chrome.management.getAll()).map(item => item.id),
      dispose: [typeof Symbol.dispose, typeof Symbol.asyncDispose, Object.getOwnPropertySymbols(Disposable.prototype).includes(Symbol.dispose)],
    };
  },

  notify: () => chrome.notifications.create("n1", {
    type: "basic", iconUrl: "icon.png", title: "Face Title", message: "Face message",
    buttons: [{ title: "First" }, { title: "Second" }],
  }),
  notifyAgain: () => chrome.notifications.create({ type: "basic", iconUrl: "icon.png", title: "Second Title", message: "Second message" }),
  missing: () => failed(chrome.notifications.create("n9", { type: "basic", title: "No icon" })),
  notifyKinds: async () => [
    await chrome.notifications.create("list", { type: "list", iconUrl: "icon.png", title: "List Title", message: "List message",
      items: [{ title: "One", message: "first" }, { title: "Two", message: "second" }] }),
    await chrome.notifications.create("progress", { type: "progress", iconUrl: "icon.png", title: "Progress Title", message: "Progress message", progress: 42 }),
  ],
  notifyIcon: ([name, iconUrl]) => chrome.notifications.create(name, { type: "basic", iconUrl, title: `${name} Title`, message: "An icon" }),
  // The extension's own icon with padding past it, which an image reader still decodes.
  notifyBig: async padding => {
    const bytes = new Uint8Array(await (await fetch("icon.png")).arrayBuffer());
    const whole = new Uint8Array(bytes.length + padding);
    whole.set(bytes);
    let text = "";
    for (let i = 0; i < whole.length; i += 0x8000) text += String.fromCharCode(...whole.subarray(i, i + 0x8000));
    return chrome.notifications.create("big", { type: "basic", iconUrl: `data:image/png;base64,${btoa(text)}`, title: "big Title", message: "An icon" });
  },
  notifyMany: count => Promise.all(Array.from({ length: count }, (_, i) => chrome.notifications.create(`m${i}`, {
    type: "basic", iconUrl: "icon.png", title: `Many ${i}`, message: "One of many" }))),
  clearAll: async () => Promise.all(Object.keys(await chrome.notifications.getAll()).map(id => chrome.notifications.clear(id))),
  notes: async () => Object.keys(await chrome.notifications.getAll()).sort(),
  clear: id => chrome.notifications.clear(id),

  idle: seconds => chrome.idle.queryState(seconds),
  interval: seconds => chrome.idle.setDetectionInterval(seconds),
  stand: reading => globalThis.__hushFaceSay("test.idle", reading),
  idleOff: () => chrome.idle.onStateChanged.removeListener(onIdle),
  idleOn: () => chrome.idle.onStateChanged.addListener(onIdle),

  async offscreen(text) {
    const has = [await chrome.offscreen.hasDocument()];
    await chrome.offscreen.createDocument({ url: "offscreen.html", reasons: [chrome.offscreen.Reason.CLIPBOARD], justification: "Copy a line" });
    has.push(await chrome.offscreen.hasDocument());
    const twice = await failed(chrome.offscreen.createDocument({ url: "offscreen.html", reasons: ["CLIPBOARD"], justification: "Again" }));
    const listed = (await chrome.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] })).map(c => c.documentUrl);
    const copied = await chrome.runtime.sendMessage({ to: "offscreen", copy: text });
    await chrome.offscreen.closeDocument();
    has.push(await chrome.offscreen.hasDocument());
    return { has, twice, listed, copied, closedTwice: await failed(chrome.offscreen.closeDocument()) };
  },

  // Text, then bytes, then the server's own close.
  socket: url => new Promise(done => {
    const socket = new WebSocket(url, ["face", "spare"]);
    socket.binaryType = "arraybuffer";
    const seen = [["made", socket.readyState, socket.url]];
    socket.onopen = () => {
      seen.push(["open", socket.readyState, socket.protocol]);
      socket.send("ping");
    };
    socket.onmessage = event => {
      if (typeof event.data === "string") {
        seen.push(["text", event.data]);
        socket.send(new Uint8Array([1, 2, 3]));
      } else {
        seen.push(["bytes", [...new Uint8Array(event.data)]]);
        socket.send("close-me");
      }
    };
    socket.onerror = () => seen.push(["error"]);
    socket.onclose = event => {
      seen.push(["close", event.code, event.reason, event.wasClean, socket.readyState]);
      done(seen);
    };
  }),
  closeOwn: url => new Promise(done => {
    const socket = new WebSocket(url);
    socket.onopen = () => socket.close(1000, "done");
    socket.onclose = event => done([event.code, event.reason, event.wasClean]);
  }),
  refused: url => new Promise(done => {
    const seen = [];
    const socket = new WebSocket(url);
    socket.onerror = () => seen.push("error");
    socket.onclose = event => done([...seen, event.code, event.wasClean]);
  }),
  badSocket() {
    const names = [];
    for (const make of [() => new WebSocket("ftp://127.0.0.1/"), () => new WebSocket("ws://127.0.0.1/#part"), () => new WebSocket("ws://127.0.0.1/", ["a", "a"])]) {
      try {
        make();
        names.push("made");
      } catch (error) {
        names.push(error.name);
      }
    }
    return names;
  },

  unbuilt: () => [typeof chrome.readingList, typeof chrome.readingList, typeof chrome.runtime.getPackageDirectoryEntry],
  unbuiltMany: count => Array.from({ length: count }, (_, i) => typeof chrome[`fake${i}`]).filter(type => type === "undefined").length,
  contexts: () => chrome.runtime.getContexts({}),
  // A read the worker makes once no document of the extension is left, told through a banner since no page is left to ask.
  clipLater: () => {
    const tick = async () => {
      if ((await chrome.runtime.getContexts({})).some(c => c.contextType !== "BACKGROUND")) return setTimeout(tick, 50);
      const said = await globalThis.__hushFaceReach("dev.hla.hush.face", { op: "clip.read" }).then(value => `read ${value}`, error => `refused ${error.message}`);
      chrome.notifications.create("clip", { type: "basic", iconUrl: "icon.png", title: "Clip Read", message: said });
    };
    setTimeout(tick, 50);
    return true;
  },
  // The face never sends a bad socket id itself, so the test posts these on the face's own port, which stays up while a socket is open.
  postRaw: messages => {
    const port = globalThis[Symbol.for("hush.face.port")];
    if (!port) return false;
    for (const message of messages) port.postMessage(message);
    return true;
  },
  // A socket the worker leaves open, so a test can see Hush close it.
  holdSocket: url => new Promise(done => {
    const socket = new WebSocket(url);
    held.push(socket);
    socket.onopen = () => done(socket.readyState);
    socket.onclose = event => { heard.push(["socket closed", event.code, event.wasClean]); done(socket.readyState); };
  }),
  release: () => {
    for (const socket of held.splice(0)) socket.close(1000);
    return true;
  },
  holdOffscreen: port => chrome.offscreen.createDocument({ url: port ? `offscreen.html?hold=${port}` : "offscreen.html", reasons: ["CLIPBOARD"], justification: "Hold a socket" }),
  hasOffscreen: () => chrome.offscreen.hasDocument(),
  request: names => chrome.permissions.request({ permissions: names }),
  holds: names => chrome.permissions.contains({ permissions: names }),
  holdsSites: origins => chrome.permissions.contains({ origins }),
  optionalUse: async () => ({
    idle: await failed(chrome.idle.queryState(60)),
    offscreen: await failed(chrome.offscreen.hasDocument()),
    notes: await failed(chrome.notifications.getAll()),
  }),

  // Each call holds a rule WebKit refuses beside rules it takes, as a filter list's calls do, so the answer shows whether the rest landed.
  rules: async () => {
    const dnr = chrome.declarativeNetRequest;
    const rule = (id, condition) => ({ id, priority: 1, action: { type: "block" }, condition: { urlFilter: "||face-rules.test^", ...condition } });
    const types = await failed(dnr.updateSessionRules({ addRules: [rule(1, { resourceTypes: ["script"] }), rule(2, { resourceTypes: ["object"] }),
      rule(3, { resourceTypes: ["csp_report", "webtransport", "webbundle"] }), rule(4, { resourceTypes: ["script", "object", "webbundle"] }),
      rule(5, { excludedResourceTypes: ["object", "csp_report", "webtransport", "webbundle"] })] }));
    const patterns = await failed(dnr.updateDynamicRules({ addRules: [rule(6, { resourceTypes: ["image"] }),
      { id: 7, priority: 1, action: { type: "block" }, condition: { regexFilter: "^https://face-rules\\.test/(?!kept)" } }] }));
    const called = await new Promise(done => dnr.updateSessionRules({ addRules: [rule(8, { resourceTypes: ["object"] }), rule(9, { resourceTypes: ["media"] })] },
      () => done(chrome.runtime.lastError ? chrome.runtime.lastError.message : null)));
    const session = await dnr.getSessionRules();
    return { types, patterns, called, session: session.map(r => r.id).sort((a, b) => a - b), mixed: session.find(r => r.id === 4)?.condition.resourceTypes ?? null,
      dynamic: (await dnr.getDynamicRules()).map(r => r.id).sort((a, b) => a - b),
      available: typeof dnr.getAvailableStaticRuleCount === "function" ? await dnr.getAvailableStaticRuleCount() : null,
      named: [dnr.RuleActionType?.MODIFY_HEADERS, dnr.ResourceType?.MAIN_FRAME, dnr.ResourceType?.XMLHTTPREQUEST, dnr.HeaderOperation?.REMOVE,
        dnr.DomainType?.THIRD_PARTY, dnr.RequestMethod?.GET, dnr.UnsupportedRegexReason?.SYNTAX_ERROR, dnr.SESSION_RULESET_ID, dnr.DYNAMIC_RULESET_ID].map(n => n ?? null),
      limits: [dnr.MAX_NUMBER_OF_SESSION_RULES, dnr.MAX_NUMBER_OF_DYNAMIC_RULES, dnr.MAX_NUMBER_OF_UNSAFE_SESSION_RULES, dnr.MAX_NUMBER_OF_UNSAFE_DYNAMIC_RULES,
        dnr.MAX_NUMBER_OF_REGEX_RULES, dnr.MAX_NUMBER_OF_DYNAMIC_AND_SESSION_RULES, dnr.MAX_NUMBER_OF_ENABLED_STATIC_RULESETS].map(n => n ?? null) };
  },
  // AdGuard turns a rule off and on as a remove and then an add once the remove answers, so a worker that goes between the two loses the rule.
  swap: ([id, hold, most]) => {
    const dnr = chrome.declarativeNetRequest;
    const rule = { id, priority: 1, action: { type: "block" }, condition: { urlFilter: `||face-swap-${id}.test^`, resourceTypes: ["script"] } };
    // This check is about a slow remove that reaches WebKit, so the face sends the remove at once.
    globalThis.__hushFaceRuleGap(0);
    if (most) globalThis.__hushFaceCallMost(most);
    (async () => {
      await dnr.updateDynamicRules({ addRules: [rule] });
      globalThis.__hushFaceHoldRules(hold);
      await dnr.updateDynamicRules({ removeRuleIds: [id] });
      await dnr.updateDynamicRules({ addRules: [rule] });
      await chrome.storage.local.set({ [`swapped${id}`]: started });
    })().catch(error => chrome.storage.local.set({ [`swapped${id}`]: String(error.message) }));
    return { started };
  },
  // AdGuard's start removes a rule and adds it back unchanged, so each half answers the rules the build reads right after it.
  pairAdd: async ([id]) => {
    await chrome.declarativeNetRequest.updateDynamicRules({ addRules: [pairRule(id)] });
    return (await chrome.declarativeNetRequest.getDynamicRules()).map(rule => rule.id).sort((a, b) => a - b);
  },
  // A remove with no gap keeps the face's own, so a test can read the gap a release build runs with.
  pairRemove: async ([id, gap]) => {
    if (gap !== undefined) globalThis.__hushFaceRuleGap(gap);
    await chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [id] });
    return (await chrome.declarativeNetRequest.getDynamicRules()).map(rule => rule.id).sort((a, b) => a - b);
  },
  // A throw or rejection nothing catches, so a test reads the line a test instance logs for it.
  throwLater: ([kind, value]) => {
    setTimeout(() => {
      if (kind === "error") throw new TypeError(value);
      if (kind === "rejection") Promise.reject(new RangeError(value));
      if (kind === "plain") throw value;
      if (kind === "plainRejection") Promise.reject(value);
    }, 0);
    return true;
  },
  commands: async () => (await chrome.commands.getAll()).map(command => command.name),
  requests: () => requests,
  tabsAt: async url => (await chrome.tabs.query({})).filter(tab => tab.url === url).map(tab => tab.id),
  // A listener made where a port has a name would hold the port, so both are made outside it.
  portsOpen: name => {
    const left = () => { chrome.storage.local.set({ portLeft: true }); };
    const open = answered => {
      const port = chrome.runtime.connectNative(name);
      port.onDisconnect.addListener(left);
      port.onMessage.addListener(answered);
      port.postMessage({ n: 1 });
    };
    return Promise.all(Array.from({ length: 6 }, () => new Promise(open))).then(answers => answers.length);
  },
  async fillMemory(rounds) {
    for (let round = 0; round < rounds; round++) {
      for (let i = 0; i < 40; i++) new Array(200_000).fill(0).map((_, n) => ({ n }));
      await new Promise(next => setTimeout(next, 20));
    }
    return rounds;
  },
  nativeSeen: () => ({ connect: typeof chrome.runtime.connectNative, send: typeof chrome.runtime.sendNativeMessage }),
  // The test instance's face lends the runtime's own send, so a check reaches Hush's gate past the face's hiding.
  reach: ([name, message]) => globalThis.__hushFaceReach(name, message).then(value => ({ value }), error => ({ error: String(error.message) })),
  // A pushState fires Chrome's event once per listener whose filter passes, so a filter that never matches shows one that didn't.
  historyOn() {
    chrome.webNavigation.onHistoryStateUpdated.addListener(details => heard.push(["history", details.url, details.tabId, details.transitionQualifiers, details.frameId]),
      { url: [{ pathPrefix: "/hello" }] });
    chrome.webNavigation.onHistoryStateUpdated.addListener(details => heard.push(["history never", details.url]), { url: [{ hostEquals: "never.invalid" }] });
    return chrome.webNavigation.onHistoryStateUpdated.hasListeners();
  },
  async disabled(ruleset) {
    const off = await chrome.declarativeNetRequest.getDisabledRuleIds({ rulesetId: ruleset });
    return { off, unknown: await failed(chrome.declarativeNetRequest.getDisabledRuleIds({ rulesetId: "nope" })) };
  },
  updateEvent: () => typeof chrome.runtime.onUpdateAvailable.addListener,
  privacyOn() {
    chrome.privacy.services.passwordSavingEnabled.onChange.addListener(details => heard.push(["privacy", details.value, details.levelOfControl]));
    return true;
  },
  privacy: ([verb, details]) => chrome.privacy.services.passwordSavingEnabled[verb](details || {}),
  privacyFails: ([verb, details]) => failed(chrome.privacy.services.passwordSavingEnabled[verb](details || {})),
};

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (!message || message.to !== "bg") return false;
  const run = commands[message.command];
  if (!run) return reply({ error: `no command ${message.command}` });
  Promise.resolve().then(() => run(message.arg)).then(value => reply({ value }), error => reply({ error: String((error && error.message) || error) }));
  return true;
});
