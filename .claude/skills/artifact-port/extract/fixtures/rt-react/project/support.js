// A fake component runtime shaped like a concurrent React root: it re-reads its own
// page, resolves <dc-import name=X> by fetching the sibling ./X.part.html, then
// renders in work slices (a fixed iteration count each, yielding through a
// MessageChannel task) and touches the DOM only at the final commit. A delay-ms
// attribute adds a one-shot timer before the commit (a late mount).
(function () {
  const SLICES = 40;
  const SLICE_ITERATIONS = 200000;
  let sink = 0;
  const work = () => { for (let k = 0; k < SLICE_ITERATIONS; k += 1) sink = (sink * 31 + k) | 0; };
  const nextTask = () => new Promise((resolve) => {
    const channel = new MessageChannel();
    channel.port1.onmessage = () => resolve();
    channel.port2.postMessage(0);
  });
  const selfText = fetch(location.href).then((r) => r.text());
  const fill = (tpl, vars) => tpl.replace(/\{\{\s*(\w+)\s*\}\}/g, (_, key) => vars[key] ?? "");
  async function mount(el) {
    const page = await selfText;
    if (!page.includes("dc-import")) throw new Error("self re-read failed");
    const name = el.getAttribute("name");
    const response = await fetch(new URL(`${name}.part.html`, location.href));
    if (!response.ok) throw new Error(`no component ${name}`);
    const tpl = await response.text();
    const vars = {};
    for (const a of el.attributes) if (a.name.startsWith("init-")) vars[a.name.slice(5)] = a.value;
    for (let i = 0; i < SLICES; i += 1) { work(); await nextTask(); }
    const delay = Number(el.getAttribute("delay-ms") || 0);
    if (delay) await new Promise((resolve) => setTimeout(resolve, delay));
    const holder = document.createElement("div");
    holder.innerHTML = fill(tpl, vars);
    for (const cond of holder.querySelectorAll("sc-if")) {
      const m = cond.getAttribute("test").match(/^(\w+)=='(.*)'$/);
      if (m && vars[m[1]] === m[2]) cond.replaceWith(...cond.childNodes); else cond.remove();
    }
    holder.querySelector("[data-toggle]").addEventListener("click", () => { holder.querySelector("[data-panel]").hidden = false; });
    el.after(holder);
  }
  const start = () => {
    for (const el of document.querySelectorAll("dc-import")) mount(el).catch((e) => { document.title = `ERR ${e.message}`; });
  };
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start); else start();
})();
