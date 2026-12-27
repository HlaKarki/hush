// A store build expects Chrome's chrome.*, so this one source fills in what WebKit lacks in its worker, content scripts and pages.
(() => {
  const g = globalThis;
  if (g.__hushFaced) return;
  const worker = typeof ServiceWorkerGlobalScope === 'function' && g instanceof ServiceWorkerGlobalScope;
  const page = !worker && typeof location === 'object' && location.protocol === 'chrome-extension:';
  // Every tab runs this script too, so anything but an extension's page or a script after config.js leaves here.
  if (!page && !(g.__hushFace && typeof g.__hushFace === 'object')) return;
  face(g, worker, page);

  function face(g, worker, page) {
    let cfg = g.__hushFace;
    if (page && !(cfg && typeof cfg === 'object')) {
      // Only Hush writes its profile's key into a copy's manifest, so a manifest without it is the build's own and its pages get no face.
      const pageKey = 'HUSH_FACE_PAGE_KEY';
      cfg = null;
      try {
        const said = g.chrome && g.chrome.runtime && g.chrome.runtime.getManifest().hush_face;
        if (said && typeof said === 'object' && said.key === pageKey && !pageKey.startsWith('HUSH_')) cfg = said;
      } catch {}
      if (!cfg) return;
    }
    if (!cfg || typeof cfg !== 'object' || !cfg.original || !g.chrome || !g.chrome.runtime) return;
    Object.defineProperty(g, '__hushFaced', { value: true });
    // Chrome's engine has Symbol.dispose and WebKit's has none, so a build's `using` helpers and its classes' dispose methods find one here.
    for (const name of ['dispose', 'asyncDispose']) {
      if (typeof Symbol[name] !== 'symbol') Object.defineProperty(Symbol, name, { value: Symbol(`Symbol.${name}`) });
    }
    const content = !worker && !page;
    const original = cfg.original;
    const asked = new Set((original.permissions || []).filter(p => typeof p === 'string'));
    // An optional namespace the face serves is there from the start, and Hush refuses its calls until the user grants it.
    const offered = new Set([...asked, ...(original.optional_permissions || []).filter(p => typeof p === 'string')]);

    // WebKit drops a namespace's wrapper once nothing holds it and makes a bare one on the next read, so the face holds each one it changes.
    const kept = [];
    Object.defineProperty(g, Symbol.for('hush.face.kept'), { value: kept });
    const keep = target => {
      if (target && (typeof target === 'object' || typeof target === 'function') && !kept.includes(target)) kept.push(target);
    };

    // WebKit sets an extension page's chrome and browser again after Hush's user script runs, so the face takes each new chrome as it lands.
    const faced = new WeakSet();
    let current = g.chrome;
    if (page) {
      Object.defineProperty(g, 'chrome', {
        configurable: true,
        enumerable: true,
        get: () => current,
        set(value) {
          current = value;
          if (value && value.runtime && !faced.has(value)) faceOn(value, false);
        },
      });
      Object.defineProperty(g, 'browser', { configurable: true, enumerable: true, get: () => undefined, set() {} });
    }

    // The face reaches Hush through the newest runtime WebKit gave it, so a page's later chrome still gets its answers.
    let reach = {};
    const sendNative = (...args) => {
      if (typeof reach.send !== 'function') return Promise.reject(new Error('Hush is out of reach from this page.'));
      return reach.send(...args);
    };
    // Chrome gives native messaging only to a build that asked for it, so the face hides WebKit's two calls from a worker's script.
    const nativeCalls = ['connectNative', 'sendNativeMessage'];
    const nativeHidden = new Set(asked.has('nativeMessaging') ? [] : nativeCalls);
    // WebKit's storage areas share one prototype, so one get is every area's and the cache keys each bound call by its area too.
    const bound = new WeakMap();
    const boundTo = (real, value) => {
      if (!bound.has(real)) bound.set(real, new WeakMap());
      const calls = bound.get(real);
      if (!calls.has(value)) calls.set(value, value.bind(real));
      return calls.get(value);
    };
    // A stand-in over an empty target, since a proxy over WebKit's own object must answer its fixed members as they are.
    const without = (real, hidden, swap = {}, held = false) => new Proxy(Object.create(null), {
      get(_, key) {
        if (hidden.has(key)) return undefined;
        if (Object.hasOwn(swap, key)) return held ? holding(key, swap[key]) : swap[key];
        const value = Reflect.get(real, key, real);
        if (typeof value !== 'function') return held ? holding(key, value) : value;
        return held && !placed.has(value) ? holding(key, boundTo(real, value)) : boundTo(real, value);
      },
      set: (_, key, value) => Reflect.set(real, key, value, real),
      has: (_, key) => !hidden.has(key) && key in real,
      ownKeys: () => Reflect.ownKeys(real).filter(key => !hidden.has(key)),
      getOwnPropertyDescriptor(_, key) {
        if (hidden.has(key)) return undefined;
        const found = Reflect.getOwnPropertyDescriptor(real, key);
        if (found) found.configurable = true;
        return found;
      },
      defineProperty: (_, key, described) => Reflect.defineProperty(real, key, described),
      deleteProperty: (_, key) => Reflect.deleteProperty(real, key),
      getPrototypeOf: () => Reflect.getPrototypeOf(real),
      setPrototypeOf: (_, proto) => Reflect.setPrototypeOf(real, proto),
    });
    // WebKit collects an open port that only its listeners hold, which ends the helper with no word to the build, so the face holds each one until it closes.
    const openPorts = new Set();
    const holdOpen = port => {
      const { disconnect } = port;
      openPorts.add(port);
      port.onDisconnect.addListener(() => openPorts.delete(port));
      // A port hears nothing of its own disconnect, so that call lets it go too.
      Object.defineProperty(port, 'disconnect', {
        value: () => {
          openPorts.delete(port);
          disconnect.call(port);
        },
        configurable: true, writable: true, enumerable: true,
      });
      return port;
    };
    // Hush's wake is a command of the face's own, so a build never sees it in its list or its listeners.
    const wakeHidden = commands => {
      const real = commands.onCommand;
      const calls = { add: real.addListener, remove: real.removeListener, has: real.hasListener, getAll: commands.getAll };
      const wrapped = new WeakMap();
      const wrap = listener => {
        if (typeof listener !== 'function') return listener;
        if (!wrapped.has(listener)) wrapped.set(listener, (name, ...rest) => (name === cfg.wake ? undefined : listener(name, ...rest)));
        return wrapped.get(listener);
      };
      return {
        onCommand: {
          addListener: listener => calls.add.call(real, wrap(listener)),
          removeListener: listener => calls.remove.call(real, wrapped.get(listener) || listener),
          hasListener: listener => calls.has.call(real, wrapped.get(listener) || listener),
        },
        getAll: callback => {
          const listed = Promise.resolve(calls.getAll.call(commands)).then(list => list.filter(command => command.name !== cfg.wake));
          if (typeof callback !== 'function') return listed;
          listed.then(callback, () => callback([]));
        },
      };
    };
    const withoutWake = commands => {
      const hidden = wakeHidden(commands);
      return without(commands, new Set(), { onCommand: without(commands.onCommand, new Set(), hidden.onCommand), getAll: hidden.getAll });
    };
    // WebKit puts its own words before a native reply's error, so the face takes them off to read as Chrome's.
    const plainError = error => new Error(String((error && error.message) || error).replace(/^Invalid call to runtime\.sendNativeMessage\(\)\. /, ''));
    const host = (op, data) => Promise.resolve()
      .then(() => sendNative(cfg.host, Object.assign({ op }, data || {})))
      .catch(error => { throw plainError(error); });

    // Chrome keeps a worker while its call runs and counts the 30 s idle from the last answer, where WebKit counts from the event that woke it, so the face tells Hush and Hush starts WebKit's count again.
    const busy = { open: new Map(), made: 0, owed: false, timer: 0, gap: 1000 };
    // Chrome stops a worker whose call runs past 5 min, so a call that never answers stops holding the worker then.
    let callMost = 5 * 60 * 1000;
    const tell = (due = true) => {
      due = due || busy.owed;
      busy.owed = false;
      const now = Date.now();
      let late = 0;
      for (const [made, at] of busy.open) {
        if (now - at < callMost) continue;
        busy.open.delete(made);
        late += 1;
      }
      if (late) host('busy.cap', { calls: late, after: callMost }).catch(() => {});
      // A beat that only held calls now past their limit tells nothing, so WebKit's count runs from the beat before.
      if (!due && !busy.open.size) return;
      host('busy', {}).then(gap => { if (gap > 0) busy.gap = gap; }, () => {});
      busy.timer = setTimeout(() => {
        busy.timer = 0;
        if (busy.owed || busy.open.size) tell(false);
      }, busy.gap);
    };
    // A build can call thousands of times a minute, so Hush hears at most once a beat and once more after the last answer.
    const stir = () => {
      if (busy.timer) busy.owed = true;
      else tell();
    };
    const holdWorker = () => {
      const made = busy.made++;
      busy.open.set(made, Date.now());
      stir();
      let done = false;
      return () => {
        if (done) return;
        done = true;
        busy.open.delete(made);
        stir();
      };
    };
    const heldCalls = new WeakMap();
    const heldCall = fn => {
      if (heldCalls.has(fn)) return heldCalls.get(fn);
      const made = function (...args) {
        if (new.target) return Reflect.construct(fn, args);
        const last = args.length - 1;
        let end = null;
        if (last >= 0 && typeof args[last] === 'function') {
          const callback = args[last];
          end = holdWorker();
          args[last] = function (...got) {
            end();
            return callback.apply(this, got);
          };
        }
        let out;
        try {
          out = fn.apply(this, args);
        } catch (error) {
          if (end) end();
          throw error;
        }
        if (!out || typeof out.then !== 'function') return out;
        const ends = end || holdWorker();
        return out.then(value => {
          ends();
          return value;
        }, error => {
          ends();
          throw error;
        });
      };
      heldCalls.set(fn, made);
      return made;
    };
    const heldParts = new WeakMap();
    // An event's addListener takes a function it never calls back, so events stay as they are and only calls hold the worker.
    const holding = (key, value) => {
      if (typeof key === 'string' && (/^on[A-Z]/.test(key) || key === 'lastError')) return value;
      if (typeof value === 'function') return heldCall(value);
      if (!value || typeof value !== 'object' || Array.isArray(value) || value instanceof Error) return value;
      if (!heldParts.has(value)) heldParts.set(value, without(value, new Set(), {}, true));
      return heldParts.get(value);
    };
    // A build also reaches WebKit's chrome through self, globalThis and a module's bare name, where no stand-in sits, so each call it can reach there holds the worker in place.
    const placed = new WeakSet();
    const holdInPlace = chrome => {
      const seen = new WeakSet();
      const walk = target => {
        if (!target || typeof target !== 'object' || Array.isArray(target) || seen.has(target)) return;
        seen.add(target);
        keep(target);
        // WebKit's own members ignore a define, so only the calls on a namespace's prototype and the face's own members take the hold.
        for (const holder of [target, Object.getPrototypeOf(target)]) {
          if (!holder || holder === Object.prototype) continue;
          for (const key of Reflect.ownKeys(holder)) {
            if (typeof key !== 'string' || key === 'constructor' || /^on[A-Z]/.test(key) || key === 'lastError') continue;
            const described = Reflect.getOwnPropertyDescriptor(holder, key);
            if (!described) continue;
            if (!('value' in described)) {
              try { walk(target[key]); } catch {}
              continue;
            }
            if (typeof described.value !== 'function') {
              walk(described.value);
              continue;
            }
            if (placed.has(described.value)) continue;
            const made = heldCall(described.value);
            placed.add(made);
            try {
              Object.defineProperty(holder, key, Object.assign(described, { value: made }));
            } catch {}
          }
        }
      };
      const names = new Set();
      for (let at = chrome; at && at !== Object.prototype; at = Object.getPrototypeOf(at)) for (const name of Object.getOwnPropertyNames(at)) names.add(name);
      for (const name of names) {
        try { walk(chrome[name]); } catch {}
      }
    };
    // A test holds one rule call's answer past WebKit's unload, as a slow compile does, so it reads whether the worker outlived the call.
    let ruleHold = 0;
    // AdGuard's start removes its dynamic rules and adds the same ones back within 1 ms of the remove's answer, so a worker's lone remove waits 1 s for an add that undoes it.
    let ruleGap = 1000;

    const missed = new Set();
    const miss = name => {
      if (missed.has(name)) return;
      missed.add(name);
      host('miss', { name }).catch(() => {});
    };

    faceOn(g.chrome, true);
    // The face's own calls to WebKit were taken before this, so Hush's beat never holds the worker itself.
    if (worker) holdInPlace(g.chrome);
    // An optional grant from an earlier launch is Hush's to say, so a build that may ask for native messaging asks Hush at once.
    if (worker && nativeHidden.size && (original.optional_permissions || []).includes('nativeMessaging')) {
      host('perm.contains', { permissions: ['nativeMessaging'] }).then(yes => { if (yes) nativeHidden.clear(); }, () => {});
    }

    function faceOn(chrome, first) {
      faced.add(chrome);
      const runtime = chrome.runtime;
      keep(chrome);
      keep(runtime);
      reach = {
        send: typeof runtime.sendNativeMessage === 'function' ? runtime.sendNativeMessage.bind(runtime) : undefined,
        connect: typeof runtime.connectNative === 'function' ? runtime.connectNative.bind(runtime) : undefined,
      };
      // WebKit's own members ignore a define and its lookups need the global's chrome, so a worker's build reads the stand-in through scope.js.
      if (first && worker && cfg.scoped) {
        // WebKit never says which page opened a native port, so a worker's is marked and its helper ends with the worker.
        const connectMarked = (name, ...rest) => holdOpen(reach.connect(typeof name === 'string' ? cfg.workerMark + name : name, ...rest));
        const swap = { runtime: without(runtime, nativeHidden, reach.connect ? { connectNative: connectMarked } : {}) };
        if (cfg.wake && chrome.commands) swap.commands = withoutWake(chrome.commands);
        if (chrome.declarativeNetRequest) swap.declarativeNetRequest = without(chrome.declarativeNetRequest, new Set(), fitRules(chrome.declarativeNetRequest));
        if (chrome.webRequest && chrome.webRequest.onBeforeRequest) {
          const seen = requestsSeen(chrome.webRequest);
          swap.webRequest = without(chrome.webRequest, new Set(), Object.fromEntries(Object.entries(seen).map(([kind, calls]) => [kind, without(chrome.webRequest[kind], new Set(), calls)])));
        }
        Object.defineProperty(g, Symbol.for('hush.face.chrome'), { value: without(chrome, new Set(), swap, true) });
      }
      // One rule WebKit refuses fails Chrome's whole call, so the face leaves out each rule WebKit can't take and the rest lands.
      function fitRules(dnr) {
        const unloaded = new Set(['object', 'csp_report', 'webtransport', 'webbundle']);
        // A request WebKit never makes can't match, so those types leave a rule's list and a rule with no other type leaves the call.
        const fitOne = async rule => {
          const condition = rule && typeof rule === 'object' ? rule.condition : null;
          if (!condition || typeof condition !== 'object') return { rule };
          let made = condition;
          const types = condition.resourceTypes;
          if (Array.isArray(types) && types.some(type => unloaded.has(type))) {
            const loaded = types.filter(type => !unloaded.has(type));
            if (!loaded.length) return { left: 'types' };
            made = Object.assign({}, made, { resourceTypes: loaded });
          }
          const excluded = condition.excludedResourceTypes;
          if (Array.isArray(excluded) && excluded.some(type => unloaded.has(type))) {
            made = Object.assign({}, made, { excludedResourceTypes: excluded.filter(type => !unloaded.has(type)) });
            if (!made.excludedResourceTypes.length) delete made.excludedResourceTypes;
          }
          if (typeof condition.regexFilter === 'string' && typeof dnr.isRegexSupported === 'function') {
            const capturing = !!(rule.action && rule.action.redirect && rule.action.redirect.regexSubstitution);
            const said = await Promise.resolve(dnr.isRegexSupported({ regex: condition.regexFilter, requireCapturing: capturing })).catch(() => null);
            if (said && said.isSupported === false) return { left: 'patterns' };
          }
          return { rule: made === condition ? rule : Object.assign({}, rule, { condition: made }) };
        };
        const canonical = value => JSON.stringify(value, (key, part) => (part && typeof part === 'object' && !Array.isArray(part)
          ? Object.fromEntries(Object.keys(part).sort().map(name => [name, part[name]])) : part));
        const ids = list => (Array.isArray(list) ? list : []);
        // An id Chrome doesn't know fails Chrome's call, so a call naming one goes on to WebKit for its error.
        const known = new Set(ids(original.declarative_net_request && original.declarative_net_request.rule_resources).map(made => made && made.id));
        const changesNothing = async (call, options) => {
          if (!options || typeof options !== 'object') return false;
          if (call === 'rulesets') {
            const enable = ids(options.enableRulesetIds), disable = ids(options.disableRulesetIds);
            if (![...enable, ...disable].every(made => known.has(made)) || enable.some(made => disable.includes(made))) return false;
            const on = new Set(await dnr.getEnabledRulesets());
            return enable.every(made => on.has(made)) && disable.every(made => !on.has(made));
          }
          const add = ids(options.addRules), remove = new Set(ids(options.removeRuleIds));
          if (!add.every(rule => rule && remove.has(rule.id)) || new Set(add.map(rule => rule.id)).size !== add.length) return false;
          const now = new Map(ids(await (call === 'session' ? dnr.getSessionRules() : calls.rules.call(dnr))).map(rule => [rule.id, rule]));
          const adding = new Map(add.map(rule => [rule.id, rule]));
          // A remove and add of a rule the set doesn't hold yet adds it, so only a rule already there unchanged counts as nothing.
          return [...remove].every(made => (adding.has(made)
            ? now.has(made) && canonical(adding.get(made)) === canonical(now.get(made))
            : !now.has(made)));
        };
        // WebKit compiles every rule again on each change, so a remove and an add of the same rules left them out for seconds, and a worker's lone remove waits for an add that undoes it.
        let held = null;
        const send = async (options, asked) => {
          const sent = Date.now();
          const answer = await calls.dynamic.call(dnr, options);
          host('rules.timed', { call: 'dynamic', added: ids(options.addRules).length, removed: ids(options.removeRuleIds).length, face: sent - asked, engine: Date.now() - sent }).catch(() => {});
          return answer;
        };
        const release = async () => {
          const was = held;
          if (!was) return;
          held = null;
          clearTimeout(was.timer);
          // The build was told the remove landed, so one WebKit refuses can only go to the log.
          try { await send(was.options, was.asked); } catch { host('fail', { what: 'held rule remove' }).catch(() => {}); }
          was.end();
        };
        // A call that adds has to land as Chrome lands it, so only a remove of rules WebKit holds can wait.
        const holds = async options => {
          if (!worker || ruleGap <= 0 || !options || typeof options !== 'object' || ids(options.addRules).length || !ids(options.removeRuleIds).length) return null;
          const remove = new Set(ids(options.removeRuleIds));
          const gone = new Map(ids(await calls.rules.call(dnr)).filter(rule => remove.has(rule.id)).map(rule => [rule.id, rule]));
          return gone.size ? gone : null;
        };
        const undoes = (was, options) => {
          if (!options || typeof options !== 'object' || ids(options.removeRuleIds).length) return false;
          const add = ids(options.addRules);
          return add.length === was.gone.size && new Set(add.map(rule => rule && rule.id)).size === add.length && add.every(rule => rule && was.gone.has(rule.id) && canonical(rule) === canonical(was.gone.get(rule.id)));
        };
        // WebKit compiles every enabled rule again on each change, so Hush logs how long the face and WebKit each took.
        const timed = async (call, options, fitting) => {
          const asked = Date.now();
          const made = await fitting();
          const count = list => (Array.isArray(list) ? list.length : 0);
          const said = { call, added: count(made.options && made.options.addRules) + count(made.options && made.options.enableRulesetIds),
            removed: count(made.options && made.options.removeRuleIds) + count(made.options && made.options.disableRulesetIds) };
          // Chrome lands an extension's rule calls in order, so any other call sends a held remove first.
          if (held) {
            if (call === 'dynamic' && undoes(held, made.options)) {
              const was = held;
              held = null;
              clearTimeout(was.timer);
              was.end();
              host('rules.held', { rules: was.gone.size, gap: asked - was.answered }).catch(() => {});
              return undefined;
            }
            await release();
          }
          // AdGuard sends its whole session set again and turns on rulesets already on, and WebKit compiles an equal set for seconds, so the face answers such a call itself.
          if (await changesNothing(call, made.options).catch(() => false)) {
            host('rules.timed', Object.assign(said, { face: Date.now() - asked, engine: 0, same: true })).catch(() => {});
            return undefined;
          }
          if (call === 'dynamic') {
            const gone = await holds(made.options).catch(() => null);
            if (gone) {
              // A worker that unloads in the hold would drop the remove it answered, so the hold keeps the worker.
              const was = { options: made.options, gone, asked, answered: Date.now(), end: holdWorker() };
              was.timer = setTimeout(() => inTurn(() => (held === was ? release() : undefined)), ruleGap);
              held = was;
              return undefined;
            }
          }
          const sent = Date.now();
          const answer = await calls[call].call(dnr, made.options);
          host('rules.timed', Object.assign(said, { face: sent - asked, engine: Date.now() - sent })).catch(() => {});
          if (ruleHold > 0) {
            const hold = ruleHold;
            ruleHold = 0;
            await new Promise(done => setTimeout(done, hold));
          }
          return answer;
        };
        // Chrome runs an extension's rule calls in order, so a check for an unchanged set never reads a set an earlier call still changes.
        let queue = Promise.resolve();
        const inTurn = task => {
          const run = queue.then(task);
          queue = run.then(() => {}, () => {});
          return run;
        };
        // A module worker's face puts its own read in WebKit's namespace, so the face keeps WebKit's read to call.
        const calls = { session: dnr.updateSessionRules, dynamic: dnr.updateDynamicRules, rulesets: dnr.updateEnabledRulesets, rules: dnr.getDynamicRules };
        const fit = call => (options, callback) => both(inTurn(() => timed(call, options, async () => {
          const add = call !== 'rulesets' && options && typeof options === 'object' && Array.isArray(options.addRules) ? options.addRules : null;
          if (!add) return { options };
          const fits = await Promise.all(add.map(fitOne));
          const kept = fits.filter(one => one.rule).map(one => one.rule);
          if (kept.length < add.length) {
            const count = left => fits.filter(one => one.left === left).length;
            host('rules.left', { call, types: count('types'), patterns: count('patterns') }).catch(() => {});
          }
          return { options: Object.assign({}, options, { addRules: kept }) };
        })), callback);
        const fitted = {};
        for (const [name, call] of [['updateSessionRules', 'session'], ['updateDynamicRules', 'dynamic'], ['updateEnabledRulesets', 'rulesets']]) {
          if (typeof dnr[name] === 'function') fitted[name] = fit(call);
        }
        // A held remove hasn't reached WebKit, so a read in the hold leaves its rules out as Chrome's read would.
        if (worker && typeof dnr.getDynamicRules === 'function') {
          fitted.getDynamicRules = (...args) => {
            const callback = typeof args[args.length - 1] === 'function' ? args.pop() : undefined;
            return both(Promise.resolve(calls.rules.apply(dnr, args))
              .then(list => (held && Array.isArray(list) ? list.filter(rule => !(rule && held.gone.has(rule.id))) : list)), callback);
          };
        }
        // WebKit can't turn off one static rule and has no updateStaticRules, so no rule is ever off and Chrome's read answers an empty list.
        if (typeof dnr.getDisabledRuleIds !== 'function') {
          fitted.getDisabledRuleIds = (options, callback) => both(Promise.resolve().then(() => {
            const asked = options && typeof options === 'object' ? options.rulesetId : undefined;
            if (!known.has(asked)) throw new Error(`Invalid ruleset id: ${asked}.`);
            return [];
          }), callback);
        }
        // WebKit has no getAvailableStaticRuleCount, so Hush counts the enabled rulesets against WebKit's own rule limit.
        if (typeof dnr.getAvailableStaticRuleCount !== 'function' && typeof dnr.getEnabledRulesets === 'function') {
          fitted.getAvailableStaticRuleCount = callback => both(Promise.resolve(dnr.getEnabledRulesets())
            .then(enabled => host('rules.available', { enabled })), callback);
        }
        return fitted;
      }
      const define = (target, key, value) => {
        keep(target);
        try {
          Object.defineProperty(target, key, { value, configurable: true, writable: true, enumerable: true });
        } catch {}
      };
      const fill = (target, values) => {
        for (const [key, value] of Object.entries(values)) if (!(key in target)) define(target, key, value);
      };
      const enumOf = (...values) => Object.freeze(Object.fromEntries(values.map(v => [v.replace(/([a-z])([A-Z])/g, '$1_$2').replace(/-/g, '_').toUpperCase(), v])));
      const b64 = bytes => {
        let text = '';
        for (let i = 0; i < bytes.length; i += 0x8000) text += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
        return btoa(text);
      };
      const unb64 = text => Uint8Array.from(atob(text), c => c.charCodeAt(0));

      // A Chrome build reads browser first when it exists and takes its Firefox or Safari path, so it never sees one.
      if (!page) define(g, 'browser', undefined);
      const nav = g.navigator;
      if (first && nav) {
        const agent = String(cfg.agent);
        for (const [key, value] of [['userAgent', agent], ['appVersion', agent.replace(/^Mozilla\//, '')], ['vendor', 'Google Inc.']]) {
          try {
            Object.defineProperty(nav, key, { get: () => value, configurable: true });
          } catch {}
        }
      }
      // Chrome gives a content script no custom elements, so a build brings a polyfill that WebKit's own registry would turn off.
      if (first && content) define(g, 'customElements', null);

      const manifestCopy = () => JSON.parse(JSON.stringify(original));
      define(runtime, 'getManifest', manifestCopy);
      fill(runtime, {
        PlatformOs: enumOf('mac', 'win', 'android', 'cros', 'linux', 'openbsd', 'fuchsia'),
        PlatformArch: enumOf('arm', 'arm64', 'x86-32', 'x86-64', 'mips', 'mips64'),
        PlatformNaclArch: enumOf('arm', 'x86-32', 'x86-64', 'mips', 'mips64'),
        OnInstalledReason: enumOf('install', 'update', 'chrome_update', 'shared_module_update'),
        OnRestartRequiredReason: enumOf('app_update', 'os_update', 'periodic'),
        RequestUpdateCheckStatus: enumOf('throttled', 'no_update', 'update_available'),
        ContextType: enumOf('TAB', 'POPUP', 'BACKGROUND', 'OFFSCREEN_DOCUMENT', 'SIDE_PANEL', 'DEVELOPER_TOOLS'),
      });
      if (chrome.scripting) fill(chrome.scripting, { ExecutionWorld: enumOf('ISOLATED', 'MAIN'), StyleOrigin: enumOf('AUTHOR', 'USER') });
      if (chrome.declarativeNetRequest) {
        fill(chrome.declarativeNetRequest, {
          RuleActionType: enumOf('block', 'redirect', 'allow', 'upgradeScheme', 'modifyHeaders', 'allowAllRequests'),
          ResourceType: enumOf('main_frame', 'sub_frame', 'stylesheet', 'script', 'image', 'font', 'object', 'xmlhttprequest', 'ping', 'csp_report',
            'media', 'websocket', 'webtransport', 'webbundle', 'other'),
          HeaderOperation: enumOf('append', 'set', 'remove'),
          DomainType: enumOf('firstParty', 'thirdParty'),
          RequestMethod: enumOf('connect', 'delete', 'get', 'head', 'options', 'patch', 'post', 'put', 'other'),
          UnsupportedRegexReason: enumOf('syntaxError', 'memoryLimitExceeded'),
          SESSION_RULESET_ID: '_session',
          DYNAMIC_RULESET_ID: '_dynamic',
        });
        // WebKit builds one limit for dynamic and session rules together, and AdGuard turns a filter group down when a Chrome limit reads undefined, so the face fills Chrome's limits inside WebKit's.
        const shared = Number.isInteger(chrome.declarativeNetRequest.MAX_NUMBER_OF_DYNAMIC_AND_SESSION_RULES) ? chrome.declarativeNetRequest.MAX_NUMBER_OF_DYNAMIC_AND_SESSION_RULES : 30000;
        fill(chrome.declarativeNetRequest, {
          MAX_NUMBER_OF_SESSION_RULES: 5000,
          MAX_NUMBER_OF_DYNAMIC_RULES: Math.max(shared - 5000, 0),
          MAX_NUMBER_OF_UNSAFE_SESSION_RULES: 5000,
          MAX_NUMBER_OF_UNSAFE_DYNAMIC_RULES: 5000,
          MAX_NUMBER_OF_REGEX_RULES: 1000,
        });
      }
      if (content) return;

      const connectNative = reach.connect;

      const withError = (error, callback) => {
        const before = Object.getOwnPropertyDescriptor(runtime, 'lastError');
        try {
          Object.defineProperty(runtime, 'lastError', { value: { message: String((error && error.message) || error) }, configurable: true });
        } catch {}
        try {
          callback();
        } finally {
          try {
            if (before) Object.defineProperty(runtime, 'lastError', before);
            else delete runtime.lastError;
          } catch {}
        }
      };
      // A Chrome call takes a callback or gives a promise, so each stand-in does both.
      const both = (promise, callback) => {
        if (typeof callback !== 'function') return promise;
        promise.then(value => callback(value), error => withError(error, callback));
      };
      // A page and a module worker read WebKit's own namespace, so the face puts its rule calls there.
      const dnr = chrome.declarativeNetRequest;
      if (dnr && !(worker && cfg.scoped)) for (const [key, value] of Object.entries(fitRules(dnr))) define(dnr, key, value);

      const fire = Symbol('fire');
      const makeEvent = name => {
        const listeners = [];
        return {
          addListener(listener) {
            if (typeof listener !== 'function' || listeners.includes(listener)) return;
            listeners.push(listener);
            if (name) listen(name);
          },
          removeListener(listener) {
            const at = listeners.indexOf(listener);
            if (at < 0) return;
            listeners.splice(at, 1);
            if (name && !listeners.length) unlisten(name);
          },
          hasListener: listener => listeners.includes(listener),
          hasListeners: () => listeners.length > 0,
          [fire](...args) {
            fireAll(listeners, ...args);
          },
        };
      };
      const events = new Map();
      const hostEvent = name => {
        const made = makeEvent(name);
        events.set(name, made);
        return made;
      };

      const fireAll = (list, ...args) => {
        for (const listener of [...list]) {
          try {
            listener(...args);
          } catch (error) {
            console.error(error);
          }
        }
      };
      const parseURL = (text, base) => {
        try {
          return new URL(text, base);
        } catch {
          return null;
        }
      };
      const PORTS = { http: 80, https: 443, ws: 80, wss: 443, ftp: 21 };
      // Hush names a page by its address and place, so a host event finds the tab id in the tab list.
      const tabFor = async (tab, ...urls) => {
        try {
          const same = (await chrome.tabs.query({})).filter(open => urls.includes(open.url));
          return same.find(open => open.index === tab.index && open.active === tab.active) || same.find(open => open.index === tab.index)
            || same.find(open => open.active === tab.active) || same[0];
        } catch {}
      };
      // A scoped worker's swap runs before the face's events exist, so this is a declaration and the event is reached only once a build adds a listener.
      function fedBy(name, tell) {
        let source = null;
        return any => {
          if (any && !source) source = events.get(name) || hostEvent(name);
          if (!source) return;
          if (any && !source.hasListener(tell)) source.addListener(tell);
          if (!any) source.removeListener(tell);
        };
      }
      const keepListener = (list, listener, filter, fallback) => {
        if (typeof listener !== 'function' || list.some(entry => entry.listener === listener)) return false;
        list.push({ listener, filter: filter && typeof filter === 'object' ? filter : fallback });
        return true;
      };
      const dropListener = (list, listener) => {
        const at = list.findIndex(entry => entry.listener === listener);
        if (at >= 0) list.splice(at, 1);
      };

      // An open port keeps a worker running, so Hush lets a worker's port rest while no socket needs it and wakes the worker for its next event.
      const held = Symbol.for('hush.face.port');
      const sockets = new Map();
      const listening = new Set();
      const hear = Symbol('hear');
      const drop = Symbol('drop');
      let port = null;
      let resting = false;
      const heard = message => {
        if (!message || typeof message !== 'object') return;
        if (message.rest === true) return void (resting = true);
        if (message.ws) return sockets.get(message.ws)?.[hear](message);
        events.get(message.event)?.[fire](...(message.args || []));
      };
      const openPort = () => {
        if (port) return port;
        if (!connectNative) throw new Error('Hush is out of reach from this page.');
        port = connectNative(cfg.host);
        resting = false;
        // A port only a local holds is dropped a moment later, so a global keeps it.
        g[held] = port;
        port.onMessage.addListener(heard);
        port.onDisconnect.addListener(() => {
          port = null;
          g[held] = null;
          for (const socket of [...sockets.values()]) socket[drop]();
          if (resting || !listening.size) return;
          setTimeout(() => {
            if (port || !listening.size) return;
            try {
              const again = openPort();
              for (const name of listening) again.postMessage({ op: 'listen', event: name });
            } catch {}
          }, 1000);
        });
        port.postMessage({ op: 'hello', kind: worker ? 'worker' : 'page' });
        return port;
      };
      function listen(name) {
        if (listening.has(name)) return;
        listening.add(name);
        try {
          openPort().postMessage({ op: 'listen', event: name });
        } catch {}
      }
      // Hush wakes a resting worker for what it listens to, so the worker says when it stops listening, even through a rested port.
      function unlisten(name) {
        if (!listening.delete(name)) return;
        try {
          openPort().postMessage({ op: 'unlisten', event: name });
        } catch {}
      }
      // WebKit delivers a command to a running worker and starts a stopped one for it, so this listener sits at the worker's top level.
      if (first && worker && cfg.wake && chrome.commands && chrome.commands.onCommand) {
        const woken = name => {
          if (name !== cfg.wake) return;
          try {
            openPort().postMessage({ op: 'awake', events: [...listening] });
          } catch {}
        };
        chrome.commands.onCommand.addListener(woken);
        // WebKit starts a stopped worker for a command only while it counts a command listener, so a test takes this one away.
        if (cfg.test) define(g, '__hushFaceUnwake', () => chrome.commands.onCommand.removeListener(woken));
      }
      // An unscoped build reads WebKit's own commands, so the face hides its wake there in place, after its own listener.
      if (cfg.wake && chrome.commands && chrome.commands.onCommand && !(worker && cfg.scoped)) {
        const hidden = wakeHidden(chrome.commands);
        for (const [key, value] of Object.entries(hidden.onCommand)) define(chrome.commands.onCommand, key, value);
        define(chrome.commands, 'getAll', hidden.getAll);
      }
      if (chrome.webRequest && chrome.webRequest.onBeforeRequest && !(worker && cfg.scoped)) {
        for (const [kind, calls] of Object.entries(requestsSeen(chrome.webRequest))) for (const [key, value] of Object.entries(calls)) define(chrome.webRequest[kind], key, value);
      }

      // WebKit sends no webRequest event for a load its rules blocked, so Hush names each block and the face fires Chrome's two events for it.
      function requestsSeen(webRequest) {
        const kept = { onBeforeRequest: [], onErrorOccurred: [] };
        let next = 0;
        const own = ['http', 'https', 'ws', 'wss', 'ftp', 'file'];
        const matches = (pattern, url) => {
          const address = parseURL(url);
          if (!address) return false;
          const scheme = address.protocol.slice(0, -1);
          if (pattern === '<all_urls>') return own.includes(scheme);
          const parts = /^(\*|[a-z][a-z0-9+.-]*):\/\/([^/]*)(\/.*)$/.exec(String(pattern));
          if (!parts) return false;
          if (parts[1] === '*' ? !['http', 'https', 'ws', 'wss'].includes(scheme) : parts[1] !== scheme) return false;
          if (parts[2] !== '*' && parts[2] !== '') {
            const host = /^(\*\.)?([^:*]+)(?::(\d+|\*))?$/.exec(parts[2].toLowerCase());
            if (!host) return false;
            const name = address.hostname;
            if (host[1] ? name !== host[2] && !name.endsWith('.' + host[2]) : name !== host[2]) return false;
            const port = address.port || String(PORTS[scheme] || '');
            if (host[3] && host[3] !== '*' && host[3] !== port) return false;
          }
          const glob = new RegExp('^' + parts[3].replace(/[.+?^${}()|[\]\\]/g, '\\$&').replace(/\*/g, '.*') + '$');
          return glob.test(address.pathname + address.search);
        };
        const wanted = (filter, details) => {
          if (Array.isArray(filter.types) && !filter.types.includes(details.type)) return false;
          if (typeof filter.tabId === 'number' && filter.tabId !== details.tabId) return false;
          if (typeof filter.windowId === 'number' && filter.windowId !== details.windowId) return false;
          return Array.isArray(filter.urls) && filter.urls.some(pattern => matches(pattern, details.url));
        };
        const say = (kind, details) => {
          const { windowId, ...shown } = details;
          fireAll(kept[kind].filter(({ filter }) => wanted(filter, details)).map(entry => entry.listener), shown);
        };
        const tell = async event => {
          const { tab, loads } = event || {};
          if (!tab || !Array.isArray(loads) || !loads.length) return;
          const found = await tabFor(tab, tab.url);
          const initiator = parseURL(tab.url)?.origin;
          for (const load of loads) {
            const details = { requestId: String(2 ** 31 + next++), url: String(load.url), method: 'GET', frameId: 0, parentFrameId: -1,
              tabId: found ? found.id : -1, windowId: found ? found.windowId : -1, type: String(load.type || 'other'), timeStamp: Date.now(),
              initiator, frameType: 'outermost_frame', documentLifecycle: 'active' };
            say('onBeforeRequest', details);
            say('onErrorOccurred', Object.assign({}, details, { timeStamp: Date.now(), fromCache: false, error: 'net::ERR_BLOCKED_BY_CLIENT' }));
          }
        };
        const feed = fedBy('webRequest.blocked', tell);
        const update = () => feed(kept.onBeforeRequest.length > 0 || kept.onErrorOccurred.length > 0);
        const made = {};
        for (const kind of Object.keys(kept)) {
          const real = webRequest[kind];
          if (!real) continue;
          const calls = { add: real.addListener, remove: real.removeListener, has: real.hasListener };
          made[kind] = {
            addListener(listener, filter, ...rest) {
              const done = calls.add.call(real, listener, filter, ...rest);
              if (keepListener(kept[kind], listener, filter, {})) update();
              return done;
            },
            removeListener(listener) {
              const done = calls.remove.call(real, listener);
              dropListener(kept[kind], listener);
              update();
              return done;
            },
            hasListener: listener => calls.has.call(real, listener),
          };
        }
        return made;
      }

      if (offered.has('notifications') && !chrome.notifications) {
        const iconOf = async url => {
          if (typeof url !== 'string' || !url) return {};
          const address = parseURL(url, location.href);
          if (!address) return {};
          if (address.protocol === 'chrome-extension:' && address.host === runtime.id) return { iconPath: decodeURIComponent(address.pathname) };
          try {
            return { iconData: b64(new Uint8Array(await (await fetch(address.href)).arrayBuffer())) };
          } catch {
            return {};
          }
        };
        const shown = async options => Object.assign({
          type: options.type === undefined ? undefined : String(options.type),
          items: Array.isArray(options.items) ? options.items.slice(0, 10).map(i => ({ title: String((i && i.title) || ''), message: String((i && i.message) || '') })) : undefined,
          progress: typeof options.progress === 'number' && Number.isFinite(options.progress) ? Math.round(options.progress) : undefined,
          title: options.title === undefined ? undefined : String(options.title),
          message: options.message === undefined ? undefined : String(options.message),
          contextMessage: options.contextMessage === undefined ? undefined : String(options.contextMessage),
          buttons: Array.isArray(options.buttons) ? options.buttons.map(b => String((b && b.title) || '')) : undefined,
        }, await iconOf(options.iconUrl));
        define(chrome, 'notifications', {
          TemplateType: enumOf('basic', 'image', 'list', 'progress'),
          PermissionLevel: enumOf('granted', 'denied'),
          create(id, options, callback) {
            if (typeof id !== 'string') {
              callback = options;
              options = id;
              id = '';
            }
            const made = (async () => {
              if (!options || typeof options !== 'object') throw new TypeError('The notification needs its options.');
              if (['type', 'iconUrl', 'title', 'message'].some(key => options[key] === undefined)) {
                throw new Error('Some of the required properties are missing: type, iconUrl, title and message.');
              }
              const named = id || crypto.randomUUID();
              await host('notify.create', Object.assign({ id: named }, await shown(options)));
              return named;
            })();
            return both(made, callback);
          },
          update(id, options, callback) {
            return both((async () => host('notify.update', Object.assign({ id: String(id) }, await shown(options || {}))))(), callback);
          },
          clear(id, callback) {
            return both(host('notify.clear', { id: String(id) }), callback);
          },
          getAll(callback) {
            return both(host('notify.getAll'), callback);
          },
          getPermissionLevel(callback) {
            return both(Promise.resolve('granted'), callback);
          },
          onClicked: hostEvent('notifications.onClicked'),
          onButtonClicked: hostEvent('notifications.onButtonClicked'),
          onClosed: hostEvent('notifications.onClosed'),
          onShowSettings: makeEvent(),
          onPermissionLevelChanged: makeEvent(),
        });
      }

      if (offered.has('idle') && !chrome.idle) {
        define(chrome, 'idle', {
          IdleState: enumOf('active', 'idle', 'locked'),
          queryState(seconds, callback) {
            return both(host('idle.query', { threshold: Number(seconds) }), callback);
          },
          setDetectionInterval(seconds) {
            host('idle.interval', { seconds: Number(seconds) }).catch(() => {});
          },
          onStateChanged: hostEvent('idle.onStateChanged'),
        });
      }

      if (offered.has('offscreen') && !chrome.offscreen) {
        define(chrome, 'offscreen', {
          Reason: enumOf('TESTING', 'AUDIO_PLAYBACK', 'IFRAME_SCRIPTING', 'DOM_SCRAPING', 'BLOBS', 'DOM_PARSER', 'USER_MEDIA',
            'DISPLAY_MEDIA', 'WEB_RTC', 'CLIPBOARD', 'LOCAL_STORAGE', 'WORKERS', 'BATTERY_STATUS', 'MATCH_MEDIA', 'GEOLOCATION'),
          createDocument(parameters, callback) {
            const made = (async () => {
              if (!parameters || typeof parameters.url !== 'string' || !Array.isArray(parameters.reasons) || typeof parameters.justification !== 'string') {
                throw new TypeError('An offscreen document needs a url, its reasons and a justification.');
              }
              if (!parameters.reasons.length) throw new Error('A reason must be provided.');
              const address = new URL(parameters.url, location.href);
              if (address.protocol !== 'chrome-extension:' || address.host !== runtime.id) throw new Error('Invalid URL.');
              await host('offscreen.create', { url: address.href });
            })();
            return both(made, callback);
          },
          closeDocument(callback) {
            return both(host('offscreen.close').then(() => undefined), callback);
          },
          hasDocument(callback) {
            return both(host('offscreen.has'), callback);
          },
        });
      }

      if (asked.has('sidePanel') && !chrome.sidePanel) {
        const path = original.side_panel && typeof original.side_panel.default_path === 'string' ? original.side_panel.default_path : undefined;
        define(chrome, 'sidePanel', {
          setOptions: (options, callback) => both(Promise.resolve(), callback),
          getOptions: (options, callback) => both(Promise.resolve(Object.assign({ enabled: true }, path ? { path } : {})), callback),
          setPanelBehavior: (behavior, callback) => both(Promise.resolve(), callback),
          getPanelBehavior: callback => both(Promise.resolve({ openPanelOnActionClick: false }), callback),
          open(options, callback) {
            miss('sidePanel.open');
            return both(Promise.reject(new Error('Hush has no side panel.')), callback);
          },
        });
      }

      if (chrome.storage && !chrome.storage.managed) {
        const readOnly = callback => both(Promise.reject(new Error('This is a read-only store.')), callback);
        define(chrome.storage, 'managed', {
          get(keys, callback) {
            return both(Promise.resolve({}), typeof keys === 'function' ? keys : callback);
          },
          getBytesInUse(keys, callback) {
            return both(Promise.resolve(0), typeof keys === 'function' ? keys : callback);
          },
          set: (items, callback) => readOnly(callback),
          remove: (keys, callback) => readOnly(callback),
          clear: callback => readOnly(callback),
          onChanged: makeEvent(),
        });
      }

      if (!chrome.management) {
        const message = text => {
          const key = /^__MSG_(\w+)__$/.exec(String(text || ''));
          return key && chrome.i18n ? chrome.i18n.getMessage(key[1]) || text : text;
        };
        const options = original.options_ui && original.options_ui.page ? original.options_ui.page : original.options_page;
        const self = () => ({
          id: runtime.id,
          name: message(original.name),
          shortName: message(original.short_name || original.name),
          description: message(original.description || ''),
          version: original.version,
          ...(original.version_name ? { versionName: original.version_name } : {}),
          mayDisable: true,
          enabled: true,
          homepageUrl: original.homepage_url || '',
          updateUrl: original.update_url || '',
          offlineEnabled: !!original.offline_enabled,
          optionsUrl: options ? runtime.getURL(options) : '',
          icons: Object.entries(original.icons || {}).map(([size, path]) => ({ size: Number(size), url: runtime.getURL(path) })),
          permissions: [...asked].filter(p => !p.includes('/') && p !== '<all_urls>'),
          hostPermissions: [...(original.host_permissions || []), ...[...asked].filter(p => p.includes('/') || p === '<all_urls>')],
          installType: 'normal',
          type: 'extension',
          isApp: false,
        });
        const management = {
          ExtensionType: enumOf('extension', 'hosted_app', 'packaged_app', 'legacy_packaged_app', 'theme', 'login_screen_extension'),
          ExtensionInstallType: enumOf('admin', 'development', 'normal', 'sideload', 'other'),
          getSelf: callback => both(Promise.resolve(self()), callback),
        };
        if (asked.has('management')) {
          Object.assign(management, {
            getAll: callback => both(Promise.resolve([self()]), callback),
            get: (id, callback) => both(id === runtime.id ? Promise.resolve(self()) : Promise.reject(new Error(`Failed to find extension with id ${id}.`)), callback),
            onInstalled: makeEvent(), onUninstalled: makeEvent(), onEnabled: makeEvent(), onDisabled: makeEvent(),
          });
        }
        define(chrome, 'management', management);
      }

      // WebKit has no chrome.privacy, so Hush keeps the password and autofill switches a password manager turns off to become the default.
      if (offered.has('privacy') && !chrome.privacy) {
        const setting = name => ({
          get: (details, callback) => both(host('privacy.get', { name, incognito: !!(details && details.incognito) }), callback),
          set: (details, callback) => both(host('privacy.set', { name, value: details && details.value, scope: details && details.scope })
            .then(() => undefined), callback),
          clear: (details, callback) => both(host('privacy.clear', { name, scope: details && details.scope }).then(() => undefined), callback),
          onChange: hostEvent(`privacy.${name}.onChange`),
        });
        const services = {};
        for (const name of ['passwordSavingEnabled', 'autofillEnabled', 'autofillAddressEnabled', 'autofillCreditCardEnabled']) {
          services[name] = setting(`services.${name}`);
        }
        define(chrome, 'privacy', { services });
      }

      // Hush installs a store update on its own and Chrome fires this only while one waits, so the event is there and never fires.
      fill(runtime, { onUpdateAvailable: makeEvent() });

      // WebKit's webNavigation has no event for a page's own pushState or replaceState, so Hush names each one and the face fires Chrome's.
      if (chrome.webNavigation && !('onHistoryStateUpdated' in chrome.webNavigation)) {
        const kept = [];
        // Chrome's events.UrlFilter, each condition a test the address must pass.
        const passes = (filter, address) => {
          const url = parseURL(address);
          if (!url || !filter || typeof filter !== 'object') return false;
          const host = url.hostname, path = url.pathname, query = url.search.slice(1), whole = url.href.replace(/#.*$/, '');
          const port = Number(url.port || PORTS[url.protocol.slice(0, -1)] || 0);
          const checks = {
            hostContains: v => ('.' + host).includes(v), hostEquals: v => host === v, hostPrefix: v => host.startsWith(v), hostSuffix: v => host.endsWith(v),
            pathContains: v => path.includes(v), pathEquals: v => path === v, pathPrefix: v => path.startsWith(v), pathSuffix: v => path.endsWith(v),
            queryContains: v => query.includes(v), queryEquals: v => query === v, queryPrefix: v => query.startsWith(v), querySuffix: v => query.endsWith(v),
            urlContains: v => whole.includes(v), urlEquals: v => whole === v, urlPrefix: v => whole.startsWith(v), urlSuffix: v => whole.endsWith(v),
            urlMatches: v => new RegExp(v).test(whole), originAndPathMatches: v => new RegExp(v).test(url.origin + path),
            schemes: v => Array.isArray(v) && v.includes(url.protocol.slice(0, -1)),
            ports: v => Array.isArray(v) && v.some(p => (Array.isArray(p) ? port >= p[0] && port <= p[1] : port === p)),
          };
          return Object.entries(filter).every(([key, value]) => !checks[key] || checks[key](value));
        };
        const tell = async event => {
          const { tab, url, kind } = event || {};
          if (!tab || typeof url !== 'string') return;
          const found = await tabFor(tab, url, tab.url);
          const details = { tabId: found ? found.id : -1, url, processId: -1, frameId: 0, parentFrameId: -1, transitionType: 'link',
            transitionQualifiers: kind === 'pop' ? ['forward_back'] : [], timeStamp: Date.now(), frameType: 'outermost_frame', documentLifecycle: 'active' };
          fireAll(kept.filter(({ filter }) => !(filter && Array.isArray(filter.url) && !filter.url.some(one => passes(one, url)))).map(entry => entry.listener), details);
        };
        const feed = fedBy('webNavigation.historyState', tell);
        const update = () => feed(kept.length > 0);
        define(chrome.webNavigation, 'onHistoryStateUpdated', {
          addListener(listener, filter) {
            if (keepListener(kept, listener, filter, null)) update();
          },
          removeListener(listener) {
            dropListener(kept, listener);
            update();
          },
          hasListener: listener => kept.some(entry => entry.listener === listener),
          hasListeners: () => kept.length > 0,
        });
      }

      define(runtime, 'requestUpdateCheck', callback => {
        const answer = Promise.resolve({ status: 'no_update' });
        if (typeof callback !== 'function') return answer;
        answer.then(r => callback(r.status, {}));
      });
      fill(runtime, {
        getContexts(filter, callback) {
          const keys = [['contextTypes', 'contextType'], ['contextIds', 'contextId'], ['tabIds', 'tabId'], ['windowIds', 'windowId'],
            ['documentIds', 'documentId'], ['frameIds', 'frameId'], ['documentUrls', 'documentUrl'], ['documentOrigins', 'documentOrigin']];
          const wanted = filter || {};
          const found = host('contexts').then(async list => {
            // Hush can't read WebKit's tab ids, so a tab's ids come from WebKit's own tab at the same address.
            if (chrome.tabs && list.some(item => item.contextType === 'TAB' || item.contextType === 'POPUP')) {
              try {
                const tabs = await chrome.tabs.query({});
                const used = new Set();
                for (const item of list) {
                  if (item.contextType === 'TAB') {
                    const tab = tabs.find(t => !used.has(t.id) && t.url === item.documentUrl);
                    if (tab) {
                      used.add(tab.id);
                      Object.assign(item, { tabId: tab.id, windowId: tab.windowId });
                    }
                  } else if (item.contextType === 'POPUP' && chrome.windows) {
                    const front = await chrome.windows.getLastFocused();
                    if (front && typeof front.id === 'number') item.windowId = front.id;
                  }
                }
              } catch {}
            }
            return list.filter(item => keys.every(([many, one]) => !Array.isArray(wanted[many]) || wanted[many].includes(item[one]))
              && (typeof wanted.incognito !== 'boolean' || wanted.incognito === item.incognito));
          });
          return both(found, callback);
        },
      });

      if (chrome.permissions) {
        const p = chrome.permissions;
        const own = { contains: p.contains.bind(p), getAll: p.getAll.bind(p), request: p.request.bind(p), remove: p.remove.bind(p) };
        const split = q => ({ names: q && Array.isArray(q.permissions) ? q.permissions.map(String) : [], origins: q && Array.isArray(q.origins) ? q.origins : [] });
        define(p, 'contains', (q, callback) => both((async () => {
          const { names, origins } = split(q);
          return (!names.length || await host('perm.contains', { permissions: names })) && (!origins.length || await own.contains({ origins }));
        })(), callback));
        define(p, 'getAll', callback => both((async () => {
          const [names, all] = await Promise.all([host('perm.all'), own.getAll()]);
          return { permissions: names, origins: (all && all.origins) || [] };
        })(), callback));
        define(p, 'request', (q, callback) => both((async () => {
          const { names, origins } = split(q);
          const plan = names.length ? await host('perm.request', { permissions: names }) : { rest: [] };
          if (plan.denied) return false;
          if ((plan.revealed || []).includes('nativeMessaging')) nativeHidden.clear();
          if (plan.rest.length || origins.length) {
            const ask = {};
            if (plan.rest.length) ask.permissions = plan.rest;
            if (origins.length) ask.origins = origins;
            // WebKit throws on a name it doesn't know where Chrome answers false, so a throw reads as a no.
            if (!await own.request(ask).catch(() => false)) return false;
          }
          return true;
        })(), callback));
        define(p, 'remove', (q, callback) => both((async () => {
          const { names, origins } = split(q);
          const rest = names.length ? await host('perm.remove', { permissions: names }) : [];
          if (names.includes('nativeMessaging') && !asked.has('nativeMessaging')) for (const name of nativeCalls) nativeHidden.add(name);
          if (!rest.length && !origins.length) return true;
          const ask = {};
          if (rest.length) ask.permissions = rest;
          if (origins.length) ask.origins = origins;
          return own.remove(ask).catch(() => false);
        })(), callback));
      }

      // A script Hush injects into a page's isolated world shares that world with the build's own, so the face goes first there too.
      if (chrome.scripting) {
        const s = chrome.scripting;
        const own = {
          executeScript: s.executeScript.bind(s),
          registerContentScripts: s.registerContentScripts && s.registerContentScripts.bind(s),
          updateContentScripts: s.updateContentScripts && s.updateContentScripts.bind(s),
          getRegisteredContentScripts: s.getRegisteredContentScripts && s.getRegisteredContentScripts.bind(s),
        };
        const files = ['hush-face/config.js', 'hush-face/face.js'];
        const isolated = world => !world || String(world).toUpperCase() !== 'MAIN';
        const faced = script => isolated(script && script.world) && Array.isArray(script.js) ? Object.assign({}, script, { js: [...files, ...script.js] }) : script;
        const plain = script => script && Array.isArray(script.js) ? Object.assign({}, script, { js: script.js.filter(f => !files.includes(f.replace(/^\//, ''))) }) : script;
        define(s, 'executeScript', (injection, callback) => both((async () => {
          if (injection && isolated(injection.world) && injection.target) {
            if (Array.isArray(injection.files)) return own.executeScript(Object.assign({}, injection, { files: [...files, ...injection.files] }));
            await own.executeScript({ target: injection.target, files, injectImmediately: !!injection.injectImmediately }).catch(() => {});
          }
          return own.executeScript(injection);
        })(), callback));
        if (own.registerContentScripts) define(s, 'registerContentScripts', (scripts, callback) => both(own.registerContentScripts((scripts || []).map(faced)), callback));
        if (own.updateContentScripts) define(s, 'updateContentScripts', (scripts, callback) => both(own.updateContentScripts((scripts || []).map(faced)), callback));
        if (own.getRegisteredContentScripts) {
          define(s, 'getRegisteredContentScripts', (filter, callback) => {
            if (typeof filter === 'function') {
              callback = filter;
              filter = undefined;
            }
            return both(own.getRegisteredContentScripts(filter).then(list => (list || []).map(plain)), callback);
          });
        }
      }

      // WebKit writes an extension page's clipboard for a build that holds clipboardWrite but never reads it with no click, so a read goes through Hush.
      if (first && page && nav && nav.clipboard && offered.has('clipboardRead')) define(nav.clipboard, 'readText', () => host('clip.read'));

      // WebKit's own WebSocket in a worker waits for good on the main thread and freezes the extension, so sockets run in a hidden page Hush relays.
      if (worker) {
        const states = { CONNECTING: 0, OPEN: 1, CLOSING: 2, CLOSED: 3 };
        const token = /^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$/;
        let next = 0;
        class WebSocket extends EventTarget {
          #sid;
          #state = 0;
          #url;
          #protocol = '';
          #extensions = '';
          #binaryType = 'blob';
          #buffered = 0;
          #handlers = {};
          #chain = Promise.resolve();

          constructor(url, protocols) {
            super();
            if (arguments.length < 1) throw new TypeError("Failed to construct 'WebSocket': 1 argument required, but only 0 present.");
            const address = parseURL(String(url), location.href);
            if (!address) throw new DOMException(`Failed to construct 'WebSocket': The URL '${url}' is invalid.`, 'SyntaxError');
            if (address.protocol === 'http:') address.protocol = 'ws:';
            else if (address.protocol === 'https:') address.protocol = 'wss:';
            if (address.protocol !== 'ws:' && address.protocol !== 'wss:') {
              throw new DOMException(`Failed to construct 'WebSocket': The URL's scheme must be either 'http', 'https', 'ws', or 'wss'. '${address.protocol.slice(0, -1)}' is not allowed.`, 'SyntaxError');
            }
            if (address.hash) {
              throw new DOMException(`Failed to construct 'WebSocket': The URL contains a fragment identifier ('${address.hash}'). Fragment identifiers are not allowed in WebSocket URLs.`, 'SyntaxError');
            }
            const list = protocols === undefined ? [] : typeof protocols === 'string' ? [protocols] : [...protocols].map(String);
            for (const [at, name] of list.entries()) {
              if (!token.test(name)) throw new DOMException(`Failed to construct 'WebSocket': The subprotocol '${name}' is invalid.`, 'SyntaxError');
              if (list.indexOf(name) !== at) throw new DOMException(`Failed to construct 'WebSocket': The subprotocol '${name}' is duplicated.`, 'SyntaxError');
            }
            this.#url = address.href;
            this.#sid = ++next;
            sockets.set(this.#sid, this);
            try {
              openPort().postMessage({ op: 'ws.open', sid: this.#sid, url: this.#url, protocols: list });
            } catch {
              setTimeout(() => this[drop](), 0);
            }
          }

          get url() { return this.#url; }
          get readyState() { return this.#state; }
          get protocol() { return this.#protocol; }
          get extensions() { return this.#extensions; }
          get bufferedAmount() { return this.#buffered; }
          get binaryType() { return this.#binaryType; }
          set binaryType(value) { if (value === 'blob' || value === 'arraybuffer') this.#binaryType = value; }

          send(data) {
            if (this.#state === 0) throw new DOMException("Failed to execute 'send' on 'WebSocket': Still in CONNECTING state.", 'InvalidStateError');
            const size = typeof data === 'string' ? new TextEncoder().encode(data).length : data instanceof Blob ? data.size : (data && data.byteLength) || 0;
            this.#buffered += size;
            if (this.#state !== 1) return;
            const sid = this.#sid;
            this.#chain = this.#chain.then(async () => {
              const message = { op: 'ws.send', sid };
              if (typeof data === 'string') message.text = data;
              else if (data instanceof Blob) message.b64 = b64(new Uint8Array(await data.arrayBuffer()));
              else if (data instanceof ArrayBuffer) message.b64 = b64(new Uint8Array(data));
              else if (ArrayBuffer.isView(data)) message.b64 = b64(new Uint8Array(data.buffer, data.byteOffset, data.byteLength));
              else message.text = String(data);
              if (port) port.postMessage(message);
              this.#buffered = Math.max(0, this.#buffered - size);
            });
          }

          close(code, reason) {
            if (code !== undefined) {
              code = Number(code);
              if (code !== 1000 && !(code >= 3000 && code <= 4999)) {
                throw new DOMException(`Failed to execute 'close' on 'WebSocket': The code must be either 1000, or between 3000 and 4999. ${code} is neither.`, 'InvalidAccessError');
              }
            }
            if (reason !== undefined) {
              reason = String(reason);
              if (new TextEncoder().encode(reason).length > 123) {
                throw new DOMException("Failed to execute 'close' on 'WebSocket': The message must not be greater than 123 bytes.", 'SyntaxError');
              }
            }
            if (this.#state >= 2) return;
            this.#state = 2;
            const sid = this.#sid;
            this.#chain = this.#chain.then(() => {
              if (port) port.postMessage({ op: 'ws.close', sid, code: code === undefined ? null : code, reason: reason === undefined ? null : reason });
            });
          }

          [hear](message) {
            if (message.type === 'open' && this.#state === 0) {
              this.#state = 1;
              this.#protocol = message.protocol || '';
              this.#extensions = message.extensions || '';
              this.dispatchEvent(new Event('open'));
            } else if (message.type === 'message' && this.#state === 1) {
              let data = message.text;
              if (message.b64 !== undefined) {
                const bytes = unb64(message.b64);
                data = this.#binaryType === 'arraybuffer' ? bytes.buffer : new Blob([bytes]);
              }
              this.dispatchEvent(new MessageEvent('message', { data, origin: new URL(this.#url).origin }));
            } else if (message.type === 'error') {
              this.dispatchEvent(new Event('error'));
            } else if (message.type === 'close') {
              this.#finish(typeof message.code === 'number' ? message.code : 1006, message.reason || '', !!message.wasClean);
            }
          }

          [drop]() {
            if (this.#state === 3) return;
            this.dispatchEvent(new Event('error'));
            this.#finish(1006, '', false);
          }

          #finish(code, reason, wasClean) {
            if (this.#state === 3) return;
            this.#state = 3;
            this.#buffered = 0;
            sockets.delete(this.#sid);
            const init = { code, reason, wasClean };
            this.dispatchEvent(typeof CloseEvent === 'function' ? new CloseEvent('close', init) : Object.assign(new Event('close'), init));
          }

          #handle(type, handler) {
            if (this.#handlers[type]) this.removeEventListener(type, this.#handlers[type].wrap);
            this.#handlers[type] = null;
            if (typeof handler !== 'function') return;
            const wrap = event => handler.call(this, event);
            this.#handlers[type] = { handler, wrap };
            this.addEventListener(type, wrap);
          }

          get onopen() { return this.#handlers.open ? this.#handlers.open.handler : null; }
          set onopen(f) { this.#handle('open', f); }
          get onmessage() { return this.#handlers.message ? this.#handlers.message.handler : null; }
          set onmessage(f) { this.#handle('message', f); }
          get onerror() { return this.#handlers.error ? this.#handlers.error.handler : null; }
          set onerror(f) { this.#handle('error', f); }
          get onclose() { return this.#handlers.close ? this.#handlers.close.handler : null; }
          set onclose(f) { this.#handle('close', f); }
        }
        for (const [name, value] of Object.entries(states)) {
          Object.defineProperty(WebSocket, name, { value, enumerable: true });
          Object.defineProperty(WebSocket.prototype, name, { value, enumerable: true });
        }
        define(g, 'WebSocket', WebSocket);
      }

      if (first && cfg.test) {
        // A blank page or a dead worker says nothing in a test window, so a test instance puts the build's throws in hush.log.
        const where = worker ? 'worker' : page ? 'page' : 'background';
        // A JSC stack names no message, so the line leads with the error's name and message and then its stack.
        const told = (what, event) => {
          try {
            if (what && typeof what === 'object' && ('message' in what || 'stack' in what)) {
              const head = `${what.name || 'Error'}: ${what.message}`;
              const stack = typeof what.stack === 'string' ? what.stack : '';
              return !stack ? head : stack.startsWith(head) ? stack : `${head} ${stack}`;
            }
            const plain = typeof what === 'string' ? what : JSON.stringify(what) ?? String(what);
            return event && event.filename ? `${plain} at ${event.filename}:${event.lineno}:${event.colno}` : plain;
          } catch {
            return Object.prototype.toString.call(what);
          }
        };
        const said = (what, event) => host('test.error', { where, text: told(what, event) }).catch(() => {});
        g.addEventListener('error', event => said(event.error !== undefined ? event.error : event.message, event));
        g.addEventListener('unhandledrejection', event => said(event.reason));
        define(g, '__hushFaceSay', (op, data) => host(op, data));
        define(g, '__hushFaceHoldRules', ms => { ruleHold = Math.max(0, Number(ms) || 0); });
        define(g, '__hushFaceCallMost', ms => { callMost = Math.max(0, Number(ms) || 0); });
        define(g, '__hushFaceRuleGap', ms => { ruleGap = Math.max(0, Number(ms) || 0); });
        define(g, '__hushFaceReach', (name, message) => Promise.resolve().then(() => sendNative(name, message)).catch(error => { throw plainError(error); }));
      }

      // A name neither WebKit nor the face has reads as undefined as it did, and Hush logs it once, so a new extension says what it misses.
      const plainKey = key => typeof key !== 'string' || /^[_@$]/.test(key)
        || ['then', 'toJSON', 'constructor', 'prototype', 'length', 'name', 'nodeType', 'tagName', 'asymmetricMatch', 'toString',
          'valueOf', 'inspect', 'caller', 'callee', 'arguments', 'toLocaleString'].includes(key);
      const dead = new Map();
      const watched = new WeakSet();
      const watch = (target, path) => {
        if (!target || typeof target !== 'object' || watched.has(target)) return;
        watched.add(target);
        keep(target);
        const proto = Object.getPrototypeOf(target);
        if (!proto) return;
        const guard = new Proxy(proto, {
          get(t, key, receiver) {
            if (plainKey(key) || key in t) return Reflect.get(t, key, receiver);
            const name = path ? `${path}.${key}` : key;
            miss(name);
            // A listener on an event that never fires is harmless, so a missing event reads as one.
            if (/^on[A-Z]/.test(key)) {
              if (!dead.has(name)) dead.set(name, makeEvent());
              return dead.get(name);
            }
            return undefined;
          },
        });
        try {
          Object.setPrototypeOf(target, guard);
        } catch {}
      };
      const names = new Set();
      for (let at = chrome; at && at !== Object.prototype; at = Object.getPrototypeOf(at)) for (const name of Object.getOwnPropertyNames(at)) names.add(name);
      watch(chrome, '');
      for (const name of names) {
        if (plainKey(name)) continue;
        let value;
        try {
          value = chrome[name];
        } catch {
          continue;
        }
        if (value && typeof value === 'object' && !Array.isArray(value)) watch(value, name);
      }
    }
  }
})();
