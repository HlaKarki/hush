import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { join } from "node:path";
import { linkScheme } from "./linkcatcher";

// A page can drop input until its first contentful paint, so a page that takes a key or click right after it
// loads moves its title on once that paint is done, and the test waits for the new title.
const onPaint = (from: string, to: string) => `<script>new PerformanceObserver(l => { if (document.title === ${JSON.stringify(from)} && l.getEntries().some(e => e.name === "first-contentful-paint")) document.title = ${JSON.stringify(to)} }).observe({ type: "paint", buffered: true })</script>`;

// A form named after a member of document takes that member's place in every script world. ?named=a,b adds these to a page.
const named = (...names: string[]) => names.map(name => `<form name="${name}"></form>`).join("");

// A page that writes its scroll, typed text, history length, session cookie and the time it loaded into its title, so a scenario with no CDP
// client can read them, and a title from before a launch tells a tab that sleeps from one that loaded.
const keep = (name: string) => `<title>${name}</title><input id="box" style="position:fixed;left:0;top:0"><div style="height:6000px"></div><script>
  const at = Date.now();
  const show = () => { document.title = ["${name}", "y" + Math.round(scrollY), "t" + box.value, "h" + history.length, /sid=/.test(document.cookie) ? "c1" : "c0", "@" + at].join(" ") };
  addEventListener("scroll", show); addEventListener("pageshow", show); box.addEventListener("input", show); setInterval(show, 100); show()</script>`;

const noteIcon = '<svg xmlns="http://www.w3.org/2000/svg" width="96" height="96"><rect width="96" height="96" fill="teal"/></svg>';
// Past the 1 MB Hush reads of a banner icon, and still a picture NSImage would draw.
const bigNoteIcon = noteIcon.replace("</svg>", "<!--" + "x".repeat(2 << 20) + "--></svg>");
// PDFKit rebuilds a missing cross-reference table, so a page with one line of text needs no byte offsets.
const onePagePDF = `%PDF-1.4
1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj
3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 400 300] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >> endobj
4 0 obj << /Length 44 >> stream
BT /F1 24 Tf 40 150 Td (Hello PDF) Tj ET
endstream endobj
5 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj
trailer << /Root 1 0 R >>
%%EOF
`;

// A 2 by 2 PNG for the image menu's items.
const dotPNG = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFElEQVR4nGP8z8DwnwEJMDGgAQBdKwIDa0HCkAAAAABJRU5ErkJggg==", "base64");

// A tall letter page then a short wide one, each with a line at its top and bottom edge, so a print that cuts a page or changes its size shows.
const twoSizePDF = (() => {
  const sizes = [[612, 792], [400, 300]];
  const objs = ["1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj", `2 0 obj << /Type /Pages /Kids [${sizes.map((_, i) => `${3 + i * 2} 0 R`).join(" ")}] /Count ${sizes.length} >> endobj`];
  const font = 3 + sizes.length * 2;
  sizes.forEach(([w, h], i) => {
    const text = `BT /F1 20 Tf 20 ${h - 30} Td (top line ${i + 1}) Tj ET BT /F1 20 Tf 20 12 Td (bottom line ${i + 1}) Tj ET`;
    objs.push(`${3 + i * 2} 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 ${w} ${h}] /Contents ${4 + i * 2} 0 R /Resources << /Font << /F1 ${font} 0 R >> >> >> endobj`);
    objs.push(`${4 + i * 2} 0 obj << /Length ${text.length} >> stream\n${text}\nendstream endobj`);
  });
  objs.push(`${font} 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj`);
  return `%PDF-1.4\n${objs.join("\n")}\ntrailer << /Root 1 0 R >>\n%%EOF\n`;
})();

// Local pages for scenarios, so nothing depends on the network or a real site.
const pages: Record<string, string> = {
  ...Object.fromEntries([..."abcdefghi"].map(name => [`/keep-${name}`, keep(name)])),
  "/hello": `<title>Hello</title><h1 style="font:48px -apple-system">hello from hush-verify</h1><input id="box" autofocus>`,
  "/second": `<title>Second</title><h1>second page</h1>`,
  // S61 wheels over a tall page with a small pane that scrolls on its own, so a check sees who took the wheel.
  "/screen-scroll": `<title>Scroll</title><style>body{margin:0;height:3000px;background:linear-gradient(#eef,#fff)}#sheet{position:absolute;left:0;top:0;width:100%;height:340px;background:#e4e4f8}#pane{position:absolute;left:20px;top:400px;width:240px;height:120px;overflow:auto;background:#ddd}#pane div{height:1200px}#chip{position:absolute;left:420px;top:600px;width:200px;height:90px;background:#cdeccd}</style><div id="sheet"></div><div id="chip"></div><div id="pane"><div>pane</div></div>`,
  // S61 reads its own size and counts clicks, so a check sees the width the page lays out at and where a click lands.
  "/screen": `<title>Screen</title><style>html,body{margin:0;height:100%}body{background:linear-gradient(#dbe7ff,#fff);font:20px -apple-system}#size{padding:12px 16px}#count{position:fixed;left:16px;bottom:16px;width:140px;height:44px;font-size:18px}</style><div id="size"></div><button id="count">Count 0</button><script>const show = () => size.textContent = innerWidth + " x " + innerHeight + (matchMedia("(max-width: 390px)").matches ? " phone" : ""); addEventListener("resize", show); show(); window.loadId = Math.random(); let clicks = 0; count.onclick = () => count.textContent = "Count " + ++clicks; window.moves = 0; count.onmousemove = () => moves++</script>`,
  "/switch": `<title>Switch</title><main><div>Crawler Hints<label>Tell search engines <button role="switch" aria-checked="false" style="position:absolute;left:40px;top:60px;width:50px;height:20px"></button></label></div><div id="host"></div><div id="shut"></div></main><script>window.pageMark = "from the page"; const button = document.querySelector("button"); button.onclick = () => button.setAttribute("aria-checked", "true"); document.querySelector("#host").attachShadow({ mode: "open" }).innerHTML = "<p>in the shadow</p>"; document.querySelector("#shut").attachShadow({ mode: "closed" }).innerHTML = "<b>shut away</b>"; window.attributeChanges = 0; new MutationObserver(list => attributeChanges += list.length).observe(document, { subtree: true, attributes: true, childList: true })</script>`,
  "/switch-frame": `<title>Switch frame</title><iframe src="/switch"></iframe>`,
  "/hop": `<title>Hop</title><img src="/stalls.png"><script>setTimeout(() => location.search === "?stop" ? stop() : location.replace(location.search.slice(1) || "/second"), 200)</script>`,
  "/hop-late": `<title>Hop late</title><script>setTimeout(() => location.href = "/second", 200)</script>`,
  "/late-title": `<script>location.hash = "content"; setTimeout(() => document.title = "Late title", 100)</script>`,
  "/needles": `<title>Needles</title><body style="margin:0;font:16px -apple-system">${Array.from({ length: 40 }, (_, i) => `<p style="height:200px;margin:0">needle ${i + 1} sits here</p>`).join("")}</body>`,
  "/longline": `<title>Long</title><p>${"x".repeat(2000)}</p>`,
  "/visits": `<title>Visits</title><style>a{position:fixed;left:0;width:100%;height:50%;display:block;background:#0000ff}a:visited{background-color:#ff0000}</style><a id="second" href="/second" style="top:0"></a><a id="third" href="/third" style="top:50%"></a>`,
  "/long": `<title>Long</title>${Array.from({ length: 2000 }, (_, i) => `<p>${i} Hush lays this page out for print with no panel and counts how long a long page takes to reach the file.</p>`).join("")}`,
  "/printable": `<title>Printable</title><style>@media print { .screen { display: none } } @media screen { .paper { display: none } } .next { break-before: page }</style><p class="screen">only on screen</p><p class="paper">only on paper</p><p class="next">second sheet</p><script>window.printEvents = []; for (const kind of ["beforeprint", "afterprint"]) addEventListener(kind, () => printEvents.push(kind))</script>`,
  "/alert": `<title>Alert</title><script>alert("hi"); document.title = "after alert"</script>`,
  "/confirm": `<title>Confirm</title><script>document.title = "confirm " + confirm("ok?")</script>`,
  "/prompt": `<title>Prompt</title><script>document.title = "prompt " + prompt("name?", "x")</script>`,
  // The beacon counts each run of the handler, so a check sees whether it ran once for a Leave.
  "/beforeunload": `<title>Unload</title><script>addEventListener("beforeunload", e => { e.preventDefault(); e.returnValue = ""; navigator.sendBeacon("/unload-ran") }); addEventListener("mousedown", () => document.title = "Unload armed")</script><p>dirty</p>${onPaint("Unload", "Unload ready")}`,
  // Each beacon names its event and the page's query, so a check reads which of a closed page's handlers ran.
  "/bye": `<title>Bye</title><script>const tag = location.search.slice(1); document.title = "Bye " + tag; for (const kind of ["pagehide", "unload"]) addEventListener(kind, () => navigator.sendBeacon("/said?" + kind + "-" + tag))</script>`,
  // A page that asks before it closes and whose unload then busy-loops 6 s.
  "/slow-bye": `<title>Unload</title><script>addEventListener("beforeunload", e => { e.preventDefault(); e.returnValue = "" }); addEventListener("unload", () => { const end = performance.now() + 6000; while (performance.now() < end); }); addEventListener("mousedown", () => document.title = "Unload armed")</script><p>dirty</p>${onPaint("Unload", "Unload ready")}`,
  "/third": `<title>Third</title><h1>third page</h1>`,
  // The count shows the poll ran since a check, so a title that still reads Idle after it means nothing gave the page or its frame activation.
  "/activation": `<title>Idle 0</title><iframe src="/hello"></iframe><script>let polls = 0; setInterval(() => { const frame = frames[0]?.navigator.userActivation.hasBeenActive; document.title = (navigator.userActivation.hasBeenActive ? "Active" : frame ? "Active frame" : "Idle") + " " + ++polls }, 50)</script>`,
  "/untitled": `<h1>untitled page</h1>`,
  // S17 keeps a token and a load count in sessionStorage, so a woken tab says in its title and text whether they came back.
  "/session": `<title>Session</title><p id="said"></p><script>const had = sessionStorage.getItem("token"); if (!had) sessionStorage.setItem("token", Math.random().toString(36).slice(2, 8)); const loads = Number(sessionStorage.getItem("loads") ?? 0) + 1; sessionStorage.setItem("loads", loads); const said = (had ? "kept " : "new ") + sessionStorage.getItem("token") + " load " + loads; document.title = "Session " + said; document.getElementById("said").textContent = said + " in sessionStorage"</script>`,
  "/signin": `<title>Sign in</title><button style="position:fixed;inset:0" onclick="document.title = 'Signed in'">Sign in</button>`,
  // A sign-in through another host: the top half leaves for Consent in this tab and the bottom half in a window, and either comes back as In.
  "/oidc": `<title>Oidc</title><button style="position:fixed;left:0;top:0;width:100%;height:50%" onclick="location.href = consent('same')">same tab</button><button style="position:fixed;left:0;top:50%;width:100%;height:50%" onclick="document.title = window.open(consent('pop'), '_blank', 'width=420,height=320') ? 'Oidc opened' : 'Oidc refused'">window</button><script>const host = new URLSearchParams(location.search).get("host") ?? "pay.test"; const consent = how => "http://" + host + ":" + location.port + "/consent?" + how; addEventListener("message", e => document.title = e.data)</script>`,
  "/consent": `<title>Consent</title><button style="position:fixed;inset:0">Allow</button><script>document.querySelector("button").onclick = () => { if (location.search === "?pop") { opener.postMessage("In by window", "*"); window.close() } else location.href = "http://127.0.0.1:" + location.port + "/oidc-in" }</script>`,
  "/oidc-in": `<title>In by tab</title><p>signed in</p>`,
  // The top half saves a file the page made as a blob, the way a page of recovery codes does, and the bottom half is a plain attachment.
  "/codes": `<title>Codes</title><button style="position:fixed;left:0;top:0;width:100%;height:50%" onclick="const a = document.createElement('a'); a.href = window.URL.createObjectURL(new Blob(['one two\\n'], { type: 'text/plain' })); a.download = 'codes.txt'; a.click()">blob</button><a href="/files/handed.txt" style="position:fixed;left:0;top:50%;width:100%;height:50%">attachment</a>`,
  "/compose": `<title>Compose</title><textarea aria-label="Message" style="position:fixed;left:0;top:0;width:100%;height:50%"></textarea><button style="position:fixed;left:10%;top:55%;width:80%;height:40%" onclick="document.title = 'Sent: ' + document.querySelector('textarea').value">Send</button>`,
  // Activation runs out by itself, so with watch the title follows Send's mark and outline and keeps whether the page held activation as the mark left.
  "/shadow": `<title>Shadow</title><div id="open"></div><div id="shut"></div><script>const root = document.querySelector("#open").attachShadow({ mode: "open" }), hidden = document.querySelector("#shut").attachShadow({ mode: "closed" }); root.innerHTML = '<button style="position:fixed;left:10%;top:55%;width:80%;height:40%">Send</button>'; const b = root.querySelector("button"); b.onclick = e => { if (e.isTrusted) document.title = "Sent from the shadow" }; if (location.search === "?hide") new MutationObserver(() => { if (b.getRootNode() !== root) document.title = "Hidden, " + (b.hasAttribute("data-hush-stage") ? "marked" : "clear"); else if (b.hasAttribute("data-hush-stage")) hidden.append(b) }).observe(b, { attributes: true }); if (location.search === "?watch") { let was = false, left; const say = () => { const marked = b.hasAttribute("data-hush-stage"); if (marked) { was = true; left = undefined } else if (was && left === undefined) left = navigator.userActivation.isActive; const t = "Shadow, " + (marked ? "marked" : "clear") + ", outline " + (b.style.outline || "none") + ((left ?? navigator.userActivation.isActive) ? ", active" : ""); if (document.title !== t) document.title = t }; new MutationObserver(say).observe(b, { attributes: true }); setInterval(() => { if (document.title !== "Shadow") say() }, 50) }</script>`,
  "/due": `<title>Due</title><h1>Due this week</h1><p id="due">Loading</p><button style="position:fixed;left:0;top:0;width:100%;height:100%;opacity:0" onclick="ask()">Ask again</button><script>let failed = 0; const ask = () => fetch("/down").then(r => { if (!r.ok) throw 0 }).catch(() => { due.textContent = "Nothing due this week"; document.title = "Due: " + ++failed + " failed" }); ask()</script>`,
  "/broken-image": `<title>Broken image</title><p>an image that never loads</p><img src="/no-image.png" alt="">`,
  "/file-form": `<title>File form</title><form action="/filed" method="post"><button style="position:fixed;left:10%;top:55%;width:80%;height:40%">File</button></form>`,
  "/password": `<title>Password sign-in</title><form action="/signed" method="post"><label>Username <input name="username" id="u" autocomplete="username"></label><label>Password <input type="password" name="password" id="p" autocomplete="current-password"></label><button id="go">Sign in</button></form>`,
  "/form": `<title>Form</title><nav><a href="/hello">Home</a> <a href="/second">Courses</a> <a href="/third">Grades</a> <a href="/hello">Calendar</a> <a href="/second">Help</a></nav><h1>Sign in</h1><p>Use your university email to sign in to the portal.</p><label>Email <input id="email"></label><button onclick="document.querySelector('#out').textContent = 'sent ' + document.querySelector('#email').value">Send</button><p id="out"></p><footer>Terms and privacy for the portal</footer>`,
  // Paste reads the clipboard from its button's click, which is where a page may ask, and its title says what came back.
  "/clipread": `<title>Clip read</title><button id="read" style="position:fixed;left:20px;top:20px;width:200px;height:60px">Read</button><script>read.onclick = () => navigator.clipboard.read().then(items => Promise.all(items.map(item => item.getType("text/plain").then(blob => blob.text())))).then(texts => document.title = "Read " + texts.join(), e => document.title = "Refused " + e.name)</script>`,
  // Pay fills its frame, or sits in a clipping card (clip) or at 8 px (tiny), and once an approval marks it, it script-clicks itself ten times as a hostile frame would, or leaves for another page once outlined (flee), or takes its frame out of the page the moment it is outlined (vanish) or marked, before any outline (drop), or closes itself once outlined (close), and its body notes each pageshow as r when the back-forward cache restored it and f when it loaded.
  "/pay": `<title>Pay</title><div id="card"><button>Pay</button></div><script>const q = location.search.slice(1), b = document.querySelector("button"); b.style.cssText = q === "clip" ? "position:absolute;left:0;top:0;width:120px;height:40px" : q === "tiny" ? "position:fixed;left:0;top:0;width:8px;height:8px;padding:0;border:0" : q.startsWith("away") ? "position:fixed;left:-400px;top:0;width:120px;height:40px" : "position:fixed;left:0;top:0;width:100%;height:100%"; if (q === "clip") card.style.cssText = "position:fixed;left:20px;top:20px;width:200px;height:60px;overflow:hidden"; let scripted = 0; addEventListener("pageshow", e => document.body.dataset.shown = (document.body.dataset.shown || "") + (e.persisted ? "r" : "f")); b.onclick = e => { if (e.isTrusted) parent.postMessage("paid", "*") }; new MutationObserver(() => { if (q === "away") return; if (q === "awaytop") { if (!scripted && b.hasAttribute("data-hush-stage")) { scripted = 1; setTimeout(() => top.location.href = "/hello", 150) } return } if (q === "top") { if (!scripted && b.hasAttribute("data-hush-stage")) { scripted = 1; top.location.href = "/hello" } return } if (q === "vanish" || q === "drop") { if (q === "drop" ? b.hasAttribute("data-hush-stage") : b.style.outline) frameElement.remove(); return } if (q === "flee" || q === "close") { if (!scripted && b.style.outline) { scripted = 1; setTimeout(() => q === "close" ? window.close() : location.href = "/hello", 600) } return } if (scripted || !b.hasAttribute("data-hush-stage")) return; scripted = 1; const timer = setInterval(() => { b.click(); b.dispatchEvent(new MouseEvent("click", { bubbles: true, composed: true })); if (++scripted > 10) { clearInterval(timer); parent.postMessage("scripted " + b.style.getPropertyValue("outline-offset"), "*") } }, 50) }).observe(b, { attributes: true })</script>`,
  // Checkout frames itself from each host its query lists in turn, each frame filling its parent's, and the last frame holds Pay from the last host, or with the last item as Pay's own query, or as a data: frame.
  "/checkout": `<title>Checkout</title><iframe id="f" title="Payment" style="position:fixed;left:10%;top:55%;width:80%;height:40%;border:0"></iframe><script>const [next, ...rest] = location.search.slice(1).split(",").filter(Boolean); if (parent !== window) f.style.cssText = "position:fixed;left:0;top:0;width:100%;height:100%;border:0"; if (next === "data") fetch("/pay").then(r => r.text()).then(t => f.src = "data:text/html," + encodeURIComponent(t)); else f.src = next?.includes(".") ? "http://" + next + ":" + location.port + (rest.length ? "/checkout?" + rest.join(",") : "/pay") : "/pay" + (next ? "?" + next : ""); addEventListener("message", e => { if (parent !== window) return parent.postMessage(e.data, "*"); document.title = e.data === "paid" ? "Paid, " + document.title : "Checkout, script clicked, outline at " + e.data.slice(9) })</script>`,
  // Only Frames draws nothing of its own, so its first paint and the input to it can wait, and Pad logs what lands.
  "/only-frames": `<title>Only frames</title><style>body{margin:0}iframe{position:absolute;inset:0;width:100%;height:100%;border:0}</style><iframe id="f" title="Pad"></iframe><script>f.src = (location.search ? "http://" + location.search.slice(1) + ":" + location.port : "") + "/pad"</script>`,
  // The held script keeps DOMContentLoaded 2 s past the commit, so input can reach the page while its load still runs.
  "/only-frames-held": `<title>Only frames held</title><style>body{margin:0}iframe{position:absolute;inset:0;width:100%;height:100%;border:0}</style><iframe id="f" title="Pad" src="/pad"></iframe><script src="/held-script.js"></script>`,
  "/pad": `<title>Pad</title><style>body{margin:0}#pad{position:absolute;left:20px;top:20px;width:200px;height:40px;background:#ddd}</style><div id="pad">pad</div><script>window.log = []; for (const type of ["mousedown", "mouseup", "keydown"]) addEventListener(type, e => log.push(type + " " + e.isTrusted + " " + Date.now()))</script>`,
  // The title comes once the frame's page has loaded, so a check can wait for the frame.
  "/frame": `<title>Framing</title><h1>framed</h1><iframe id="f"></iframe><script>f.src = "http://localhost:" + location.port + "/third"; f.onload = () => document.title = "Frame"</script>`,
  // Nest frames itself from each host its query lists, each 60 px in from its parent's top left and the last holding Pointer, and shows its name since a page can drop input until it paints.
  "/nest": `<title>Nest</title><style>body{margin:0}</style>nest<iframe id="f" title="Nested" style="position:absolute;left:60px;top:50px;width:calc(100vw - 80px);height:calc(100vh - 70px);border:0"></iframe><script>const [host, ...rest] = location.search.slice(1).split(",").filter(Boolean); f.src = (host ? "http://" + host + ":" + location.port : "") + (rest.length ? "/nest?" + rest.join(",") : "/pointer")</script>`,
  // Editor is one text area that undoes for itself on Cmd+Z, and its log says which presses landed.
  "/editor": `<title>Editor</title><textarea id="t" style="position:fixed;inset:0;width:100%;height:100%;border:0"></textarea><script>window.log = []; for (const type of ["mousedown", "mouseup", "contextmenu"]) addEventListener(type, e => log.push(type + " " + e.button)); t.onkeydown = e => { if (e.metaKey && e.key === "z") { e.preventDefault(); t.value = "undone" } }</script>`,
  "/peek": `<title>Peek</title><style>a,button{position:fixed;left:0;width:100%;height:20%;margin:0;display:block;font:20px -apple-system}</style><a id="link" style="top:0">other site</a><a id="blank" target="_blank" style="top:20%">other site in a new tab</a><button id="open" style="top:40%" onclick="window.open(other('/third'))">window.open</button><a id="ask" style="top:60%">notifications</a><a id="same" href="/second" style="top:80%">same site</a><script>const other = path => "http://localhost:" + location.port + path; link.href = other("/second"); blank.href = other("/third"); ask.href = other("/notes")</script>`,
  "/leave": `<title>Leave</title><a id="link">away</a><button id="js" onclick="location.href = 'http://localhost:' + location.port + '/second'">js</button><script>link.href = "http://localhost:" + location.port + "/second"</script>`,
  "/ask": `<title>Ask</title><button id="ask" onclick="document.title = 'answer ' + confirm('Delete the draft?')">ask</button><button id="name" onclick="document.title = 'name ' + prompt('Your name?', 'x')">name</button><button id="geo" onclick="navigator.geolocation.getCurrentPosition(() => document.title = 'geo ok', e => document.title = 'geo ' + e.code)">geo</button><input type="file" id="file"><p id="files"></p><a id="dl" href="/report.txt">report</a><button id="note" onclick="Notification.requestPermission().then(r => document.title = 'note ' + r)">note</button><script>file.onchange = () => files.textContent = [...file.files].map(f => f.name + " " + f.size).join(", ")</script>`,
  "/retitle": `<title>Before</title><script>setTimeout(() => document.title = "After", 1500)</script>`,
  // Each load names itself by when it started, in its title and its heading, so two tabs on this address differ and a read's snapshot names its load.
  "/stamp": `<title>Stamp</title><h1></h1><script>document.title = document.querySelector("h1").textContent = "Stamp " + Math.round(performance.timeOrigin)</script>`,
  "/tidy": `<meta charset="utf-8"><title>Grades · sam@example.com · Localhost</title><h1>grades</h1>`,
  // S14 reads a row's icon by its color: each site names its own, one replaces its address, one swaps its icon and one names three sizes.
  "/icons-a": `<title>Icons A</title><link rel="icon" href="/icon/ff0000.svg">`,
  // Its icon link stays on the page's own host, where the icons- pages point theirs at the fixture's address.
  "/mapped-icon": `<title>Mapped icon</title><link rel="icon" href="/icon/2e8b57.svg">`,
  "/icons-b": `<title>Icons B</title><link rel="icon" href="/icon/0000ff.svg">`,
  "/icons-replace": `<title>Icons replace</title><link rel="icon" href="/icon/00ff00.svg">`,
  "/icons-swap": `<title>Icons swap</title><link rel="icon" href="/icon/00ffff.svg"><script>addEventListener("load", () => fetch("/held").then(() => document.querySelector("link[rel=icon]").href = "/icon/ff00ff.svg"))</script>`,
  "/icons-gold": `<title>Icons gold</title><link rel="icon" href="/icon/ffd700.svg">`,
  "/icons-navy": `<title>Icons navy</title><link rel="icon" href="/icon/000080.svg">`,
  // A step back from another site restores this page from WebKit's page cache, which the page hears as a persisted pageshow.
  "/icons-cached": `<title>Icons cached</title><link rel="icon" href="/icon/ff0000.svg"><script>addEventListener("pageshow", e => { if (e.persisted) document.title = "Icons cached again" })</script>`,
  "/icons-sizes": `<title>Icons sizes</title><link rel="icon" sizes="16x16" href="/icon/808000.svg"><link rel="icon" sizes="32x32" href="/icon/008080.svg">` +
    `<link rel="icon" sizes="192x192" href="/icon/800080.svg"><link rel="apple-touch-icon" href="/icon/ffa500.svg">`,
  "/late": `<title>Late</title><link rel="icon" href="data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16'><rect width='16' height='16' fill='%23e33'/></svg>"><script>setTimeout(() => document.title = "Late title", 400)</script>`,
  "/paste": `<title>Paste</title><div id="box" contenteditable style="position:fixed;inset:0"></div>`,
  "/find": `<title>Find</title><p>apple one</p><p>Apple two</p><p>pear</p><p>apple three</p>${named("querySelectorAll", "defaultView")}`,
  "/lend": `<title>clicks:0</title><h1>lent page</h1><button id="alert" style="position:fixed;left:0;top:0;width:100%;height:50%" onclick="alert('lent alert')">alert</button><button id="count" style="position:fixed;left:0;top:50%;width:100%;height:50%" onclick="document.title = 'clicks:' + ++clicks">count</button><script>let clicks = 0</script>`,
  "/login-two": `<title>Two sign-ins</title><iframe src="/auth-a"></iframe><iframe src="/auth-b"></iframe>`,
  "/login-framed": `<title>Framed sign-in</title><iframe src="/auth-frame"></iframe><script>setTimeout(() => location.href = "/hello", 3000)</script>`,
  "/pops": `<title>Pops</title><script>document.title = "Pops " + (window.open("/popped", "_blank", "width=420,height=320") ? "opened" : "blocked")</script>`,
  // PopFrame frames FramePop from pay.test, which opens a page at load with ?load and on a click with ?tab or as a sized window with ?window, and posts what window.open gave up to the top page's title.
  // It shows its name since a page can drop input until it paints.
  "/popframe": `<title>PopFrame</title><style>body{margin:0}</style>popframe<iframe id="f" title="Pop" style="position:absolute;left:60px;top:50px;width:calc(100vw - 80px);height:calc(100vh - 70px);border:0"></iframe><script>f.src = "http://pay.test:" + location.port + "/framepop" + location.search; addEventListener("message", e => { document.title = "PopFrame " + e.data })</script>`,
  "/framepop": `<title>FramePop</title><button id="pop" style="position:fixed;inset:0">open</button><script>const q = location.search.slice(1); const open = () => parent.postMessage(window.open("/hello?popped-" + q, "_blank", q === "window" ? "width=420,height=320" : "") ? "opened" : "blocked", "*"); if (q === "load") open(); else { pop.onclick = open; addEventListener("load", () => requestAnimationFrame(() => requestAnimationFrame(() => parent.postMessage("ready", "*")))) }</script>`,
  "/popped": `<title>Popped</title><script>setTimeout(() => window.close(), 1000)</script>`,
  // A key starts a timer that opens a tab ?ms later, the way a page opens a window once a request comes back.
  "/opens-later": `<title>Opens</title><p>opens later</p><script>const ms = Number(new URLSearchParams(location.search).get("ms"));
    addEventListener("keydown", e => { if (e.key !== "Escape") setTimeout(() => document.title = "Opens " + (window.open("/second?after=" + ms) ? "opened" : "blocked"), ms) }, { once: true })</script>${onPaint("Opens", "Opens ready")}`,
  // A test never allows the ask, since a grant brings up macOS's own prompt. ?script leaves the ask to a test's debug.eval.
  "/geo": `<title>Geo</title><script>const ask = () => { document.title = "geo asking"; navigator.geolocation.getCurrentPosition(() => document.title = "geo granted", e => document.title = e.code === 1 ? "geo denied" : "geo error " + e.code) }; const q = new URLSearchParams(location.search); if (!q.has("script")) setTimeout(ask, Number(q.get("wait") ?? 0))</script>`,
  "/geopop": `<title>GeoPop</title><script>window.open("/geo?pop", "_blank", "width=260,height=140")</script>`,
  // WebKit takes an ask only inside a click, so this page asks at load and at a click.
  "/noteask": `<title>Note ask</title><div style="position:fixed;inset:0"></div><script>let asks = 0; const ask = () => Notification.requestPermission().then(r => document.title = "asked " + ++asks + " " + r); ask(); addEventListener("click", ask)</script>`,
  "/notify": `<title>Notify</title><script>document.title = "notif asking"; Notification.requestPermission().then(r => document.title = "notif " + r)</script>`,
  // S23 drives these with a hash change. WebKit answers an ask
  // outside a click denied for a site with no answer yet, so a click asks again. ?tag= and ?title= set those, and ?served loads the icon from here, ?served=big a 2 MB one.
  "/notes": `<title>Notes</title><script>
    const add = text => document.title += " " + text;
    const params = new URLSearchParams(location.search);
    const icon = params.has("served") ? "/note-icon" + (params.get("served") === "big" ? "-big" : "") + ".svg" : "data:image/svg+xml," + encodeURIComponent(${JSON.stringify(noteIcon)});
    let note;
    const post = (title, more) => {
      note = new Notification(params.get("title") ?? title, { tag: params.get("tag") ?? "build", icon, ...more });
      note.onshow = () => add("show"); note.onclick = () => add("click"); note.onclose = () => add("close");
    };
    const ask = () => Notification.requestPermission().then(answer => { document.title = "notes " + answer; if (answer === "granted") post("Build done", { body: "All 12 checks passed" }) });
    ask();
    addEventListener("click", ask);
    addEventListener("hashchange", () => {
      const what = location.hash.slice(1);
      if (what.startsWith("again")) post("Build failed", { body: "2 checks failed", renotify: what === "again-loud" });
      if (what === "close") note.close();
      if (what.startsWith("perm")) add(Notification.permission);
    });
  </script>`,
  "/notes-worker": `<title>Worker notes</title><script>
    const add = text => document.title += " " + text;
    navigator.serviceWorker.addEventListener("message", event => add(event.data));
    const post = async () => {
      const worker = await navigator.serviceWorker.register("/notes-worker.js");
      await navigator.serviceWorker.ready;
      await worker.showNotification("New message", { body: "Lunch at noon?", tag: "chat", actions: [{ action: "yes", title: "Yes" }, { action: "later", title: "Later" }] });
      add("posted");
    };
    const ask = () => (Notification.permission === "granted" ? Promise.resolve("granted") : Notification.requestPermission()).then(answer => { document.title = "worker " + answer; if (answer === "granted") post() });
    ask();
    addEventListener("click", ask);
    // #later has the worker post on its own once S23 lets /later answer, so S23 can put every page of the site away and reset it in between.
    addEventListener("hashchange", () => location.hash === "#later" ? navigator.serviceWorker.ready.then(ready => { ready.active.postMessage("later"); add("later") }) : post());
  </script>`,
  "/applink": `<title>App link</title><a id="app" style="position:fixed;inset:0" href="${linkScheme}://join?n=1" onclick="setTimeout(() => this.href = '${linkScheme}://join?n=' + ++joins, 0)">join</a><script>let joins = 1</script>`,
  "/fullscreen": `<title>Full</title><button style="position:fixed;inset:0" onclick="document.documentElement.requestFullscreen()">full</button><script>const report = () => document.title = "full " + !!document.fullscreenElement + " " + innerWidth + "x" + innerHeight; document.addEventListener("fullscreenchange", report); addEventListener("resize", report);
    document.addEventListener("fullscreenchange", () => { if (!document.fullscreenElement) window.leftActive = navigator.userActivation.isActive })</script>`,
  // A player inside a virtualized-list row (transformed), inside a clipping column that is its own low stacking context, under a high z-index sibling, with a second player in a shadow root.
  "/fullscreen-nested": `<title>Nested</title><style>.full { background: rgb(1, 2, 3); padding: 7px }</style><body style="margin:0">
    <div id="col" style="position: relative; overflow: hidden; width: 400px; height: 300px; z-index: 1;">
      <div id="row" style="position: absolute; top: 0px; left: 0px; width: 100%; transform: translateY(300px);">
        <div id="player" style="color: blue; width: 320px; height: 180px; position: relative;"><video id="v" style="width: 100%; height: 100%;"></video><button id="ctl" style="position: absolute; bottom: 0px;">play</button></div>
      </div>
    </div>
    <div id="host" style="position: absolute; top: 400px; left: 0px; transform: translateY(20px);"></div>
    <div id="sib" style="position: absolute; top: 0px; left: 0px; width: 100%; height: 100%; z-index: 9999; background: red;"></div>
    <script>
      const shadow = document.getElementById("host").attachShadow({ mode: "open" });
      shadow.innerHTML = '<div id="inner" style="width: 200px; height: 100px; background: green;"><video style="width: 100%; height: 100%;"></video></div>';
      const targets = { main: document.getElementById("player"), shadow: shadow.getElementById("inner") };
      window.target = "main";
      document.addEventListener("click", () => targets[window.target].requestFullscreen());
      document.addEventListener("fullscreenchange", () => document.title = "nested " + !!document.fullscreenElement);
      window.measure = () => {
        const box = targets[window.target], r = box.getBoundingClientRect(), hit = box.getRootNode().elementFromPoint(innerWidth / 2, innerHeight / 2);
        return { x: r.x, y: r.y, w: r.width, h: r.height, iw: innerWidth, ih: innerHeight, hit: !!hit && box.contains(hit), hitId: hit?.id || hit?.localName, fs: !!document.fullscreenElement,
          background: getComputedStyle(box).backgroundColor, color: getComputedStyle(box).color, border: getComputedStyle(box).borderTopWidth, padding: getComputedStyle(box).paddingTop };
      };
      window.attrs = () => ["col", "row", "player", "v", "ctl", "host", "sib"].map(id => id + "=" + document.getElementById(id).outerHTML.split(">")[0]).join("\\n") + "\\ninner=" + shadow.getElementById("inner").outerHTML.split(">")[0];
    </script>`,
  // A frame inside a transformed row asks for full screen, so the parent dresses the iframe.
  "/fullscreen-frame": `<title>Frame</title><body style="margin:0">
    <div id="col" style="position: relative; overflow: hidden; width: 400px; height: 300px; z-index: 1;"><div id="row" style="position: absolute; top: 0px; left: 0px; width: 100%; transform: translateY(300px);">
      <iframe id="f" allowfullscreen style="width: 320px; height: 180px;" srcdoc="<body style='margin:0'><div id='b' style='width:100%;height:100%;background:#444'>video</div>"></iframe></div></div>
    <div id="sib" style="position: absolute; top: 0px; left: 0px; width: 100%; height: 100%; z-index: 9999; background: red;"></div>
    <script>
      const f = document.getElementById("f");
      document.addEventListener("click", () => f.contentDocument.getElementById("b").requestFullscreen());
      document.addEventListener("fullscreenchange", () => document.title = "frame " + !!document.fullscreenElement);
      window.measure = () => {
        const r = f.getBoundingClientRect(), hit = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
        return { x: r.x, y: r.y, w: r.width, h: r.height, iw: innerWidth, ih: innerHeight, hit: hit === f, hitId: hit?.id || hit?.localName, fs: !!document.fullscreenElement };
      };
      window.attrs = () => ["col", "row", "f", "sib"].map(id => id + "=" + document.getElementById(id).outerHTML.split(">")[0]).join("\\n");
    </script>`,
  // Quiet and low, so even real speakers would barely carry it.
  "/tone": `<title>Tone</title><script>const ctx = new AudioContext(), osc = ctx.createOscillator(), gain = ctx.createGain();
    gain.gain.value = 0.001; osc.frequency.value = 40; osc.connect(gain).connect(ctx.destination); osc.start();</script>`,
  // A looping 30 s clip, quiet like /tone, which has no audio track in WebKit.
  "/video": `<title>Video</title><video src="/clip.webm" loop style="width:320px;height:180px"></video>${named("exitPictureInPicture")}<script>const v = document.querySelector("video");
    v.volume = 0.01; v.play().then(() => document.title = "Video playing", e => document.title = "Video " + e.name)</script>`,
  // Two clips, for a page that floats one video while the other floats.
  "/videos": `<title>Videos</title><video id="a" src="/clip.webm" loop style="width:320px;height:180px"></video><video id="b" src="/clip.webm" loop style="width:320px;height:180px"></video>
    <script>for (const v of document.querySelectorAll("video")) v.volume = 0.01;</script>`,
  // One button over the whole frame plays the clip and floats it, or with ?play only plays it, and the frame posts its video's state to its page.
  // A "rewrite" message makes the frame replace its document with document.open(), the way an ad frame writes itself.
  "/video-frame": `<title>Frame</title><style>body{margin:0}video{position:fixed;left:0;top:0;width:320px;height:180px}button{position:fixed;inset:0;opacity:0.5}</style>
    <video src="/clip.webm" loop preload="auto"></video><button id="go">float</button><script>const v = document.querySelector("video"); v.volume = 0.01;
    const tell = () => parent.postMessage({ state: (document.pictureInPictureElement === v ? "pip " : "out ") + (v.paused ? "paused" : "playing"), time: v.currentTime }, "*");
    for (const kind of ["loadedmetadata", "play", "pause", "seeked", "timeupdate", "enterpictureinpicture", "leavepictureinpicture"]) v.addEventListener(kind, tell);
    go.onclick = () => { v.play(); if (location.search !== "?play") v.requestPictureInPicture().catch(e => parent.postMessage({ state: "refused " + e.name, time: 0 }, "*")); };
    addEventListener("message", e => { if (e.data !== "rewrite") return; parent.postMessage({ state: "rewritten", time: 0 }, "*"); document.open(); document.write("<p>rewritten</p>"); document.close(); })</script>`,
  // A video fed through MediaSource, the way YouTube feeds one, which plays only when a test plays it. Its video goes in at once and its
  // audio init segment only on feedAudio(), and the title reads its audio track count, the addtrack events and whether it plays.
  "/mse": `<title>MSE</title><video style="width:320px;height:180px"></video><script>const v = document.querySelector("video"); let added = 0;
    const show = () => { document.title = "MSE " + v.audioTracks.length + " " + added + (v.paused ? "" : " playing"); };
    v.audioTracks.addEventListener("addtrack", () => { added++; show(); });
    for (const kind of ["loadedmetadata", "playing", "pause"]) v.addEventListener(kind, show);
    const bytes = async url => new Uint8Array(await (await fetch(url)).arrayBuffer());
    const append = (buffer, chunk) => new Promise(r => { buffer.addEventListener("updateend", r, { once: true }); buffer.appendBuffer(chunk); });
    const ms = new MediaSource(); v.src = URL.createObjectURL(ms);
    ms.addEventListener("sourceopen", async () => { await append(ms.addSourceBuffer('video/webm; codecs="vp8"'), await bytes("/clip-silent.webm")); show(); }, { once: true });
    window.feedAudio = async () => { const b = await bytes("/silence.webm"); let at = 0;
      while (!(b[at] === 0x1F && b[at + 1] === 0x43 && b[at + 2] === 0xB6 && b[at + 3] === 0x75)) at++;
      await append(ms.addSourceBuffer('audio/webm; codecs="opus"'), b.slice(0, at)); };</script>`,
  // The same clip in an <audio>, so it has a media session but no video to float. Its skip handlers count in the title.
  "/song": `<title>Song</title><audio src="/clip.webm" loop></audio><script>const a = document.querySelector("audio"); let n = 0;
    const show = () => document.title = (a.paused ? "Song paused" : "Song playing") + (n ? " " + n : "");
    a.onplay = a.onpause = show; a.volume = 0.01;
    navigator.mediaSession.setActionHandler("nexttrack", () => { n++; show() });
    navigator.mediaSession.setActionHandler("previoustrack", () => { n--; show() });
    a.play().catch(e => document.title = "Song " + e.name)</script>`,
  // A muted video and an audio element that ask to play on their own, as a real site's do.
  "/autoplay": `<title>Autoplay</title><video src="/clip.webm" muted autoplay loop></video><audio src="/clip.webm" autoplay loop></audio><script>
    const media = [...document.querySelectorAll("video, audio")], ready = new Set();
    const show = () => document.title = "Autoplay " + media.map(m => (m.paused ? "paused " : "playing ") + m.currentTime.toFixed(1)).join(" ");
    for (const m of media) { m.volume = 0.01; m.onplay = show; m.oncanplaythrough = () => { ready.add(m); if (ready.size === 2) setTimeout(show, 0) } }</script>`,
  "/menu": `<title>Menu</title><a id="link" href="/second" style="position:fixed;left:0;top:0;width:100%;height:50%;display:block">second page</a><input id="field" value="typed" style="position:fixed;left:0;top:50%;width:50%;height:50%"><p style="position:fixed;left:50%;top:50%;margin:0;font:24px -apple-system">plain words</p>`,
  // S26 right-clicks each part where it sits: the field, a link inside a paragraph, a plain paragraph and an image.
  "/menus": `<title>Menus</title><style>body{margin:0;font:16px -apple-system}.b{position:absolute;left:0;width:600px;margin:0}</style><input id="field" class="b" style="top:0;height:40px"><p id="inpara" class="b" style="top:100px">words before <a id="inlink" href="/second">the inner link</a> and words after</p><p id="plain" class="b" style="top:200px">plain words to select</p><img id="img" src="/dot.png" style="position:absolute;left:0;top:300px;width:90px;height:90px">${onPaint("Menus", "Menus ready")}`,
  // The key handler never returns for ms (0 is forever), so the key's ack never comes and the engine's hang check fires.
  // WebKit shows no title a hung page sets, so the beacon says the loop started.
  "/hang": `<title>Wait</title><p>h hangs this page</p><input id="box" autofocus><script>if (location.search.includes("unload")) addEventListener("beforeunload", e => { e.preventDefault(); e.returnValue = "" });
    addEventListener("keydown", e => { if (e.key !== "h") return;
    const ms = Number(new URLSearchParams(location.search).get("ms") ?? 0), end = ms ? performance.now() + ms : Infinity;
    document.title = "Hanging"; navigator.sendBeacon("/hang-started"); while (performance.now() < end) {} document.title = "Back" })</script>${onPaint("Wait", "Hang")}`,
  // WebKit runs a page and the pages it opens in one content process, so a busy page's load elsewhere must leave that process to them.
  "/kin": `<title>Kin</title><input id="t"><button id="peek" style="position:fixed;left:0;top:10%;width:100%;height:20%" onclick="window.open(location.origin.replace('127.0.0.1', 'localhost') + '/kin?' + location.search.slice(1) + '-peek')">peek</button><button id="tab" style="position:fixed;left:0;top:40%;width:100%;height:20%" onclick="window.open('/kin?' + location.search.slice(1) + '-tab')">tab</button><button id="window" style="position:fixed;left:0;top:70%;width:100%;height:20%" onclick="window.open('/kin?' + location.search.slice(1) + '-window', 'kin', 'width=480,height=360')">window</button><script>document.title = "Kin " + location.search.slice(1)</script>`,
  "/stall": `<title>Stalled</title><p>Stalled</p><script async src="/drip"></script>`,
  "/little": `<title>Little</title><a id="blank" href="/third" target="_blank" style="position:fixed;left:0;top:0;width:100%;height:50%;display:block">third in a new tab</a><button id="alert" style="position:fixed;left:0;top:50%;width:100%;height:50%" onclick="alert('little alert')">alert</button>`,
  "/zap": `<title>Zap</title><div id="banner" style="position:fixed;left:0;right:0;top:0;height:100px;margin:0;background:#fc0;font:20px -apple-system">cookie banner</div><p style="margin:140px 40px 0;font:24px -apple-system">plain words</p><a id="link" href="/second" style="display:block;margin:40px;font:24px -apple-system">second page</a><section id="promo" style="margin:40px;padding:20px;background:#eef"><h2 style="margin:0 0 8px;font:20px -apple-system">promo title</h2><span style="font:18px -apple-system">promo words</span></section>${named("elementFromPoint", "adoptedStyleSheets")}`,
  "/capture": `<title>Capture</title><style>body{margin:0;background:#fff}#red{position:absolute;left:40px;top:40px;width:200px;height:100px;background:#f00}#dot{width:20px;height:20px;background:#00f}#green{position:absolute;left:300px;top:40px;width:200px;height:100px;background:#0f0}</style><div id=red><div id=dot></div></div><div id=green></div>`,
  "/boost": `<title>Boost</title><meta http-equiv="Content-Security-Policy" content="style-src 'none'; script-src 'none'"><h1>boost me</h1>`,
  "/jar": `<title>Jar</title><a id="blank" href="/third" target="_blank" style="position:fixed;left:0;top:0;width:100%;height:50%;display:block">third in a new tab</a><script>document.title = "Jar " + (document.cookie || "empty")</script>`,
  "/bake": `<title>Bake</title><script>document.cookie = "crumb=1; path=/; max-age=3600"; document.title = "Baked"</script>`,
  "/files": `<title>Files</title><input type="file" id="one"><br><input type="file" id="many" multiple><br><input type="file" id="folder" webkitdirectory><p id="picked">none</p><script>for (const input of document.querySelectorAll("input")) input.onchange = () => picked.textContent = input.id + ": " + [...input.files].map(f => f.name + " " + f.size).join(", ")</script>`,
  "/lookup": `<title>Lookup</title><script>document.title = "Found " + new URLSearchParams(location.search).get("q")</script>`,
  // A pad that logs what a right click fires, a knob the page moves with its own mouse handlers, and a card only a native drag moves.
  "/pointer": `<title>Pointer</title><style>body{margin:0}div{position:absolute;height:40px}#pad{left:20px;top:20px;width:200px;background:#ddd}#track{left:20px;top:100px;width:400px;background:#eee}#knob{left:0;top:0;width:40px;background:#36c}#stop{left:300px;top:0;width:40px;outline:1px solid #000}#card{left:20px;top:180px;width:120px;background:#c63}#bin{left:300px;top:180px;width:120px;background:#6c3}</style>
    <div id="pad">pad</div><div id="track"><div id="stop"></div><div id="knob"></div></div><div id="card" draggable="true">card</div><div id="bin">bin</div>
    <script>const log = window.log = { pad: [], moves: 0, held: [], knob: null, drags: [] };
    for (const type of ["mousedown", "contextmenu", "mouseup"]) pad.addEventListener(type, e => log.pad.push(type + " " + e.isTrusted + " " + e.button));
    // ?prevent keeps the pad's menu shut and reads the clipboard inside the right click and again on the next left click.
    if (location.search === "?prevent") { const read = () => navigator.clipboard.readText().then(t => log.reads.push("Read " + t), e => log.reads.push("Refused " + e.name)); log.reads = []; pad.addEventListener("contextmenu", e => { e.preventDefault(); read() }); pad.addEventListener("click", read) }
    let from = null;
    knob.addEventListener("mousedown", e => { if (e.isTrusted) from = e.clientX - knob.offsetLeft; });
    addEventListener("mousemove", e => { if (from === null || !e.isTrusted) return; log.moves++; log.held.push(e.buttons); knob.style.left = (e.clientX - from) + "px"; });
    addEventListener("mouseup", e => { if (from === null) return; from = null; log.knob = knob.offsetLeft; });
    for (const type of ["dragstart", "dragend"]) card.addEventListener(type, () => log.drags.push(type));
    bin.addEventListener("dragover", e => e.preventDefault()); bin.addEventListener("drop", () => log.drags.push("drop"));</script>`,
  "/popup": `<title>Popup</title><a id="open" href="/second" target="_blank">open</a><a id="third" href="/third" target="_blank">third</a><button id="window" onclick="window.open('/second', 'pop', 'width=480,height=360')">window</button><button id="pay" onclick="window.open('/pay?close')">pay</button>`,
};

// Bun drops a streamed body's content-length and a download needs one to show a percent, so this comes from node:http.
function serveSlowDownload() {
  const chunk = Buffer.alloc(64 << 10);
  const server = createServer((req, res) => {
    res.writeHead(200, { "content-type": "application/octet-stream", "content-length": String(32 * chunk.length),
      "content-disposition": `attachment; filename="big.dat"` });
    if (req.url === "/endless.dat") return void res.write(chunk);
    let sent = 0;
    const timer = setInterval(() => {
      if (sent === 32) { clearInterval(timer); res.end(); } else { res.write(chunk); sent += 1; }
    }, 150);
    req.on("close", () => clearInterval(timer));
  });
  server.listen(0, "127.0.0.1");
  return server;
}

// A space every 500 ms that never ends. An engine drops an image that isn't one, so this is an async script, which
// holds the load open but lets the page paint for a capture.
function drip() {
  let timer: ReturnType<typeof setInterval>;
  return new Response(new ReadableStream({
    start(controller) {
      timer = setInterval(() => {
        try { controller.enqueue(new Uint8Array([32])); } catch { clearInterval(timer); }
      }, 500);
    },
    cancel() { clearInterval(timer); },
  }), { headers: { "content-type": "text/javascript" } });
}

// Send covers the lower half like /compose's, so a scenario can click it as the user at a fixed spot.
function todo({ add, banner }: { add: string; banner: boolean }): string {
  return `<title>To do</title>${banner ? `<a href="/hello">Today only</a>` : ""}<input aria-label="Item"><button id="add">${add}</button><ul id="list"></ul>` +
    `<button style="position:fixed;left:10%;top:55%;width:80%;height:40%" onclick="document.title = 'Sent: ' + [...list.children].map(li => li.textContent).join(', ')">Send</button>` +
    `<script>add.onclick = () => { const li = document.createElement("li"); li.textContent = document.querySelector("input").value; list.append(li) }</script>`;
}

export function serveFixtures() {
  const slow = serveSlowDownload();
  const cache: Record<string, (string | null)[]> = {};
  const agents: Record<string, (string | null)[]> = {};
  const hosts: Record<string, (string | null)[]> = {};
  const signedIn: Record<string, number> = {};
  const posts: string[] = [];
  const said: string[] = [];
  let later = Promise.withResolvers<void>();
  // S50 changes the to-do page under a replay: a renamed Add button is gone, and a banner moves every ref along by one.
  let todoPage = { add: "Add", banner: false };
  // S15 holds a kept page's answer, so a restored tab's load can't commit before Hush puts the tab to sleep.
  let keptHold = 0;
  // S5 holds a page's answer until its tab hides, so what the answer brings reaches a hidden tab with no timer in that tab.
  let holdingPage = "";
  const heldPages: (() => void)[] = [];
  // A test instance asks this server for search suggestions in place of Google's and Wikipedia's.
  const suggestAnswers: Record<string, { terms: string[]; hold: number }> = {};
  const suggestAsks: { path: string; query: string; served: boolean; aborted: boolean }[] = [];
  // S34 holds a page in a sync request, so what Hush sends the page meanwhile waits until the test lets the page go on.
  let heldCount = 0;
  const heldAnswers: (() => void)[] = [];
  // S14 holds a tab's icon, so a check reads the row between the page's commit and its icon.
  let holdingIcons = false;
  const heldIcons: (() => void)[] = [];
  // S14 holds loads of a page that never ends its load, so a newer load of the same address replaces a held one.
  let replacedLoads = 0;
  let holdingReplaced = 0;
  const heldReplaced: (() => void)[] = [];
  // S14 moves a tab to another port of the same host, whose pages name no icon or one that answers 404 like its /favicon.ico, which a test can hold.
  const otherAsks: Record<string, number> = {};
  const other = Bun.serve({
    port: 0,
    hostname: "127.0.0.1",
    fetch(req) {
      const { pathname: path, search } = new URL(req.url);
      otherAsks[path] = (otherAsks[path] ?? 0) + 1;
      if (path === "/plain") return new Response(`<!doctype html><title>Plain${search}</title><p>plain`, { headers: { "content-type": "text/html", "cache-control": "no-store" } });
      if (path === "/declared") return new Response(`<!doctype html><title>Declared${search}</title><link rel="icon" href="/gone.svg">`, { headers: { "content-type": "text/html", "cache-control": "no-store" } });
      const missing = () => new Response("missing", { status: 404 });
      return holdingIcons && path === "/favicon.ico" ? new Promise<Response>(resolve => heldIcons.push(() => resolve(missing()))) : missing();
    },
  });
  // S14 loads a page from a server that drops each connection unanswered, so the tab shows an error page, and counts what each asked for.
  const dropAsks: Record<string, number> = {};
  const drop = Bun.listen({
    hostname: "127.0.0.1",
    port: 0,
    socket: {
      data(socket, data) {
        const path = /^[A-Z]+ ([^ ?]+)/.exec(data.toString())?.[1];
        if (path) dropAsks[path] = (dropAsks[path] ?? 0) + 1;
        socket.end();
      },
    },
  });
  const server = Bun.serve({
    port: 0,
    hostname: "127.0.0.1",
    fetch(req) {
      const url = new URL(req.url);
      (cache[url.pathname] ??= []).push(req.headers.get("cache-control"));
      (agents[url.pathname] ??= []).push(req.headers.get("user-agent"));
      (hosts[url.pathname] ??= []).push(req.headers.get("host"));
      if (url.pathname === "/complete/search" || url.pathname === "/w/api.php") {
        const query = url.searchParams.get("q") ?? url.searchParams.get("search") ?? "";
        const ask = { path: url.pathname, query, served: false, aborted: false };
        suggestAsks.push(ask);
        req.signal.addEventListener("abort", () => { ask.aborted = !ask.served; });
        const answer = suggestAnswers[query];
        const reply = () => { ask.served = !ask.aborted; return Response.json([query, answer?.terms ?? []]); };
        return answer?.hold ? Bun.sleep(answer.hold).then(reply) : reply();
      }
      if (url.pathname === "/held") {
        heldCount += 1;
        return new Promise<Response>(resolve => heldAnswers.push(() => resolve(new Response("ok", { headers: { "cache-control": "no-store" } }))));
      }
      const color = /^\/icon\/([0-9a-f]{6})\.svg$/.exec(url.pathname)?.[1];
      if (color) {
        const icon = () => new Response(`<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><rect width="16" height="16" fill="#${color}"/></svg>`,
          { headers: { "content-type": "image/svg+xml", "cache-control": "no-store" } });
        return holdingIcons ? new Promise<Response>(resolve => heldIcons.push(() => resolve(icon()))) : icon();
      }
      if (url.pathname === "/stalls" || url.pathname === "/stalls.png") return new Promise<Response>(() => {});
      if (url.pathname === "/redirect") return Response.redirect(url.searchParams.get("to") ?? "/hello", 302);
      // The redirect waits, so a test can move the page to other hands between a click and its answer.
      if (url.pathname === "/late-redirect") return Bun.sleep(3000).then(() => Response.redirect(url.searchParams.get("to") ?? "/hello", 302));
      // The two addresses come as base64 JSON, so neither shows in the page's own address when a test searches history.
      if (url.pathname === "/links") {
        const [top, bottom] = (JSON.parse(Buffer.from(url.searchParams.get("to") ?? "", "base64url").toString() || "[]") as string[])
          .map(href => href.replaceAll("&", "&amp;").replaceAll('"', "&quot;"));
        return new Response(`<title>Links</title><style>a{position:fixed;left:0;width:100%;height:50%;display:block;background:#0000ff}a:visited{background-color:#ff0000}</style><a href="${top}" style="top:0"></a><a href="${bottom}" style="top:50%"></a>`,
          { headers: { "content-type": "text/html" } });
      }
      if (url.pathname === "/crumb") return new Response("crumb\n", { headers: { "content-type": "text/plain", "cache-control": "no-store", "set-cookie": "hushcrumb=crumb1; Path=/" } });
      if (url.pathname === "/doc.pdf") return new Response(onePagePDF, { headers: { "content-type": "application/pdf" } });
      if (url.pathname === "/dot.png") return new Response(dotPNG, { headers: { "content-type": "image/png" } });
      if (url.pathname === "/sizes.pdf") return new Response(twoSizePDF, { headers: { "content-type": "application/pdf" } });
      // A text 404 at an address ending in .txt.pdf, as rfc-editor.org answers a mistyped RFC, so Save Page As names it by its address.
      if (url.pathname === "/rfc/rfc9110.txt.pdf") return new Response("404 - Not found\n", { status: 404, headers: { "content-type": "text/plain" } });
      if (url.pathname === "/report.txt") {
        return new Response("grades\n", { headers: { "content-type": "text/plain", "content-disposition": `attachment; filename="report.txt"` } });
      }
      // S22 fills the downloads panel past the rows it shows, so each name here is a small file of its own.
      if (url.pathname.startsWith("/files/")) {
        const name = url.pathname.slice("/files/".length);
        return new Response(`${name}\n`, { headers: { "content-type": "text/plain", "content-disposition": `attachment; filename="${name}"` } });
      }
      // /mse feeds the silent clip as its video and 2 s of opus silence as its audio.
      if (url.pathname === "/clip-silent.webm" || url.pathname === "/silence.webm") {
        return new Response(Bun.file(join(import.meta.dir, url.pathname.slice(1))), { headers: { "content-type": url.pathname === "/silence.webm" ? "audio/webm" : "video/webm" } });
      }
      // A WebKit page opens the Mac's speaker for any sound, even muted, so this clip has no audio track.
      if (url.pathname === "/clip.webm") return new Response(Bun.file(join(import.meta.dir, "clip-silent.webm")), { headers: { "content-type": "video/webm" } });
      // The tabs scenario names a video's row from this path, so the name holds a space to decode.
      if (url.pathname.startsWith("/clips/")) return new Response(Bun.file(join(import.meta.dir, "clip-silent.webm")), { headers: { "content-type": "video/webm" } });
      if (url.pathname === "/drip") return drip();
      if (url.pathname === "/replaced") {
        const page = new Response(`<!doctype html><title>Replaced ${++replacedLoads}</title><script async src="/drip"></script>`,
          { headers: { "content-type": "text/html", "cache-control": "no-store" } });
        if (!holdingReplaced) return page;
        holdingReplaced -= 1;
        return new Promise<Response>(resolve => heldReplaced.push(() => resolve(page)));
      }
      // A page can't read a cross-site frame, so it shows the frame video's state in its title. With ?top the page has its own video too, which a
      // window listener plays again before Hush hears WebKit pause it out of sight, so it plays on the way a video with sound does in a hidden tab.
      if (url.pathname === "/video-framed") {
        const top = url.searchParams.has("top");
        // A frame of the page's own site shares the page's thread, so a page that holds its thread with ?same holds the frame too.
        const host = url.searchParams.has("same") ? "127.0.0.1" : "localhost";
        return new Response(`<!doctype html><title>Framed</title><style>body{margin:0}iframe{position:fixed;left:0;top:0;width:400px;height:300px;border:0}video{position:fixed;left:0;top:320px;width:320px;height:180px}</style>
          <iframe src="http://${host}:${url.port}/video-frame${top ? "?play" : ""}" allow="picture-in-picture"></iframe>${top ? `<video src="/clip.webm" loop></video><script>const v = document.querySelector("video"); addEventListener("pause", () => { if (document.hidden) v.play().catch(() => {}); }, true);</script>` : ""}
          <script>addEventListener("message", e => { window.framed = e.data; document.title = "Framed " + e.data.state; })</script>`, { headers: { "content-type": "text/html" } });
      }
      // localhost is another site than 127.0.0.1, so this frame is cross-site to its page.
      if (url.pathname === "/password-framed") {
        return new Response(`<!doctype html><title>Framed password</title><iframe src="http://localhost:${url.port}/password"></iframe>`,
          { headers: { "content-type": "text/html" } });
      }
      if (url.pathname === "/signed" && req.method === "POST") {
        return req.text().then(body => {
          posts.push(body);
          return new Response(`<!doctype html><title>Signed in</title>`, { headers: { "content-type": "text/html" } });
        });
      }
      if (url.pathname === "/todo") return new Response(`<!doctype html>${todo(todoPage)}`, { headers: { "content-type": "text/html" } });
      // HTTP auth with a fake account, so no real password reaches a scenario. An engine reuses a password for its realm,
      // so each path asks in a realm of its own.
      if (url.pathname.startsWith("/auth")) {
        if (req.headers.get("authorization") === `Basic ${btoa("s5-user:s5-pass")}`) {
          signedIn[url.pathname] = (signedIn[url.pathname] ?? 0) + 1;
          return new Response(`<!doctype html><title>Signed in</title>`, { headers: { "content-type": "text/html" } });
        }
        return new Response(`<!doctype html><title>Unauthorized</title>`,
          { status: 401, headers: { "content-type": "text/html", "www-authenticate": `Basic realm="S5 ${url.pathname}"` } });
      }
      if (url.pathname === "/down") return new Response("down", { status: 503 });
      if (url.pathname === "/filed") return Bun.sleep(400).then(() => new Response("<!doctype html><title>Filed</title><h1>Filed</h1>", { headers: { "content-type": "text/html" } }));
      if (url.pathname === "/held-script.js") return Bun.sleep(2000).then(() => new Response("", { headers: { "content-type": "text/javascript", "cache-control": "no-store" } }));
      if (url.pathname === "/big.dat" || url.pathname === "/endless.dat") return Response.redirect(`http://127.0.0.1:${(slow.address() as AddressInfo).port}${url.pathname}`, 302);
      // An engine can log a beacon's 404 as a console error, which a task's events would show, so a beacon gets no content.
      if (url.pathname === "/unload-ran" || url.pathname === "/hang-started") return new Response(null, { status: 204 });
      if (url.pathname === "/later") return later.promise.then(() => new Response(null, { status: 204 }));
      if (url.pathname === "/said") {
        said.push(url.search.slice(1));
        return new Response(null, { status: 204 });
      }
      if (url.pathname === "/note-icon.svg") return new Response(noteIcon, { headers: { "content-type": "image/svg+xml" } });
      if (url.pathname === "/note-icon-big.svg") return new Response(bigNoteIcon, { headers: { "content-type": "image/svg+xml" } });
      if (url.pathname === "/notes-worker.js") {
        return new Response(`addEventListener("install", () => skipWaiting()); addEventListener("activate", event => event.waitUntil(clients.claim()));
          const pages = () => clients.matchAll({ includeUncontrolled: true });
          const tell = text => pages().then(all => all.forEach(page => page.postMessage(text)));
          addEventListener("notificationclick", event => { event.notification.close(); event.waitUntil(tell("picked:" + (event.action || "body")).then(async () => {
            if (event.action === "yes") return;
            // S23's Later button asks for its page 3 s on, after Hush stopped listening for the pick's answer.
            if (event.action) await new Promise(done => setTimeout(done, 3000));
            // Engines order matchAll differently and the other tabs share this origin, so the worker picks its own page by path.
            const own = (await pages()).find(page => new URL(page.url).pathname === "/notes-worker");
            const shown = await own?.focus().catch(() => null);
            await tell("focused:" + !!shown?.focused);
          })) });
          addEventListener("notificationclose", event => event.waitUntil(Promise.all([tell("closed"), event.notification.tag === "later" && fetch("/said?closed")])));
          addEventListener("message", event => event.data === "later" && event.waitUntil(fetch("/later")
            .then(() => registration.showNotification("Still here", { body: "Posted after its tab closed", tag: "later" }))
            .then(() => "posted", () => "refused").then(outcome => fetch("/said?" + outcome))
            .then(() => registration.getNotifications({ tag: "later" })).then(list => fetch("/said?listed:" + list.length))));`, { headers: { "content-type": "text/javascript" } });
      }
      // WebKit fetches a tab's icon outside the page's network and past the test's host map, so the icons sit on the server's own address.
      const own = url.pathname.startsWith("/icons-") ? pages[url.pathname]?.replaceAll(`"/icon/`, `"http://127.0.0.1:${server.port}/icon/`) : pages[url.pathname];
      // WebKit draws no frame of a ?held page until release() answers its stylesheet.
      const held = url.searchParams.has("held") && own ? `${own}<link rel="stylesheet" href="/held">` : own;
      const names = url.searchParams.get("named")?.split(",");
      const body = names && held ? held + named(...names) : held;
      // A restore reads a page from the cache when it can, which skips the hold, so a kept page answers with a header that keeps it out.
      const kept = url.pathname.startsWith("/keep-");
      const page = () => body ? new Response(`<!doctype html>${body}`, { headers: { "content-type": "text/html", ...(kept ? { vary: "*" } : {}) } })
        : new Response("missing", { status: 404 });
      if (url.pathname === holdingPage) return new Promise<Response>(resolve => heldPages.push(() => resolve(page())));
      return keptHold && kept ? Bun.sleep(keptHold).then(page) : page();
    },
  });
  return { url: (path: string) => `http://127.0.0.1:${server.port}${path}`, holdKept: (ms: number) => { keptHold = ms }, holdPage: (path: string) => { holdingPage = path }, pagesHeld: () => heldPages.length, releasePages: () => { holdingPage = ""; for (const answer of heldPages.splice(0)) answer(); }, cacheControl: (path: string) => cache[path] ?? [], userAgents: (path: string) => agents[path] ?? [], hosts: (path: string) => hosts[path] ?? [], signedIn: (path: string) => signedIn[path] ?? 0, posts: () => [...posts], said: () => [...said], letLater: () => { later.resolve(); later = Promise.withResolvers<void>(); }, changeTodo: (change: Partial<typeof todoPage>) => { todoPage = { ...todoPage, ...change }; }, suggest: (query: string, terms: string[], hold = 0) => { suggestAnswers[query] = { terms, hold }; }, suggestAsks: () => suggestAsks.map(ask => ({ ...ask })), held: () => heldCount, release: () => { for (const answer of heldAnswers.splice(0)) answer(); }, holdIcons: () => { holdingIcons = true; }, iconsHeld: () => heldIcons.length, releaseIcons: () => { holdingIcons = false; for (const answer of heldIcons.splice(0)) answer(); }, holdReplaced: (loads = 1) => { holdingReplaced = loads; }, replacedHeld: () => heldReplaced.length, releaseReplaced: () => { for (const answer of heldReplaced.splice(0)) answer(); }, otherUrl: (path: string) => `http://127.0.0.1:${other.port}${path}`, otherAsks: (path: string) => otherAsks[path] ?? 0, dropUrl: (path: string) => `http://127.0.0.1:${drop.port}${path}`, dropAsks: (path: string) => dropAsks[path] ?? 0, stop: () => { for (const answer of [...heldAnswers.splice(0), ...heldIcons.splice(0), ...heldReplaced.splice(0), ...heldPages.splice(0)]) answer(); server.stop(true); other.stop(true); drop.stop(true); slow.closeAllConnections(); slow.close(); } };
}
