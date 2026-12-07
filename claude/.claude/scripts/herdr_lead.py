#!/usr/bin/env python3
"""herdr_lead.py — statusline lines for the LEAD running in the Herdr app (herdr-core / hc).

Prints nothing unless this terminal ($HC_TERMINAL_ID) carries the hc label role=lead.
Teammates are the hc terminals labelled role=teammate (+ name=, task=, progress=<file>):
  hc label t4 role=lead
  hc label t2 role=teammate name=notifs "task=банери + Telegram" progress=~/.claude/fleet-board/w47/progress/17.md
The «чекає на» part is the last «Чекаю на: …» line of the teammate's progress file (the screen may be scrolled).
  herdr_lead.py             render
  herdr_lead.py --selftest  check the parsing
"""
import glob
import json
import os
import re
import subprocess
import sys

HC = os.path.expanduser("~/.local/bin/herdr-core")
R, DIM, CYAN, GREEN, YELLOW, RED, BOLD = "\033[0m", "\033[2m", "\033[36m", "\033[32m", "\033[33m", "\033[31m", "\033[1m"
# hc status.state → how the row reads; «done» = finished its turn, the ball is on someone else
STATE = {"working": (CYAN, "🔄 працює"), "blocked": (RED, "⛔ дозвіл"), "done": (GREEN, "✅ хід зроблено"),
         "idle": (DIM, "💤 вільний")}


def hc(*args):
    try:
        out = subprocess.run([HC, *args, "--json"], capture_output=True, text=True, timeout=2).stdout
        return json.loads(out or "null")
    except (OSError, subprocess.SubprocessError, ValueError):
        return None


def waits_on(text):
    """the last «Чекаю на: X» of a progress file → X (None when the file never says)."""
    hits = re.findall(r"Чекаю на:\s*(.+)", text or "")
    return hits[-1].strip() if hits else None


def on_mike(st, who):
    """the ball is with Mike only when he is the FIRST one named («лід → Mike» = still the lead's)."""
    return bool(who) and st != "working" and who.lower().lstrip(" 🙋").startswith("mike")


def board():
    """newest sprint board dir (numeric: w48 after w9)."""
    ws = glob.glob(os.path.expanduser("~/.claude/fleet-board/w[0-9]*/"))
    return sorted(ws, key=lambda d: int(re.search(r"/w(\d+)/$", d)[1]))[-1] if ws else ""


def tsv(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return [ln.rstrip("\n").split("\t") for ln in fh if "\t" in ln]
    except OSError:
        return []


def try_line(name, who):
    """Mike 03.12 «чому статуслайн не пише про проби»: a window that waits on Mike's try → «#PR jb2b <recipe>» (board files only)."""
    if not on_mike("done", who) or not re.search(r"\bпроба\b|\bjb2b\s+\S+-try\b", who or ""):
        return None  # only a try that waits on Mike himself (not «lock held by …-try», not «MFA token»)
    b = board()
    prs = [f[0] for f in tsv(f"{b}pr-windows.tsv") if f[1:2] == [f"W48:{name}"] or f[1:2] == [name]]
    recipes = dict((f[0], f[1]) for f in tsv(f"{b}preflight-map.tsv") if len(f) > 1)
    pr = next((n for n in reversed(prs) if n in recipes), None)
    return f"#{pr} jb2b {recipes[pr]}" if pr else None


WHO_CACHE = "/tmp/herdr-lead-who-badge.txt"


def who_badge(session):
    """Mike 03.12: the /who badge in the statusline, emoji + count only («👥16 · 🔄1 · 🙋4 · 🧪3 …»); cached 30 s."""
    import time
    try:
        if time.time() - os.path.getmtime(WHO_CACHE) < 30:
            return open(WHO_CACHE, encoding="utf-8").read().strip()
    except OSError:
        pass
    try:
        out = subprocess.run([sys.executable, os.path.expanduser("~/.claude/scripts/lead.py"), "who"], capture_output=True, text=True,
                             timeout=3, env={**os.environ, "LEAD_SESSION": session,  # the statusline runs with a bare PATH: lead.py needs `hc`
                                             "PATH": os.path.expanduser("~/.local/bin") + ":/opt/homebrew/bin:/usr/local/bin:" + os.environ.get("PATH", "")}).stdout
    except (OSError, subprocess.SubprocessError):
        return ""
    first = next((ln for ln in out.splitlines() if ln.startswith("👥")), "")
    badge = " · ".join(part.split()[0] for part in first.split(" · ") if part.strip())
    if not badge or badge.startswith("👥0"):
        return ""  # lead.py saw no windows (hc missing / timeout): fall back to own counts, never cache a zero
    try:
        with open(WHO_CACHE, "w", encoding="utf-8") as fh:
            fh.write(badge)
    except OSError:
        pass
    return badge


def cut(s, n):
    return s if len(s) <= n else s[: n - 1] + "…"


def prio_of(task):
    """«PUN-2202» in the task label → its score from priorities.tsv (Mike's 0-100), else 50."""
    m = re.search(r"PUN-\d+", task or "")
    if not m:
        return 50
    weeks = glob.glob(os.path.expanduser("~/.claude/fleet-board/w[0-9]*/priorities.tsv"))
    for path in sorted(weeks, key=lambda p: int(re.search(r"/w(\d+)/", p)[1]))[-1:]:  # numeric: w48 after w9
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                f = line.split("\t")
                if f[0] == m[0] and len(f) > 1 and (d := re.search(r"\d+", f[1])):
                    return int(d[0])
    return 50


def row(t, info):
    """one short line: address name icon · task · who it waits on (no «where», it repeats the task)."""
    lb = info.get("labels") or {}
    st = (info.get("status") or {}).get("state") or ("ended" if info.get("state") != "live" else "?")
    colour, word = STATE.get(st, (DIM, "⚫ " + st))
    name = lb.get("name") or t["address"]
    who = None
    if lb.get("progress"):
        try:
            with open(os.path.expanduser(lb["progress"]), encoding="utf-8") as f:
                who = waits_on(f.read())
        except OSError:
            pass
    mk = on_mike(st, who)
    icon = word.split()[0] if st in ("working", "blocked") or not who else ("🙋" if mk else "⏳")
    out = f"{DIM}{t['address']}{R} {BOLD}{name}{R} {YELLOW if mk else colour}{icon}{R}"
    task = re.sub(r"^\W+\s*", "", lb.get("task") or "")  # drop the leading colour emoji
    if task:
        out += f" {cut(task, 34)}"
    if st == "working" and (info.get("status") or {}).get("msg"):
        out += f" {DIM}· {cut(info['status']['msg'], 30)}{R}"
    elif who:
        out += f" {DIM}·{R} {YELLOW if mk else DIM}{cut(who, 30)}{R}"
    return out, st, who


def rank(st, who, task):
    """sort key: permission prompt → on Mike → working → the rest; inside a group the higher PUN score first."""
    group = 0 if st == "blocked" else 1 if on_mike(st, who) else 2 if st == "working" else 3
    return group, -prio_of(task)


TOP = 5  # Mike 02.12: only the most important rows, the rest folds into «… +N»


def main():
    me = os.environ.get("HC_TERMINAL_ID")
    if not me:
        return
    mine = hc("get", me) or {}
    if (mine.get("labels") or {}).get("role") != "lead":
        return
    rows, n_mike, busy, tries = [], 0, 0, []
    for t in (hc("ls") or {}).get("terminals", []):
        info = hc("get", t["address"]) or {}
        lb = info.get("labels") or {}
        if lb.get("role") != "teammate" or lb.get("herdr.space") != (mine.get("labels") or {}).get("herdr.space"):
            continue  # only this lead's own Space (W48 lead must not list the dotfiles teammates)
        line, st, who = row(t, info)
        rows.append((rank(st, who, lb.get("task")), line, lb.get("name") or t["address"]))
        if st != "working" and (tl := try_line(lb.get("name") or "", who)):
            tries.append(tl)
        busy += st == "working"
        n_mike += on_mike(st, who)
    rows.sort(key=lambda r: r[0])
    session = ((mine.get("labels") or {}).get("where") or mine.get("where") or "W48").split(" /")[0].strip() or "W48"
    badge = who_badge(session)  # same counts as /who: 🔄 працюють · 🙋 на тобі · 🧪 проби · 🧭 лід · 🚂 dev · ⏳ інше вікно · 💤
    head = f"👑 {BOLD}ЛІД{R} {DIM}{me} ·{R} " + (badge or f"👥 {len(rows)}")
    if rows and not badge:
        head += f" {DIM}·{R} {CYAN}🔄 {busy}{R} {DIM}·{R} {YELLOW}🙋 {n_mike}{R}"
    elif not rows:
        head += f" {DIM}тімейтів нема (hc label tN role=teammate){R}"
    print(head)
    if tries:  # tries first: they are the one thing only Mike can do
        print(f"  {YELLOW}🧪 проба для тебе ({len(tries)}):{R} " + f" {DIM}·{R} ".join(tries))
    for _, line, _ in rows[:TOP]:
        print("  " + line)
    if len(rows) > TOP:
        rest = rows[TOP:]
        print(f"  {DIM}… +{len(rest)}: {' '.join(n for *_, n in rest)}{R}")


def selftest():
    assert waits_on("Стан: x · Чекаю на: Mike (Focus)\n") == "Mike (Focus)"
    assert waits_on("Чекаю на: лід\n…\nСтан: y · Чекаю на: нікого") == "нікого"
    assert waits_on("нічого") is None
    line, st, who = row({"address": "t2"}, {"state": "live", "status": {"state": "done"},
                                            "labels": {"name": "notifs", "task": "банери", "where": "s / 1"}})
    assert st == "done" and "notifs" in line and "банери" in line and who is None
    assert rank("blocked", None, "") < rank("done", "Mike", "") < rank("working", None, "") < rank("done", "lead", "")
    _, st, _ = row({"address": "t9"}, {"state": "finished"})
    assert st == "ended"
    assert on_mike("done", "Mike — план так") and not on_mike("done", "лід → Mike «план так»")
    print("selftest ok")


if __name__ == "__main__":
    selftest() if "--selftest" in sys.argv else main()
