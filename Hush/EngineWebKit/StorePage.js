(() => {
  if (window.hushStore) return;
  const handler = window.webkit?.messageHandlers?.hushStore;
  if (!handler) return;
  const titles = ["Add to Hush", "Adding 100%", "Adding 99.9 MB", "Added to Hush"];
  const taken = new WeakMap();
  let button = null, label = null, shown = null, item = null, note = null, fixes = 0, watch = null;

  const id = () => location.pathname.split("/").reverse().find(part => /^[a-p]{32}$/.test(part)) || null;
  const hide = node => { if (node && node.style.display !== "none") node.style.setProperty("display", "none", "important"); };

  // The store opens another item in the same document and keeps the last one hidden, so only the item in view counts.
  function find() {
    const title = [...document.querySelectorAll("main h1")].find(each => each.getClientRects().length);
    const head = title?.closest("section");
    if (!head) return null;
    const all = [...head.querySelectorAll("button")];
    const dead = all.filter(each => each.disabled);
    const found = all.find(each => taken.has(each)) || (dead.length === 1 ? dead[0] : null);
    return found && { head, found, name: title.textContent };
  }

  function clear(head) {
    const outer = head.parentElement?.closest("section");
    const other = outer && [...outer.querySelectorAll("button")].find(each => !head.contains(each));
    let banner = other;
    while (banner && banner.parentElement && !banner.parentElement.contains(head)) banner = banner.parentElement;
    if (banner && banner !== outer && !banner.contains(head)) hide(banner);
    hide(document.querySelector('iframe[name="callout"]')?.parentElement);
  }

  function widen(extra) {
    button.style.minWidth = "";
    const style = getComputedStyle(label);
    const pen = document.createElement("canvas").getContext("2d");
    pen.font = style.font;
    const wide = text => pen.measureText(text).width;
    const room = button.getBoundingClientRect().width - wide(label.textContent);
    button.style.minWidth = Math.ceil(room + Math.max(...titles.concat(extra || []).map(wide))) + "px";
    label.style.fontVariantNumeric = "tabular-nums";
    label.style.whiteSpace = "nowrap";
  }

  function paint(head) {
    if (!button || !shown) return;
    if (head) clear(head);
    if (label.textContent !== shown.title || button.disabled === shown.acts) {
      // A page that keeps writing its own label back would trade writes with this script forever, so it gives up after 50.
      if (++fixes > 50) return watch.disconnect();
      label.textContent = shown.title;
      button.disabled = !shown.acts;
    }
    if (shown.note) {
      if (!note) {
        note = document.createElement("div");
        note.setAttribute("role", "status");
        note.style.cssText = "position:absolute;font:13px system-ui;white-space:nowrap;pointer-events:none;z-index:5";
        document.body.append(note);
      }
      const box = button.getBoundingClientRect();
      const back = (getComputedStyle(document.body).backgroundColor.match(/[0-9.]+/g) || [255, 255, 255]).map(Number);
      note.style.color = back[0] + back[1] + back[2] < 384 && back[3] !== 0 ? "#f28b82" : "#c5221f";
      if (note.textContent !== shown.note) note.textContent = shown.note;
      note.style.top = Math.round(box.bottom + scrollY + 6) + "px";
      note.style.right = Math.round(document.documentElement.clientWidth - box.right - scrollX) + "px";
    } else if (note) {
      note.remove();
      note = null;
    }
  }

  async function settle() {
    const now = id(), at = now && find();
    if (!at) return;
    // The address changes before the store swaps the item in view, so a button keeps its item until its view's title changes.
    const owner = taken.get(at.found);
    if (owner && owner.id !== now && owner.name === at.name) return;
    if (at.found === button && now === item) return paint(at.head);
    button = at.found;
    taken.set(button, { id: now, name: at.name });
    item = now;
    shown = null;
    fixes = 0;
    note?.remove();
    note = null;
    label = [...button.querySelectorAll("span")].find(span => !span.children.length && span.textContent.trim()) || button;
    const first = await handler.postMessage({ verb: "state", id: now }).catch(() => null);
    if (item !== now || !first || !button.isConnected) return;
    widen(first.title);
    shown = shown || first;
    paint(at.head);
  }

  addEventListener("click", event => {
    if (!button || !event.isTrusted || !button.contains(event.target)) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    // The address can change with nothing drawn, so a click never adds the item the button was last set for.
    if (id() !== item) return settle();
    if (!shown?.acts) return;
    const box = button.getBoundingClientRect();
    handler.postMessage({ verb: "add", id: item, rect: { x: box.x, y: box.y, width: box.width, height: box.height } }).catch(() => null);
  }, true);

  window.hushStore = (about, state) => {
    if (about !== item) return;
    shown = state;
    fixes = 0;
    paint();
  };

  watch = new MutationObserver(settle);
  watch.observe(document.documentElement, { subtree: true, childList: true, attributes: true, attributeFilter: ["disabled"], characterData: true });
  addEventListener("resize", () => paint());
  window.navigation?.addEventListener("currententrychange", () => settle());
  settle();
})();
