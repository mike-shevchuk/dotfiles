---
description: "Хто їсть пам'ять, свап і CPU — словами, що це, чи воно тобі треба, і що забуте (старий moli, зайві сесії Claude, вкладки)"
argument-hint: ""
---
Mike wants to know what eats his Mac right now and what of it he does not need. Answer in Ukrainian, plain words.

1. Gather (one Bash call, nothing else first):
   - `/usr/bin/python3 -I ~/.hammerspoon/bin/topmem.py --all` — JSON: `groups[]` (name, desc, kb = footprint incl. compressed + swap, cpu, n, items[] with pid/label/kb/cpu/etime, Claude items named by tmux window) and `sys` (used, total, swapUsed, swapTotal, pressure).
   - `ps -Ao pid,ppid,etime,%cpu,rss,command | rg '[m]oli serve'` and `top -l 2 -s 2 -o cpu -n 8 -stats pid,command,cpu` (CPU now, not since start).
2. Print a short table, heaviest first (top 8 groups): Група · RAM · CPU · × · **що це** (one human phrase — never a bare `com.apple…` name) · **треба?** (так / частково / ні + why).
   Then one line: RAM used/total, swap used/total, pressure 🟢/🟡/🔴.
3. Then **«Забуте або зайве»** — only what the data proves, each with the exact fix:
   - `moli serve` older than 1 day with CPU > 20% → a page was left open in it. Claude uses `moli serve` on :9222 for screenshots, so **restart, don't just kill**:
     `kill <pid> && nohup moli serve --layout --timeout 120 > ~/.cache/moli/serve-9222.log 2>&1 &`. The one on `--port 9444` is light — leave it.
   - Claude sessions: several in one tmux window (extra split panes), many days old and idle, or `bg-spare` — name them by window; `/prune` closes temporary ones.
   - Safari / Brave: Safari keeps one process per open tab until it is closed, and which process is which tab Safari never says — so give the total and the advice (close duplicates, reload Gmail/Slack/claude.ai once a day), not per-tab guesses.
   - Anything with `ppid 1` that is a user CLI tool (not a macOS daemon) and burns CPU → probably orphaned.
4. Never kill or close anything yourself. End with the fixes as copy-paste lines (`! <cmd>`) in order of how much they free, and «скажи "так" — зроблю 1–N».
