// ⭐ + 💬 + 🗑 on every [data-item-id] of a hub page (Mike 28.11) — <script src="/_fb-note.js" defer></script>
// Saves to the Mac (GET/POST /_fb-note/<page>, the lead reads ~/.claude/fleet-board/notes/<page>.json =
// {item_id: {stars 0–5, comment, trash, ts}}). Offline: the change waits in localStorage and is sent when the Mac answers.
// Cards added later by the page's own JS get the widget too; a data-note-slot inside a card chooses where it sits;
// data-item-title names the card in the 🗑 bin (else its first heading/bold text).
// 🗑: the card hides, «🗑 Кошик (N)» at the bottom of the page lists it with «↩ повернути».
// window event 'fbnote' {id, stars, comment, trash, source: 'change'|'load'} — pages may re-render on it.
// window.fbnote.set(id, {stars?, comment?, trash?}) / .get(id) — the same as a tap, for a page's own gestures.
(() => {
  // one key per page whatever URL opened it (/_esp/x/ = /_esp/x/index.html = /_fb/esp/x/…) — the server maps them to one file too
  const PAGE = location.pathname.replace(/\/index\.html?$/i, "/").replace(/^\/_fb\/esp\//, "/_esp/"), API = "/_fb-note" + PAGE, QK = "fbn:q", CK = "fbn:c:" + PAGE;
  const ls = { get: (k, d) => { try { const v = localStorage.getItem(k); return v === null ? d : JSON.parse(v); } catch { return d; } },
               set: (k, v) => { try { localStorage.setItem(k, JSON.stringify(v)); } catch {} } };
  let notes = ls.get(CK, {});                  // last known server copy (shown while offline)
  const queue = () => ls.get(QK, []);
  const pending = id => queue().some(o => o.page === PAGE && o.id === id);
  const view = id => { const q = queue().filter(o => o.page === PAGE && o.id === id).pop(), n = q || notes[id] || {};
    return { stars: n.stars || 0, comment: n.comment || "", trash: !!n.trash }; };
  const emit = (id, source) => dispatchEvent(new CustomEvent("fbnote", { detail: { id, ...view(id), source } }));
  const esc = s => String(s).replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);

  const css = document.createElement("style");
  css.textContent = `.fbn{display:flex;flex-wrap:wrap;align-items:center;gap:0 2px;margin-top:8px;font:16px/1.35 system-ui,-apple-system,sans-serif}
.fbn button,.fbn-bin button{all:unset;box-sizing:border-box;cursor:pointer;min-width:44px;min-height:44px;display:inline-grid;place-items:center;border-radius:10px;font-size:24px;line-height:1;-webkit-tap-highlight-color:transparent}
.fbn button:focus-visible,.fbn-bin button:focus-visible{outline:2px solid #f5a524}
.fbn .s{color:#f5a524}.fbn .s.e{opacity:.45;filter:grayscale(.3)}.fbn .s:hover{transform:scale(1.15)}
.fbn .cm,.fbn .tr{font-size:22px;margin-left:2px;position:relative}.fbn .cm.has::after{content:"";position:absolute;top:7px;right:6px;width:8px;height:8px;border-radius:50%;background:#f5a524}
.fbn .st{font-size:16px;opacity:.75;margin-left:4px;min-width:1.2em}
.fbn .txt{flex-basis:100%;white-space:pre-wrap;font-size:16px;opacity:.85;padding:2px 2px 0;overflow-wrap:anywhere}
.fbn .ed{flex-basis:100%;display:none;gap:6px;flex-direction:column;margin-top:4px}.fbn.open .ed{display:flex}.fbn.open .txt{display:none}
.fbn textarea{font:inherit;font-size:16px;min-height:88px;padding:8px;border-radius:9px;border:1px solid #8886;background:transparent;color:inherit;resize:vertical;width:100%;box-sizing:border-box}
.fbn .row{display:flex;gap:8px;flex-wrap:wrap}
.fbn .ed button,.fbn-bin .rs{font-size:16px;min-height:44px;padding:0 18px;border:1px solid #8886}
[data-item-id].fbn-gone{display:none!important}
.fbn-bin{margin:24px 0 72px;border:1px dashed #8888;border-radius:12px;padding:0 12px;font:16px/1.4 system-ui,-apple-system,sans-serif}
.fbn-bin[hidden]{display:none}.fbn-bin summary{cursor:pointer;min-height:44px;display:flex;align-items:center;font-weight:600}
.fbn-bin li{display:flex;align-items:center;gap:10px;flex-wrap:wrap;padding:6px 0;border-top:1px solid #8883;list-style:none}
.fbn-bin ul{margin:0;padding:0 0 8px}.fbn-bin .nm{flex:1;min-width:12em;overflow-wrap:anywhere}.fbn-bin .why{display:block;opacity:.75}
@media (prefers-reduced-motion:reduce){.fbn .s:hover{transform:none}}`;
  document.head.appendChild(css);

  // 🗑 bin at the bottom of the page: every trashed item of this page, with its reason and «↩ повернути»
  const bin = document.createElement("details"); bin.className = "fbn-bin"; bin.hidden = true;
  bin.addEventListener("click", e => { const b = e.target.closest("button[data-restore]"); if (b) { e.preventDefault(); change(b.dataset.restore, { trash: false }); } });
  const titles = {};                           // id → card name (read before the widget adds its own text)
  function paintBin() {
    const ids = [...new Set([...Object.keys(notes), ...queue().filter(o => o.page === PAGE).map(o => o.id)])].filter(id => view(id).trash);
    bin.hidden = !ids.length;
    bin.innerHTML = `<summary>🗑 Кошик (${ids.length})</summary><ul>` + ids.map(id => { const n = view(id);
      return `<li><span class="nm">${esc(titles[id] || id)}${n.comment ? `<span class="why">${esc(n.comment)}</span>` : ""}</span>` +
        `<button class="rs" data-restore="${esc(id)}">↩ повернути</button></li>`; }).join("") + "</ul>";
    if (bin.parentNode !== document.body || bin.nextElementSibling?.matches?.(":not(script)")) document.body.appendChild(bin);
  }

  function paint(box) {
    const id = box.dataset.for, n = view(id), q = pending(id);
    box.querySelectorAll(".s").forEach((b, i) => { b.textContent = i < n.stars ? "★" : "☆"; b.classList.toggle("e", i >= n.stars); });
    box.querySelector(".cm").classList.toggle("has", !!n.comment);
    box.querySelector(".txt").textContent = n.comment || "";
    box._el?.classList.toggle("fbn-gone", n.trash);
    const st = box.querySelector(".st"); st.textContent = q ? "⏳" : box._err ? "⚠" : box._ok ? "✓" : "";
    st.title = q ? "чекає зв'язку з Mac — збережеться сам" : box._err || (box._ok ? "збережено на Mac" : "");
  }
  const paintAll = () => { document.querySelectorAll(".fbn").forEach(paint); paintBin(); };

  function change(id, patch) {
    const n = { ...view(id), ...patch };
    const q = queue().filter(o => !(o.page === PAGE && o.id === id));
    q.push({ page: PAGE, id, stars: n.stars, comment: n.comment, trash: n.trash, ts: new Date().toISOString() });
    ls.set(QK, q); paintAll(); emit(id, "change"); flush();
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
        // read the reply BEFORE dropping the op from the queue: view(id) never sees a gap with neither (🧩deals-ui 28.11)
        const box = document.querySelector(`.fbn[data-for="${CSS.escape(o.id)}"]`);
        let saved = null, err = "";
        try { if (r.ok) saved = await r.json(); else err = (await r.text()).slice(0, 120); } catch { break; }   // reply cut off: retry
        if (saved && o.page === PAGE) { notes = saved; ls.set(CK, notes); }
        ls.set(QK, queue().filter(x => !(x.page === o.page && x.id === o.id && x.ts === o.ts)));
        if (saved && box) { box._ok = true; box._err = ""; setTimeout(() => { box._ok = false; paint(box); }, 1500); }
        else if (!r.ok && box) box._err = "не збережено: " + err;   // 4xx never succeeds on retry
      }
    } finally { busy = false; paintAll(); }
  }

  function edit(box, id, mode) {               // one editor: 💬 comment, or 🗑 «чому прибрав?»
    const open = box.classList.contains("open") && box.dataset.mode === mode;
    box.classList.toggle("open", !open); box.dataset.mode = mode; if (open) return;
    const t = box.querySelector("textarea"), sv = box.querySelector(".sv");
    t.placeholder = mode === "trash" ? "Чому прибрав? (необов'язково)" : "Коментар для ліда…";
    sv.textContent = mode === "trash" ? "🗑 Прибрати" : "Зберегти";
    t.value = view(id).comment || ""; t.focus();
  }

  function mount(el) {
    const id = el.dataset.itemId; if (!id || el.querySelector(":scope .fbn")) return;
    titles[id] = el.dataset.itemTitle || (el.querySelector("h1,h2,h3,h4,.title,b,strong") || el).textContent.trim().replace(/\s+/g, " ").slice(0, 90);
    const box = document.createElement("div"); box.className = "fbn"; box.dataset.for = id; box._el = el;
    box.innerHTML = [1, 2, 3, 4, 5].map(i => `<button class="s" data-v="${i}" aria-label="${i} з 5"></button>`).join("") +
      `<button class="cm" aria-label="коментар">💬</button><button class="tr" aria-label="прибрати в кошик">🗑</button><span class="st"></span><div class="txt"></div>` +
      `<div class="ed"><textarea></textarea><div class="row"><button class="sv">Зберегти</button><button class="cn">Скасувати</button></div></div>`;
    // the card may be a link or have its own click handler: the widget's taps stay inside it
    box.addEventListener("click", e => {
      e.stopPropagation(); const b = e.target.closest("button"); if (!b) return; e.preventDefault();
      if (b.classList.contains("s")) { const v = +b.dataset.v; change(id, { stars: view(id).stars === v ? 0 : v }); }
      else if (b.classList.contains("cm")) edit(box, id, "comment");
      else if (b.classList.contains("tr")) edit(box, id, "trash");
      else if (b.classList.contains("cn")) box.classList.remove("open");
      else if (b.classList.contains("sv")) { const c = box.querySelector("textarea").value.trim();
        change(id, box.dataset.mode === "trash" ? { comment: c, trash: true } : { comment: c }); box.classList.remove("open"); }
    });
    box.addEventListener("keydown", e => { e.stopPropagation(); if (e.key === "Escape") box.classList.remove("open");
      if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) box.querySelector(".sv").click(); });
    (el.querySelector("[data-note-slot]") || el).appendChild(box);
    paint(box);
  }
  const scan = root => { if (root.matches?.("[data-item-id]")) mount(root); root.querySelectorAll?.("[data-item-id]").forEach(mount); };

  let loaded = false;
  async function load() {
    const old = JSON.parse(JSON.stringify(notes));
    try { const r = await fetch(API, { cache: "no-store" }); if (r.ok) { notes = await r.json(); ls.set(CK, notes); } } catch {}
    paintAll();
    // tell the page: the first load = every known item (its starting state); later loads = only what changed (another device)
    const ids = new Set([...Object.keys(old), ...Object.keys(notes), ...queue().filter(o => o.page === PAGE).map(o => o.id)]);
    ids.forEach(id => { if (!loaded || JSON.stringify(old[id]) !== JSON.stringify(notes[id])) emit(id, "load"); });
    loaded = true;
  }
  const start = () => {
    scan(document.body); paintBin();
    new MutationObserver(ms => ms.forEach(m => m.addedNodes.forEach(n => n.nodeType === 1 && scan(n)))).observe(document.body, { childList: true, subtree: true });
    load().then(flush);
  };
  // for pages with their own gestures (ali-deals swipe: → ⭐4, ← 🗑, «скасувати» = set the previous state back):
  // fbnote.set(id, {stars?, comment?, trash?}) → same path as a tap (queue → Mac, 'fbnote' event); fbnote.get(id) → current state
  window.fbnote = {
    get: id => view(String(id)),
    set(id, patch = {}) {
      id = String(id);
      const p = {}, bad = Object.keys(patch).filter(k => !["stars", "comment", "trash"].includes(k));
      if (bad.length) throw new TypeError("fbnote.set: unknown " + bad.join(", ") + " (stars | comment | trash)");
      if ("stars" in patch) { if (!Number.isInteger(patch.stars) || patch.stars < 0 || patch.stars > 5) throw new RangeError("fbnote.set: stars 0–5"); p.stars = patch.stars; }
      if ("comment" in patch) p.comment = String(patch.comment ?? "").trim();
      if ("trash" in patch) p.trash = !!patch.trash;
      change(id, p); return view(id);
    },
  };
  document.readyState === "loading" ? document.addEventListener("DOMContentLoaded", start) : start();
  addEventListener("online", flush); setInterval(flush, 20000);
  addEventListener("visibilitychange", () => { if (!document.hidden) load().then(flush); });   // another device rated meanwhile
})();
