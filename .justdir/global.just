# =============================================================================
# global.just — shared recipes available from anywhere via `just -g <recipe>`
# =============================================================================
#
# This file is symlinked from ~/.config/just/justfile — the path that
# `just --global-justfile` (alias `-g`) resolves to. After running
# `just install-global` from ~/dotfiles, `just -g <recipe>` works from
# any directory on the machine.
#
# CONVENTIONS (per ~/CLAUDE.md justfile visibility rules)
# ═══════════════════════════════════════════════════════
# Every recipe echoes progress to stderr — `→ doing X` before work,
# `OK`/`FAIL` after. Recipes that hit the network show the xh command
# inside a `━━━ xh ... ━━━` banner so it's copy-pasteable.
#
# ZSH SHORTCUTS (defined in zsh/.zshrc)
# ═════════════════════════════════════
#   jj   = grouped fzf chooser → echoes the chosen `just -g <recipe>`,
#          then runs it (prompts for args if the recipe takes any)
#   jd   = `just -g --dry-run` (print commands without running)
#   jv   = `just -g --verbose` (echo each shell command before running)
#   jq-  = `just -g --quiet`   (suppress recipe banners — `jq` is taken)
# =============================================================================

# Forward recipe args faithfully to wrappers (e.g. `proj`) as "$@" — preserves
# quoted/spaced args and empty positionals. (Only affects top-level $@ in recipe
# bodies; awk $1 and shell-function args are unaffected.)
set positional-arguments

# Topic files live next to this one. Absolute (~) because this file is read
# through the ~/.config/just/justfile symlink; `import?` so a machine without
# one of them still loads, and a second import of the same file is harmless.
import? '~/dotfiles/.justdir/lan.just'
import? '~/dotfiles/.justdir/mem.just'

# Browse every HTML report under ~/zettelkasten/claude_code and open one.
# Serves the whole tree once (dir listing = "see all"), fzf-picks one to open.
[group('reports')]
reports filter="":
    #!/usr/bin/env bash
    set -uo pipefail
    root="$HOME/zettelkasten/claude_code"
    [ -d "$root" ] || { echo "  FAIL: $root not found" >&2; exit 1; }
    echo "→ [1/3] picking a free port..." >&2
    PORT=""
    for P in 8899 8898 8897 8896 8895 8894; do
        lsof -nP -iTCP:$P -sTCP:LISTEN >/dev/null 2>&1 || { PORT=$P; break; }
    done
    [ -n "$PORT" ] || { echo "  FAIL: no free port 8894-8899" >&2; exit 1; }
    echo "→ [2/3] serving $root in tmux (session 'reports', port $PORT)..." >&2
    tmux has-session -t reports 2>/dev/null && tmux kill-session -t reports 2>/dev/null || true
    tmux new-session -d -s reports -c "$root" "python3 -m http.server $PORT --bind 0.0.0.0"
    ip=$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo 127.0.0.1)
    echo "  OK — index: http://$ip:$PORT/   (dir listing of ALL reports)" >&2
    echo "→ [3/3] pick a page to open (fzf)..." >&2
    rel=""
    if command -v fzf >/dev/null && command -v fd >/dev/null; then
        rel=$(fd -e html {{filter}} "$root" 2>/dev/null | sed "s#$root/##"               | fzf --prompt="report > " --height=70% --reverse                     --preview "echo http://$ip:$PORT/{}") || true
    fi
    if [ -n "$rel" ]; then
        url="http://$ip:$PORT/$rel"
    else
        url="http://$ip:$PORT/"
        echo "  (no pick — opening the index listing)" >&2
    fi
    echo "  → open $url" >&2
    echo "━━━ open '$url' ━━━" >&2
    open "$url" 2>/dev/null || echo "  (open failed — paste the URL in a browser)" >&2
    echo "  stop later: tmux kill-session -t reports" >&2

# bun ↔ justfile: this recipe body IS a TypeScript program run by bun (just runs
# shebang recipes in any language). THE hub for your notes tree — it regenerates the
# curated index (pin/rename/preview/search, via _hub.py if present) then serves the
# tree on fixed :8890 with LIVE-RELOAD. Native Bun.serve, 0 npm deps, survives a
# worktree. Replaces the old manual `python _hub.py; python -m http.server`.
#   jg hub        -> regenerate + serve ~/zettelkasten/claude_code on :8890
#   jg hub 8891   -> other port    ·    /_all = flat listing of every file
#   :8890 busy?   -> jg hub-fix    (frees the port + restarts)
[group('reports')]
hub port="8890" root="~/zettelkasten/claude_code":
    #!/usr/bin/env bun
    import { watch, existsSync } from "node:fs";
    import { readdir, stat, readFile, writeFile, rename } from "node:fs/promises";
    import { networkInterfaces } from "node:os";
    import { join, extname, relative } from "node:path";
    import { timingSafeEqual } from "node:crypto";

    const PORT = Number("{{port}}");
    const HOME = process.env.HOME!;
    const ROOT = "{{root}}".replace(/^~/, HOME);
    const lanIP = Object.values(networkInterfaces()).flat()
      .find(i => i && i.family === "IPv4" && !i.internal)?.address ?? "127.0.0.1";

    // 1) refresh the curated index.html (the rich pin/rename/preview hub) via its
    //    generator, if present — keeps the landing page current with new articles.
    const gen = join(ROOT, "_hub.py");
    if (existsSync(gen)) {
      console.error("→ regenerating index.html via _hub.py …");
      const r = Bun.spawnSync(["python3", gen], { cwd: ROOT, stderr: "inherit" });
      if (!r.success) console.error("  (_hub.py failed — serving the existing index.html)");
    }

    // "state" = only the hub state file changed (archive/tags/pins) — the index re-renders itself, pages don't reload
    // Mike 19.11 «чому ця сторінка так часто мигає»: a file page reloads only when ITS file changed (the fleet board loop
    // rewrites another page every 2 min); directory listings still reload on any change, since they list files.
    const RELOAD = `<script>(()=>{const me=decodeURIComponent(location.pathname).replace(/^\\//,"").replace(/\\/$|^$/,m=>m+"index.html");new EventSource("/__reload").onmessage=e=>{if(e.data==="change:"+me)location.reload()}})()</script>`;
    const RELOAD_ANY = `<script>new EventSource("/__reload").onmessage=e=>{if(e.data.startsWith("change"))location.reload()}</script>`;
    // every page links back to the hub index by LAN IP (Mike 16.10), so a link opened on the phone/another machine still works
    // LAN IP re-read per request: DHCP moves it (.15 → .182 → .85), a value cached at start went stale
    const curIP = () => Object.values(networkInterfaces()).flat().find(i => i && i.family === "IPv4" && !i.internal)?.address ?? "127.0.0.1";
    const HOME_LINK = () => `<a href="http://macbook.local:${PORT}/" title="hub" style="position:fixed;left:12px;bottom:12px;z-index:2147483647;background:#161b22;color:#58a6ff;border:1px solid #30363d;border-radius:18px;padding:5px 12px;font:600 13px system-ui,sans-serif;text-decoration:none;box-shadow:0 2px 8px #0006">🏠 Hub</a>`;
    const DARK = `<style>body{background:#0d1117;color:#c9d1d9;font:15px/1.6 system-ui,-apple-system,sans-serif;max-width:900px;margin:2rem auto;padding:0 1rem}a{color:#58a6ff;text-decoration:none}a:hover{text-decoration:underline}h1,h2,h3{border-bottom:1px solid #21262d;padding-bottom:.3em}pre{background:#161b22;border-radius:6px;padding:12px;overflow:auto}code{background:#161b22;border-radius:6px;padding:2px 5px}li{margin:.2em 0}.d{color:#8b949e;font-size:.85em}</style>`;
    const html = (s: string) => new Response(s, { headers: { "content-type": "text/html; charset=utf-8" } });

    // /_links ▶ ■ ↻: projects with a running `just -g proj …` (one action per project at a time)
    const ctlBusy = new Map<string, string>();
    // who may press them: this Mac, or a LAN browser that sends the deck's own token (Mike 22.11: he sits at the MacBook).
    // The page keeps it in localStorage (per port, unlike a cookie, which every service on macbook.local would receive).
    const isSelf = (ip: string) => /^(127\.|::1$|::ffff:127\.)/.test(ip) || ip.replace(/^::ffff:/, "") === curIP();
    const deckTok = async () => ((await readFile(join(HOME, ".hammerspoon/.env"), "utf8").catch(() => "")).match(/^DECK_TOKEN=([0-9a-f]{16,})\s*$/im) ?? [])[1] ?? "";
    const keyOk = async (req: Request) => { const a = Buffer.from(req.headers.get("x-hub-key") ?? ""), b = Buffer.from(await deckTok()); return b.length > 0 && a.length === b.length && timingSafeEqual(a, b); };
    const clients = new Set<ReadableStreamDefaultController>();
    const push = (ev: string) => { for (const c of clients) { try { c.enqueue(`data: ${ev}\n\n`); } catch {} } };
    // A new/edited article re-runs _hub.py (debounced) so the index lists it without a restart.
    let regenT: ReturnType<typeof setTimeout> | undefined;
    const regen = () => { clearTimeout(regenT); regenT = setTimeout(() => { if (existsSync(gen)) Bun.spawnSync(["python3", gen], { cwd: ROOT }); }, 800); };
    try {
      watch(ROOT, { recursive: true }, (_ev, f) => {
        const name = String(f ?? "");
        if (name.endsWith(STATE_NAME) || name.endsWith(".tmp")) return push("state");
        if (/\.html?$/i.test(name) && name !== "index.html") regen();
        push("change:" + name.split("\\").join("/"));
      });
    } catch {}
    // a new/edited page in ~/.claude/fleet-board shows up on / by itself (served at /_fb/…; same skips as _hub.py)
    try { watch(join(HOME, ".claude/fleet-board"), { recursive: true }, (_ev, f) => { if (/\.html$/i.test(String(f ?? "")) && !/\.body\.html$|\.bak|backup/i.test(String(f))) regen(); }); } catch {}

    // ── hub state: archive / manual tags / pins / renames, shared by every device ──
    // One JSON file under ROOT; mutated only through small ops (never a whole-state overwrite),
    // so a phone and a laptop can't clobber each other. LAN-only, paths must stay under ROOT.
    const STATE_NAME = "_hub_state.json";
    const STATE = join(ROOT, STATE_NAME);
    type HubState = { archived: string[]; tags: Record<string, string[]>; pins: string[]; renames: Record<string, string>; updated?: string };
    const emptyState = (): HubState => ({ archived: [], tags: {}, pins: [], renames: {} });
    async function readState(): Promise<HubState> {
      try { return { ...emptyState(), ...JSON.parse(await readFile(STATE, "utf8")) }; } catch { return emptyState(); }
    }
    let writing: Promise<unknown> = Promise.resolve();   // serialize read-modify-write
    const isLan = (ip: string) => /^(127\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|::1$|::ffff:(127|10|192\.168)\.|fe80:)/.test(ip);
    const okRel = (r: unknown): r is string => {
      if (typeof r !== "string" || !r || r.length > 400 || r.includes("\0") || r.startsWith("/") || !/\.html?$/i.test(r)) return false;
      const abs = join(ROOT, r);
      return abs.startsWith(ROOT + "/") && !r.split("/").includes("..");
    };
    const okTag = (t: unknown): t is string => typeof t === "string" && /^[\p{L}\p{N}_.:+-]{1,40}$/u.test(t);
    const bad = (m: string) => new Response(m, { status: 400 });
    async function applyOp(b: any): Promise<HubState | Response> {
      const st = await readState();
      const rels = (x: unknown) => Array.isArray(x) && x.length <= 500 && x.every(okRel) ? x as string[] : null;
      const setOf = (arr: string[], add: string[], on: boolean) => { const s = new Set(arr); add.forEach(r => on ? s.add(r) : s.delete(r)); return [...s]; };
      switch (b?.op) {
        case "archive": case "unarchive": {
          const r = rels(b.rels); if (!r) return bad("rels: array of relative .html paths under the hub root");
          st.archived = setOf(st.archived, r, b.op === "archive"); break; }
        case "pin": {
          if (!okRel(b.rel) || typeof b.on !== "boolean") return bad("pin: {rel, on}");
          st.pins = setOf(st.pins, [b.rel], b.on); break; }
        case "rename": {
          if (!okRel(b.rel) || !(b.name === null || (typeof b.name === "string" && b.name.length <= 200))) return bad("rename: {rel, name|null}");
          if (b.name) st.renames[b.rel] = b.name.trim(); else delete st.renames[b.rel]; break; }
        case "tags": {
          if (!okRel(b.rel) || !Array.isArray(b.tags) || b.tags.length > 20 || !b.tags.every(okTag)) return bad("tags: {rel, tags[] ≤20, [letters digits _ . : + -]}");
          if (b.tags.length) st.tags[b.rel] = [...new Set(b.tags as string[])]; else delete st.tags[b.rel]; break; }
        case "merge": {   // one-time migration of old per-browser pins/renames; never overwrites server values
          const p = rels(b.pins ?? []); if (!p) return bad("merge.pins");
          const rn = b.renames ?? {}; if (typeof rn !== "object" || Array.isArray(rn)) return bad("merge.renames");
          st.pins = setOf(st.pins, p, true);
          for (const [k, v] of Object.entries(rn)) if (okRel(k) && typeof v === "string" && v.length <= 200 && !st.renames[k]) st.renames[k] = v;
          break; }
        default: return bad("op must be archive|unarchive|pin|rename|tags|merge");
      }
      st.updated = new Date().toISOString();
      const tmp = STATE + ".tmp";
      await writeFile(tmp, JSON.stringify(st, null, 1));
      await rename(tmp, STATE);                          // atomic replace
      return st;
    }

    const esc = (t: string) => t.replace(/&/g, "&amp;").replace(/</g, "&lt;");
    function md(s: string): string {
      s = s.replace(/```(\w*)\n([\s\S]*?)```/g, (_, l, c) => `<pre><code>${esc(c)}</code></pre>`);
      s = s.replace(/^### (.*)$/gm, "<h3>$1</h3>").replace(/^## (.*)$/gm, "<h2>$1</h2>").replace(/^# (.*)$/gm, "<h1>$1</h1>");
      s = s.replace(/`([^`]+)`/g, (_, c) => `<code>${esc(c)}</code>`);
      s = s.replace(/\*\*([^*]+)\*\*/g, "<b>$1</b>");
      s = s.replace(/\[([^\]]+)\]\(([^)]+)\)/g, '<a href="$2">$1</a>');
      s = s.replace(/^[-*] (.*)$/gm, "<li>$1</li>").replace(/(<li>[\s\S]*?<\/li>)/g, "<ul>$1</ul>");
      return s.split(/\n\n+/).map(p => /^\s*<(h|ul|pre)/.test(p) ? p : `<p>${p}</p>`).join("\n");
    }

    async function walk(dir: string): Promise<string[]> {
      const out: string[] = [];
      let entries;
      try { entries = await readdir(dir, { withFileTypes: true }); } catch { return out; }
      for (const e of entries) {
        if (e.name.startsWith(".")) continue;
        const p = join(dir, e.name);
        if (e.isDirectory()) out.push(...await walk(p));
        else if (/\.(html?|md)$/i.test(e.name)) out.push(p);
      }
      return out;
    }

    // Flat listing of every html/md under a dir — the fallback for a folder with no
    // index.html, and the /_all "see everything" view (catches files not in the
    // curated hub yet).
    async function dirListing(dir: string): Promise<string> {
      const files = (await walk(dir)).sort();
      const items = files.map(f => `<li><a href="/${relative(ROOT, f)}">${relative(ROOT, f)}</a></li>`).join("\n");
      const label = relative(ROOT, dir) || "all files";
      return `<!doctype html><meta charset=utf-8><title>hub — ${label}</title>${DARK}${RELOAD_ANY}<h1>🗂️ ${label} <span class=d>${files.length} files · ${ROOT.replace(HOME, "~")}</span></h1><ul>${items}</ul>`;
    }

    console.error(`→ serving ${ROOT.replace(HOME, "~")} on 0.0.0.0:${PORT} (bun, live-reload)`);
    Bun.serve({
      port: PORT, hostname: "0.0.0.0", idleTimeout: 0,
      async fetch(req, server) {
        const p = new URL(req.url).pathname;
        if (p === "/_hub/state") {
          const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
          if (req.method === "GET") return json(await readState());
          if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
          const ip = server.requestIP(req)?.address ?? "";
          if (!isLan(ip)) return new Response("LAN only", { status: 403 });
          const body = await req.text();
          if (body.length > 65536) return new Response("too large", { status: 413 });
          let b; try { b = JSON.parse(body); } catch { return bad("invalid JSON"); }
          const job = writing.then(() => applyOp(b)); writing = job.catch(() => {});
          const res = await job;
          if (res instanceof Response) return res;
          console.error(`  state ← ${b.op} from ${ip}`);
          return json(res);
        }
        if (p === "/_fleet/prio") {   // Mike 18.11: «дозволь на html board міняти пріоритет» → card prio + w<N>/priorities.tsv
          const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
          const ip = server.requestIP(req)?.address ?? "";
          if (!isLan(ip)) return new Response("LAN only", { status: 403 });
          if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
          let w: unknown, id: unknown, prio: unknown;
          try { ({ w, id, prio } = JSON.parse(await req.text())); } catch { return bad("invalid JSON"); }
          if (typeof w !== "string" || !/^\d{1,3}$/.test(w) || typeof id !== "string" || !/^(PR|WIN)\d{1,6}$/.test(id) || typeof prio !== "number" || !Number.isInteger(prio) || prio < 0 || prio > 100) return bad("w: week, id: PR<n>|WIN<n>, prio: 0–100");
          const dir = join(HOME, ".claude/fleet-board", `w${w}`), tdir = join(dir, "tiki");
          let file = "", text = "";
          try { for (const f of await readdir(tdir)) if (f.endsWith(".md")) { const t = await readFile(join(tdir, f), "utf8"); if (t.startsWith(`---\nid: ${id}\n`)) { file = join(tdir, f); text = t; break; } } } catch {}
          if (!file) return new Response("no such card", { status: 404 });
          const title = (text.match(/^title: "?(.*?)"?$/m) ?? [])[1] ?? "";
          const pun = (title.match(/PUN-\d+/) ?? [""])[0];
          await writeFile(file, /^prio: \d+$/m.test(text) ? text.replace(/^prio: \d+$/m, `prio: ${prio}`) : text.replace(/^(id: .*)$/m, `$1\nprio: ${prio}`));
          const now = new Date(); const pad = (n: number) => String(n).padStart(2, "0");
          const at = `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())} ${pad(now.getHours())}:${pad(now.getMinutes())}`;
          if (pun) { const pf = join(dir, "priorities.tsv"); let old = ""; try { old = await readFile(pf, "utf8"); } catch {} await writeFile(pf, old + `${pun}\tprio ${prio}\tMike ${at}: змінив на борді\t${at}\n`); }
          const run = Bun.spawnSync(["python3", join(HOME, ".claude/fleet-board/bin/board-html.py"), w], { stderr: "pipe", stdout: "pipe" });
          console.error(`  fleet prio ← ${id} ${pun} = ${prio} from ${ip} (board exit ${run.exitCode})`);
          return json({ ok: true, id, pun, prio, at });
        }
        if (p === "/_fleet/read") {   // Mike 18.11: checkbox on a board card «прочитав картку / Visual plan» → w<N>/card-reads.tsv (gate for «план так»)
          const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
          const ip = server.requestIP(req)?.address ?? "";
          if (!isLan(ip)) return new Response("LAN only", { status: 403 });
          if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
          let w: unknown, id: unknown, kind: unknown;
          try { ({ w, id, kind } = JSON.parse(await req.text())); } catch { return bad("invalid JSON"); }
          if (typeof w !== "string" || !/^\d{1,3}$/.test(w) || typeof id !== "string" || !/^(PR|WIN)\d{1,6}$/.test(id) || (kind !== "card" && kind !== "vp")) return bad("w: week, id: PR<n>|WIN<n>, kind: card|vp");
          const dir = join(HOME, ".claude/fleet-board", `w${w}`);
          let title = "";
          try { for (const f of await readdir(join(dir, "tiki"))) if (f.endsWith(".md")) { const t = await readFile(join(dir, "tiki", f), "utf8"); if (t.startsWith(`---\nid: ${id}\n`)) { title = (t.match(/^title: "?(.*?)"?$/m) ?? [])[1] ?? ""; break; } } } catch {}
          if (!title) return new Response("no such card", { status: 404 });
          const pun = (title.match(/PUN-\d+/) ?? [""])[0];
          const now = new Date(); const pad = (n: number) => String(n).padStart(2, "0");
          const at = `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())} ${pad(now.getHours())}:${pad(now.getMinutes())}`;
          const f = join(dir, "card-reads.tsv"); let old = ""; try { old = await readFile(f, "utf8"); } catch {}
          await writeFile(f, old + `${pun}\t${id}\t${at}\t${kind}\n`);
          const run = Bun.spawnSync(["python3", join(HOME, ".claude/fleet-board/bin/board-html.py"), w], { stderr: "pipe", stdout: "pipe" });
          console.error(`  fleet read ← ${id} ${pun} ${kind} from ${ip} (board exit ${run.exitCode})`);
          return json({ ok: true, id, pun, kind, at });
        }
        if (p === "/_fleet/reply") {   // fleet web board «Відповісти» → the tiki card's `reply` field (W<N>:11 relays it)
          const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
          const ip = server.requestIP(req)?.address ?? "";
          if (!isLan(ip)) return new Response("LAN only", { status: 403 });
          let w: unknown, id: unknown, reply: unknown;
          if (req.method === "GET") { const q = new URL(req.url).searchParams; w = q.get("w"); id = q.get("id"); }
          else if (req.method === "POST") {
            const body = await req.text(); if (body.length > 4096) return new Response("too large", { status: 413 });
            try { ({ w, id, reply } = JSON.parse(body)); } catch { return bad("invalid JSON"); }
          } else return new Response("method not allowed", { status: 405 });
          if (typeof w !== "string" || !/^\d{1,3}$/.test(w) || typeof id !== "string" || !/^(PR|WIN)\d{1,6}$/.test(id)) return bad("w: week number, id: PR<n>|WIN<n>");
          const dir = join(HOME, ".claude/fleet-board", `w${w}`, "tiki");
          let card = "";
          try { for (const f of await readdir(dir)) if (f.endsWith(".md")) { const t = await readFile(join(dir, f), "utf8"); if (t.startsWith(`---\nid: ${id}\n`)) { card = t; break; } } } catch {}
          if (!card) return new Response("no such card", { status: 404 });
          const field = (k: string) => (card.match(new RegExp(`^${k}: "?(.*?)"?$`, "m")) ?? [])[1] ?? "";
          if (req.method === "GET") return json({ id, reply: field("reply"), reply_done: field("reply_done") });
          // one line, no quotes/backslashes: the value sits inside tiki's "…" query string (args list, no shell)
          const r = typeof reply === "string" ? reply.replace(/[\u0000-\u001f\u007f\\]/g, " ").replace(/"/g, "'").trim() : "";
          if (!r || r.length > 300) return bad("reply: 1–300 chars");
          const run = Bun.spawnSync(["tiki", "exec", `update where id = "${id}" set reply="${r}"`], { cwd: dir, stderr: "pipe", stdout: "pipe" });
          console.error(`  fleet reply ← ${id} from ${ip}: ${r.slice(0, 80)} (tiki exit ${run.exitCode})`);
          if (!run.success) return new Response("tiki failed: " + run.stderr.toString().slice(0, 300), { status: 500 });
          return json({ ok: true, id, reply: r });
        }
        // ── /_hs: Hammerspoon + memory dashboard (page: .justdir/hub-hs.html). Reads from anyone on the LAN;
        //    anything that changes the Mac (run, toggle, kill) only from the Mac itself.
        if (p === "/_hs" || p.startsWith("/_hs/")) {
          const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
          const ip = server.requestIP(req)?.address ?? "";
          if (!isLan(ip)) return new Response("LAN only", { status: 403 });
          const self = /^(127\.|::1$|::ffff:127\.)/.test(ip) || ip.replace(/^::ffff:/, "") === curIP();
          // hs CLI: never killed, never a `timeout` (crashes HS) — only its own -t; args go in base64, no quoting games
          const hsc = async (lua: string) => {
            const r = Bun.spawn(["/opt/homebrew/bin/hs", "-q", "-t", "8", "-c", lua], { stdout: "pipe", stderr: "pipe" });
            const out = await new Response(r.stdout).text(); await r.exited; return out.trim();
          };
          const b64 = (o: unknown) => Buffer.from(JSON.stringify(o)).toString("base64");
          if (p === "/_hs") return html(await readFile(join(HOME, "dotfiles/.justdir/hub-hs.html"), "utf8") + HOME_LINK());
          if (p === "/_hs/mem") {
            const r = Bun.spawnSync(["/usr/bin/python3", "-I", join(HOME, ".hammerspoon/bin/topmem.py"), "--all"], { stdout: "pipe", stderr: "pipe" });
            return new Response(r.stdout, { headers: { "content-type": "application/json", "cache-control": "no-store" } });
          }
          if (p === "/_hs/state") {
            const out = await hsc(`local s,g,po=require("modules.system"),require("modules.guard"),require("modules.pomodoro")
              local pal=require("modules.palette") if #pal.entries==0 then pal.parse() end
              local e={} for _,x in ipairs(pal.entries) do e[#e+1]={title=x.title,chord=x.chord,category=x.category,kind=x.kind,detail=x.detail,source=x.source,fav=x.fav,params=x.params and true or nil,mods=x.mods,key=x.key} end
              return hs.json.encode({caffeine=hs.caffeinate.get("displayIdle"),pinch=s.isPinchZoomBlocked(),scroll=s.getScrollMultiplier(),
                guard=g.enabled,pomodoro=po.state,pomoTitle=po.getTitle() or "",dark=hs.host.interfaceStyle()=="Dark",
                hotkeys=#hs.hotkey.getHotkeys(),entries=e})`);
            try { return json({ ...JSON.parse(out), self }); } catch { return json({ error: "hs did not answer: " + out.slice(0, 200), self }, 502); }
          }
          if (p === "/_hs/live") {
            const out = await hsc(`local o={screens={},wins={},errors={}}
              for _,s in ipairs(hs.screen.allScreens()) do local f=s:fullFrame() o.screens[#o.screens+1]={name=s:name(),x=f.x,y=f.y,w=f.w,h=f.h,main=(s==hs.screen.mainScreen())} end
              local fw=hs.window.focusedWindow() local fid=fw and fw:id() or -1
              for _,w in ipairs(hs.window.orderedWindows()) do local f=w:frame() local a=w:application()
                o.wins[#o.wins+1]={id=w:id(),app=a and a:name() or "?",title=w:title() or "",x=f.x,y=f.y,w=f.w,h=f.h,focused=(w:id()==fid)} end
              local d=hs.audiodevice.defaultOutputDevice()
              if d then o.audio={name=d:name(),vol=math.floor((d:outputVolume() or 0)+0.5),mute=d:outputMuted()} end
              local b=hs.brightness.get() if b and b==b then o.bright=b end
              o.wifi=hs.wifi.currentNetwork()
              local errs={} for l in (hs.console.getConsole() or ""):gmatch("[^\\n]+") do if l:find("rror") or l:find("traceback") then errs[#errs+1]=l:sub(1,240) end end
              for i=math.max(1,#errs-11),#errs do o.errors[#o.errors+1]=errs[i] end
              return hs.json.encode(o)`);
            let hsd: any = {}; try { hsd = JSON.parse(out); } catch { hsd = { error: "hs: " + out.slice(0, 120) }; }
            // window titles / console lines can carry mail subjects, paths, tokens: only the Mac itself sees them
            if (!self) { for (const w of hsd.wins ?? []) w.title = ""; hsd.errors = []; }
            const sh = (...a: string[]) => Bun.spawnSync(a, { stdout: "pipe", stderr: "pipe" }).stdout.toString().trim();
            const load = sh("sysctl", "-n", "vm.loadavg").replace(/[{}]/g, "").trim().split(/\s+/).map(Number);
            const boot = Number((sh("sysctl", "-n", "kern.boottime").match(/sec = (\d+)/) ?? [])[1] ?? 0);
            const df = sh("df", "-k", "/System/Volumes/Data").split("\n")[1]?.split(/\s+/) ?? [];
            // stallprof: "HH:MM:SS slow <what> <file:line> N ms" / "HH:MM:SS HS stall N ms …" — last 3000 lines, grouped by site
            const slow: Record<string, { n: number; max: number; sum: number; last: string }> = {}; let stalls = 0, stallMax = 0;
            try {
              const lines = (await readFile(join(HOME, "Library/Logs/deck-slow.log"), "utf8")).trimEnd().split("\n").slice(-3000);
              for (const l of lines) {
                let m = l.match(/^(\S+) slow (\S+) (\S+) (\d+) ms/);
                if (m) { const k = `${m[3]} · ${m[2]}`.replace(/^.*\/(extensions\/hs\/)/, "$1"); const e = (slow[k] ??= { n: 0, max: 0, sum: 0, last: "" }); e.n++; e.sum += +m[4]; e.max = Math.max(e.max, +m[4]); e.last = m[1]; continue; }
                m = l.match(/HS stall (\d+) ms/); if (m) { stalls++; stallMax = Math.max(stallMax, +m[1]); }
              }
            } catch {}
            const top = Object.entries(slow).map(([site, v]) => ({ site, ...v })).sort((a, b) => b.sum - a.sum).slice(0, 12);
            return json({ ...hsd, load, uptime: boot ? Math.floor(Date.now() / 1000) - boot : 0, disk: { freeKB: +df[3] || 0, totalKB: +df[1] || 0 }, ip: curIP(), slow: top, stalls, stallMax });
          }
          if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
          if (!self) return json({ error: "керувати можна лише з цього Mac (з телефона — тільки перегляд)" }, 403);
          const body = await req.text(); if (body.length > 4096) return new Response("too large", { status: 413 });
          let q: any; try { q = JSON.parse(body); } catch { return bad("invalid JSON"); }
          if (p === "/_hs/run") {
            if (typeof q.title !== "string" || typeof q.source !== "string") return bad("title + source");
            console.error(`  hs run ← ${q.title} (${q.source})`);
            // same paths as the palette's own run(): replay a chord, an action, a just recipe, or a module function
            return json({ result: await hsc(`local q=hs.json.decode(hs.base64.decode("${b64(q)}"))
              local p=require("modules.palette") if #p.entries==0 then p.parse() end
              for _,e in ipairs(p.entries) do if e.title==q.title and e.source==q.source then
                if e.kind=="just" and e.params then return "needs-args" end
                hs.timer.doAfter(0.05,function() local ok,err=pcall(function()
                  if e.kind=="just" then p.runRecipe(e,"")
                  elseif e.kind=="action" then p._actions[e.source]()
                  elseif e.kind=="key" then hs.eventtap.keyStroke(e.mods,e.key,0)
                  else require("modules."..e.module)[e.fn]() end end)
                  if not ok then hs.alert.show("hub: "..tostring(err),3) end end)
                return "ok" end end return "not-found"`) });
          }
          if (p === "/_hs/toggle") {
            const lua: Record<string, string> = {
              caffeine: `return tostring(hs.caffeinate.toggle("displayIdle"))`,
              pinch: `require("modules.system").togglePinchZoom() return "ok"`,
              guard: `require("modules.guard").toggle() return "ok"`,
              pomodoro: `require("modules.pomodoro").toggle() return "ok"`,
              dark: `require("modules.system").toggleDarkMode() return "ok"`,
              scroll: `require("modules.system").setScrollMultiplier(${Number(q.value) || 1}, true) return "ok"`,
              volume: `local d=hs.audiodevice.defaultOutputDevice() if d then d:setOutputVolume(${Math.round(Number(q.value))}) end return "ok"`,
              mute: `local d=hs.audiodevice.defaultOutputDevice() if d then d:setOutputMuted(not d:outputMuted()) end return "ok"`,
              brightness: `hs.brightness.set(${Math.round(Number(q.value))}) return "ok"`,
            };
            if (!lua[q.what]) return bad("what: " + Object.keys(lua).join("|"));
            if (q.what === "scroll" && !(Number(q.value) >= 0.25 && Number(q.value) <= 5)) return bad("value 0.25–5");
            if ((q.what === "volume" || q.what === "brightness") && !(Number(q.value) >= 0 && Number(q.value) <= 100)) return bad("value 0–100");
            console.error(`  hs toggle ← ${q.what} ${q.value ?? ""}`);
            return json({ result: await hsc(lua[q.what]) });
          }
          if (p === "/_hs/focus") {
            const id = Number(q.id); if (!Number.isInteger(id)) return bad("id");
            return json({ result: await hsc(`local w=hs.window.get(${id}) if not w then return "gone" end w:unminimize() w:focus() return "ok"`) });
          }
          if (p === "/_hs/kill") {
            const pid = Number(q.pid);
            if (!Number.isInteger(pid) || pid < 2) return bad("pid");
            const ps = Bun.spawnSync(["ps", "-o", "user=,comm=", "-p", String(pid)]).stdout.toString().trim();
            const [user, ...rest] = ps.split(/\s+/); const comm = rest.join(" ");
            if (!ps) return json({ error: "no such process" }, 404);
            if (user !== process.env.USER) return json({ error: `${comm}: чужий процес (${user})` }, 403);
            // HS dies → CFMessagePort crash; the hub → this page; WindowServer/loginwindow → logout
            if (/Hammerspoon|WindowServer|loginwindow|launchd/.test(comm) || pid === process.pid) return json({ error: `${comm}: не вбиваю` }, 403);
            console.error(`  hs kill ← ${pid} ${comm}`);
            try { process.kill(pid, "SIGTERM"); return json({ ok: true, pid, comm }); } catch (e) { return json({ error: String(e) }, 500); }
          }
          return new Response("not found", { status: 404 });
        }
        // ── /_links: one page with every link Mike has (Mike 18.11). Data = .justdir/hub-links.yaml + projctl registry.conf;
        //    ●/○ = a TCP connect to the port (or the path exists) done HERE, not in the browser. LAN only, no secrets in it.
        //    /_esp/… = the esp briefs/reports in ~/.claude/fleet-board/esp (.md rendered, .html/images as they are).
        // POST /_links/ctl {id, action}: `just -g proj up|down|restart <id>` from a card (Mike 22.11). From this Mac or with the
        // key (X-Hub-Key), only names in registry.conf; Host + Origin checked so another site open in the browser can't press the button.
        if (p === "/_links/ctl") {
          const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
          const ip = server.requestIP(req)?.address ?? "", u = new URL(req.url);
          if (!isLan(ip) || !(isSelf(ip) || await keyOk(req))) return json({ error: "потрібен ключ: відкрий /_links#k=… ще раз" }, 403);
          if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
          if (!["macbook.local", "localhost", "127.0.0.1", curIP()].includes(u.hostname) || req.headers.get("origin") !== u.origin) return json({ error: "чужий Host або Origin" }, 403);
          const body = await req.text(); if (body.length > 1024) return new Response("too large", { status: 413 });
          let q: any; try { q = JSON.parse(body); } catch { return bad("invalid JSON"); }
          const id = q?.id, act = q?.action;
          if (!["up", "down", "restart"].includes(act)) return bad("action: up|down|restart");
          const names = (await readFile(join(HOME, "code/projctl/registry.conf"), "utf8")).split("\n").filter(l => l.trim() && !l.startsWith("#")).map(l => l.split("|")[0].trim());
          if (typeof id !== "string" || !names.includes(id)) return json({ error: "немає в registry.conf" }, 404);
          if (id === "hub") return json({ error: "hub не зупиняє сам себе: just -g proj restart hub" }, 409);
          if (ctlBusy.has(id)) return json({ error: `уже виконується: ${ctlBusy.get(id)}` }, 409);
          ctlBusy.set(id, act);
          try {
            console.error(`━━━ just ━━━  just -g proj ${act} ${id}   ← ${ip}`);
            // output to a file, not a pipe: a service the recipe leaves behind would keep a pipe open forever
            const log = join(HOME, `Library/Logs/hub-proj-${id}.log`);
            const r = Bun.spawn(["sh", "-c", `exec just -g proj "$1" "$2" >"$3" 2>&1 </dev/null`, "sh", act, id, log], { timeout: 180000 });
            const code = await r.exited;
            const out = (await readFile(log, "utf8").catch(() => "")).replace(/\x1b\[[0-9;]*m/g, "").slice(-4000);
            console.error(`  ${code === 0 ? "OK" : "FAIL"} (${act} ${id}, exit ${code})`);
            return json({ ok: code === 0, code, out });
          } catch (e) { return json({ ok: false, error: String(e) }, 500);
          } finally { ctlBusy.delete(id); }
        }
        // GET /_links/phone[/next/] → the phone app (:8072). The app keeps its token per address, so a plain link to macbook.local opens
        // «невірний токен» (Mike 22.11). On this Mac the redirect carries #token (a fragment: never sent to a server, not in
        // /_links/data); any other device gets the plain address.
        if (p === "/_links/phone" || p === "/_links/phone/next/") {
          const ip = server.requestIP(req)?.address ?? "", h = new URL(req.url).hostname;
          if (!isLan(ip)) return new Response("LAN only", { status: 403 });
          const tok = isSelf(ip) && ["macbook.local", "localhost", "127.0.0.1", curIP()].includes(h) ? await deckTok() : "";
          return new Response(null, { status: 302, headers: { location: `https://macbook.local:8072/${p.endsWith("/next/") ? "next/" : ""}${tok ? "#token=" + tok : ""}`, "cache-control": "no-store" } });
        }
        // ── /_fb-note/<page path>: ⭐ + 💬 per item (data-item-id) on any of our pages, for the lead to read (Mike 28.11).
        //    One JSON per page in ~/.claude/fleet-board/notes/<page>.json = {item_id: {stars 0–5, comment, trash, ts}}; the same page
        //    opened as /_esp/x/, /_fb/esp/x/index.html shares one file. LAN only, ≤64 KB per POST, atomic temp+rename,
        //    newer ts wins (an offline queue replayed late never overwrites a fresher note). /_fb-note.js = the widget.
        if (p === "/_fb-note.js") return new Response(Bun.file(join(HOME, "dotfiles/.justdir/hub-notes.js")), { headers: { "content-type": "text/javascript; charset=utf-8", "cache-control": "no-cache" } });
        if (p.startsWith("/_fb-note/")) {
          const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
          const ip = server.requestIP(req)?.address ?? "";
          if (!isLan(ip)) return new Response("LAN only", { status: 403 });
          let k = decodeURIComponent(p.slice("/_fb-note/".length)).replace(/^\/+/, "");
          k = k.startsWith("_esp/") ? "esp/" + k.slice(5) : k.startsWith("_fb/") ? k.slice(4) : "zk/" + k;   // zk = zettelkasten pages
          if (k.endsWith("/")) k += "index.html"; else if (!/\.html?$/i.test(k)) k += "/index.html";
          const seg = /^[\p{L}\p{N}_.@+ -]+$/u;
          if (k.length > 300 || !k.split("/").every(s => seg.test(s) && s !== "." && s !== "..")) return bad("page path");
          const NOTES = join(HOME, ".claude/fleet-board/notes"), file = join(NOTES, k + ".json");
          if (!file.startsWith(NOTES + "/")) return new Response("forbidden", { status: 403 });
          const load = async (): Promise<Record<string, any>> => { try { return JSON.parse(await readFile(file, "utf8")); } catch { return {}; } };
          if (req.method === "GET") return json(await load());
          if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
          const body = await req.text(); if (body.length > 65536) return new Response("too large", { status: 413 });
          let b: any; try { b = JSON.parse(body); } catch { return bad("invalid JSON"); }
          const id = b?.id, stars = b?.stars ?? 0, comment = b?.comment ?? "", trash = b?.trash ?? false, ts = typeof b?.ts === "string" && !isNaN(Date.parse(b.ts)) ? b.ts : new Date().toISOString();
          if (typeof id !== "string" || !/^[\p{L}\p{N}_.:@#\/+-]{1,160}$/u.test(id)) return bad("id: 1–160 chars [letters digits _ . : @ # / + -]");
          if (!Number.isInteger(stars) || stars < 0 || stars > 5) return bad("stars: 0–5");
          if (typeof comment !== "string" || comment.length > 8000) return bad("comment: ≤8000 chars");
          if (typeof trash !== "boolean") return bad("trash: true|false");   // 🗑 Mike 28.11: «деякі товари кидати в мусорку»
          const job = writing.then(async () => {
            const all = await load();
            if (all[id] && Date.parse(all[id].ts) > Date.parse(ts)) return all;   // a fresher note already there
            if (!stars && !comment.trim() && !trash) delete all[id]; else all[id] = { stars, comment: comment.trim(), trash, ts };
            await Bun.write(file + ".tmp", JSON.stringify(all, null, 1));   // Bun.write creates the folders
            await rename(file + ".tmp", file);
            return all;
          });
          writing = job.catch(() => {});
          const all = await job;
          console.error(`  note ← ${k} ${id} ★${stars}${comment ? " 💬" : ""}${trash ? " 🗑" : ""} from ${ip}`);
          return json(all);
        }
        // ── /_fb/…: the pages we make in ~/.claude/fleet-board, read-only, LAN only, never outside that folder (Mike 28.11:
        //    «усі html, що створюємо, мають відображатися там»; _hub.py lists them on /). Pages + their images/css/js only —
        //    no .md/.json/.tsv (cards, state, logs).
        if (p === "/_fb" || p.startsWith("/_fb/")) {
          if (!isLan(server.requestIP(req)?.address ?? "")) return new Response("LAN only", { status: 403 });
          const FBD = join(HOME, ".claude/fleet-board"), r = decodeURIComponent(p.slice(4)).replace(/^\/+/, ""), f = join(FBD, r);
          if (!f.startsWith(FBD + "/") || r.split("/").includes("..")) return new Response("forbidden", { status: 403 });
          let fst; try { fst = await stat(f); } catch { return new Response("not found", { status: 404 }); }
          const target = fst.isDirectory() ? join(f, "index.html") : f, e = extname(target).toLowerCase();
          if (e === ".html") { try { return html(await readFile(target, "utf8") + HOME_LINK()); } catch { return new Response("not found", { status: 404 }); } }
          if ([".png", ".jpg", ".jpeg", ".webp", ".svg", ".gif", ".css", ".js"].includes(e)) return new Response(Bun.file(target));
          return new Response("not found", { status: 404 });
        }
        if (p === "/_links" || p === "/_links/data" || p === "/_esp" || p.startsWith("/_esp/")) {
          const ip = server.requestIP(req)?.address ?? "";
          if (!isLan(ip)) return new Response("LAN only", { status: 403 });
          if (p === "/_links") return html(await readFile(join(HOME, "dotfiles/.justdir/hub-links.html"), "utf8"));
          if (p === "/_links/data") {
            // links by name, not IP: the Mac's IP changes (Mike 18.11)
            const h0 = new URL(req.url).hostname, IP = /^(127\.|localhost$|\d+\.\d+\.\d+\.\d+$)/.test(h0) ? "macbook.local" : h0, now = new Date(), jan = new Date(now.getFullYear(), 0, 1);
            const fm = new Date(now.getFullYear(), 0, 1 + (8 - jan.getDay()) % 7);   // W1 = week of the first Monday (not ISO)
            const W = Math.floor((+now - +fm) / 864e5 / 7) + 1;
            const fill = (s: unknown) => String(s ?? "").replaceAll("{HUB}", `http://${IP}:${PORT}`).replaceAll("{IP}", IP).replaceAll("{W}", String(W));
            let cfg: any = {};
            try { cfg = Bun.YAML.parse(await readFile(join(HOME, "dotfiles/.justdir/hub-links.yaml"), "utf8")) ?? {}; } catch (e) { cfg = { error: "hub-links.yaml: " + String(e).slice(0, 200) }; }
            const projects: any[] = (cfg.projects ?? []).map((x: any) => ({ ...x }));
            const tmuxOf: Record<string, string> = {};
            const tmuxLive = new Set(Bun.spawnSync(["tmux", "ls", "-F", "#S"], { stdout: "pipe", stderr: "ignore" }).stdout.toString().split("\n"));
            try {   // registry projects missing from the yaml show up by themselves
              for (const l of (await readFile(join(HOME, "code/projctl/registry.conf"), "utf8")).split("\n")) {
                if (!l.trim() || l.startsWith("#")) continue;
                const [name, , sess = "", port = "", , on] = l.split("|").map(s => s.trim());
                tmuxOf[name] = sess;
                const ports = port.split(/\s+/).filter(Boolean), known = projects.find(x => x.id === name);
                if (known) { known.reg = true; known.check ??= ports[0] ? Number(ports[0]) : undefined; continue; }
                projects.push({ id: name, reg: true, name, icon: "▫️", group: "projctl", about: "з registry.conf" + (on === "0" ? " · вручну" : ""),
                  url: ports[0] ? `http://{IP}:${ports[0]}/` : "", check: ports[0] ? Number(ports[0]) : undefined,
                  links: ports.slice(1).map(q => [`:${q}`, `http://{IP}:${q}/`]) });
              }
            } catch {}
            const alive = (c: unknown): Promise<boolean | null> => typeof c === "number"
              ? new Promise(res => {
                  const done = (v: boolean) => { clearTimeout(t); res(v); }, t = setTimeout(() => res(false), 700);
                  Bun.connect({ hostname: "127.0.0.1", port: c, socket: { open(s) { s.end(); done(true); }, connectError() { done(false); }, data() {} } }).catch(() => done(false));
                })
              : Promise.resolve(typeof c === "string" ? existsSync(c.replace(/^~/, HOME)) : null);
            // 127.0.0.1 links (the board simulator) only make sense on the Mac itself; a dead card's own ports are greyed (off),
            // links to the hub / files stay clickable (Mike 18.11: «я натискаю на неіснуючі посилання»)
            const self = isSelf(ip), ctl = self || await keyOk(req);
            const host = (u: string) => { try { return new URL(u); } catch { return null; } };
            const local = (u: string) => /^(127\.0\.0\.1|localhost)$/.test(host(u)?.hostname ?? "");
            const probes = new Map<number, Promise<boolean | null>>();   // one TCP probe per port per request
            const off = async (u: string) => { const h = host(u); if (!h || ![IP, curIP(), "macbook.local", "127.0.0.1", "localhost"].includes(h.hostname)) return false;
              const port = Number(h.port || (h.protocol === "https:" ? 443 : 80)); if (port === PORT) return false;
              if (!probes.has(port)) probes.set(port, alive(port)); return !(await probes.get(port)); };
            const phone = (s: string) => self ? s.replace(/^https:\/\/[^/]+:8072\/(next\/)?$/, (_, n) => "/_links/phone" + (n ? "/next/" : "")) : s;
            const out = await Promise.all(projects.map(async x => { const sess = !!tmuxOf[x.id] && tmuxLive.has(tmuxOf[x.id]);
              const up = x.reg && x.check === undefined ? sess : await alive(x.check), url = fill(x.url);   // no port → its tmux session
              const links = (x.links ?? []).map((l: any) => ({ t: fill(l[0]), u: fill(l[1]) })).filter((l: any) => self || !local(l.u));
              return { id: String(x.id ?? x.name), name: fill(x.name), icon: x.icon ?? "", group: x.group ?? "projctl",
                about: fill(x.about), url: phone(url), off: await off(url), up, reg: !!x.reg, sess, busy: ctlBusy.get(x.id) ?? null, port: typeof x.check === "number" ? x.check : null,
                links: await Promise.all(links.map(async (l: any) => ({ ...l, u: phone(l.u), off: await off(l.u) }))) }; }));
            return new Response(JSON.stringify({ groups: cfg.groups ?? [], projects: out, self, ctl, ip: IP, week: W, error: cfg.error }),
              { headers: { "content-type": "application/json", "cache-control": "no-store" } });
          }
          const ESP = join(HOME, ".claude/fleet-board/esp"), r = decodeURIComponent(p.slice(5)).replace(/^\/+/, ""), f = join(ESP, r);
          if ((f !== ESP && !f.startsWith(ESP + "/")) || r.split("/").includes("..")) return new Response("forbidden", { status: 403 });
          let fst; try { fst = await stat(f); } catch { return new Response("not found", { status: 404 }); }
          if (fst.isDirectory()) {
            if (existsSync(join(f, "index.html"))) return html(await readFile(join(f, "index.html"), "utf8") + HOME_LINK());
            const items = (await walk(f)).sort().map(x => `<li><a href="/_esp/${relative(ESP, x)}">${esc(relative(ESP, x))}</a></li>`).join("\n");
            return html(`<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><title>esp — briefs</title>${DARK}${HOME_LINK()}<h1>🎛 esp <span class=d>~/.claude/fleet-board/esp</span></h1><ul>${items}</ul>`);
          }
          const e = extname(f).toLowerCase();
          if (e === ".md") return html(`<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1">${DARK}${HOME_LINK()}` + md(await readFile(f, "utf8")));
          if (e === ".html") return html(await readFile(f, "utf8") + HOME_LINK());
          if ([".png", ".jpg", ".jpeg", ".webp", ".svg", ".gif", ".css", ".js"].includes(e)) return new Response(Bun.file(f));   // a page's own css/js (ali-deals)
          return new Response("not found", { status: 404 });
        }
        if (p === "/__reload") {
          let self: ReadableStreamDefaultController;
          return new Response(new ReadableStream({ start(c) { self = c; clients.add(c); }, cancel() { clients.delete(self); } }),
            { headers: { "content-type": "text/event-stream", "cache-control": "no-cache", "connection": "keep-alive" } });
        }
        if (p === "/_all") return html(await dirListing(ROOT));
        const rel = decodeURIComponent(p).replace(/^\/+/, "");
        const path = rel === "" ? ROOT : join(ROOT, rel);
        if (path !== ROOT && !path.startsWith(ROOT + "/")) return new Response("forbidden", { status: 403 });
        let st;
        try { st = await stat(path); } catch { return new Response("not found", { status: 404 }); }
        if (st.isDirectory()) {
          const idx = join(path, "index.html");     // the curated hub page at / (or a folder's own index.html)
          try { if ((await stat(idx)).isFile()) return html((await Bun.file(idx).text()) + RELOAD); } catch {}
          return html(await dirListing(path));
        }
        const ext = extname(path).toLowerCase();
        if (ext === ".md") return html(`<!doctype html><meta charset=utf-8>${DARK}${RELOAD}${HOME_LINK()}` + md(await Bun.file(path).text()));
        if (ext === ".html" || ext === ".htm") { const t = await Bun.file(path).text(); return html(t + (t.includes('<meta name="hub-noreload">') ? "" : RELOAD) + HOME_LINK()); }
        return new Response(Bun.file(path));
      },
    });
    const url = `http://${lanIP}:${PORT}/`;
    console.error(`  OK — LAN index (curated): ${url}   ·   all files: ${url}_all`);
    console.error(`━━━ hub ━━━  ${url}   (Ctrl-C to stop)`);

# Bring the hub UP as a persistent detached tmux session (survives this shell).
# `jg hub` = foreground with live logs; `jg hub-up` = background, keeps running.
[group('reports')]
hub-up port="8890":
    #!/usr/bin/env bash
    set -uo pipefail
    tmux kill-session -t hub 2>/dev/null || true
    echo "━━━ just ━━━  tmux new -d -s hub  just -g hub {{port}}" >&2
    tmux new-session -d -s hub "just -g hub {{port}}"
    url=""
    for _ in $(seq 1 15); do
        url=$(tmux capture-pane -t hub -p 2>/dev/null | grep -oE 'http://[0-9.]+:[0-9]+/' | head -1)
        [ -n "$url" ] && break
        sleep 0.2
    done
    echo "  OK — hub in tmux session 'hub': ${url:-starting… (tmux attach -t hub)}" >&2
    echo "  watch:  tmux attach -t hub   (detach = Ctrl-b d)" >&2
    echo "  stop:   jg hub-down" >&2

# Stop the detached hub session.
[group('reports')]
hub-down:
    #!/usr/bin/env bash
    if tmux kill-session -t hub 2>/dev/null; then echo "  OK — hub stopped" >&2; else echo "  hub was not running" >&2; fi

# Fix a stuck hub: free the port (kill WHATEVER squats it — a stray `python -m
# http.server`, an old articles-hub, a zombie bun), clear stale tmux sessions, then
# start the merged hub fresh. Use whenever :8890 is held by the wrong thing.
[group('reports')]
hub-fix port="8890":
    #!/usr/bin/env bash
    set -uo pipefail
    echo "→ [1/3] checking :{{port}} …" >&2
    pids=$(lsof -nP -tiTCP:{{port}} -sTCP:LISTEN 2>/dev/null || true)
    if [ -n "$pids" ]; then
        for pid in $pids; do
            cmd=$(ps -p "$pid" -o comm= 2>/dev/null | xargs || true)
            echo "   :{{port}} held by PID $pid ($cmd) — killing" >&2
            kill "$pid" 2>/dev/null || true
        done
        sleep 0.6
        pids=$(lsof -nP -tiTCP:{{port}} -sTCP:LISTEN 2>/dev/null || true)
        if [ -n "$pids" ]; then echo "   still up — forcing (kill -9)" >&2; for pid in $pids; do kill -9 "$pid" 2>/dev/null || true; done; sleep 0.3; fi
    else
        echo "   :{{port}} already free" >&2
    fi
    echo "→ [2/3] clearing stale tmux sessions (hub, articles-hub) …" >&2
    tmux kill-session -t hub 2>/dev/null || true
    tmux kill-session -t articles-hub 2>/dev/null || true
    echo "→ [3/3] starting the merged hub …" >&2
    echo "━━━ just ━━━  just -g hub-up {{port}}" >&2
    just -g hub-up {{port}}

# Default: pop the chooser (use `jjg` from zsh for the grouped preview view)
default:
    @just -g --choose

# --- Cheatsheets ------------------------------------------------------------
#
# ONE fuzzy entry point for every cheatsheet on the machine. Sources:
#   1. ~/dotfiles/README.md   — each `## …` section, split into the cache
#   2. ~/zettelkasten/IT/cheatsheet/**/*.md
#   3. ~/zettelkasten/claude_code/**/*cheatsheet*.md
# Nothing is moved: README sections are exploded into ~/.cache/cheat/readme/
# only when README is newer than the cache. fzf shows "SOURCE  title",
# previews with bat, Enter opens the full sheet in the pager.
#
#   just -g cheat            → browse everything
#   just -g cheat tmux       → pre-filter the fzf query to "tmux"
#   just -g cheat-list       → plain list of all sheets (no fzf, scriptable)
# To add a sheet: drop any *.md into ~/zettelkasten/IT/cheatsheet/ — done.

# Rebuild the README→sections cache (only when README changed). Emits the
# full tab-delimited index "SOURCE\tTITLE\tPATH" to stdout. Private helper
# shared by `cheat` and `cheat-list` so the glob/split logic lives once.
[group('cheat')]
[private]
_cheat-index:
    #!/usr/bin/env bash
    set -uo pipefail
    # NB: macOS system bash is 3.2 (no globstar) → use find for any-depth walks.
    cache="$HOME/.cache/cheat/readme"
    readme="$HOME/dotfiles/README.md"
    zk="$HOME/zettelkasten"
    mkdir -p "$cache"

    marker="$cache/.src-mtime"
    src_mtime=$(stat -f %m "$readme" 2>/dev/null || stat -c %Y "$readme" 2>/dev/null || echo 0)
    if [ "$(cat "$marker" 2>/dev/null || echo 0)" != "$src_mtime" ]; then
        echo "→ indexing README sections into $cache ..." >&2
        rm -f "$cache"/*.md
        awk -v dir="$cache" '
            /^## / {
                n++; title=$0; sub(/^## /,"",title)
                slug=tolower(title); gsub(/[^a-z0-9]+/,"-",slug); gsub(/^-|-$/,"",slug)
                cur=sprintf("%s/%02d-%s.md", dir, n, slug)
            }
            cur { print > cur }
        ' "$readme"
        echo "$src_mtime" > "$marker"
    fi

    # README sections (one file per `##` heading in the split cache)
    find "$cache" -maxdepth 1 -name '*.md' 2>/dev/null | sort | while IFS= read -r f; do
        printf 'README\t%s\t%s\n' "$(head -1 "$f" | sed 's/^#* *//')" "$f"
    done

    # Every cheatsheet under zettelkasten, any depth: files inside a
    # `cheatsheet/` dir OR any file with "cheatsheet" in its name. Tag the
    # SOURCE by top area (claude_code → claude, else zettel). Dedupe by path.
    if [ -d "$zk" ]; then
        # -not -path '*/.*/*' skips hidden dirs (.git, .claude/worktrees, .obsidian)
        { find "$zk" -type f -name '*.md' -path '*/cheatsheet/*' -not -path '*/.*/*' 2>/dev/null
          find "$zk" -type f -iname '*cheatsheet*.md' -not -path '*/.*/*' 2>/dev/null; } | sort -u | \
        while IFS= read -r f; do
            case "$f" in *"/claude_code/"*) src=claude ;; *) src=zettel ;; esac
            label="$(basename "$(dirname "$f")")/$(basename "$f" .md)"
            printf '%s\t%s\t%s\n' "$src" "$label" "$f"
        done
    fi

# Fuzzy-browse every cheatsheet (README sections + zettelkasten notes)
[group('cheat')]
cheat query="":
    #!/usr/bin/env bash
    set -uo pipefail
    index=$(just -g _cheat-index | sort -t"$(printf '\t')" -k1,2 -u)
    if [ -z "$index" ]; then echo "  no cheatsheets found" >&2; exit 1; fi

    # fzf: show "SOURCE  title" (fields 1-2), preview field 3 with bat.
    pick=$(printf '%s\n' "$index" | \
        fzf --query="{{query}}" --delimiter='\t' --with-nth=1,2 \
            --prompt='cheat ❯ ' --height=90% --border --ansi \
            --preview='bat --color=always --style=numbers,grid {3} 2>/dev/null || cat {3}' \
            --preview-window='right,65%,wrap')
    [ -z "$pick" ] && { echo "  (nothing selected)" >&2; exit 0; }

    path=$(printf '%s' "$pick" | cut -f3)
    bat --paging=always --style=full "$path" 2>/dev/null || less "$path"

# Plain list of all cheatsheets — scriptable, no fzf (SOURCE + title)
[group('cheat')]
cheat-list:
    #!/usr/bin/env bash
    set -uo pipefail
    printf "\n  %-8s  %s\n  %-8s  %s\n" "SOURCE" "CHEATSHEET" "------" "----------"
    just -g _cheat-index | sort -t"$(printf '\t')" -k1,2 -u | \
        awk -F'\t' '{ printf "  %-8s  %s\n", $1, $2 }'
    printf "\n"

# --- Reminders (🔔 statusline badge; wraps ~/.claude/reminders.sh) -----------

# List active reminders (the 🔔<n> statusline badge counts these).
[group('reminders')]
[doc('active reminders — the 🔔 statusline badge source')]
rem:
    #!/usr/bin/env bash
    set -uo pipefail
    REM="$HOME/.claude/reminders.sh"
    [ -x "$REM" ] || { echo "  FAIL: $REM missing" >&2; exit 1; }
    echo "→ reminders: $("$REM" count) active" >&2
    "$REM" list

# List ALL reminders including done ones.
[group('reminders')]
[doc('all reminders incl. done')]
rem-all:
    #!/usr/bin/env bash
    set -uo pipefail
    "$HOME/.claude/reminders.sh" list all

# Show one reminder's body (fzf-pick when SLUG omitted; renders md via glow/bat).
[group('reminders')]
[doc('show a reminder body (fzf-pick if SLUG omitted)')]
rem-show SLUG="":
    #!/usr/bin/env bash
    set -uo pipefail
    REM="$HOME/.claude/reminders.sh"
    SLUG="$1"
    if [ -z "$SLUG" ]; then
        if { : </dev/tty; } 2>/dev/null; then
            SLUG=$("$REM" list | fzf --prompt='reminder ❯ ' --height=70% --reverse \
                --with-nth=3.. --preview="$REM show {1}" --preview-window='right,60%,wrap' </dev/tty | awk '{print $1}')
        elif [ "$("$REM" count)" = "1" ]; then
            SLUG=$("$REM" list | awk 'NR==1{print $1}')
            echo "  (no TTY — auto-showing the only active reminder)" >&2
        else
            echo "  no TTY for fzf-pick — pass a slug: just -g rem-show <slug>" >&2
            "$REM" list >&2; exit 0
        fi
    fi
    [ -n "$SLUG" ] || { echo "  (nothing selected)" >&2; exit 0; }
    echo "━━━ reminders ━━━  $REM show $SLUG" >&2
    if command -v glow >/dev/null; then "$REM" show "$SLUG" | glow -
    elif command -v bat >/dev/null; then "$REM" show "$SLUG" | bat --language=md --style=plain
    else "$REM" show "$SLUG"; fi

# Mark a reminder done (fzf-pick if omitted, gum-confirm) → drops off the 🔔 badge.
[group('reminders')]
[doc('mark a reminder done (fzf-pick + gum-confirm) → clears from 🔔')]
rem-done SLUG="":
    #!/usr/bin/env bash
    set -uo pipefail
    REM="$HOME/.claude/reminders.sh"
    SLUG="$1"
    HAVE_TTY=0; { : </dev/tty; } 2>/dev/null && HAVE_TTY=1
    if [ -z "$SLUG" ]; then
        if [ "$HAVE_TTY" = "1" ]; then
            SLUG=$("$REM" list | fzf --prompt='done ❯ ' --height=70% --reverse \
                --with-nth=3.. --preview="$REM show {1}" --preview-window='right,60%,wrap' </dev/tty | awk '{print $1}')
        else
            echo "  no TTY — pass a slug explicitly: just -g rem-done <slug>" >&2
            "$REM" list >&2; exit 0
        fi
    fi
    [ -n "$SLUG" ] || { echo "  (nothing selected)" >&2; exit 0; }
    if [ "$HAVE_TTY" = "1" ] && command -v gum >/dev/null; then
        gum confirm "mark '$SLUG' done?" </dev/tty || { echo "  (cancelled)" >&2; exit 0; }
    fi
    echo "━━━ reminders ━━━  $REM done $SLUG" >&2
    "$REM" done "$SLUG"

# Re-activate a done reminder.
[group('reminders')]
[doc('reopen a done reminder')]
rem-reopen SLUG:
    #!/usr/bin/env bash
    set -uo pipefail
    echo "━━━ reminders ━━━  $HOME/.claude/reminders.sh reopen $1" >&2
    "$HOME/.claude/reminders.sh" reopen "$1"

# Add a reminder: `just -g rem-add <slug> <title…>` (body from gum/$EDITOR or stdin).
[group('reminders')]
[doc('add a reminder: rem-add <slug> <title…> (body via gum or stdin)')]
rem-add SLUG *TITLE:
    #!/usr/bin/env bash
    set -uo pipefail
    REM="$HOME/.claude/reminders.sh"
    SLUG="$1"; shift; TITLE="$*"; [ -n "$TITLE" ] || TITLE="$SLUG"
    if command -v gum >/dev/null && [ -t 0 ]; then
        BODY=$(gum write --placeholder "reminder body (commands, notes)…" </dev/tty)
    else
        echo "  (paste body, then Ctrl-D)" >&2; BODY=$(cat)
    fi
    echo "━━━ reminders ━━━  printf … | $REM add $SLUG \"$TITLE\"" >&2
    printf '%s\n' "$BODY" | "$REM" add "$SLUG" "$TITLE"
    echo "  🔔 now $("$REM" count) active" >&2

# Active reminder count (scriptable — same value the statusline badge shows).
[group('reminders')]
[doc('active reminder count (scriptable)')]
rem-count:
    #!/usr/bin/env bash
    set -uo pipefail
    "$HOME/.claude/reminders.sh" count

# --- Git / repo sync --------------------------------------------------------

# Pull dotfiles, show status — used by night-job
[group('git')]
dotfiles-sync:
    #!/usr/bin/env bash
    set -uo pipefail
    cd "$HOME/dotfiles"
    echo "→ git -C ~/dotfiles pull --ff-only" >&2
    git pull --ff-only 2>&1 | sed 's/^/  /' >&2 || echo "  FAIL — non-fast-forward" >&2
    echo "→ git status --short" >&2
    git status --short | sed 's/^/  /' >&2 || true

# Pull zettelkasten, show status — used by night-job
[group('git')]
zettel-sync:
    #!/usr/bin/env bash
    set -uo pipefail
    zk="$HOME/zettelkasten"
    if [ ! -d "$zk/.git" ]; then
        echo "→ $zk is not a git repo — skipping" >&2; exit 0
    fi
    cd "$zk"
    echo "→ git -C ~/zettelkasten pull --ff-only" >&2
    git pull --ff-only 2>&1 | sed 's/^/  /' >&2 || echo "  FAIL — non-fast-forward" >&2
    echo "→ git status --short" >&2
    git status --short | sed 's/^/  /' >&2 || true

# Show uncommitted changes across every git repo under ~/dotfiles, ~/zettelkasten, ~/code
[group('git')]
git-status-all:
    #!/usr/bin/env bash
    set -uo pipefail
    echo "→ scanning git repos for uncommitted changes..." >&2
    dirty_count=0
    for root in "$HOME/dotfiles" "$HOME/zettelkasten" "$HOME/code"; do
        [ -d "$root" ] || continue
        while IFS= read -r dot; do
            repo="$(dirname "$dot")"
            dirty=$(git -C "$repo" status --short 2>/dev/null)
            if [ -n "$dirty" ]; then
                dirty_count=$((dirty_count + 1))
                echo ""
                echo "  ${repo/$HOME/~}:"
                echo "$dirty" | sed 's/^/    /'
            fi
        done < <(find "$root" -maxdepth 3 -type d -name .git 2>/dev/null)
    done
    echo "  OK — $dirty_count repo(s) with uncommitted changes" >&2

# --- Projects (projctl fleet launcher) --------------------------------------

# projctl — start/stop/watch every tmux-based project from anywhere:
#   just -g proj              → TUI dashboard
#   just -g proj up|down|status|git|commits|list|tui
#   just -g proj add <name> <dir> <session> [port] [extra] [run]
# Delegates to ~/code/projctl (stowed) so its registry.conf + self-calls resolve.
[group('projects')]
proj *args:
    #!/usr/bin/env bash
    set -uo pipefail
    echo "━━━ projctl ━━━  cd ~/code/projctl && just ${*:-tui}" >&2
    cd ~/code/projctl && exec just "$@"

# lampac — devices ⇄ shared account (fzf + gum) and the rest of its justfile:
#   just -g lampac                → pick devices, link/unlink them to the shared account
#   just -g lampac users list     → just the table
#   just -g lampac status|logs|restart
# lampac: devices ⇄ shared account (fzf + gum); other args go to its justfile
[group('projects')]
lampac *args:
    #!/usr/bin/env bash
    set -uo pipefail
    [ $# -gt 0 ] || set -- users
    echo "━━━ just ━━━  cd ~/code/prj/new_lampac/lampac && just $*" >&2
    cd ~/code/prj/new_lampac/lampac && exec just "$@"

# --- Reddit daily digest ----------------------------------------------------

# Build today's Reddit digest (calls ~/code/reddit-digest/run.sh if present)
[group('night')]
reddit-digest:
    #!/usr/bin/env bash
    set -uo pipefail
    runner="$HOME/code/reddit-digest/run.sh"
    if [ -x "$runner" ]; then
        echo "→ $runner" >&2
        "$runner"
    else
        echo "→ reddit-digest runner not found at $runner — stub" >&2
        echo "  Create $runner and chmod +x to enable the nightly digest." >&2
        echo "  Tracked in MEMORY.md → project_reddit_digest" >&2
        exit 2   # exit-2 = SKIP (night-job differentiates SKIP from FAIL)
    fi

# --- Night job (the cron entry runs this) -----------------------------------

# Run all nightly automation jobs in sequence; box-render summary to log
[group('night')]
night-job:
    #!/usr/bin/env bash
    set -uo pipefail
    cache="$HOME/.cache/night-jobs"
    mkdir -p "$cache"
    summary="$cache/summary.log"   # one boxed entry per run (rendered)
    detail="$cache/detail.log"     # full stdout/stderr from every step

    run_step() {
        # $1=label  $2=just-target
        local label="$1" target="$2" out status one
        out=$(just -g "$target" 2>&1); status=$?
        {
            echo ""
            echo "─── $(date '+%H:%M:%S')  $label ───────────────────────────"
            echo "$out"
        } >> "$detail"
        one=$(echo "$out" | grep -v '^$' | tail -1 | sed 's/^[[:space:]]*//' | head -c 30)
        case "$status" in
            0) printf "OK   %s" "${one:-done}" ;;
            2) printf "SKIP %s" "${one:-skipped}" ;;
            *) printf "FAIL %s" "${one:-error}" ;;
        esac
    }

    start_ts=$(date +%s)
    label=$(date '+%Y-%m-%d %H:%M:%S')
    s1=$(run_step "dotfiles-sync" "dotfiles-sync")
    s2=$(run_step "zettel-sync"    "zettel-sync")
    s3=$(run_step "reddit-digest"  "reddit-digest")
    elapsed=$(( $(date +%s) - start_ts ))

    {
        printf "┌─ %s ─────────────────────────────────────┐\n" "$label"
        printf "│ [1/3] dotfiles-sync          %-30s│\n" "$s1"
        printf "│ [2/3] zettel-sync            %-30s│\n" "$s2"
        printf "│ [3/3] reddit-digest          %-30s│\n" "$s3"
        printf "│        elapsed: %-42ds│\n" "$elapsed"
        printf "└────────────────────────────────────────────────────────────┘\n"
    } | tee -a "$summary"

# Tail the boxed summary log with status colours (default 4 most recent runs)
[group('night')]
night-log n="4":
    #!/usr/bin/env bash
    [[ "{{n}}" =~ ^[0-9]+$ ]] || { echo "FAIL — n must be a positive integer, got: {{n}}" >&2; exit 1; }
    log="$HOME/.cache/night-jobs/summary.log"
    if [ ! -f "$log" ]; then
        echo "no log yet at $log — run: just -g night-job" >&2; exit 0
    fi
    # 6 lines per box → show last n*6 lines, then colourize OK/FAIL/SKIP
    lines=$(( {{n}} * 6 ))
    echo "→ tail -$lines $log (last {{n}} box(es))" >&2
    tail -"$lines" "$log" \
        | sed -E "s/OK  /$(printf '\033[32m')OK  $(printf '\033[0m')/g" \
        | sed -E "s/FAIL/$(printf '\033[31m')FAIL$(printf '\033[0m')/g" \
        | sed -E "s/SKIP/$(printf '\033[33m')SKIP$(printf '\033[0m')/g"

# Tail the full detail log (per-step stdout/stderr) — default last 100 lines
[group('night')]
night-log-detail n="100":
    #!/usr/bin/env bash
    [[ "{{n}}" =~ ^[0-9]+$ ]] || { echo "FAIL — n must be a positive integer, got: {{n}}" >&2; exit 1; }
    log="$HOME/.cache/night-jobs/detail.log"
    if [ ! -f "$log" ]; then
        echo "no detail log yet at $log — run: just -g night-job" >&2; exit 0
    fi
    echo "→ tail -{{n}} $log" >&2
    tail -{{n}} "$log"

# Install a cron entry that runs night-job at HOUR:00 daily (default 03:00)
[group('night')]
night-install hour="3":
    #!/usr/bin/env bash
    set -euo pipefail
    [[ "{{hour}}" =~ ^([0-9]|1[0-9]|2[0-3])$ ]] || { echo "FAIL — hour must be 0-23, got: {{hour}}" >&2; exit 1; }
    just_bin=$(command -v just || echo /opt/homebrew/bin/just)
    line="0 {{hour}} * * * $just_bin -g night-job >/dev/null 2>&1"
    echo "→ proposed crontab entry:" >&2
    echo "    $line" >&2
    if crontab -l 2>/dev/null | grep -qF 'just -g night-job'; then
        echo "  already installed — edit with: crontab -e" >&2; exit 0
    fi
    ( crontab -l 2>/dev/null; echo "$line" ) | crontab -
    echo "  OK — installed. Inspect with: crontab -l" >&2

# Remove the night-job cron entry
[group('night')]
night-uninstall:
    #!/usr/bin/env bash
    set -euo pipefail
    if ! crontab -l 2>/dev/null | grep -qF 'just -g night-job'; then
        echo "→ no night-job cron entry to remove" >&2; exit 0
    fi
    crontab -l 2>/dev/null | grep -vF 'just -g night-job' | crontab -
    echo "  OK — removed." >&2

# Show currently installed cron entries
[group('night')]
cron-list:
    #!/usr/bin/env bash
    echo "→ crontab -l" >&2
    crontab -l 2>/dev/null || echo "  (no crontab installed)"

# --- Network / system info --------------------------------------------------

# Current public IP
[group('system')]
ip:
    #!/usr/bin/env bash
    echo "━━━ xh -b --ignore-stdin GET https://ifconfig.me/ip ━━━" >&2
    xh -b --ignore-stdin GET https://ifconfig.me/ip && echo ""

# Local weather, optional CITY arg (multi-word OK: `weather "New York"`)
[group('system')]
weather city="":
    #!/usr/bin/env bash
    # URL-encode the city so spaces / non-ASCII work
    city_enc=$(printf %s "{{city}}" | jq -sRr @uri)
    url="https://wttr.in/${city_enc}?format=3"
    echo "━━━ xh -b --ignore-stdin GET '$url' ━━━" >&2
    xh -b --ignore-stdin GET "$url"; echo

# All forecast views behind ONE entry. No view + TTY → gum menu.
#   just -g forecast                 → pick a view (gum)
#   just -g forecast kyiv chart      → straight to a view
#   just -g forecast "" week         → auto-locate, 7-day
# views: days|narrow|graph (wttr) · chart|hourly|week (Open-Meteo). days=1|2|3 (wttr).
[group('system')]
forecast city="" view="" days="3":
    #!/usr/bin/env bash
    set -uo pipefail
    CITY="$1"; VIEW="$2"; DAYS="$3"
    # back-compat: `forecast kyiv 2` (pre-merge signature city days) → days view
    [[ "$VIEW" =~ ^[0-9]+$ ]] && { DAYS="$VIEW"; VIEW=days; }
    if [ -z "$VIEW" ] && { : </dev/tty; } 2>/dev/null && command -v gum >/dev/null; then
        VIEW=$(gum choose --header "forecast ❯ $CITY" days narrow graph chart hourly week </dev/tty) || exit 0
    fi
    [ -z "$VIEW" ] && VIEW=days
    case "$VIEW" in
        days|narrow|graph)
            city_enc=$(printf %s "$CITY" | jq -sRr @uri)
            case "$VIEW" in
                days)   q="${DAYS}FMq" ;;   # F=hide follow line, M=metric wind, q=no header
                narrow) q="nFMq" ;;          # n=narrow morning/noon/evening/night table
                graph)  q="format=v2" ;;     # v2=hourly temp curve, precip bars, wind arrows
            esac
            url="https://wttr.in/${city_enc}?${q}"
            echo "━━━ xh -b --ignore-stdin GET '$url' ━━━" >&2
            xh -b --ignore-stdin GET "$url" ;;
        chart)  echo "━━━ just ━━━  just -g _fc-chart \"$CITY\"" >&2; just -g _fc-chart "$CITY" ;;
        hourly) echo "━━━ just ━━━  just -g _fc-hourly \"$CITY\"" >&2; just -g _fc-hourly "$CITY" ;;
        week)   echo "━━━ just ━━━  just -g _fc-week \"$CITY\"" >&2; just -g _fc-week "$CITY" ;;
        *) echo "  unknown view: $VIEW (days|narrow|graph|chart|hourly|week)" >&2; exit 1 ;;
    esac

# Resolve a city (or auto-detect via ip-api) → lat<TAB>lon<TAB>name on stdout
[group('system')]
[private]
_resolve-location city="":
    #!/usr/bin/env bash
    set -uo pipefail
    if [ -z "{{city}}" ]; then
        geo_url="http://ip-api.com/json/?fields=city,lat,lon"
        echo "━━━ xh -b --ignore-stdin GET '$geo_url' ━━━" >&2
        xh -b --ignore-stdin GET "$geo_url" | jq -r '[.lat, .lon, .city] | @tsv'
    else
        city_enc=$(printf %s "{{city}}" | jq -sRr @uri)
        geo_url="https://geocoding-api.open-meteo.com/v1/search?count=1&name=${city_enc}"
        echo "━━━ xh -b --ignore-stdin GET '$geo_url' ━━━" >&2
        out=$(xh -b --ignore-stdin GET "$geo_url" | jq -r ".results[0] // empty | [.latitude, .longitude, (.name // \"{{city}}\")] | @tsv")
        [ -z "$out" ] && { echo "  FAIL — city '{{city}}' not found" >&2; exit 1; }
        printf '%s\n' "$out"
    fi

# Pretty 24h chart: Unicode temp chart + rain/precip-prob/wind bars (Open-Meteo)
[group('system')]
[private]
_fc-chart city="":
    #!/usr/bin/env bash
    set -uo pipefail
    echo "[1/2] resolving location..." >&2
    IFS=$'\t' read -r lat lon name < <(just -g _resolve-location "{{city}}")
    [ -z "$lat" ] && exit 1
    echo "[2/2] fetching 24h forecast for $name..." >&2
    url="https://api.open-meteo.com/v1/forecast?latitude=${lat}&longitude=${lon}&hourly=temperature_2m,precipitation,precipitation_probability,wind_speed_10m&forecast_hours=24&timezone=auto"
    echo "━━━ xh -b --ignore-stdin GET '$url' ━━━" >&2
    fc=$(xh -b --ignore-stdin GET "$url")
    NAME="$name" JSON="$fc" python3 - <<'PY'
    import json, sys, os, math
    data = json.loads(os.environ['JSON'])
    h = data['hourly']
    N = min(24, len(h['time']))
    times  = h['time'][:N]
    temps  = h['temperature_2m'][:N]
    precip = h['precipitation'][:N]
    pprob  = h['precipitation_probability'][:N]
    wind   = h['wind_speed_10m'][:N]
    name   = os.environ.get('NAME', '')
    W = 2  # column width (each hour spans W chars)
    # ── temp chart bounds, snapped to multiples of 3°
    tmin, tmax = min(temps), max(temps)
    span = max(tmax - tmin, 3)
    tmin_r = math.floor((tmin - span * 0.1) / 3) * 3
    tmax_r = math.ceil ((tmax + span * 0.1) / 3) * 3
    rows = 5
    step = (tmax_r - tmin_r) / rows
    blocks = ' ▁▂▃▄▅▆▇█'
    GREEN = "\033[38;5;82m"; YELLOW = "\033[38;5;226m"; RED = "\033[38;5;203m"
    BLUE  = "\033[38;5;39m"; GREY = "\033[38;5;244m"; RESET = "\033[0m"
    def temp_color(t):
        if t < 5:  return BLUE
        if t < 15: return GREEN
        if t < 25: return YELLOW
        return RED
    # build chart matrix
    def temp_cell(t, r):
        cell_bot = tmin_r + r * step
        cell_top = tmin_r + (r + 1) * step
        if t >= cell_top: return '█'
        if t <= cell_bot: return ' '
        frac = (t - cell_bot) / step
        return blocks[min(8, max(1, round(frac * 8)))]
    print()
    header_pad = max(0, 52 - len(name) - len(" · next 24h "))
    print(f"  ──── {GREY}{name}{RESET} · next 24h " + "─" * header_pad)
    for r in range(rows - 1, -1, -1):
        label = f"{int(tmin_r + (r + 1) * step):3d}°"
        line = ''
        for t in temps:
            ch = temp_cell(t, r)
            line += (temp_color(t) + ch + RESET) * W
        print(f"  {label}┤{line}")
    print(f"      └" + "─" * (N * W))
    xax_chars = []
    for i in range(N):
        hh = int(times[i][11:13])
        if i % 3 == 0:
            xax_chars.append(f"{hh:02d}" + " " * (W * 3 - 2))
    print("       " + "".join(xax_chars))
    # ── bottom strips
    def shaded_bar(vals, maxv):
        out = ''
        for v in vals:
            f = min(1.0, v / maxv) if maxv > 0 else 0
            if f < 0.01:   c = ' '
            elif f < 0.25: c = '░'
            elif f < 0.50: c = '▒'
            elif f < 0.75: c = '▓'
            else:          c = '█'
            out += c * W
        return out
    def block_bar(vals, maxv):
        out = ''
        for v in vals:
            f = min(1.0, v / maxv) if maxv > 0 else 0
            ch = ' ' if f < 0.01 else blocks[min(8, max(1, round(f * 8)))]
            out += ch * W
        return out
    print()
    rain_max = max(precip) if precip else 0
    wind_max = max(wind)   if wind   else 0
    print(f"  rain  │{BLUE}{block_bar(precip, max(rain_max, 0.1))}{RESET}│ max {rain_max:.1f} mm")
    print(f"  p(%)  │{BLUE}{shaded_bar(pprob, 100)}{RESET}│ peak {max(pprob)}%")
    print(f"  wind  │{GREY}{block_bar(wind, max(wind_max, 1))}{RESET}│ {min(wind):.0f}–{wind_max:.0f} km/h")
    print()
    PY

# Hourly numeric table for next 24h via Open-Meteo
[group('system')]
[private]
_fc-hourly city="":
    #!/usr/bin/env bash
    set -uo pipefail
    echo "[1/2] resolving location..." >&2
    IFS=$'\t' read -r lat lon name < <(just -g _resolve-location "{{city}}")
    [ -z "$lat" ] && exit 1
    echo "[2/2] fetching next 24h for $name..." >&2
    url="https://api.open-meteo.com/v1/forecast?latitude=${lat}&longitude=${lon}&hourly=temperature_2m,precipitation,precipitation_probability,wind_speed_10m&forecast_hours=24&timezone=auto"
    echo "━━━ xh -b --ignore-stdin GET '$url' ━━━" >&2
    xh -b --ignore-stdin GET "$url" | jq -r '
        .hourly as $h
        | "  time              temp    precip   p(%)   wind",
          "  ──────────────────────────────────────────────────",
          (range(0; $h.time|length) as $k |
            "  \($h.time[$k] | sub("T"; " "))   \($h.temperature_2m[$k])°    \($h.precipitation[$k])mm    \($h.precipitation_probability[$k])%    \($h.wind_speed_10m[$k]) km/h")
    '

# 7-day forecast via Open-Meteo (free, no key). Resolves city → lat/lon first.
[group('system')]
[private]
_fc-week city="":
    #!/usr/bin/env bash
    set -uo pipefail
    echo "[1/2] resolving location..." >&2
    IFS=$'\t' read -r lat lon name < <(just -g _resolve-location "{{city}}")
    [ -z "$lat" ] && exit 1
    echo "[2/2] fetching 7-day forecast for $name (lat=$lat lon=$lon)..." >&2
    fc_url="https://api.open-meteo.com/v1/forecast?latitude=${lat}&longitude=${lon}&daily=temperature_2m_max,temperature_2m_min,precipitation_sum,weather_code&timezone=auto&forecast_days=7"
    echo "━━━ xh -b --ignore-stdin GET '$fc_url' ━━━" >&2
    fc=$(xh -b --ignore-stdin GET "$fc_url")
    echo "$fc" | jq -r '
        def wmo(c):
            {"0":"☀️  clear","1":"🌤️  mostly clear","2":"⛅️ partly cloudy","3":"☁️  overcast",
             "45":"🌫️  fog","48":"🌫️  rime fog","51":"🌦️  drizzle","53":"🌦️  drizzle","55":"🌦️  drizzle",
             "61":"🌧️  rain","63":"🌧️  rain","65":"🌧️  heavy rain","71":"🌨️  snow","73":"🌨️  snow",
             "75":"🌨️  heavy snow","80":"🌦️  showers","81":"🌦️  showers","82":"⛈️  violent showers",
             "95":"⛈️  thunderstorm","96":"⛈️  thunder+hail","99":"⛈️  thunder+hail"}[c|tostring] // "  ?";
        .daily as $d
        | "  date          min   max   precip   weather",
          "  ───────────────────────────────────────────────",
          (range(0; $d.time|length) as $k |
            "  \($d.time[$k])  \($d.temperature_2m_min[$k])°  \($d.temperature_2m_max[$k])°   \($d.precipitation_sum[$k])mm    \(wmo($d.weather_code[$k]))")
    '

# Listening TCP ports
[group('system')]
ports:
    #!/usr/bin/env bash
    echo "→ lsof -iTCP -sTCP:LISTEN -P -n" >&2
    lsof -iTCP -sTCP:LISTEN -P -n 2>/dev/null | awk 'NR==1 || /LISTEN/'

# --- Disk usage / cleanup (macOS) -------------------------------------------
#
# WHAT THIS IS — one console for "why is my disk full and how do I fix it".
# CHECK recipes are read-only. CLEAN recipes are DRY-RUN by default and only
# delete when you pass apply=1 (or, for snapshots/docker, run the named recipe).
#
#   just -g disk                  overview: free space + snapshots + top ~ dirs
#   just -g disk-top DIR n        top-N biggest entries under DIR   (default: ~ , 15)
#   just -g disk-hogs             ranked "usual suspects" (Docker.raw, caches, Xcode, node_modules, Trash)
#   just -g disk-snapshots        list APFS local snapshots — the invisible eater
#   just -g disk-clean [1]        SAFE cleanup — dry-run; add `1` to actually delete
#   just -g disk-pick [min]       INTERACTIVE: fzf-pick targets (preview shows contents+safety+size), gum-approve, delete
#   just -g disk-clean-snapshots  thin APFS local snapshots (reclaims "purgeable" GB, needs sudo)
#   just -g disk-clean-docker     docker system prune -a --volumes (confirms first)

# Cheat-sheet of the disk-* recipes
[group('disk')]
disk-help:
    #!/usr/bin/env bash
    cat >&2 <<'EOF'
    disk-*  —  macOS disk check & cleanup

    CHECK (read-only):
      disk                overview: free space, snapshot count, top 15 dirs in ~
      disk-top DIR n      top-N biggest entries under DIR (default ~ , 15)
                          e.g.  just -g disk-top ~/Library 20
      disk-hogs           ranked usual suspects (Docker.raw, caches, Xcode, node_modules…)
      disk-snapshots      list APFS local Time Machine snapshots

    CLEAN (dry-run unless told otherwise):
      disk-clean          show what SAFE cleanup would free (Trash, caches, tmp)
      disk-clean 1        actually delete those safe targets
      disk-pick [min]     INTERACTIVE fzf picker (preview: contents+safety+size) → gum approve → delete
                          e.g.  just -g disk-pick        (hides items <50MB)
                                just -g disk-pick 200     (only items ≥200MB)
      disk-clean-snapshots   thin APFS snapshots — biggest single win, needs sudo
      disk-clean-docker      docker system prune -a --volumes (asks first)

    Typical fix when disk is 100%:
      just -g disk-clean-snapshots   # frees the invisible "purgeable" GB
      just -g disk-hogs              # find the real hog
      just -g disk-clean 1           # wipe safe caches/Trash/tmp
    EOF

# Overview: free space + APFS snapshot count + top 15 dirs in $HOME
[group('disk')]
disk:
    #!/usr/bin/env bash
    set -uo pipefail
    echo "→ disk overview" >&2
    echo "── free space (Data volume) ──"
    df -H /System/Volumes/Data
    n=$(tmutil listlocalsnapshots / 2>/dev/null | grep -c 'com.apple') || n=0
    echo ""
    echo "── APFS local snapshots: ${n:-0}  (list: just -g disk-snapshots · reclaim: just -g disk-clean-snapshots) ──"
    echo ""
    echo "── top 15 dirs in \$HOME (incl. hidden dotdirs like ~/.docker) ──"
    du -sh "$HOME"/* "$HOME"/.[!.]* 2>/dev/null | sort -rh | head -15 || true

# Top-N biggest entries under a dir (params over variants). dir default ~, n default 15
[group('disk')]
disk-top dir="" n="15":
    #!/usr/bin/env bash
    set -uo pipefail
    d="{{dir}}"; [ -z "$d" ] && d="$HOME"
    d="${d/#\~/$HOME}"                       # expand a leading ~
    echo "→ du -sh top {{n}} under $d (incl. dotfiles)" >&2
    du -sh "$d"/* "$d"/.[!.]* 2>/dev/null | sort -rh | head -{{n}} || true

# Ranked scan of the usual macOS/dev disk hogs (Docker.raw, caches, Xcode, node_modules, Trash)
[group('disk')]
disk-hogs:
    #!/usr/bin/env bash
    set -uo pipefail
    echo "→ scanning usual disk hogs (du can take ~30s)..." >&2
    tmp=$(mktemp)
    add() { [ -e "$2" ] && du -sh "$2" 2>/dev/null | awk -v l="$1" -F'\t' '{print $1"\t"l}' >> "$tmp"; }
    add "Docker.raw"          "$HOME/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"
    for f in "$HOME/Library/Containers/com.docker.docker/Data/"*.raw; do add "Docker.raw" "$f"; done
    add "Library/Caches"      "$HOME/Library/Caches"
    add "Homebrew cache"      "$HOME/Library/Caches/Homebrew"
    add "Xcode DerivedData"   "$HOME/Library/Developer/Xcode/DerivedData"
    add "iOS Simulators"      "$HOME/Library/Developer/CoreSimulator/Devices"
    add "iOS DeviceSupport"   "$HOME/Library/Developer/Xcode/iOS DeviceSupport"
    add "Trash"               "$HOME/.Trash"
    add "npm cache"           "$HOME/.npm"
    add "pip/uv cache"        "$HOME/.cache"
    add "App Support"         "$HOME/Library/Application Support"
    # node_modules across ~/code (summed) — often GBs spread over many repos
    if [ -d "$HOME/code" ]; then
        echo "  …summing node_modules under ~/code" >&2
        nm=$(find "$HOME/code" -name node_modules -type d -prune 2>/dev/null \
             | xargs -I{} du -sk {} 2>/dev/null | awk '{s+=$1} END{printf "%.1fG", s/1024/1024}')
        [ -n "$nm" ] && printf '%s\t%s\n' "$nm" "node_modules (~/code, summed)" >> "$tmp"
    fi
    echo "" >&2
    echo "── biggest hogs (top → bottom) ──"
    sort -rh "$tmp" | awk -F'\t' '{printf "  %-8s  %s\n", $1, $2}'
    rm -f "$tmp"
    echo "" >&2
    echo "  fix Docker.raw:  docker system prune -a --volumes   (or just -g disk-clean-docker)" >&2
    echo "  fix caches/Trash: just -g disk-clean 1" >&2

# List APFS local Time Machine snapshots (the space that du can't see)
[group('disk')]
disk-snapshots:
    #!/usr/bin/env bash
    set -uo pipefail
    echo "→ tmutil listlocalsnapshots /" >&2
    out=$(tmutil listlocalsnapshots / 2>/dev/null | grep 'com.apple' || true)
    if [ -z "$out" ]; then
        echo "  none — no local snapshots holding space" >&2
    else
        echo "$out"
        echo "" >&2
        echo "  reclaim all: just -g disk-clean-snapshots" >&2
    fi

# SAFE cleanup — Trash, user caches, Homebrew cache, npm, Claude tmp.
# Always previews sizes first. apply=0 → dry-run (default); apply=1 → preview then gum-confirm then delete.
[group('disk')]
disk-clean apply="0":
    #!/usr/bin/env bash
    set -uo pipefail
    A="{{apply}}"
    targets=(
        "$HOME/.Trash"
        "$HOME/Library/Caches"
        "$HOME/Library/Caches/Homebrew"
        "$HOME/.npm/_cacache"
        "/private/tmp/claude-501"
    )
    # ── 1. preview: measure every present target + total ──
    echo "→ disk-clean — the following would be deleted:" >&2
    present=(); total_kb=0
    for t in "${targets[@]}"; do
        [ -e "$t" ] || { echo "  · skip (absent): $t" >&2; continue; }
        sz=$(du -sh  "$t" 2>/dev/null | cut -f1); [ -z "$sz" ] && sz="0B"
        kb=$(du -sk  "$t" 2>/dev/null | cut -f1); [ -z "$kb" ] && kb=0
        printf "  ✗ %-7s  %s\n" "$sz" "$t/*" >&2
        present+=("$t"); total_kb=$((total_kb + kb))
    done
    total_h=$(awk -v k="$total_kb" 'BEGIN{printf (k>1048576)?"%.1fG":"%.0fM", (k>1048576)?k/1048576:k/1024}')
    echo "  ── total to reclaim: ~$total_h ──" >&2

    # ── 2. dry-run stops here ──
    if [ "$A" != "1" ]; then
        echo "  (dry-run — nothing deleted. Run 'just -g disk-clean 1' to delete with confirmation.)" >&2
        exit 0
    fi

    # ── 3. confirm (gum preferred, y/N fallback) ──
    if command -v gum >/dev/null 2>&1; then
        gum confirm "Delete the ${#present[@]} targets above (~$total_h)?" || { echo "  aborted — nothing deleted." >&2; exit 0; }
    else
        printf "  Delete the %d targets above (~%s)? [y/N] " "${#present[@]}" "$total_h" >&2; read -r ans
        [ "$ans" = "y" ] || { echo "  aborted — nothing deleted." >&2; exit 0; }
    fi

    # ── 4. delete ──
    before=$(df -k /System/Volumes/Data | awk 'END{print $4}')
    i=0; N=${#present[@]}
    for t in "${present[@]}"; do
        i=$((i+1))
        echo "  [$i/$N] wiping $t ..." >&2
        rm -rf "$t"/* 2>/dev/null && echo "      OK" >&2 || echo "      FAIL (in use / perms)" >&2
    done
    after=$(df -k /System/Volumes/Data | awk 'END{print $4}')
    freed=$(( (after - before) / 1024 ))
    echo "" >&2
    echo "disk-clean: done — freed ~${freed} MiB · free now: $(df -H /System/Volumes/Data | awk 'END{print $4}')" >&2

# Thin APFS local snapshots — reclaims "purgeable" space (needs sudo). Biggest single win
[group('disk')]
disk-clean-snapshots:
    #!/usr/bin/env bash
    set -uo pipefail
    echo "→ thinning APFS local snapshots (needs sudo)" >&2
    echo "  before: $(df -H /System/Volumes/Data | awk 'END{print $4}') free" >&2
    sudo tmutil thinlocalsnapshots / 999999999999 4 || { echo "  FAIL" >&2; exit 1; }
    echo "  after:  $(df -H /System/Volumes/Data | awk 'END{print $4}') free" >&2
    echo "  OK" >&2

# Reclaim Docker disk (prune unused images/containers/volumes/build cache). Asks first
[group('disk')]
disk-clean-docker:
    #!/usr/bin/env bash
    set -uo pipefail
    command -v docker >/dev/null 2>&1 || { echo "  docker not installed — nothing to do" >&2; exit 0; }
    echo "→ docker system df (current usage)" >&2
    docker system df 2>/dev/null || { echo "  docker daemon not running — start Docker Desktop" >&2; exit 1; }
    if command -v gum >/dev/null 2>&1; then
        gum confirm "Run docker system prune -a --volumes ?" || { echo "  aborted" >&2; exit 0; }
    else
        printf "  Run docker system prune -a --volumes ? [y/N] " >&2; read -r ans
        [ "$ans" = "y" ] || { echo "  aborted" >&2; exit 0; }
    fi
    echo "→ docker system prune -a --volumes -f" >&2
    docker system prune -a --volumes -f
    echo "  OK — note: Docker.raw only shrinks after Docker Desktop → Troubleshoot → Clean/Purge" >&2

# Interactive cleanup picker: fzf multi-select (preview = contents + safety + size) → gum approve → delete
[group('disk')]
disk-pick min="50":
    #!/usr/bin/env bash
    set -uo pipefail
    command -v fzf >/dev/null 2>&1 || { echo "  fzf required (brew install fzf)" >&2; exit 1; }
    command -v gum >/dev/null 2>&1 || { echo "  gum required (brew install gum)" >&2; exit 1; }
    MIN_MB="{{min}}"
    echo "→ disk-pick — measuring candidates ≥${MIN_MB}MB (du can take ~20s)..." >&2
    tmp=$(mktemp)

    # add SAFETY  LABEL  PATH  MODE  [always]  — measures size, drops rows below MIN_MB unless always=1
    add() {
        local safety="$1" label="$2" path="$3" mode="$4" always="${5:-0}" kb sz
        [ -e "$path" ] || return 0
        kb=$(du -sk "$path" 2>/dev/null | cut -f1); [ -z "$kb" ] && kb=0
        [ "$always" != "1" ] && [ "$kb" -lt $((MIN_MB*1024)) ] && return 0
        sz=$(du -sh "$path" 2>/dev/null | cut -f1); [ -z "$sz" ] && sz="?"
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$kb" "$sz" "$safety" "$label" "$path" "$mode" >> "$tmp"
    }

    # 🟢 SAFE — every big child of ~/Library/Caches (browsers, pip, playwright, node-gyp…)
    for d in "$HOME/Library/Caches"/*/; do d="${d%/}"; add "🟢SAFE" "cache · $(basename "$d")" "$d" contents; done
    # 🟢 SAFE — trash + dev caches
    add "🟢SAFE" "Trash"           "$HOME/.Trash"        contents 1
    add "🟢SAFE" "npm cache"       "$HOME/.npm/_cacache" contents
    add "🟡CARE" "~/.cache (uv/pip + HF models, pre-commit envs…)" "$HOME/.cache" contents
    # 🟡 CARE — regenerated but costly to rebuild / re-download
    add "🟡CARE" "Claude local-agent VMs (re-downloads)" "$HOME/Library/Application Support/Claude/vm_bundles"  contents
    add "🟡CARE" "Xcode DerivedData"                      "$HOME/Library/Developer/Xcode/DerivedData"           contents
    add "🟡CARE" "iOS Simulators"                         "$HOME/Library/Developer/CoreSimulator/Devices"       contents
    # 🟠 DOCKER — special: prune unused, never rm the whole store
    add "🟠DOCK" "Docker images/volumes (prune -a)" "$HOME/Library/Containers/com.docker.docker" docker 1
    # 🟢 SAFE (sudo) — macOS Aerial wallpaper/screensaver downloads pile up in ROOT's TMPDIR
    # (idleassetsd bug: filled the disk with 78G on 2026-09-29). Root-owned → measured via sudo.
    # root's T/ is drwx------ → a user-side glob sees nothing; resolve it as root (asks sudo password once)
    echo "  · sudo — checking Aerial cache in root TMPDIR (idleassetsd)..." >&2
    for ia in $(sudo sh -c 'ls -d /private/var/folders/zz/*/T/com.apple.idleassetsd 2>/dev/null'); do
        kb=$(sudo du -sk "$ia" 2>/dev/null | cut -f1); [ -z "$kb" ] && kb=0
        [ "$kb" -lt $((MIN_MB*1024)) ] && continue
        sz=$(sudo du -sh "$ia" 2>/dev/null | cut -f1)
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$kb" "$sz" "🟢SAFE" "Aerial videos (idleassetsd, sudo) — then set a static wallpaper" "$ia" rootcontents >> "$tmp"
    done

    [ -s "$tmp" ] || { echo "  nothing ≥${MIN_MB}MB to clean 🎉" >&2; rm -f "$tmp"; exit 0; }
    sort -rn "$tmp" -o "$tmp"   # biggest first

    # ── disk overview: size / used / free / capacity / snapshots / reclaimable ──
    read -r SIZE USED AVAIL CAP < <(df -H /System/Volumes/Data | awk 'END{print $2, $3, $4, $5}')
    SNAP=$(tmutil listlocalsnapshots / 2>/dev/null | grep -c 'com.apple') || SNAP=0
    # docker row = whole container incl. Docker.raw, which prune doesn't shrink → not "reclaimable"
    reclaim_kb=$(awk -F'\t' '$6 != "docker" {s+=$1} END{print s+0}' "$tmp")
    RECLAIM=$(awk -v k="$reclaim_kb" 'BEGIN{printf (k>1048576)?"%.1fG":"%.0fM", (k>1048576)?k/1048576:k/1024}')
    NCAND=$(grep -c . "$tmp")
    {
        echo "── disk: /System/Volumes/Data ──"
        printf "  size %s · used %s · free %s · %s used\n" "$SIZE" "$USED" "$AVAIL" "$CAP"
        printf "  APFS local snapshots: %s   (reclaim: just -g disk-clean-snapshots)\n" "${SNAP:-0}"
        printf "  candidates ≥%sMB: %s · up to ~%s reclaimable\n" "$MIN_MB" "$NCAND" "$RECLAIM"
    } >&2

    # fields: 1=kb 2=size 3=safety 4=label 5=path 6=mode  ·  show 2,3,4  ·  preview reads {5}/{2}/{3}
    sel=$(fzf --multi --delimiter='\t' --with-nth=2,3,4 --ansi \
        --header="used $USED · free $AVAIL/$SIZE ($CAP) · ${NCAND} items ≤ ~$RECLAIM"$'\nTAB=pick · ENTER=confirm · ESC=cancel    🟢 safe  🟡 care  🟠 docker' \
        --preview 'p={5}; echo "PATH : $p"; echo "SIZE : {2}"; echo "CLASS: {3}"; echo; case "{3}" in *SAFE*) echo "🟢 Безпечно — кеш/сміття, застосунок відновить сам.";; *CARE*) echo "🟡 Обережно — відновиться, але повторна збірка/завантаження займе час.";; *DOCK*) echo "🟠 Docker — НЕ rm; запущу docker prune -a (лише невживане).";; esac; echo; echo "── що всередині (top 20) ──"; du -sh "$p"/* 2>/dev/null | sort -rh | head -20' \
        --preview-window='right,55%,wrap' < "$tmp") || { echo "  cancelled — nothing deleted." >&2; rm -f "$tmp"; exit 0; }
    rm -f "$tmp"
    [ -n "$sel" ] || { echo "  nothing selected." >&2; exit 0; }

    # summary of the picks
    echo "→ selected:" >&2
    total_kb=0
    while IFS=$'\t' read -r kb sz safety label path mode; do
        printf "  %s  %-7s  %s\n" "$safety" "$sz" "$label" >&2
        [ "$mode" = docker ] || total_kb=$((total_kb + kb))
    done <<< "$sel"
    total_h=$(awk -v k="$total_kb" 'BEGIN{printf (k>1048576)?"%.1fG":"%.0fM", (k>1048576)?k/1048576:k/1024}')
    n=$(printf '%s\n' "$sel" | grep -c .)
    echo "  ── reclaim up to ~$total_h across $n item(s) ──" >&2

    gum confirm "Delete/prune the $n selected item(s) (~$total_h)?" || { echo "  aborted — nothing deleted." >&2; exit 0; }

    before=$(df -k /System/Volumes/Data | awk 'END{print $4}')
    i=0
    while IFS=$'\t' read -r kb sz safety label path mode; do
        i=$((i+1))
        case "$mode" in
            docker)
                echo "  [$i/$n] docker prune ($label) ..." >&2
                if docker system df >/dev/null 2>&1; then
                    echo "━━━ just ━━━  docker system prune -a --volumes -f" >&2
                    docker system prune -a --volumes -f && echo "      OK (Docker.raw shrinks only via Docker Desktop → Troubleshoot → Purge)" >&2
                else
                    echo "      SKIP — Docker daemon not running; start Docker Desktop, then rerun" >&2
                fi ;;
            contents)
                echo "  [$i/$n] wiping $path/* ..." >&2
                rm -rf "$path"/* 2>/dev/null && echo "      OK" >&2 || echo "      FAIL (in use / perms)" >&2 ;;
            rootcontents)
                # stop the downloader first, else it refills while we delete; glob expands as root
                echo "  [$i/$n] sudo: stop idleassetsd + wipe $path/* ..." >&2
                echo "━━━ sudo ━━━  sudo killall idleassetsd; sudo sh -c 'rm -rf \"$path\"/*'" >&2
                sudo killall idleassetsd 2>/dev/null || true
                sudo sh -c 'rm -rf "$1"/*' _ "$path" && echo "      OK — now System Settings → Wallpaper + Screen Saver: pick a non-Aerial one, or it refills" >&2 || echo "      FAIL" >&2 ;;
        esac
    done <<< "$sel"
    after=$(df -k /System/Volumes/Data | awk 'END{print $4}')
    freed=$(( (after - before) / 1024 ))
    echo "" >&2
    echo "disk-pick: done — freed ~${freed} MiB · free now: $(df -H /System/Volumes/Data | awk 'END{print $4}')" >&2

# --- Worktree cleanup (fzf+gum picker; YOU pick & confirm — never a raw remove) ---
#
# Interactive worktree cleaner mirroring disk-pick. Enumerates every
# .claude/worktrees/* of rescue-serverless, classes each, fzf multi-select with a
# preview (status / size / branch / uncommitted / untracked junk / live tmux pane),
# then gum-confirm → git worktree remove --force + prune. Never removes without
# your pick + confirm; risky classes get an extra "точно?" gate.
#   just -g wt-clean            усі ворктрі (TAB=позначити, ENTER=підтвердити)
#   just -g wt-clean safe       перед-фільтр fzf на "SAFE" (merged+clean, без пана)
[group('worktree')]
wt-clean filter="":
    #!/usr/bin/env bash
    set -uo pipefail
    command -v fzf >/dev/null 2>&1 || { echo "  fzf required (brew install fzf)" >&2; exit 1; }
    command -v gum >/dev/null 2>&1 || { echo "  gum required (brew install gum)" >&2; exit 1; }
    repo="$HOME/code/b2b/rescue-serverless"
    cd "$repo" || { echo "  FAIL: $repo not found" >&2; exit 1; }
    echo "→ wt-clean — збираю статус ворктрі (fetch + du, ~15s)…" >&2
    git fetch --prune origin >/dev/null 2>&1 || true
    main=$(git rev-parse origin/main 2>/dev/null || git rev-parse main)
    panes=$(tmux list-panes -a -F '#{pane_current_path}' 2>/dev/null | sort -u)
    self=$(git -C "{{invocation_directory()}}" rev-parse --show-toplevel 2>/dev/null || true)   # never offer the wt we run from
    tmp=$(mktemp)
    for wt in .claude/worktrees/*/; do
        wt="${wt%/}"; name="${wt##*/}"; abs="$repo/$wt"
        [ "$abs" = "$self" ] && continue                 # ніколи не чіпати це вікно
        head=$(git -C "$wt" rev-parse HEAD 2>/dev/null) || continue
        br=$(git -C "$wt" rev-parse --abbrev-ref HEAD 2>/dev/null)
        dirty=$(git -C "$wt" status --porcelain 2>/dev/null | grep -c . || true)
        live="no"; printf '%s\n' "$panes" | awk -v a="$abs" '$0 == a || index($0, a "/") == 1 {f=1} END{exit !f}' && live="yes"
        if git merge-base --is-ancestor "$head" "$main" 2>/dev/null; then merged=yes; else merged=no; fi
        if   [ "$live" = yes ];   then safety="🔒LIVE"
        elif [ "$merged" = no ];  then safety="🔴UNMERGED"
        elif [ "$dirty" -ne 0 ];  then safety="🟡DIRTY"
        else                           safety="🟢SAFE"; fi
        kb=$(du -sk "$abs" 2>/dev/null | cut -f1); [ -z "$kb" ] && kb=0
        sz=$(du -sh "$abs" 2>/dev/null | cut -f1); [ -z "$sz" ] && sz="?"
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$kb" "$sz" "$safety" "$name" "$abs" "$dirty" "$br" >> "$tmp"
    done
    [ -s "$tmp" ] || { echo "  немає ворктрі для показу" >&2; rm -f "$tmp"; exit 0; }
    sort -rn "$tmp" -o "$tmp"                             # найбільші зверху
    reclaim_kb=$(awk -F'\t' '$3 ~ /SAFE/ {s+=$1} END{print s+0}' "$tmp")
    RECLAIM=$(awk -v k="$reclaim_kb" 'BEGIN{printf (k>1048576)?"%.1fG":"%.0fM",(k>1048576)?k/1048576:k/1024}')
    NSAFE=$(awk -F'\t' '$3 ~ /SAFE/' "$tmp" | grep -c . || true)
    # fields: 1kb 2size 3safety 4name 5path 6dirty 7branch · show 2,3,4 · preview reads {5}
    sel=$(fzf --multi --delimiter='\t' --with-nth=2,3,4 --ansi --query="{{filter}}" \
        --header="🟢SAFE: ${NSAFE} · до ~${RECLAIM} безпечно"$'\nTAB=позначити · ENTER=підтвердити · ESC=скасувати   🟢 merged+clean  🟡 dirty  🔴 unmerged  🔒 live-pane' \
        --preview 'p={5}; echo "WT   : {4}"; echo "PATH : $p"; echo "SIZE : {2}"; echo "CLASS: {3}"; echo "BR   : {7}"; echo "DIRTY: {6} файл(ів)"; echo; case "{3}" in *SAFE*) echo "🟢 Змерджено в origin/main, чисто, без живого пана — безпечно знести.";; *DIRTY*) echo "🟡 Змерджено, АЛЕ є некомічене — знесення втратить його.";; *UNMERGED*) echo "🔴 НЕ в origin/main — гілка не змерджена, знесення = втрата роботи.";; *LIVE*) echo "🔒 Активний tmux-пан у ворктрі — НЕ чіпати.";; esac; echo; echo "── некомічене (git status --short) ──"; git -C "$p" status --short 2>/dev/null | head -20; echo; echo "── untracked-сміття (git clean -nd) ──"; git -C "$p" clean -nd 2>/dev/null | head -15' \
        --preview-window='right,62%,wrap' < "$tmp") || { echo "  скасовано — нічого не знесено." >&2; rm -f "$tmp"; exit 0; }
    rm -f "$tmp"
    [ -n "$sel" ] || { echo "  нічого не обрано." >&2; exit 0; }
    echo "→ обрано:" >&2; risky=0; total_kb=0
    while IFS=$'\t' read -r kb sz safety name path dirty br; do
        printf "  %s  %-7s  %s\n" "$safety" "$sz" "$name" >&2
        case "$safety" in *SAFE*) ;; *) risky=1 ;; esac
        total_kb=$((total_kb + kb))
    done <<< "$sel"
    total_h=$(awk -v k="$total_kb" 'BEGIN{printf (k>1048576)?"%.1fG":"%.0fM",(k>1048576)?k/1048576:k/1024}')
    n=$(printf '%s\n' "$sel" | grep -c . || true)
    echo "  ── знести $n ворктрі, звільнити ~$total_h ──" >&2
    if [ "$risky" = 1 ]; then
        gum confirm --default=false "⚠ Серед обраних є 🟡/🔴/🔒 (втрата роботи / активні). Точно знести всі $n?" </dev/tty || { echo "  скасовано." >&2; exit 0; }
    fi
    gum confirm "Знести $n ворктрі (~$total_h)?" </dev/tty || { echo "  скасовано." >&2; exit 0; }
    before=$(df -k /System/Volumes/Data | awk 'END{print $4}')
    i=0
    while IFS=$'\t' read -r kb sz safety name path dirty br; do
        i=$((i+1))
        echo "  [$i/$n] ━━━ git ━━━ worktree remove $path --force" >&2
        if git worktree remove "$path" --force 2>&1 | sed 's/^/      /' >&2; then echo "      OK" >&2; else echo "      FAIL" >&2; fi
    done <<< "$sel"
    git worktree prune 2>/dev/null || true
    after=$(df -k /System/Volumes/Data | awk 'END{print $4}')
    freed=$(( (after - before) / 1024 ))
    echo "" >&2
    echo "wt-clean: готово — звільнено ~${freed} MiB · вільно: $(df -H /System/Volumes/Data | awk 'END{print $4}')" >&2

# --- Todoist / Claude quick refs --------------------------------------------

# Today's Todoist tasks (uses $TODOIST_TOKEN from ~/dotfiles/.env)
[group('claude/todoist')]
todo-today:
    #!/usr/bin/env bash
    set -uo pipefail
    [ -f "$HOME/dotfiles/.env" ] && set -a && source "$HOME/dotfiles/.env" && set +a
    if [ -z "${TODOIST_TOKEN:-}" ]; then
        echo "TODOIST_TOKEN not set — add it to ~/dotfiles/.env" >&2; exit 1
    fi
    echo "━━━ xh -b --ignore-stdin GET 'https://api.todoist.com/api/v1/tasks' filter==today 'Authorization:Bearer \$TODOIST_TOKEN' ━━━" >&2
    xh -b --ignore-stdin GET "https://api.todoist.com/api/v1/tasks" \
        filter==today \
        "Authorization:Bearer $TODOIST_TOKEN" \
        | jq -r '.results[]? | "  • \(.content)   [\(.id)]"' 2>/dev/null \
        || echo "  (no tasks or jq missing)"

# Forward to the project-local Claude statusline tokens recipe
[group('claude/todoist')]
tokens:
    #!/usr/bin/env bash
    echo "━━━ just ━━━  cd ~/dotfiles && just tokens" >&2
    cd ~/dotfiles && exec just tokens

# --- Claude Code profiles (окремі теки через CLAUDE_CONFIG_DIR) --------------
#
# default        = живий ~/.claude (не копіюється, stow як є)
# <name>         = самодостатня копія у ~/.claude-profiles/<name>
# активний стан  = ~/.claude-active (1 слово; відсутній → default)
# zsh-обгортка   = zsh/.zsh_spaces/claude/claude-space.zsh задає
#                  CLAUDE_CONFIG_DIR при запуску `claude`.
#
# Перемикання діє з НАСТУПНОГО запуску `claude`, не в живій сесії.
# setup/save зберігають конфіг + plugins/ + .claude.json (MCP/trust; логін на macOS — Keychain),
# але ВИКЛЮЧАЮТЬ рантайм-логи (jobs/ projects/ sessions/ ...) — новий
# профіль наростить свої. Правила копіювання — одні, у _c-sync.
#
#   jg c-list            усі профілі + активний
#   jg c-setup <name>    створити новий зі знімка активного (fail якщо є)
#   jg c-save <name>     оновити знімок активного → <name>
#   jg c-switch <name>   зробити активним (default = живий ~/.claude)
#   jg c-delete <name>   видалити (gum confirm; не default, не активний)

# Список профілів + активний (● = активний)
[group('claude/profiles')]
c-list:
    #!/usr/bin/env bash
    set -uo pipefail
    green='\033[32m'; cyan='\033[36m'; dim='\033[2m'; yellow='\033[33m'; reset='\033[0m'
    profiles="$HOME/.claude-profiles"
    echo "━━━ just ━━━  just -g _c-active" >&2; active=$(just -g _c-active)
    printf "\n  ${cyan}%-3s%-14s %-8s %s${reset}\n" "" "PROFILE" "SIZE" "PATH"
    mark=" "; [ "$active" = default ] && mark="●"
    # default = живий ~/.claude (2ГБ+ рантайму) — не du-имо його заради колонки
    printf "  ${green}%s${reset}  %-14s %-8s ${dim}%s${reset}\n" "$mark" "default" "live" "$HOME/.claude"
    if [ -d "$profiles" ]; then
        for d in "$profiles"/*/; do
            [ -d "$d" ] || continue
            name=$(basename "$d")
            mark=" "; [ "$active" = "$name" ] && mark="●"
            sz=$(du -sh "$d" 2>/dev/null | cut -f1)
            printf "  ${green}%s${reset}  %-14s %-8s ${dim}%s${reset}\n" "$mark" "$name" "${sz:-?}" "$d"
        done
    fi
    printf "\n  ${dim}активний:${reset} ${yellow}%s${reset}  ${dim}(діє з наступного запуску claude)${reset}\n\n" "$active"

# Створити новий профіль зі знімка поточного активного (fail якщо існує)
[group('claude/profiles')]
c-setup name:
    #!/usr/bin/env bash
    set -euo pipefail
    name="$1"
    [[ "$name" =~ ^[A-Za-z0-9_-]+$ && "$name" != default ]] || { echo "  назва недопустима: лише [A-Za-z0-9_-], не 'default' (блокує . .. / → \$HOME)" >&2; exit 1; }
    dst="$HOME/.claude-profiles/$name"
    [ -e "$dst" ] && { echo "  профіль '$name' вже існує — онови через: jg c-save $name" >&2; exit 1; }
    echo "━━━ just ━━━  just -g _c-active" >&2; active=$(just -g _c-active)
    echo "━━━ just ━━━  just -g _c-dir \"$active\"" >&2; src=$(just -g _c-dir "$active")
    echo "→ setup '$name' зі знімка '$active'..." >&2
    echo "━━━ just ━━━  just -g _c-sync \"$src\" \"$dst\"" >&2
    if ! just -g _c-sync "$src" "$dst"; then
        echo "  ✗ setup провалився — прибираю частковий $dst" >&2
        rm -rf "$dst"
        exit 1
    fi
    echo "  OK — профіль '$name' створено. Активувати: jg c-switch $name" >&2

# Оновити знімок поточного активного → <name> (rsync mirror; створює за потреби)
[group('claude/profiles')]
c-save name:
    #!/usr/bin/env bash
    set -euo pipefail
    name="$1"
    [[ "$name" =~ ^[A-Za-z0-9_-]+$ && "$name" != default ]] || { echo "  назва недопустима: лише [A-Za-z0-9_-], не 'default' (блокує . .. / → \$HOME)" >&2; exit 1; }
    dst="$HOME/.claude-profiles/$name"
    echo "━━━ just ━━━  just -g _c-active" >&2; active=$(just -g _c-active)
    echo "━━━ just ━━━  just -g _c-dir \"$active\"" >&2; src=$(just -g _c-dir "$active")
    [ "$src" = "$dst" ] && { echo "  '$name' зараз активний — він уже живий, зміни вже там" >&2; exit 1; }
    echo "→ save '$active' → '$name'..." >&2
    echo "━━━ just ━━━  just -g _c-sync \"$src\" \"$dst\"" >&2
    just -g _c-sync "$src" "$dst"
    echo "  OK — знімок збережено у '$name'" >&2

# Зробити профіль активним (default = живий ~/.claude)
[group('claude/profiles')]
c-switch name:
    #!/usr/bin/env bash
    set -euo pipefail
    name="$1"
    [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "  назва недопустима: лише [A-Za-z0-9_-]" >&2; exit 1; }
    if [ "$name" != default ] && [ ! -d "$HOME/.claude-profiles/$name" ]; then
        echo "  профіль '$name' не існує — створи: jg c-setup $name" >&2
        exit 1
    fi
    echo "$name" > "$HOME/.claude-active"
    echo "→ активний профіль: $name" >&2
    echo "  ⚠ діє з НАСТУПНОГО запуску \`claude\` (не в поточній сесії)" >&2

# Видалити профіль (заборонено default + активний; gum confirm)
[group('claude/profiles')]
c-delete name:
    #!/usr/bin/env bash
    set -euo pipefail
    name="$1"
    [ "$name" = default ] && { echo "  'default' видалити не можна — це живий ~/.claude" >&2; exit 1; }
    [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "  назва недопустима: лише [A-Za-z0-9_-] (блокує ../ поза ~/.claude-profiles)" >&2; exit 1; }
    dst="$HOME/.claude-profiles/$name"
    [ -d "$dst" ] || { echo "  профіль '$name' не існує" >&2; exit 1; }
    echo "━━━ just ━━━  just -g _c-active" >&2; active=$(just -g _c-active)
    [ "$active" = "$name" ] && { echo "  '$name' зараз активний — спершу: jg c-switch default" >&2; exit 1; }
    sz=$(du -sh "$dst" 2>/dev/null | cut -f1)
    if command -v gum >/dev/null 2>&1; then
        gum confirm "Видалити профіль '$name' (${sz})?" || { echo "  скасовано" >&2; exit 0; }
    else
        printf "  Видалити профіль '%s' (%s)? [y/N] " "$name" "$sz" >&2; read -r ans
        [ "$ans" = y ] || { echo "  скасовано" >&2; exit 0; }
    fi
    echo "→ rm -rf $dst" >&2
    rm -rf "$dst"
    echo "  OK — профіль '$name' видалено" >&2

# Приватне: активний профіль (default, якщо файл відсутній/порожній). Єдине
# джерело правди для читання ~/.claude-active (дзеркалиться в claude-space.zsh).
[private]
[group('claude/profiles')]
_c-active:
    #!/usr/bin/env bash
    a=default; [ -f "$HOME/.claude-active" ] && a=$(cat "$HOME/.claude-active")
    [ -z "$a" ] && a=default
    printf '%s\n' "$a"

# Приватне: конфіг-тека профілю (default → живий ~/.claude, інакше profiles/<name>).
# Єдине джерело правди для мапи назва→тека.
[private]
[group('claude/profiles')]
_c-dir name:
    #!/usr/bin/env bash
    [ "{{name}}" = default ] && printf '%s\n' "$HOME/.claude" || printf '%s\n' "$HOME/.claude-profiles/{{name}}"

# Приватне: rsync конфіга src→dst, розіменовуючи stow-симлінки, виключаючи
# рантайм-логи. Єдине джерело правди для правил копіювання (setup + save).
[private]
[group('claude/profiles')]
_c-sync src dst:
    #!/usr/bin/env bash
    set -euo pipefail
    src="{{src}}"; dst="{{dst}}"
    [ -d "$src" ] || { echo "  джерело не існує: $src" >&2; exit 1; }
    # Рантайм-стан → якоримо на КОРІНЬ (ведучий /), щоб не зачепити однойменні
    # теки в plugins/ (напр. plugins/*/cache). Патерни без / (*.sock, *.bak) —
    # на будь-якій глибині. Масив = єдине джерело + резолвлений банер нижче.
    excludes=(
        --exclude '/jobs/' --exclude '/projects/' --exclude '/file-history/'
        --exclude '/sessions/' --exclude '/shell-snapshots/' --exclude '/telemetry/'
        --exclude '/cache/' --exclude '/paste-cache/' --exclude '/daemon/'
        --exclude '/worktrees/' --exclude '/backups/' --exclude '/debug/'
        --exclude '/chrome/' --exclude '/downloads/' --exclude '/ide/'
        --exclude '/tasks/' --exclude '/channels/' --exclude '/session-env/'
        --exclude '/history.jsonl' --exclude '/cost-log.jsonl' --exclude '/session-costs.log'
        --exclude '/daemon.log' --exclude '/daemon.lock' --exclude '/daemon-*'
        --exclude '/daemon.status.json'
        --exclude '/gh-pr-status-cache.json' --exclude '/stats-cache.json'
        --exclude '/.last-*'
        --exclude '*.sock' --exclude '.DS_Store'
        --exclude '*.bak' --exclude '*.bak.*' --exclude '*.bak-*'
    )
    mkdir -p "$dst"
    echo "━━━ rsync ━━━  rsync -aL --delete ${excludes[*]} $src/ $dst/" >&2
    # rc=24 (файли зникли під час копії живого ~/.claude) — доброякісний, не падаємо.
    rc=0; rsync -aL --delete "${excludes[@]}" "$src/" "$dst/" || rc=$?
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 24 ]; then
        echo "  ✗ rsync впав (rc=$rc)" >&2; exit "$rc"
    fi
    # default тримає стан (MCP, trust, onboarding) у ~/.claude.json — ПОЗА ~/.claude;
    # профіль з CLAUDE_CONFIG_DIR читає $dst/.claude.json. Логін на macOS — у Keychain.
    if [ "$src" = "$HOME/.claude" ] && [ -f "$HOME/.claude.json" ]; then
        echo "  + ~/.claude.json → $dst/.claude.json" >&2; cp "$HOME/.claude.json" "$dst/.claude.json"
    fi
    sz=$(du -sh "$dst" 2>/dev/null | cut -f1)
    echo "  OK — $dst (${sz})" >&2

# --- Search / FS helpers ----------------------------------------------------

# Fuzzy-pick a directory under ~ via fd + fzf, print path
[group('search')]
pickdir:
    #!/usr/bin/env bash
    echo "→ fd dirs under \$HOME → fzf..." >&2
    fd --type d --hidden --exclude .git --exclude node_modules . "$HOME" \
        | fzf --prompt="cd → " --height=50% --border --preview='ls -la {}'

# ast-grep: structural (AST-aware) code search — matches SYNTAX, not text.
# $CODE-patterns with metavariables: $X = one node, $$$ = any number of nodes.
# Unlike rg, ніколи не спрацює на коментарі/рядку — тільки на реальному коді.
[group('search')]
astg pattern lang="python":
    #!/usr/bin/env bash
    set -euo pipefail
    echo "━━━ ast-grep run -p '{{pattern}}' -l {{lang}} ━━━" >&2
    ast-grep run -p '{{pattern}}' -l {{lang}} .

# ast-grep interactive: results → fzf + bat preview, Enter = nvim at the line
[group('search')]
astgp pattern lang="python":
    #!/usr/bin/env bash
    set -euo pipefail
    echo "━━━ ast-grep run -p '{{pattern}}' -l {{lang}} --json ━━━" >&2
    pick=$(ast-grep run -p '{{pattern}}' -l {{lang}} --json=compact . \
        | jq -r '.[] | "\(.file):\(.range.start.line + 1): \(.lines | split("\n")[0])"' \
        | fzf --prompt='ast-grep → ' --height=70% --border --delimiter=: \
              --preview='bat --color=always --style=numbers --highlight-line {2} {1}' \
              --preview-window='right,60%,+{2}/2') || exit 0
    nvim "+$(echo "$pick" | cut -d: -f2)" "$(echo "$pick" | cut -d: -f1)"

# ast-grep cheatsheet — house-rule hunts for rescue-serverless
[group('search')]
astg-help:
    @echo 'ast-grep — структурний пошук по AST (не текст — синтаксис)'
    @echo ''
    @echo '  СУТЬ: $X = будь-який ОДИН вузол, $$$ = скільки завгодно вузлів.'
    @echo '  rg знайде getattr і в коментарі/рядку — ast-grep тільки РЕАЛЬНИЙ виклик.'
    @echo ''
    @echo '  Полювання на house-rule порушення:'
    @echo '    just -g astg "getattr($O, $A)"            # заборонений getattr'
    @echo '    just -g astg "hasattr($O, $A)"            # заборонений hasattr'
    @echo '    just -g astg "$T.scan($$$)"               # DynamoDB scan без дозволу'
    @echo '    just -g astg "print($$$)"                 # debug-leftover print'
    @echo '    just -g astg "except $E: pass"            # проковтнутий exception'
    @echo ''
    @echo '  Рефакторинг з заміною (spot-check перед --update-all):'
    @echo '    ast-grep run -p "$X.format($$$)" -r "f-string тут" -l python .'
    @echo ''
    @echo '  Інтерактивно: just -g astgp "<pattern>"     # fzf+bat, Enter → nvim'
    @echo '  Мови: -l python|ts|tsx|js|rust|go|lua ...'

# rg + bat preview from the current dir
[group('search')]
rgp pattern:
    #!/usr/bin/env bash
    echo "→ rg '{{pattern}}' in $(pwd) → fzf+bat preview..." >&2
    rg --color=always --line-number -- "{{pattern}}" \
        | fzf --ansi --delimiter=: \
              --preview='bat --color=always --style=numbers --highlight-line {2} {1}' \
              --preview-window='right,60%,+{2}/2'

# П'ятнична stale-тріаж (self-review pro-note #1): кожен PR старший за
# N днів без оновлень — merge / close / явний план. Мета: у п'ятницю 0 рядків.
[group('git')]
pr-stale days="7":
    #!/usr/bin/env bash
    set -euo pipefail
    echo "→ мої open PR, stale > {{days}}d (мета: порожньо)…" >&2
    gh pr list --author "@me" --state open \
        --json number,title,updatedAt,createdAt,url \
        | jq -r --argjson d {{days}} '
            .[] | select((now - (.updatedAt | fromdateiso8601)) / 86400 > $d)
            | [(.number | tostring),
               (((now - (.createdAt | fromdateiso8601)) / 86400 | floor | tostring) + "d open"),
               (((now - (.updatedAt | fromdateiso8601)) / 86400 | floor | tostring) + "d stale"),
               .title[:55], .url] | @tsv' \
        | { grep . || { echo "  ✅ 0 stale PR — тріаж чистий" >&2; exit 0; }; } \
        | while IFS=$'\t' read -r n open stale title url; do
            printf "  🔴 #%-5s %-9s %-10s %s\n     %s\n" "$n" "$open" "$stale" "$title" "$url"
          done
    echo "" >&2
    echo "  Правило: merge / close / коментар-план — третього не дано." >&2

# Інтерактивна тріаж stale PR-ів (gum): по кожному — merge / план / close / skip.
# П'ятничний ритуал з pr-stale, але з діями замість списку. Merge = --merge
# (конвенція репо — merge commits). Всі дії робиш ТИ — з confirm-ами.
[group('git')]
pr-stale-fix days="7":
    #!/usr/bin/env bash
    set -euo pipefail
    command -v gum >/dev/null 2>&1 || { echo "  gum відсутній: brew install gum" >&2; exit 1; }
    echo "→ інтерактивна тріаж stale > {{days}}d…" >&2
    list=$(gh pr list --author "@me" --state open \
        --json number,title,updatedAt,createdAt,url \
        | jq -r --argjson d {{days}} '
            .[] | select((now - (.updatedAt | fromdateiso8601)) / 86400 > $d)
            | [(.number | tostring),
               (((now - (.updatedAt | fromdateiso8601)) / 86400 | floor | tostring) + "d stale"),
               .title[:60], .url] | @tsv')
    if [ -z "$list" ]; then gum style --foreground 2 --bold "✅ 0 stale PR — тріаж чистий"; exit 0; fi
    while IFS=$'\t' read -r n age title url; do
        gum style --border rounded --padding "0 1" --border-foreground 3 "#$n · $age" "$title"
        act=$(gum choose --header "Що робимо з #$n?" \
            "🌐 відкрити в браузері" "✅ merge" "📝 план-коментар" "❌ close" "⏭ skip") || act="⏭ skip"
        case "$act" in
            🌐*) echo "  → open $url" >&2; open "$url" ;;
            ✅*) gum confirm "Merge #$n (--merge)?" \
                    && { echo "  ━━━ gh pr merge $n --merge ━━━" >&2; gh pr merge "$n" --merge; } ;;
            📝*) plan=$(gum write --header "План по #$n (порожньо = скасувати)" \
                        --placeholder "що і коли зробиш; це піде коментарем у PR") || plan=""
                 if [ -n "$plan" ]; then
                     echo "  ━━━ gh pr comment $n --body <план> ━━━" >&2
                     gh pr comment "$n" --body "$plan" >/dev/null && echo "  OK — коментар запощено" >&2
                 fi ;;
            ❌*) gum confirm "Close #$n?" \
                    && { echo "  ━━━ gh pr close $n ━━━" >&2; gh pr close "$n"; } ;;
            *) echo "  ⏭ пропущено" >&2 ;;
        esac
    done <<< "$list"
    echo "" >&2; just -g pr-stale {{days}}

# gh-dash: TUI-дашборд усіх PR/issues (0 токенів — без Claude). Розділи й
# фільтри — стандартний конфіг gh-dash (~/.config/gh-dash/config.yml).
[group('git')]
dash:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "→ gh dash (q — вийти, ? — довідка)…" >&2
    gh dash

# house-rules gate (self-review pro-note #2): ast-grep по ЗМІНЕНИХ python-файлах
# vs merge-base — ловить машинно-перевірювані правила ДО пушу/рев'ю.
# Патерни = найчастіші класи зі 123 feedback-пам'ятей.
[group('git')]
rules-check base="origin/main":
    #!/usr/bin/env bash
    set -euo pipefail
    echo "→ house-rules gate: ast-grep по diff vs {{base}}…" >&2
    mb=$(git merge-base {{base}} HEAD 2>/dev/null || echo {{base}})
    files=$( { git diff --name-only "$mb"; git diff --name-only; } | sort -u | grep '\.py$' || true)
    if [ -z "$files" ]; then echo "  ✅ python-файлів у diff нема" >&2; exit 0; fi
    echo "  файлів: $(echo "$files" | wc -l | tr -d ' ')" >&2
    fail=0
    check() { # $1=pattern $2=label
        local hits
        hits=$(echo "$files" | xargs ast-grep run -p "$1" -l python 2>/dev/null || true)
        if [ -n "$hits" ]; then
            echo ""; echo "  🔴 $2  (pattern: $1)"
            echo "$hits" | sed 's/^/     /' | head -12
            fail=1
        fi
    }
    check 'getattr($O, $A)'   'getattr заборонений — прямий доступ до Pydantic-поля'
    check 'hasattr($O, $A)'   'hasattr заборонений'
    check '$T.scan($$$)'      'DynamoDB scan без дозволу — Query або GSI'
    check 'print($$$)'        'debug print — прибери або logger'
    check 'except $E: pass'   'проковтнутий exception — logger.exception обов'"'"'язковий'
    if [ "$fail" -eq 0 ]; then echo "  ✅ house-rules чисто" >&2
    else echo "" ; echo "  FAIL — виправ або усвідомлено проігноруй (звіт вище)" >&2; exit 1; fi

# --- TIL: engineering growth loop -------------------------------------------
# Capture: /til у Claude-сесії пише wiki/til-*.md у zettelkasten.
# Review:  ці рецепти — читання, повторення (spaced repetition), пошук.

TIL_DIR := env_var('HOME') / "zettelkasten/claude_code/wiki"

# Browse all TILs: fzf + bat preview, Enter = open in nvim
[group('til')]
til:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "→ TIL browser ({{TIL_DIR}}/til-*.md) → fzf+bat..." >&2
    pick=$(fd 'til-.*\.md' "{{TIL_DIR}}" 2>/dev/null | sort -r \
        | fzf --prompt="TIL → " --height=80% --border \
              --preview='bat --color=always --style=plain {}' \
              --preview-window='right,65%') || { echo "  (нічого не обрано)" >&2; exit 0; }
    nvim "$pick"

# Random TIL in the terminal — spaced repetition, add to shell startup or cron
[group('til')]
til-random:
    #!/usr/bin/env bash
    set -euo pipefail
    f=$(fd 'til-.*\.md' "{{TIL_DIR}}" 2>/dev/null | sort -R | head -1)
    if [ -z "$f" ]; then echo "  поки нема TIL — у Claude-сесії: /til <що вивчив>" >&2; exit 0; fi
    echo "━━━ 🎲 random TIL: $(basename "$f") ━━━" >&2
    bat --color=always --style=plain --paging=never "$f"   # never a pager: the first shell of the day may be a service window (health-srv stuck at boot 27.11)

# Full-text search across TILs (rg + fzf + bat)
[group('til')]
til-grep pattern:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "→ rg '{{pattern}}' у TIL-ах..." >&2
    rg --color=always --line-number -- "{{pattern}}" "{{TIL_DIR}}" --glob 'til-*.md' \
        | fzf --ansi --delimiter=: \
              --preview='bat --color=always --style=plain --highlight-line {2} {1}' \
              --preview-window='right,60%,+{2}/2'

# Новий TIL з терміналу (gum) — без Claude: title → topic → body → нотатка
# з vault-frontmatter + рядок у log.md. Для перевірених технічних фактів
# краще /til (Claude верифікує) — це швидкий ручний шлях.
[group('til')]
til-new:
    #!/usr/bin/env bash
    set -euo pipefail
    command -v gum >/dev/null 2>&1 || { echo "  gum відсутній: brew install gum" >&2; exit 1; }
    title=$(gum input --header "TIL — що вивчив? (один рядок)" --width 80) || exit 0
    [ -z "$title" ] && exit 0
    topic=$(gum choose --header "Топік:" \
        "topic/backend" "topic/aws" "topic/python" "topic/devops" \
        "topic/tooling" "topic/dotfiles" "topic/git" "topic/llm") || topic="topic/misc"
    body=$(gum write --header "Тіло (Що вивчив / Чому так / Приклад / Як застосовувати)" \
        --width 100 --height 12) || body=""
    slug=$(echo "$title" | iconv -t ascii//TRANSLIT 2>/dev/null | tr '[:upper:]' '[:lower:]' \
        | sed 's/[^a-z0-9]\+/-/g; s/^-//; s/-$//' | cut -c1-40)
    [ -z "$slug" ] && slug="note-$(date +%H%M%S)"
    d=$(date +%F)
    f="{{TIL_DIR}}/til-$d-$slug.md"
    {
        printf -- '---\ntags: [wiki, til, %s]\ntype: wiki\nproject: misc\ndate: %s\naliases: []\n---\n\n' "$topic" "$d"
        printf '# TIL — %s\n\n%s\n\n## Related\n- [[MOC-wiki]]\n' "$title" "$body"
    } > "$f"
    echo "- [[wiki/til-$d-$slug]] \`til\` — $title  $d" >> "$HOME/zettelkasten/claude_code/log.md"
    gum style --border rounded --padding "0 1" --border-foreground 2 \
        "✅ $f" "переглянути: just -g til · повторення: til-random"

# TIL cheatsheet
[group('til')]
til-help:
    @echo "TIL — конвеєр інженерного росту (capture → review → repeat)"
    @echo ""
    @echo "  /til <урок>        # у Claude-сесії: перевірена лекція → wiki/til-*.md"
    @echo "  /til               # без арг.: Claude майнить уроки з поточної сесії"
    @echo "  just -g til-new    # швидкий TIL з терміналу (gum, без Claude)"
    @echo "  just -g til        # fzf+bat браузер, Enter → nvim"
    @echo "  just -g til-random # випадковий TIL (spaced repetition; 1/день у новому терміналі)"
    @echo "  just -g til-grep X # повнотекстовий пошук"
    @echo ""
    @echo "  Файли: ~/zettelkasten/claude_code/wiki/til-YYYY-MM-DD-<slug>.md"

# --- Self-help --------------------------------------------------------------

# List all global recipes
[group('self')]
ls:
    @just -g --list

# Show source of a recipe without running it
[group('self')]
show recipe:
    @just -g --show {{recipe}}

# Rebuild fleet.json (tmux 🙋 badges) from the live b2b windows; 🙋 only from ~/.claude/fleet-board/need-mike.tsv
[group('fleet')]
fleet-icons:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "→ [1/2] rebuilding fleet.json from live b2b windows..." >&2
    python3 ~/.claude/fleet-board/bin/fleet-icons.py
    echo "→ [2/2] syncing tmux badges (fleet-sync.sh)..." >&2
    bash ~/dotfiles/tmux/scripts/fleet-sync.sh && echo "  OK" >&2 || { echo "  FAIL (fleet-sync.sh)" >&2; exit 1; }

# Print the fleet board once (same renderer + format as tmux window 3); w=width, plain=1 strips colors
[group('fleet')]
fleet w="" plain="":
    #!/usr/bin/env bash
    set -euo pipefail
    echo "→ rendering fleet board once (FLEET_ONCE=1 ~/.claude/fleet-board/fleet-live.sh)..." >&2
    W="{{w}}"; [[ -n "$W" ]] || W=$(tput cols 2>/dev/null || echo 120)
    # newest sprint board (w<N>) unless FLEET_S is set — the old "b2b" session is gone
    if [[ -z "${FLEET_S:-}" ]]; then
      N=$(ls -d ~/.claude/fleet-board/w[0-9]* 2>/dev/null | sed 's/.*w//' | sort -n | tail -1)
      export FLEET_S=W$N FLEET_B=~/.claude/fleet-board/w$N FLEET_CS=~/.claude/fleet-board/w$N/panel-collapsed
      echo "  session $FLEET_S" >&2
    fi
    if [[ -n "{{plain}}" ]]; then
      FLEET_ONCE=1 FLEET_W="$W" ~/.claude/fleet-board/fleet-live.sh | sed $'s/\x1b\\[[0-9;]*m//g'
    else
      FLEET_ONCE=1 FLEET_W="$W" ~/.claude/fleet-board/fleet-live.sh
    fi
    echo "  OK" >&2

# after a reboot: reopen the Claude sessions that were alive, one tmux window each (gum picks; hours=6, --all also b2b, --yes no picker, --dry only list)
claude-restore *args="":
    @echo "━━━ python ━━━  python3 ~/.claude/scripts/restore-sessions.py {{args}}" >&2
    python3 ~/.claude/scripts/restore-sessions.py {{args}}
