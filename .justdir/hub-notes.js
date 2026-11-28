// ⭐ + 💬 on every [data-item-id] of a hub page (Mike 28.11) — <script src="/_fb-note.js" defer></script>
// Saves to the Mac (GET/POST /_fb-note/<page>, the lead reads ~/.claude/fleet-board/notes/<page>.json).
// Offline: the change waits in localStorage and is sent when the Mac answers again. Cards added later by the page's
// own JS get the widget too. Optional: put an element with data-note-slot inside a card to choose where it sits.
(() => {
  // one key per page whatever URL opened it (/_esp/x/ = /_esp/x/index.html = /_fb/esp/x/…) — the server maps them to one file too
  const PAGE = location.pathname.replace(/\/index\.html?$/i, "/").replace(/^\/_fb\/esp\//, "/_esp/"), API = "/_fb-note" + PAGE, QK = "fbn:q", CK = "fbn:c:" + PAGE;
  const ls = { get: (k, d) => { try { const v = localStorage.getItem(k); return v === null ? d : JSON.parse(v); } catch { return d; } },
               set: (k, v) => { try { localStorage.setItem(k, JSON.stringify(v)); } catch {} } };
  let notes = ls.get(CK, {});                  // last known server copy (shown while offline)
  const queue = () => ls.get(QK, []);
  const pending = id => queue().some(o => o.page === PAGE && o.id === id);
  const view = id => { const q = queue().filter(o => o.page === PAGE && o.id === id).pop(); return q || notes[id] || { stars: 0, comment: "" }; };

  const css = document.createElement("style");
  css.textContent = `.fbn{display:flex;flex-wrap:wrap;align-items:center;gap:0 2px;margin-top:8px;font:16px/1.35 system-ui,-apple-system,sans-serif}
.fbn button{all:unset;box-sizing:border-box;cursor:pointer;min-width:44px;min-height:44px;display:inline-grid;place-items:center;border-radius:10px;font-size:24px;line-height:1;-webkit-tap-highlight-color:transparent}
.fbn button:focus-visible{outline:2px solid #f5a524}
.fbn .s{color:#f5a524}.fbn .s.e{opacity:.45;filter:grayscale(.3)}.fbn .s:hover{transform:scale(1.15)}
.fbn .cm{font-size:22px;margin-left:2px;position:relative}.fbn .cm.has::after{content:"";position:absolute;top:7px;right:6px;width:8px;height:8px;border-radius:50%;background:#f5a524}
.fbn .st{font-size:16px;opacity:.75;margin-left:4px;min-width:1.2em}
.fbn .txt{flex-basis:100%;white-space:pre-wrap;font-size:16px;opacity:.85;padding:2px 2px 0;overflow-wrap:anywhere}
.fbn .ed{flex-basis:100%;display:none;gap:6px;flex-direction:column;margin-top:4px}.fbn.open .ed{display:flex}.fbn.open .txt{display:none}
.fbn textarea{font:inherit;font-size:16px;min-height:88px;padding:8px;border-radius:9px;border:1px solid #8886;background:transparent;color:inherit;resize:vertical;width:100%;box-sizing:border-box}
.fbn .ed button{font-size:16px;min-height:44px;padding:0 18px;border:1px solid #8886;align-self:flex-start}
@media (prefers-reduced-motion:reduce){.fbn .s:hover{transform:none}}`;
  document.head.appendChild(css);

  function paint(box) {
    const id = box.dataset.for, n = view(id), q = pending(id);
    box.querySelectorAll(".s").forEach((b, i) => { b.textContent = i < n.stars ? "★" : "☆"; b.classList.toggle("e", i >= n.stars); });
    box.querySelector(".cm").classList.toggle("has", !!n.comment);
    box.querySelector(".txt").textContent = n.comment || "";
    const st = box.querySelector(".st"); st.textContent = q ? "⏳" : box._err ? "⚠" : box._ok ? "✓" : "";
    st.title = q ? "чекає зв'язку з Mac — збережеться сам" : box._err || (box._ok ? "збережено на Mac" : "");
  }
  const paintAll = () => document.querySelectorAll(".fbn").forEach(paint);

  function change(id, patch) {
    const n = { ...view(id), ...patch };
    const q = queue().filter(o => !(o.page === PAGE && o.id === id));
    q.push({ page: PAGE, id, stars: n.stars, comment: n.comment, ts: new Date().toISOString() });
    ls.set(QK, q); paintAll(); flush();
  }

  let busy = false;
  async function flush() {
    if (busy) return; busy = true;
    try {
      for (let q = queue(); q.length; q = queue()) {
        const o = q[0];
        let r;
        try { r = await fetch("/_fb-note" + o.page, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(o) }); }
        catch { break; }                       // offline: keep the queue, retry later
        if (r.status >= 500) break;
        ls.set(QK, queue().filter(x => !(x.page === o.page && x.id === o.id && x.ts === o.ts)));
        const box = document.querySelector(`.fbn[data-for="${CSS.escape(o.id)}"]`);
        if (r.ok && o.page === PAGE) { notes = await r.json(); ls.set(CK, notes); if (box) { box._ok = true; box._err = ""; setTimeout(() => { box._ok = false; paint(box); }, 1500); } }
        else if (!r.ok && box) box._err = "не збережено: " + (await r.text()).slice(0, 120);   // 4xx never succeeds on retry
      }
    } finally { busy = false; paintAll(); }
  }

  function mount(el) {
    const id = el.dataset.itemId; if (!id || el.querySelector(":scope .fbn")) return;
    const box = document.createElement("div"); box.className = "fbn"; box.dataset.for = id;
    box.innerHTML = [1, 2, 3, 4, 5].map(i => `<button class="s" data-v="${i}" aria-label="${i} з 5"></button>`).join("") +
      `<button class="cm" aria-label="коментар">💬</button><span class="st"></span><div class="txt"></div>` +
      `<div class="ed"><textarea placeholder="Коментар для ліда…"></textarea><button class="sv">Зберегти</button></div>`;
    // the card may be a link or have its own click handler: the widget's taps stay inside it
    box.addEventListener("click", e => {
      e.stopPropagation(); const b = e.target.closest("button"); if (!b) return; e.preventDefault();
      if (b.classList.contains("s")) { const v = +b.dataset.v; change(id, { stars: view(id).stars === v ? 0 : v }); }
      else if (b.classList.contains("cm")) { box.classList.toggle("open"); if (box.classList.contains("open")) { const t = box.querySelector("textarea"); t.value = view(id).comment || ""; t.focus(); } }
      else if (b.classList.contains("sv")) { change(id, { comment: box.querySelector("textarea").value.trim() }); box.classList.remove("open"); }
    });
    box.addEventListener("keydown", e => { e.stopPropagation(); if (e.key === "Escape") box.classList.remove("open");
      if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) box.querySelector(".sv").click(); });
    (el.querySelector("[data-note-slot]") || el).appendChild(box);
    paint(box);
  }
  const scan = root => { if (root.matches?.("[data-item-id]")) mount(root); root.querySelectorAll?.("[data-item-id]").forEach(mount); };

  async function load() {
    try { const r = await fetch(API, { cache: "no-store" }); if (r.ok) { notes = await r.json(); ls.set(CK, notes); } } catch {}
    paintAll();
  }
  const start = () => {
    scan(document.body);
    new MutationObserver(ms => ms.forEach(m => m.addedNodes.forEach(n => n.nodeType === 1 && scan(n)))).observe(document.body, { childList: true, subtree: true });
    load().then(flush);
  };
  document.readyState === "loading" ? document.addEventListener("DOMContentLoaded", start) : start();
  addEventListener("online", flush); setInterval(flush, 20000);
  addEventListener("visibilitychange", () => { if (!document.hidden) load().then(flush); });   // another device rated meanwhile
})();
