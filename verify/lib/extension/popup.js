// The title shows what reached the field, an x closes the popup from inside, a p asks for bookmarks, a c for clipboardWrite, and a w moves to a pop-up window.
const q = document.getElementById("q");
q.addEventListener("input", () => {
  document.title = q.value;
  if (q.value.endsWith("x")) window.close();
  if (q.value.endsWith("p")) chrome.permissions.request({ permissions: ["bookmarks"] });
  if (q.value.endsWith("c")) chrome.permissions.request({ permissions: ["clipboardWrite"] });
  if (q.value.endsWith("w")) chrome.windows.create({ url: "popup.html?out", type: "popup", width: 260, height: 140 }, () => window.close());
});
// The field takes focus a moment after the popup shows, so the title says when typed keys will reach it.
const ready = setInterval(() => {
  if (document.activeElement !== q) return;
  clearInterval(ready);
  if (document.title === "Popup") document.title = "Ready";
}, 10);
