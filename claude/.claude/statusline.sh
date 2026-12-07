#!/bin/bash
set -f # disable globbing

# Force C numeric locale so awk printf uses '.' (not ',') as the decimal
# separator. Under uk_UA.UTF-8, "%.2f" emits "84,00", which then breaks any
# awk expression it is interpolated into (ep = 84,00 → syntax error) and the
# pace/speed indicator collapses to a bare "~x". LC_NUMERIC only affects number
# formatting — LC_CTYPE stays UTF-8 so emoji still render.
export LC_NUMERIC=C

input=$(cat)

if [ -z "$input" ]; then
  printf "Claude"
  exit 0
fi

now_epoch=$(date +%s)

# ANSI colors matching oh-my-posh theme
blue='\033[38;2;0;153;255m'
orange='\033[38;2;255;176;85m'
green='\033[38;2;0;160;0m'
cyan='\033[38;2;46;149;153m'
red='\033[38;2;255;85;85m'
yellow='\033[38;2;230;200;0m'
white='\033[38;2;220;220;220m'
purple='\033[38;2;190;130;255m'
dim='\033[2m'
reset='\033[0m'

# Wrap a label in an OSC 8 hyperlink (clickable / copyable in supporting
# terminals). Emits literal \033..\a so it composes into line2 and is decoded by
# the final `printf %b`, same as the colour vars. One home for the escape format.
osc8_link() { printf '\\033]8;;%s\\a%s\\033]8;;\\a' "$1" "$2"; }

# Format token counts (e.g., 50k / 200k)
format_tokens() {
  local num=$1
  if [ "$num" -ge 1000000 ]; then
    awk "BEGIN {printf \"%.1fm\", $num / 1000000}"
  elif [ "$num" -ge 1000 ]; then
    awk "BEGIN {printf \"%.0fk\", $num / 1000}"
  else
    printf "%d" "$num"
  fi
}

# Build a colored progress bar
# Usage: build_bar <pct> <width>
build_bar() {
  local pct=$1
  local width=$2
  [ "$pct" -lt 0 ] 2>/dev/null && pct=0
  [ "$pct" -gt 100 ] 2>/dev/null && pct=100

  local filled=$((pct * width / 100))
  local empty=$((width - filled))

  # Color based on usage level
  local bar_color
  if [ "$pct" -ge 90 ]; then
    bar_color="$red"
  elif [ "$pct" -ge 70 ]; then
    bar_color="$yellow"
  elif [ "$pct" -ge 50 ]; then
    bar_color="$orange"
  else
    bar_color="$green"
  fi

  local filled_str="" empty_str=""
  for ((i = 0; i < filled; i++)); do filled_str+="●"; done
  for ((i = 0; i < empty; i++)); do empty_str+="○"; done

  printf "${bar_color}${filled_str}${dim}${empty_str}${reset}"
}

# Cross-platform ISO to epoch conversion
iso_to_epoch() {
  local iso_str="$1"

  local epoch
  epoch=$(date -d "${iso_str}" +%s 2>/dev/null)
  if [ -n "$epoch" ]; then
    echo "$epoch"
    return 0
  fi

  local stripped="${iso_str%%.*}"
  stripped="${stripped%%Z}"
  stripped="${stripped%%+*}"
  stripped="${stripped%%-[0-9][0-9]:[0-9][0-9]}"

  if [[ "$iso_str" == *"Z"* ]] || [[ "$iso_str" == *"+00:00"* ]] || [[ "$iso_str" == *"-00:00"* ]]; then
    epoch=$(env TZ=UTC date -j -f "%Y-%m-%dT%H:%M:%S" "$stripped" +%s 2>/dev/null)
  else
    epoch=$(date -j -f "%Y-%m-%dT%H:%M:%S" "$stripped" +%s 2>/dev/null)
  fi

  if [ -n "$epoch" ]; then
    echo "$epoch"
    return 0
  fi

  return 1
}

# Check if a reset time (ISO string) has already passed
is_reset_past() {
  local iso_str="$1"
  [ -z "$iso_str" ] || [ "$iso_str" = "null" ] && return 1
  local epoch
  epoch=$(iso_to_epoch "$iso_str")
  [ -z "$epoch" ] && return 1
  [ "$epoch" -le "$now_epoch" ]
}

# ===== Extract data from JSON =====
model_name=$(echo "$input" | jq -r '.model.display_name // "Claude"')

# Context window
size=$(echo "$input" | jq -r '.context_window.context_window_size // 200000')
[ "$size" -eq 0 ] 2>/dev/null && size=200000
# the deck's ctx % needs the real window size (1m or 200k); the transcript doesn't say
[ -n "${TMUX_PANE:-}" ] && tmux set -w -t "$TMUX_PANE" @agent_ctx_max "$size" 2>/dev/null

# Token usage
input_tokens=$(echo "$input" | jq -r '.context_window.current_usage.input_tokens // 0')
cache_create=$(echo "$input" | jq -r '.context_window.current_usage.cache_creation_input_tokens // 0')
cache_read=$(echo "$input" | jq -r '.context_window.current_usage.cache_read_input_tokens // 0')
current=$((input_tokens + cache_create + cache_read))

used_tokens=$(format_tokens $current)
total_tokens=$(format_tokens $size)

sep=" ${dim}|${reset} "

# ===== LINE 1: Git info (branch, remote, worktree, dirty, ahead/behind) =====
line1=""

cwd=$(echo "$input" | jq -r '.cwd // empty')
worktree_name=$(echo "$input" | jq -r '.worktree.name // empty')
if [ -n "$cwd" ]; then
  # Resolve repo name — in a worktree, toplevel is the worktree root, not the repo root
  # Use git-common-dir to find the real .git of the main repo
  toplevel=$(git -C "${cwd}" --no-optional-locks rev-parse --show-toplevel 2>/dev/null)
  common_dir=$(git -C "${cwd}" --no-optional-locks rev-parse --git-common-dir 2>/dev/null)
  if [ -n "$common_dir" ]; then
    # Resolve to absolute path (common_dir can be relative)
    abs_common_dir=$(cd "${cwd}" && cd "${common_dir}" 2>/dev/null && pwd)
    abs_git_dir=$(git -C "${cwd}" --no-optional-locks rev-parse --absolute-git-dir 2>/dev/null)
    if [ -n "$abs_common_dir" ] && [ -n "$abs_git_dir" ] && [ "$abs_common_dir" != "$abs_git_dir" ]; then
      # We're in a worktree — repo root is parent of .git common dir
      repo_root="${abs_common_dir%/.git}"
      display_dir="${repo_root##*/}"
    else
      display_dir="${toplevel##*/}"
    fi
  else
    display_dir="${toplevel##*/}"
  fi
  # Fallback
  [ -z "$display_dir" ] && display_dir="${cwd##*/}"

  local_branch=$(git -C "${cwd}" --no-optional-locks branch --show-current 2>/dev/null)
  remote_branch=$(cd "$cwd" && git --no-optional-locks rev-parse --abbrev-ref --symbolic-full-name @{u} 2>/dev/null)
  # Reuse common_dir from above to detect worktree
  git_dir=$(git -C "${cwd}" --no-optional-locks rev-parse --git-dir 2>/dev/null)
  if [ -n "$git_dir" ] && [ -n "$common_dir" ] && [ "$git_dir" != "$common_dir" ]; then
    worktree_label=$(basename "$cwd")
  else
    worktree_label="-"
  fi

  if [ -n "$worktree_name" ]; then
    line1+="🌲 ${cyan}${display_dir}${reset}"
  else
    line1+="📁 ${cyan}${display_dir}${reset}"
  fi
  # Local branch
  if [ -n "$local_branch" ]; then
    line1+=" 🌿 ${green}${local_branch}${reset}"
  fi
  # Remote: same-named upstream collapses to "→ origin" (no branch-name repeat);
  # full name only when the upstream branch DIFFERS; dim dash when not pushed.
  if [ -n "$remote_branch" ]; then
    remote_name="${remote_branch%%/*}"
    remote_branch_name="${remote_branch#*/}"
    if [ "$remote_branch_name" = "$local_branch" ]; then
      line1+=" ${dim}→ ${remote_name}${reset}"
    else
      line1+=" ${dim}→${reset} ${cyan}${remote_branch}${reset}"
    fi
  else
    line1+=" ${dim}→ --${reset}"
  fi
  # Worktree label: silent in the main repo; bare [wt] when the worktree is
  # named after the branch (no third repeat); full name only when it differs.
  if [ "$worktree_label" != "-" ]; then
    if [ "$worktree_label" = "$local_branch" ]; then
      line1+=" ${dim}[wt]${reset}"
    else
      line1+=" ${dim}[wt:${reset}${orange}${worktree_label}${dim}]${reset}"
    fi
  fi

  # Git dirty indicator
  dirty_count=$(git -C "${cwd}" --no-optional-locks status --porcelain 2>/dev/null | wc -l | tr -d ' ')
  if [ "$dirty_count" -gt 0 ]; then
    line1+=" ✏️ ${orange}${dirty_count}${reset}"
  else
    line1+=" ✅"
  fi

  # Ahead/behind remote
  ab=$(git -C "${cwd}" --no-optional-locks rev-list --left-right --count HEAD...@{upstream} 2>/dev/null)
  if [ -n "$ab" ]; then
    ahead=$(echo "$ab" | awk '{print $1}')
    behind=$(echo "$ab" | awk '{print $2}')
    if [ "$ahead" -gt 0 ] || [ "$behind" -gt 0 ]; then
      line1+=" ${green}↑${ahead}${reset} ${red}↓${behind}${reset}"
    fi
  fi

  # Last commit age
  last_commit_epoch=$(git -C "${cwd}" --no-optional-locks log -1 --format=%ct 2>/dev/null)
  if [ -n "$last_commit_epoch" ]; then
    age_secs=$((now_epoch - last_commit_epoch))
    if [ "$age_secs" -lt 60 ]; then
      commit_age="just now"
    elif [ "$age_secs" -lt 3600 ]; then
      commit_age="$((age_secs / 60))m ago"
    elif [ "$age_secs" -lt 86400 ]; then
      commit_age="$((age_secs / 3600))h ago"
    else
      commit_age="$((age_secs / 86400))d ago"
    fi
    line1+=" 🕐 ${dim}${commit_age}${reset}"
  fi
fi

# ===== Token usage cache (5h + 7d, async background refresh) =====
# Cache file has 2 lines: line1=5h count, line2=7d count
_tokens_cache="/tmp/claude/tokens-usage.txt"
_tokens_stamp="/tmp/claude/tokens-usage.stamp"
_tokens_script="/tmp/claude/tokens-usage.py"

# Write the Python scanner script once (idempotent)
mkdir -p /tmp/claude
cat > "$_tokens_script" <<'PYEOF'
import json, os, glob
from datetime import datetime, timezone, timedelta
now = datetime.now(timezone.utc)
cut5h = now - timedelta(hours=5)
cut7d = now - timedelta(days=7)
# Sync with API window boundaries when available (written by statusline after OAuth fetch)
try:
    wf = '/tmp/claude/tokens-windows.txt'
    if os.path.exists(wf):
        wlines = open(wf).read().strip().splitlines()
        if len(wlines) >= 2 and wlines[0] and wlines[1]:
            r5h = datetime.fromisoformat(wlines[0].replace('Z', '+00:00'))
            r7d = datetime.fromisoformat(wlines[1].replace('Z', '+00:00'))
            if r5h > now:   # window hasn't reset yet — use its start as cutoff
                cut5h = r5h - timedelta(hours=5)
            if r7d > now:
                cut7d = r7d - timedelta(days=7)
except Exception:
    pass
t5h, t7d, seen = 0, 0, set()
for path in glob.glob(os.path.expanduser('~/.claude/projects/**/*.jsonl'), recursive=True):
    try:
        with open(path) as f:
            for line in f:
                try:
                    obj = json.loads(line)
                    msg = obj.get('message', {})
                    mid, ts_str = msg.get('id', ''), obj.get('timestamp', '')
                    if not ts_str or not mid or mid in seen: continue
                    ts = datetime.fromisoformat(ts_str.replace('Z', '+00:00'))
                    if ts < cut7d: continue
                    seen.add(mid)
                    u = msg.get('usage', {})
                    toks = u.get('input_tokens', 0) + u.get('output_tokens', 0)
                    t7d += toks
                    if ts >= cut5h: t5h += toks
                except: pass
    except: pass
def fmt(n):
    if n >= 1_000_000: return f'{n/1000000:.1f}M'
    if n >= 1000: return f'{n//1000}k'
    return str(n) if n > 0 else ''
print(fmt(t5h))
print(fmt(t7d))
PYEOF

refresh_tokens_usage() {
  local now_s stamp_val stamp_age=999999
  now_s=$(date +%s)
  if [ -f "$_tokens_stamp" ]; then
    stamp_val=$(cat "$_tokens_stamp" 2>/dev/null)
    stamp_age=$(( now_s - stamp_val ))
  fi
  if [ "$stamp_age" -gt 300 ]; then
    echo "$now_s" > "$_tokens_stamp"
    # Write to tmp then rename — avoids truncating cache to 0 before Python finishes
    ( python3 "$_tokens_script" > "${_tokens_cache}.tmp" 2>/dev/null && mv "${_tokens_cache}.tmp" "$_tokens_cache" ) </dev/null >/dev/null 2>&1 & # own fds: an inherited stdout keeps the caller's pipe open ~11 s
    disown $!
  fi
}

refresh_tokens_usage

# ===== LINE 2: Model | PR | tokens | thinking =====
line2=""
# Session launched via claude-free → backend is local OmniRoute, not Anthropic
if [[ "$ANTHROPIC_BASE_URL" == *:20128* ]]; then
    line2+="🔀 ${yellow}OmniRoute:${ANTHROPIC_MODEL:-$model_name}${reset}"
else
    line2+="🤖 ${blue}${model_name}${reset}"
fi

# PR number + state from git remote (cached to avoid slowdown).
# Cache line format: "number|state|isDraft|mirror|bugbot|bugsha|bugurl" (state =
# OPEN/MERGED/CLOSED; mirror = Cursor Bugbot duplicate PR number, usually N+1
# titled "REVIEW: ..."; bugbot = count of UNRESOLVED review threads on the mirror
# — i.e. open Bugbot findings NOT yet triaged by us; resolved OR reacted (+1/-1 by
# mike-shevchuk) threads don't count. bugsha = newest unresolved finding's commit
# (abbrev); bugurl = mirror-PR link for the OSC 8 hyperlink on the 🐛 badge).
pr_cache_file="/tmp/claude/pr-cache-${cwd//\//-}.txt"
mkdir -p /tmp/claude
pr_cache_max_age=120
needs_pr_refresh=true
pr_number=""
pr_state=""
pr_isdraft=""
pr_mirror=""
pr_bugbot=""
pr_bugsha=""
pr_bugurl=""
pr_nwo=""
if [ -f "$pr_cache_file" ]; then
  pr_cache_mtime=$(stat -c %Y "$pr_cache_file" 2>/dev/null || stat -f %m "$pr_cache_file" 2>/dev/null)
  pr_cache_age=$((now_epoch - pr_cache_mtime))
  if [ "$pr_cache_age" -lt "$pr_cache_max_age" ]; then
    needs_pr_refresh=false
    IFS='|' read -r pr_number pr_state pr_isdraft pr_mirror pr_bugbot pr_bugsha pr_bugurl pr_nwo pr_mergeable < "$pr_cache_file"
  fi
fi
if $needs_pr_refresh && [ -n "$cwd" ]; then
  if command -v gh >/dev/null 2>&1; then
    pr_json=$(cd "$cwd" && gh pr view --json number,state,isDraft,mergeable 2>/dev/null || true)
    if [ -z "$pr_json" ]; then
      pr_remote_branch=$(cd "$cwd" && git branch -r --points-at HEAD 2>/dev/null | grep -v '/HEAD' | sed 's|^ *origin/||' | head -1)
      if [ -n "$pr_remote_branch" ]; then
        pr_json=$(cd "$cwd" && gh pr view "$pr_remote_branch" --json number,state,isDraft,mergeable 2>/dev/null || true)
      fi
    fi
    if [ -n "$pr_json" ]; then
      pr_number=$(echo "$pr_json" | jq -r '.number // ""')
      pr_state=$(echo "$pr_json" | jq -r '.state // ""')
      pr_isdraft=$(echo "$pr_json" | jq -r '.isDraft // false')
      pr_mergeable=$(echo "$pr_json" | jq -r '.mergeable // ""')
      # Cursor Bugbot mirror: PR N+1 with a "REVIEW:" title.
      if [ -n "$pr_number" ] && [ "$pr_number" != "null" ]; then
        # owner/repo once — powers the OSC 8 links on PR#, (+mirror) and 🐛.
        pr_nwo=$(cd "$cwd" && gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null || true)
        _nwo="$pr_nwo"
        _mirror_title=$(cd "$cwd" && gh pr view $((pr_number + 1)) --json title --jq '.title' 2>/dev/null || true)
        case "$_mirror_title" in
          REVIEW:*) pr_mirror=$((pr_number + 1)) ;;
        esac
        # Open Bugbot findings = unresolved review threads on the mirror PR.
        # Also capture the newest unresolved finding's commit SHA + a link to the
        # mirror PR, so the badge can show @sha(-N) and be click/copy-able.
        if [ -n "$pr_mirror" ]; then
          if [ -n "$_nwo" ]; then
            _bb_json=$(cd "$cwd" && gh api graphql -f query="query{repository(owner:\"${_nwo%/*}\",name:\"${_nwo#*/}\"){pullRequest(number:${pr_mirror}){reviewThreads(first:100){nodes{isResolved comments(first:1){nodes{originalCommit{abbreviatedOid} reactions(first:20){nodes{user{login}}}}}}}}}}" \
              --jq '[.data.repository.pullRequest.reviewThreads.nodes[]|select(.isResolved|not)|select([.comments.nodes[0].reactions.nodes[]?.user.login]|index("mike-shevchuk")|not)|(.comments.nodes[0].originalCommit.abbreviatedOid // "")]' 2>/dev/null || true)
            if [ -n "$_bb_json" ]; then
              pr_bugbot=$(echo "$_bb_json" | jq 'length' 2>/dev/null || true)
              pr_bugsha=$(echo "$_bb_json" | jq -r '.[-1] // ""' 2>/dev/null || true)
            fi
            [ -n "$pr_bugbot" ] && [ "$pr_bugbot" -gt 0 ] 2>/dev/null && pr_bugurl="https://github.com/${_nwo}/pull/${pr_mirror}"
          fi
        fi
      fi
    fi
    echo "${pr_number}|${pr_state}|${pr_isdraft}|${pr_mirror}|${pr_bugbot}|${pr_bugsha}|${pr_bugurl}|${pr_nwo}|${pr_mergeable}" > "$pr_cache_file"
    # GitHub computes mergeability lazily: UNKNOWN on an OPEN PR → backdate the cache so the next render (~10s) asks again (no sleep in a render).
    if [ "$pr_state" = OPEN ] && { [ "$pr_mergeable" = UNKNOWN ] || [ -z "$pr_mergeable" ]; }; then
      touch -t "$(date -v-$((pr_cache_max_age - 10))S +%Y%m%d%H%M.%S 2>/dev/null)" "$pr_cache_file" 2>/dev/null || true
    fi
  fi
fi
# Merged/closed PR: show nothing and blank the cache (the next lookup is the 120s TTL away).
case "$pr_state" in
  MERGED|CLOSED) pr_number=""; pr_state=""; : > "$pr_cache_file" ;;
esac
if [ -n "$pr_number" ] && [ "$pr_number" != "null" ]; then
  line2+="${sep}"
  # PR# and (+mirror) are OSC 8 hyperlinks to their GitHub PRs when owner/repo is
  # known — click to open, or copy the link. Plain text otherwise.
  if [ -n "$pr_nwo" ]; then
    line2+="🔀 ${orange}$(osc8_link "https://github.com/${pr_nwo}/pull/${pr_number}" "PR#${pr_number}")${reset}"
    [ -n "$pr_mirror" ] && line2+="${dim}$(osc8_link "https://github.com/${pr_nwo}/pull/${pr_mirror}" "(+${pr_mirror})")${reset}"
  else
    line2+="🔀 ${orange}PR#${pr_number}${reset}"
    [ -n "$pr_mirror" ] && line2+="${dim}(+${pr_mirror})${reset}"
  fi
  # Merge conflict against the base branch → loud red ⚠ badge. GitHub's
  # mergeable is CONFLICTING (branch diverged), MERGEABLE (clean), or UNKNOWN
  # (still computing). Only CONFLICTING is worth a warning.
  if [ "$pr_mergeable" = "CONFLICTING" ]; then
    line2+=" ${red}⚠conflict${reset}"
  fi
  # 🐛N = open (unresolved) Bugbot findings; silence when clean.
  # Shows @sha(-M): the newest unresolved finding's commit and how many commits
  # behind HEAD it is. COLOUR encodes whether we've addressed it:
  #   -0 (finding still on HEAD)  → RED   — not fixed yet, live.
  #   -M, M>0 (finding behind HEAD) → YELLOW — later commits exist; they MAY
  #        have fixed it (commit count proves nothing), re-review pending.
  #   (rebased) — sha no longer in HEAD's history → RED, age unknown.
  # Unknown age (no sha) stays red — can't prove it's fixed. The whole badge is
  # an OSC 8 hyperlink to the mirror PR — click to open, or copy the link.
  if [ -n "$pr_bugbot" ] && [ "$pr_bugbot" -gt 0 ] 2>/dev/null; then
    _bug_label="🐛${pr_bugbot}"
    _bug_colour="$red"   # default: unfixed / unknown
    if [ -n "$pr_bugsha" ]; then
      # Only meaningful if the finding's commit is still in HEAD's history —
      # after a rebase/force-push sha..HEAD counts the whole rewritten branch.
      if (cd "$cwd" && git merge-base --is-ancestor "$pr_bugsha" HEAD 2>/dev/null); then
        _bug_ago=$(cd "$cwd" && git rev-list --count "${pr_bugsha}..HEAD" 2>/dev/null || true)
        _bug_label="🐛${pr_bugbot} @${pr_bugsha}(-${_bug_ago})"
        # later commits exist, but that doesn't prove they fixed it → yellow, not green
        [ "${_bug_ago:-0}" -gt 0 ] 2>/dev/null && _bug_colour="$yellow"
      else
        _bug_label="🐛${pr_bugbot} @${pr_bugsha}(rebased)"
      fi
    fi
    if [ -n "$pr_bugurl" ]; then
      # OSC 8: ESC ] 8 ; ; URL BEL  <label>  ESC ] 8 ; ; BEL
      line2+=" ${_bug_colour}$(osc8_link "${pr_bugurl}" "${_bug_label}")${reset}"
    else
      line2+=" ${_bug_colour}${_bug_label}${reset}"
    fi
  fi

  # PR state badge: open / draft / merged / closed
  case "$pr_state" in
    OPEN)
      if [ "$pr_isdraft" = "true" ]; then
        line2+=" 📝 ${dim}draft${reset}"
      else
        line2+=" 🟢 ${green}open${reset}"
      fi
      ;;
    MERGED) line2+=" 🟣 ${purple}merged${reset}" ;;
    CLOSED) line2+=" 🔴 ${red}closed${reset}" ;;
  esac

  # ===== PR deploy status (async background refresh, throttled 30s) =====
  # Classify the PR's deploy-* checks into one state word, cached to a file so
  # the statusline render stays fast (gh call happens in the background).
  _deploy_cache="/tmp/claude/pr-deploy-${pr_number}.txt"
  _deploy_stamp="/tmp/claude/pr-deploy-${pr_number}.stamp"
  _dnow=$(date +%s)
  _dage=999999
  [ -f "$_deploy_stamp" ] && _dage=$(( _dnow - $(cat "$_deploy_stamp" 2>/dev/null || echo 0) ))
  if [ "$_dage" -gt 30 ] && command -v gh >/dev/null 2>&1 && [ -n "$cwd" ]; then
    echo "$_dnow" > "$_deploy_stamp"
    (
      # Use ALL check-runs for the head SHA, not `gh pr checks` (which keeps only
      # the LATEST run per check name). The deploy workflow serialises through a
      # concurrency group, so a duplicate queued run gets cancelled and becomes
      # "latest" even when an earlier run of the same check deployed successfully
      # — that made a healthy deploy render as "failed".
      # SHA must be the PR's *pushed* head, not local HEAD: with unpushed commits
      # `git rev-parse HEAD` points at a SHA GitHub has no runs for, so a real
      # deploy renders as "none". @{u} is the pushed upstream tip (the PR head);
      # fall back to the PR's headRefOid if there is no upstream ref.
      _dsha=$(cd "$cwd" && git rev-parse '@{u}' 2>/dev/null)
      [ -n "$_dsha" ] || _dsha=$(cd "$cwd" && gh pr view "$pr_number" --json headRefOid --jq .headRefOid 2>/dev/null)
      _c=$(cd "$cwd" && gh api "repos/{owner}/{repo}/commits/${_dsha}/check-runs" \
             --jq '[.check_runs[] | {name: .name, bucket: (.conclusion // .status)}]' 2>/dev/null)
      _st=$(jq -r '[.[] | select(.name | test("deploy"; "i"))] |
        if length == 0 then "none"
        elif any(.[]; .bucket == "in_progress" or .bucket == "queued" or .bucket == "pending") then "deploying"
        elif any(.[]; .bucket == "failure" or .bucket == "timed_out") then "failed"
        elif any(.[]; .bucket == "success") then "deployed"
        elif any(.[]; .bucket == "cancelled") then "failed"
        else "skipped" end' <<<"${_c:-[]}" 2>/dev/null)
      # While deploying, grab the in-progress deploy run's start time so the
      # render can draw a live elapsed-based progress bar between refreshes.
      _start=""
      if [ "$_st" = "deploying" ]; then
        _start=$(cd "$cwd" && gh run list --limit 8 --json status,startedAt,name,workflowName 2>/dev/null \
          | jq -r 'first(.[] | select(.status == "in_progress" and (((.name // "") + (.workflowName // "")) | test("deploy"; "i")))) | .startedAt // empty')
      fi
      echo "${_st:-none}|${_start}" > "${_deploy_cache}.tmp" && mv "${_deploy_cache}.tmp" "$_deploy_cache"
    ) </dev/null >/dev/null 2>&1 &
    disown $!
  fi
  if [ -f "$_deploy_cache" ]; then
    IFS='|' read -r _dstate _dstart < "$_deploy_cache"
    case "$_dstate" in
      deploying)
        line2+=" 🟡 ${yellow}deploying${reset}"
        # Live elapsed-based progress bar (baseline ~280s = a typical deploy).
        _sepoch=""
        [ -n "$_dstart" ] && _sepoch=$(iso_to_epoch "$_dstart")
        if [ -n "$_sepoch" ]; then
          _dpct=$(( (now_epoch - _sepoch) * 100 / 280 ))
          [ "$_dpct" -gt 99 ] && _dpct=99
          [ "$_dpct" -lt 0 ] && _dpct=0
          _bw=8; _bf=$(( _dpct * _bw / 100 )); _be=$(( _bw - _bf ))
          _fill=""; _emp=""
          for ((i = 0; i < _bf; i++)); do _fill+="●"; done
          for ((i = 0; i < _be; i++)); do _emp+="○"; done
          line2+=" ${cyan}${_fill}${dim}${_emp}${reset} ${yellow}${_dpct}%${reset}"
        fi
        ;;
      deployed)  line2+=" 🟢 ${green}deployed${reset}" ;;
      failed)    line2+=" 🔴 ${red}deploy failed${reset}" ;;
      skipped)   line2+=" ⚪ ${dim}deploy skipped${reset}" ;;
    esac
  fi
fi

# ===== GSD phase slot (context-aware — Phase A) =====
# When a GSD project is active (.planning/STATE.md) AND there is no open PR, the
# pipeline slot shows GSD lifecycle progress *instead of* the PR badges (the two
# axes never render together — see /pr-state for full detail). Cached + background-
# refreshed (45s) like the PR/deploy blocks so the render stays in the hot path.
# Slot: 🛠 <STEP> <done>/<total>  — STEP = next action of the current (first non-
# Complete) phase, derived from gsd-sdk's phase status.
_gsd_mode=""
if [ -z "$pr_number" ] && [ -n "$cwd" ] && [ -f "$cwd/.planning/STATE.md" ]; then
  _gsd_mode=1
  _gsd_cache="/tmp/claude/gsd-${cwd//\//-}.txt"
  _gsd_stamp="/tmp/claude/gsd-${cwd//\//-}.stamp"
  _gnow=$(date +%s); _gage=999999
  [ -f "$_gsd_stamp" ] && _gage=$(( _gnow - $(cat "$_gsd_stamp" 2>/dev/null || echo 0) ))
  if [ "$_gage" -gt 45 ] && [ -n "$cwd" ]; then
    echo "$_gnow" > "$_gsd_stamp"
    (
      # gsd-sdk is a node CLI; the statusline's PATH may lack node/~/.local/bin.
      export PATH="$HOME/.local/bin:$HOME/.local/share/mise/shims:$PATH"
      command -v gsd-sdk >/dev/null 2>&1 || exit 0
      _gj=$(cd "$cwd" && gsd-sdk query progress 2>/dev/null) || exit 0
      printf '%s' "$_gj" | jq -r '
        (.phases // []) as $p
        | ($p | map(select(.status == "Complete")) | length) as $done
        | ($p | length) as $total
        | (first($p[] | select(.status != "Complete")) // null) as $cur
        | (if $cur == null then "SHP"
           else {"Pending":"PLN","Planned":"EXE","In Progress":"EXE",
                 "Executed":"VER","Needs Review":"RVW","Complete":"SHP"}[$cur.status] // "EXE"
           end) as $abbr
        | "\($abbr)|\($done)|\($total)|\(.percent // 0)"
      ' > "${_gsd_cache}.tmp" 2>/dev/null && mv "${_gsd_cache}.tmp" "$_gsd_cache"
    ) </dev/null >/dev/null 2>&1 &
    disown $!
  fi
  if [ -f "$_gsd_cache" ]; then
    IFS='|' read -r _gstep _gdone _gtotal _gpct < "$_gsd_cache"
    if [ -n "${_gtotal:-}" ] && [ "$_gtotal" -gt 0 ] 2>/dev/null; then
      line2+="${sep}🛠 ${cyan}${_gstep}${reset} ${dim}${_gdone}/${_gtotal}${reset}"
    fi
  fi
fi

# ===== Pipeline progress badges (read-only) =====
# Renders the per-branch state file that `/pr-state` + the stamping skills write
# (~/.claude/pipeline-stamp.sh). Each stamp carries an anchor commit (`head`);
# we show how many commits landed AFTER the check ran (staleness).
# Glyph per step: green ✓ = done & fresh, yellow ✓-N = done N commits ago,
# dim · = pending. Order: CR PT RPR JT FE DEMO (FE/DEMO appended, existing order unchanged).
# Skipped in GSD mode (_gsd_mode=1) — the 🛠 GSD slot above takes the slot instead.
if [ -n "$local_branch" ] && [ -z "$_gsd_mode" ]; then
  # Durable state (survives reboot); /tmp is the legacy mirror.
  # Same key as pipeline-stamp.sh state_file: rescue-serverless = branch, other repos = "<repo>--<branch>"
  _pl_repo=$(basename "$(dirname "$(git -C "${cwd}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)")")
  _pl_key="${local_branch//\//-}"; case "$_pl_repo" in ""|.|rescue-serverless) ;; *) _pl_key="${_pl_repo}--${_pl_key}" ;; esac
  _pl_file="$HOME/.claude/pipeline-state/pipeline-${_pl_key}.json"
  [ -f "$_pl_file" ] || _pl_file="/tmp/claude/pipeline-${_pl_key}.json"
  if [ -f "$_pl_file" ]; then
    # One line per badge step: "<done 1/0> <anchor-sha or ->"
    _pl_steps=$(jq -r '
      ["code-review","ponytail","review-pr","just-test","just-fe","demo"][] as $k
      | [ (if .steps[$k].done == true then "1" else "0" end),
          (.steps[$k].head // "-") ] | join(" ")' "$_pl_file" 2>/dev/null)
    _pl=""
    _pl_labels=(CR PT RPR JT FE DEMO)
    _pl_i=0
    _pl_next=""   # first step needing attention (stale or pending) = next action
    while read -r _pf _ph; do
      _plabel="${_pl_labels[$_pl_i]:-?}"; _pl_i=$((_pl_i + 1))
      if [ "$_pf" = "1" ]; then
        _ago=""
        if [ "$_ph" != "-" ] && [ -n "$cwd" ]; then
          # Own commits only: a merge of main does not make a check stale.
          _ago=$(git -C "$cwd" --no-optional-locks rev-list --count --first-parent --no-merges "${_ph}..HEAD" 2>/dev/null || true)
        fi
        if [ -n "$_ago" ] && [ "$_ago" -gt 0 ] 2>/dev/null; then
          _pl+=" ${yellow}${_plabel}✓-${_ago}${reset}"   # done, but N commits behind
          [ -z "$_pl_next" ] && _pl_next="$_plabel"
        else
          _pl+=" ${green}${_plabel}✓${reset}"            # done & fresh (or no anchor)
        fi
      else
        _pl+=" ${dim}${_plabel}·${reset}"
        [ -z "$_pl_next" ] && _pl_next="$_plabel"
      fi
    done <<< "$_pl_steps"
    line2+="${sep}🧭${_pl}"
    # Next-action chip: the one step to do next (stale re-run or first pending).
    [ -n "$_pl_next" ] && line2+=" ${dim}➜${reset}${white}${_pl_next}${reset}"
  fi
fi

line2+="${sep}"
line2+="🪙 ${orange}${used_tokens}/${total_tokens}${reset}"

# 5h + 7d session token counts (from async Python cache) — rendered on line3
# next to their usage bars (same domain), keeping line2 to work-state only.
_tok_5h=""
_tok_7d=""
if [ -f "$_tokens_cache" ]; then
  _tok_5h=$(sed -n '1p' "$_tokens_cache" 2>/dev/null | tr -d '[:space:]')
  _tok_7d=$(sed -n '2p' "$_tokens_cache" 2>/dev/null | tr -d '[:space:]')
fi

# Subscription renewal countdown — auto-rolls to the next billing day each month
# (always current; no hardcoded date to go stale). Set your billing day-of-month:
renewal_day=10
today_day=$((10#$(date +%d)))
if [ "$today_day" -le "$renewal_day" ]; then
  # billing day is still ahead (or is today) this month
  ry=$(date +%Y); rm=$(date +%m)
else
  # billing day passed — roll to the 1st of next month, take its year/month
  ry=$(date -v1d -v+1m +%Y 2>/dev/null || date -d "$(date +%Y-%m-01) +1 month" +%Y)
  rm=$(date -v1d -v+1m +%m 2>/dev/null || date -d "$(date +%Y-%m-01) +1 month" +%m)
fi
renewal_date=$(printf "%04d-%02d-%02d" "$((10#$ry))" "$((10#$rm))" "$renewal_day")
renewal_epoch=$(date -d "$renewal_date" +%s 2>/dev/null || \
  date -j -f "%Y-%m-%d" "$renewal_date" +%s 2>/dev/null)
# Rendered at the end of line3 (usage domain), not line2.
_renewal_seg=""
if [ -n "$renewal_epoch" ]; then
  days_left=$(( (renewal_epoch - now_epoch) / 86400 ))
  if [ "$days_left" -le 0 ]; then
    _renewal_seg="${sep}💳 ${red}renew today!${reset}"
  elif [ "$days_left" -le 3 ]; then
    _renewal_seg="${sep}💳 ${red}${days_left}d${reset}"
  elif [ "$days_left" -le 7 ]; then
    _renewal_seg="${sep}💳 ${yellow}${days_left}d${reset}"
  else
    _renewal_seg="${sep}💳 ${dim}${days_left}d${reset}"
  fi
fi

# ===== Cross-platform OAuth token resolution =====
get_oauth_token() {
  local token=""

  if [ -n "$CLAUDE_CODE_OAUTH_TOKEN" ]; then
    echo "$CLAUDE_CODE_OAUTH_TOKEN"
    return 0
  fi

  if command -v security >/dev/null 2>&1; then
    local blob
    blob=$(security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null)
    if [ -n "$blob" ]; then
      token=$(echo "$blob" | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null)
      if [ -n "$token" ] && [ "$token" != "null" ]; then
        echo "$token"
        return 0
      fi
    fi
  fi

  local creds_file="${HOME}/.claude/.credentials.json"
  if [ -f "$creds_file" ]; then
    token=$(jq -r '.claudeAiOauth.accessToken // empty' "$creds_file" 2>/dev/null)
    if [ -n "$token" ] && [ "$token" != "null" ]; then
      echo "$token"
      return 0
    fi
  fi

  if command -v secret-tool >/dev/null 2>&1; then
    local blob
    blob=$(timeout 2 secret-tool lookup service "Claude Code-credentials" 2>/dev/null)
    if [ -n "$blob" ]; then
      token=$(echo "$blob" | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null)
      if [ -n "$token" ] && [ "$token" != "null" ]; then
        echo "$token"
        return 0
      fi
    fi
  fi

  echo ""
}

# ===== Usage snapshot history (for recent pace) =====
# Defined here (before the usage-data fetch below) because that fetch calls
# record_usage_snapshot on both cache-hit and API-refresh paths.
history_file="/tmp/claude/statusline-usage-history.txt"

# Append a snapshot; prune entries older than 24h
# Deduplicates: skip if last entry has same values and is < 60s old
record_usage_snapshot() {
  local five_pct=$1 seven_pct=$2
  if [ -f "$history_file" ]; then
    local last_line
    last_line=$(tail -1 "$history_file")
    local last_epoch last_five last_seven
    last_epoch=$(echo "$last_line" | cut -d: -f1)
    last_five=$(echo "$last_line" | cut -d: -f2)
    last_seven=$(echo "$last_line" | cut -d: -f3)
    # Skip if same values and less than 60s ago
    if [ "$last_five" = "$five_pct" ] && [ "$last_seven" = "$seven_pct" ] && \
       [ -n "$last_epoch" ] && [ $((now_epoch - last_epoch)) -lt 60 ]; then
      return
    fi
  fi
  echo "${now_epoch}:${five_pct}:${seven_pct}" >> "$history_file"
  local cutoff=$((now_epoch - 86400))
  awk -F: -v c="$cutoff" '$1 >= c' "$history_file" > "${history_file}.tmp" && \
    mv "${history_file}.tmp" "$history_file"
}

# ===== Usage data (cached) =====
cache_file="/tmp/claude/statusline-usage-cache.json"
backoff_file="/tmp/claude/statusline-usage.backoff"
cache_max_age=180
mkdir -p /tmp/claude

# A cached window whose reset time has passed belongs to the previous window: never show it
cache_is_current() {
  ! is_reset_past "$(echo "$1" | jq -r '.five_hour.resets_at // empty')"
}

needs_refresh=true
usage_data=""

if [ -f "$cache_file" ]; then
  cache_mtime=$(stat -c %Y "$cache_file" 2>/dev/null || stat -f %m "$cache_file" 2>/dev/null)
  cache_age=$((now_epoch - cache_mtime))
  if [ "$cache_age" -lt "$cache_max_age" ]; then
    cached_candidate=$(cat "$cache_file" 2>/dev/null)
    # Only use cache if it is valid JSON without an error field and its window has not rolled over
    if echo "$cached_candidate" | jq -e 'has("error") | not' >/dev/null 2>&1 && cache_is_current "$cached_candidate"; then
      needs_refresh=false
      usage_data="$cached_candidate"
      # Record snapshot from cache for recent pace (dedup handles repeated values)
      _snap_five=$(echo "$cached_candidate" | jq -r '.five_hour.utilization // 0' | awk '{printf "%.0f", $1}')
      _snap_seven=$(echo "$cached_candidate" | jq -r '.seven_day.utilization // 0' | awk '{printf "%.0f", $1}')
      record_usage_snapshot "$_snap_five" "$_snap_seven"
    fi
  fi
fi

# Shared backoff across all panes: one stamp file holds "retry not before" (epoch).
# 429s came from ~20 panes each refetching; a claim (+60s) stops parallel fetches, a failure waits 5 min.
backoff_until=$(cat "$backoff_file" 2>/dev/null)
backoff_until=${backoff_until:-0}

if $needs_refresh && [ "$now_epoch" -ge "$backoff_until" ]; then
  token=$(get_oauth_token)
  if [ -n "$token" ] && [ "$token" != "null" ]; then
    echo $((now_epoch + 60)) >"$backoff_file"
    response=$(xh -b --ignore-stdin --timeout 10 GET "https://api.anthropic.com/api/oauth/usage" \
      Accept:application/json \
      Content-Type:application/json \
      "Authorization:Bearer $token" \
      anthropic-beta:oauth-2025-04-20 \
      User-Agent:claude-code/2.1.34 \
      2>/dev/null)
    # Only accept the response if it is valid JSON and does NOT contain an error field (429 included)
    if [ -n "$response" ] && echo "$response" | jq -e 'has("error") | not' >/dev/null 2>&1; then
      usage_data="$response"
      echo "$response" >"$cache_file"
      rm -f "$backoff_file"
      # Record snapshot for recent pace calculation
      _snap_five=$(echo "$response" | jq -r '.five_hour.utilization // 0' | awk '{printf "%.0f", $1}')
      _snap_seven=$(echo "$response" | jq -r '.seven_day.utilization // 0' | awk '{printf "%.0f", $1}')
      record_usage_snapshot "$_snap_five" "$_snap_seven"
    else
      echo $((now_epoch + 300)) >"$backoff_file"
    fi
  fi
fi
# No fallback to an expired or failed cache: the stdin rate_limits branch below takes over.


format_reset_time() {
  local iso_str="$1"
  local style="$2"
  [ -z "$iso_str" ] || [ "$iso_str" = "null" ] && return

  local epoch
  epoch=$(iso_to_epoch "$iso_str")
  [ -z "$epoch" ] && return

  case "$style" in
  time)
    (date -d "@$epoch" +"%H:%M" 2>/dev/null || date -r "$epoch" +"%H:%M" 2>/dev/null)
    ;;
  datetime)
    (date -d "@$epoch" +"%b %-d, %H:%M" 2>/dev/null || date -r "$epoch" +"%b %-d, %H:%M" 2>/dev/null) | sed 's/  / /g; s/^ //'
    ;;
  *)
    (date -d "@$epoch" +"%b %-d" 2>/dev/null || date -r "$epoch" +"%b %-d" 2>/dev/null)
    ;;
  esac
}

# ===== Usage snapshot history (for recent pace) =====
# record_usage_snapshot + history_file are defined ABOVE, before the usage-data
# fetch that calls them (bash needs the function defined before the call site).
# history_file stays a global, referenced by calc_recent_pace below.

# Recent pace over a lookback window
# Usage: calc_recent_pace <current_pct> <window_secs> <lookback_secs> <col>
# col: 2=five_hour, 3=seven_day
calc_recent_pace() {
  local current_pct=$1 window_secs=$2 lookback_secs=$3 col=$4
  [ ! -f "$history_file" ] && return

  local cutoff=$((now_epoch - lookback_secs))
  local oldest_line
  oldest_line=$(awk -F: -v c="$cutoff" '$1 >= c' "$history_file" | head -1)
  [ -z "$oldest_line" ] && return

  local old_epoch old_pct
  old_epoch=$(echo "$oldest_line" | cut -d: -f1)
  old_pct=$(echo "$oldest_line" | cut -d: -f"$col")
  [ -z "$old_epoch" ] || [ -z "$old_pct" ] && return

  local time_delta=$((now_epoch - old_epoch))
  # Need at least 2 min AND 10% of lookback window for meaningful rate
  [ "$time_delta" -lt 120 ] && return
  local min_span=$((lookback_secs / 10))
  [ "$min_span" -lt 120 ] && min_span=120
  [ "$time_delta" -lt "$min_span" ] && return

  awk "BEGIN {
    delta_pct = $current_pct - $old_pct
    if (delta_pct < 0) exit  # window reset happened
    delta_elapsed_pct = ($time_delta / $window_secs) * 100
    if (delta_elapsed_pct <= 0) exit
    printf \"%.2f\", delta_pct / delta_elapsed_pct
  }"
}

# ===== Pace calculation =====
# pace = (usage% / elapsed%) where elapsed% = time_elapsed / total_window
# pace 1.0 = sustainable, >1.0 = burning fast, <1.0 = have headroom
calc_pace() {
  local pct=$1
  local reset_iso=$2
  local window_secs=$3

  [ "$pct" -eq 0 ] 2>/dev/null && echo "0.0" && return
  [ -z "$reset_iso" ] || [ "$reset_iso" = "null" ] && echo "0.0" && return

  local reset_epoch
  reset_epoch=$(iso_to_epoch "$reset_iso")
  [ -z "$reset_epoch" ] && echo "0.0" && return

  local elapsed_secs=$((window_secs - (reset_epoch - now_epoch)))
  [ "$elapsed_secs" -le 0 ] && echo "0.0" && return

  local elapsed_pct
  elapsed_pct=$(awk "BEGIN {printf \"%.4f\", ($elapsed_secs / $window_secs) * 100}")

  awk "BEGIN {
    ep = $elapsed_pct
    if (ep <= 0) { printf \"0.0\"; exit }
    printf \"%.2f\", $pct / ep
  }"
}

# Format remaining time estimate
calc_remaining() {
  local pct=$1
  local pace=$2
  local window_secs=$3
  local reset_iso=$4

  local reset_epoch
  reset_epoch=$(iso_to_epoch "$reset_iso")
  [ -z "$reset_epoch" ] && return

  local remaining_secs=$((reset_epoch - now_epoch))
  [ "$remaining_secs" -le 0 ] && return

  # At current pace, how long until 100%?
  local remaining_pct=$((100 - pct))
  [ "$remaining_pct" -le 0 ] && echo "0m" && return

  local pace_num
  pace_num=$(echo "$pace" | awk '{printf "%.2f", $1}')

  # If pace is 0 or very low, don't predict
  local is_low
  is_low=$(awk "BEGIN {print ($pace_num < 0.1) ? 1 : 0}")
  [ "$is_low" -eq 1 ] && return

  # Time to exhaust = remaining_pct / (pct / elapsed_secs)
  local elapsed_secs=$((window_secs - remaining_secs))
  [ "$elapsed_secs" -le 0 ] && return

  local exhaust_secs
  exhaust_secs=$(awk "BEGIN {
    rate = $pct / $elapsed_secs
    if (rate <= 0) { print 0; exit }
    printf \"%.0f\", $remaining_pct / rate
  }")

  if [ "$exhaust_secs" -le 0 ] 2>/dev/null; then
    echo "0m"
  elif [ "$exhaust_secs" -lt 3600 ] 2>/dev/null; then
    echo "$((exhaust_secs / 60))m"
  elif [ "$exhaust_secs" -lt 86400 ] 2>/dev/null; then
    local h=$((exhaust_secs / 3600))
    local m=$(( (exhaust_secs % 3600) / 60 ))
    if [ "$m" -gt 0 ]; then
      echo "${h}h${m}m"
    else
      echo "${h}h"
    fi
  else
    echo "$((exhaust_secs / 86400))d"
  fi
}

# Cold-to-hot color gradient for pace values
# 0.0–0.4 icy blue, 0.5–0.7 cool cyan, 0.8–1.0 green (sustainable),
# 1.1–1.5 yellow (warm), 1.6–2.0 orange (hot), 2.0+ red (burning)
pace_color_for() {
  local pace=$1
  local pace_int
  pace_int=$(echo "$pace" | awk '{printf "%.0f", $1 * 10}')

  if [ "$pace_int" -le 4 ]; then
    printf '\033[38;2;80;160;255m'    # icy blue
  elif [ "$pace_int" -le 7 ]; then
    printf '\033[38;2;46;200;200m'    # cool cyan
  elif [ "$pace_int" -le 10 ]; then
    printf '\033[38;2;0;200;80m'      # green (sustainable)
  elif [ "$pace_int" -le 15 ]; then
    printf '\033[38;2;230;200;0m'     # yellow (warm)
  elif [ "$pace_int" -le 20 ]; then
    printf '\033[38;2;255;140;40m'    # orange (hot)
  else
    printf '\033[38;2;255;60;60m'     # red (burning)
  fi
}

format_pace() {
  local pace=$1
  local remaining=$2
  local recent_pace=$3
  local pace_color
  pace_color=$(pace_color_for "$pace")

  local result="${dim}~${reset}${pace_color}${pace}x${reset}"

  # Show recent pace when available
  if [ -n "$recent_pace" ]; then
    local recent_color
    recent_color=$(pace_color_for "$recent_pace")
    result+=" ${white}⚡${reset}${recent_color}${recent_pace}x${reset}"
  fi

  # Show remaining time when pace > 1.0 (will exhaust before window ends)
  local pace_int
  pace_int=$(echo "$pace" | awk '{printf "%.0f", $1 * 10}')
  if [ -n "$remaining" ] && [ "$pace_int" -gt 10 ]; then
    result+=" ${dim}~${remaining} left${reset}"
  fi

  echo "$result"
}

# ===== LINE 3: 5h bar | 7d bar | pace | extra =====
line3=""

# Prefer the OAuth API usage_data; fall back to rate_limits from stdin JSON.
# The stdin JSON provides used_percentage (0-100) and resets_at (Unix epoch seconds).
use_oauth=false
use_stdin_limits=false

if [ -n "$usage_data" ] && echo "$usage_data" | jq -e 'has("five_hour") or has("seven_day")' >/dev/null 2>&1; then
  use_oauth=true
else
  # Check if stdin JSON has rate_limits data
  # One-time sample of the stdin contract, to verify rate_limits is present in real renders
  [ -f /tmp/claude/statusline-stdin-sample.json ] || printf '%s\n' "$input" >/tmp/claude/statusline-stdin-sample.json
  stdin_five_pct=$(echo "$input" | jq -r '.rate_limits.five_hour.used_percentage // empty')
  stdin_seven_pct=$(echo "$input" | jq -r '.rate_limits.seven_day.used_percentage // empty')
  if [ -n "$stdin_five_pct" ] || [ -n "$stdin_seven_pct" ]; then
    use_stdin_limits=true
  fi
fi

# Convert Unix epoch seconds (from stdin rate_limits) to ISO-like string for iso_to_epoch
epoch_to_iso() {
  date -d "@$1" +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || \
    date -r "$1" -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null
}

if $use_oauth; then
  bar_width=6

  # ---- 5-hour (current) ----
  five_hour_pct=$(echo "$usage_data" | jq -r '.five_hour.utilization // 0' | awk '{printf "%.0f", $1}')
  five_hour_reset_iso=$(echo "$usage_data" | jq -r '.five_hour.resets_at // empty')

  if is_reset_past "$five_hour_reset_iso"; then
    five_hour_bar=$(build_bar 0 "$bar_width")
    line3+="⏱ ${white}5h${reset} ${five_hour_bar} ${dim}↻${reset}"
  else
    five_hour_reset=$(format_reset_time "$five_hour_reset_iso" "time")
    five_hour_bar=$(build_bar "$five_hour_pct" "$bar_width")

    five_pace=$(calc_pace "$five_hour_pct" "$five_hour_reset_iso" 18000)
    five_remaining=$(calc_remaining "$five_hour_pct" "$five_pace" 18000 "$five_hour_reset_iso")
    five_recent=$(calc_recent_pace "$five_hour_pct" 18000 1800 2)
    five_pace_fmt=$(format_pace "$five_pace" "$five_remaining" "$five_recent")

    line3+="⏱ ${white}5h${reset} ${five_hour_bar} ${cyan}${five_hour_pct}%${reset}"
    [ -n "$_tok_5h" ] && line3+=" ${yellow}${_tok_5h}${reset}"
    line3+=" ${five_pace_fmt}"
    [ -n "$five_hour_reset" ] && line3+=" ${dim}@${five_hour_reset}${reset}"

    # Suggest throttling when recent 5h pace is very high
    if [ -n "$five_recent" ]; then
      _recent_int=$(echo "$five_recent" | awk '{printf "%.0f", $1 * 10}')
      if [ "$_recent_int" -ge 35 ]; then
        line3+=" ${yellow}💡/model sonnet${reset}"
      elif [ "$_recent_int" -ge 25 ]; then
        line3+=" ${dim}💡effort↓${reset}"
      fi
    fi
  fi

  # ---- 7-day: bar + pace ----
  seven_day_pct=$(echo "$usage_data" | jq -r '.seven_day.utilization // 0' | awk '{printf "%.0f", $1}')
  seven_day_reset_iso=$(echo "$usage_data" | jq -r '.seven_day.resets_at // empty')

  # Write API window boundaries so token scanner can align to same windows
  if [ -n "$five_hour_reset_iso" ] && [ "$five_hour_reset_iso" != "null" ] && \
     [ -n "$seven_day_reset_iso" ] && [ "$seven_day_reset_iso" != "null" ]; then
    printf "%s\n%s\n" "$five_hour_reset_iso" "$seven_day_reset_iso" > "/tmp/claude/tokens-windows.txt"
  fi

  if is_reset_past "$seven_day_reset_iso"; then
    seven_day_bar=$(build_bar 0 "$bar_width")
    line3+="${sep}📅 ${white}7d${reset} ${seven_day_bar} ${dim}↻${reset}"
  else
    seven_day_reset=$(format_reset_time "$seven_day_reset_iso" "datetime")
    seven_day_bar=$(build_bar "$seven_day_pct" "$bar_width")

    seven_pace=$(calc_pace "$seven_day_pct" "$seven_day_reset_iso" 604800)
    seven_remaining=$(calc_remaining "$seven_day_pct" "$seven_pace" 604800 "$seven_day_reset_iso")
    seven_recent=$(calc_recent_pace "$seven_day_pct" 604800 60480 3)
    seven_pace_fmt=$(format_pace "$seven_pace" "$seven_remaining" "$seven_recent")

    line3+="${sep}📅 ${white}7d${reset} ${seven_day_bar} ${cyan}${seven_day_pct}%${reset}"
    [ -n "$_tok_7d" ] && line3+=" ${yellow}${_tok_7d}${reset}"
    line3+=" ${seven_pace_fmt}"
    [ -n "$seven_day_reset" ] && line3+=" ${dim}@${seven_day_reset}${reset}"
  fi

  # ---- Extra usage ----
  extra_enabled=$(echo "$usage_data" | jq -r '.extra_usage.is_enabled // false')
  if [ "$extra_enabled" = "true" ]; then
    extra_pct=$(echo "$usage_data" | jq -r '.extra_usage.utilization // 0' | awk '{printf "%.0f", $1}')
    extra_used=$(echo "$usage_data" | jq -r '.extra_usage.used_credits // 0' | awk '{printf "%.2f", $1/100}')
    extra_limit=$(echo "$usage_data" | jq -r '.extra_usage.monthly_limit // 0' | awk '{printf "%.2f", $1/100}')
    extra_bar=$(build_bar "$extra_pct" "$bar_width")

    line3+="${sep}💳 ${white}extra${reset} ${extra_bar} ${cyan}\$${extra_used}/\$${extra_limit}${reset}"
  fi

elif $use_stdin_limits; then
  bar_width=6

  # ---- 5-hour from stdin rate_limits ----
  if [ -n "$stdin_five_pct" ]; then
    five_hour_pct=$(printf "%.0f" "$stdin_five_pct" 2>/dev/null || echo "0")
    stdin_five_resets=$(echo "$input" | jq -r '.rate_limits.five_hour.resets_at // empty')
    if [ -n "$stdin_five_resets" ]; then
      five_hour_reset_iso=$(epoch_to_iso "$stdin_five_resets")
    else
      five_hour_reset_iso=""
    fi
    five_hour_reset=$(format_reset_time "$five_hour_reset_iso" "time")
    five_hour_bar=$(build_bar "$five_hour_pct" "$bar_width")

    five_pace=$(calc_pace "$five_hour_pct" "$five_hour_reset_iso" 18000)
    five_remaining=$(calc_remaining "$five_hour_pct" "$five_pace" 18000 "$five_hour_reset_iso")
    five_recent=$(calc_recent_pace "$five_hour_pct" 18000 1800 2)
    five_pace_fmt=$(format_pace "$five_pace" "$five_remaining" "$five_recent")

    line3+="⏱ ${white}5h${reset} ${five_hour_bar} ${cyan}${five_hour_pct}%${reset}"
    [ -n "$_tok_5h" ] && line3+=" ${yellow}${_tok_5h}${reset}"
    line3+=" ${five_pace_fmt}"
    [ -n "$five_hour_reset" ] && line3+=" ${dim}@${five_hour_reset}${reset}"
  fi

  # ---- 7-day from stdin rate_limits ----
  if [ -n "$stdin_seven_pct" ]; then
    seven_day_pct=$(printf "%.0f" "$stdin_seven_pct" 2>/dev/null || echo "0")
    stdin_seven_resets=$(echo "$input" | jq -r '.rate_limits.seven_day.resets_at // empty')
    if [ -n "$stdin_seven_resets" ]; then
      seven_day_reset_iso=$(epoch_to_iso "$stdin_seven_resets")
    else
      seven_day_reset_iso=""
    fi
    seven_day_reset=$(format_reset_time "$seven_day_reset_iso" "datetime")
    seven_day_bar=$(build_bar "$seven_day_pct" "$bar_width")

    seven_pace=$(calc_pace "$seven_day_pct" "$seven_day_reset_iso" 604800)
    seven_remaining=$(calc_remaining "$seven_day_pct" "$seven_pace" 604800 "$seven_day_reset_iso")
    seven_recent=$(calc_recent_pace "$seven_day_pct" 604800 60480 3)
    seven_pace_fmt=$(format_pace "$seven_pace" "$seven_remaining" "$seven_recent")

    line3+="${sep}📅 ${white}7d${reset} ${seven_day_bar} ${cyan}${seven_day_pct}%${reset}"
    [ -n "$_tok_7d" ] && line3+=" ${yellow}${_tok_7d}${reset}"
    line3+=" ${seven_pace_fmt}"
    [ -n "$seven_day_reset" ] && line3+=" ${dim}@${seven_day_reset}${reset}"
  fi
fi

# Subscription renewal lives with the rest of the usage info.
[ -n "$line3" ] && line3+="${_renewal_seg}"

# ---- Kanban dashboard indicator (claude-code-kanban) ----
# Instant bash /dev/tcp probe (builtin: no process spawn, no real network I/O)
# → when the dashboard is up, show its LAN address so any device can open it.
kanban_seg=""
if (exec 3<>/dev/tcp/127.0.0.1/3541) 2>/dev/null; then
  exec 3>&- 3<&- 2>/dev/null
  kanban_lan=$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null)
  kanban_seg=" ${dim}·${reset} ${green}📋${reset} ${cyan}${kanban_lan:-localhost}:3541${reset}"
fi
line1+="$kanban_seg"

# ---- Reminders indicator (~/.claude/reminders.sh) ----
# Surfaces active reminders so a deferred task (e.g. a post-deploy prod migration)
# stays visible on the statusline. Fail-safe: nothing shown if the helper is
# missing or the active count is 0. Manage with `~/.claude/reminders.sh`.
if [ -x "$HOME/.claude/reminders.sh" ]; then
  rem_badge=$("$HOME/.claude/reminders.sh" badge 2>/dev/null || true)
  [ -n "$rem_badge" ] && line1+=" ${dim}·${reset} ${yellow}${rem_badge}${reset}"
fi

# ---- /monitor-tiki indicator (Mike 06.11) ----
# The lead's 10-minute fleet monitor: until when it runs and how long is left.
mt_state="$HOME/.claude/fleet-board/monitor-tiki.json"
if [ -f "$mt_state" ]; then
  mt_until=$(jq -r '.until // empty' "$mt_state" 2>/dev/null)
  mt_end=$(date -j -f "%H:%M" "$mt_until" +%s 2>/dev/null || echo 0)
  mt_left=$(( (mt_end - $(date +%s)) / 60 ))
  if [ "$mt_left" -gt 0 ]; then
    line1+=" ${dim}·${reset} ${green}🛰 tiki${reset} ${dim}до${reset} ${cyan}${mt_until}${reset} ${dim}(ще $((mt_left / 60))г$((mt_left % 60))хв · /monitor-tiki off)${reset}"
  else
    line1+=" ${dim}· 🛰 tiki off${reset}"
  fi
fi

# ---- /deputy-monitor indicator (Mike 26.11): deputy W<N>:13 health-check, last tick ----
dm_sess=$(tmux display -p '#S' 2>/dev/null | tr '[:upper:]' '[:lower:]')
dm_dir="$HOME/.claude/fleet-board/${dm_sess}"
dm_until=$(awk '{print $2}' "$dm_dir/deputy-monitor.on" 2>/dev/null)
dm_end=$(date -j -f "%H:%M" "${dm_until:-00:00}" +%s 2>/dev/null || echo 0)
if [ -n "$dm_sess" ] && [ -f "$dm_dir/deputy-monitor.on" ] && [ -n "$dm_until" ] && [ "$dm_end" -le "$(date +%s)" ]; then
  dm_core="${dim}🫡 mon off (до ${dm_until} · /deputy-monitor on)${reset}"; dm_seg=" ${dim}·${reset} ${dm_core}"; line1+="$dm_seg"
elif [ -n "$dm_sess" ] && [ -f "$dm_dir/deputy-monitor.on" ]; then
  dm_last=$(head -1 "$dm_dir/deputy-monitor.last" 2>/dev/null)
  dm_hm=${dm_last%% *}
  dm_ts=$(date -j -f "%H:%M" "$dm_hm" +%s 2>/dev/null || echo 0)
  if [ -z "$dm_last" ] || [ $(( $(date +%s) - dm_ts )) -gt 1500 ]; then
    dm_core="${yellow}🫡 mon ⚠ мовчить з ${dm_hm:-?}${reset}"; dm_seg=" ${dim}·${reset} ${dm_core}"
  else
    dm_core="${green}🫡 mon${reset} ${cyan}${dm_last}${reset}${dm_until:+ ${dim}до ${dm_until}${reset}}"; dm_seg=" ${dim}·${reset} ${dm_core}"
  fi
  line1+="$dm_seg"
fi

# ---- fleet badge (Mike 17.11): teammates working / blocked / asking the lead — lead window only ----
# the lead may run as a background session (claude agents) with no TMUX env → also match its session name
fl_name=$(printf %s "$input" | jq -r '.session_name // empty' 2>/dev/null)
if { [ -n "${TMUX_PANE:-}" ] && [ "$(tmux display -p -t "$TMUX_PANE" '#I' 2>/dev/null)" = "1" ]; } || printf %s "$fl_name" | grep -qi 'lead'; then
  fl_badge=$(python3 "$HOME/.claude/scripts/lead.py" badge 2>/dev/null || true)
  [ -n "$fl_badge" ] && line2+=" ${dim}·${reset} ${fl_badge}"
fi

# ---- role lines (Mike 19.11): a fleet window shows its role instead of the shared checkout ----
# statusline_role.py prints the role's own lines (lead · PR/plan teammate · guru · service) or NOTHING for any session
# outside the fleet → the default three lines below stay as they are. The last line is shared by every role.
role_lines=""
if printf %s "$fl_name" | grep -qi 'lead'; then
  role_lines=$(python3 "$HOME/.claude/scripts/statusline_role.py" --lead "$cwd" 2>/dev/null || true)
elif [ -n "${TMUX_PANE:-}" ]; then
  role_lines=$(python3 "$HOME/.claude/scripts/statusline_role.py" "$cwd" 2>/dev/null || true)
fi
# the lead in the Herdr app (Mike 01.12): its hc terminal is labelled role=lead → teammate rows from hc labels
if [ -z "$role_lines" ] && [ -n "${HC_TERMINAL_ID:-}" ]; then
  role_lines=$(python3 "$HOME/.claude/scripts/herdr_lead.py" 2>/dev/null || true)
fi
if [ -n "$role_lines" ]; then
  _ctx_pct=$(( size > 0 ? current * 100 / size : 0 ))
  # just the percent, coloured (Mike 19.11: no «/handoff» text): cyan <50 · yellow 50–79 · red ≥80
  if [ "$_ctx_pct" -ge 80 ]; then _ctx_seg="${red}${_ctx_pct}%${reset}"; elif [ "$_ctx_pct" -ge 50 ]; then _ctx_seg="${yellow}${_ctx_pct}%${reset}"; else _ctx_seg="${cyan}${_ctx_pct}%${reset}"; fi
  line4="${line2%%"${sep}"*} ${dim}·${reset} 🪙 ${orange}${used_tokens}/${total_tokens}${reset} ${_ctx_seg}"
  line3="${line3#"${sep}"}"   # no 5h segment yet → line3 starts with a separator
  [ -n "$line3" ] && line4+="${sep}${line3}"
  _cost=$(printf %s "$input" | jq -r '.cost.total_cost_usd // empty' 2>/dev/null)
  [ -n "$_cost" ] && line4+=" ${dim}·${reset} 💵 ${orange}\$$(awk "BEGIN {printf \"%.2f\", $_cost}")${reset}"
  _dur=$(printf %s "$input" | jq -r '.cost.total_duration_ms // empty' 2>/dev/null)
  if [ -n "$_dur" ]; then
    _dm=$(( ${_dur%.*} / 60000 ))
    if [ "$_dm" -ge 60 ]; then line4+=" ${dim}·${reset} ⏲ ${dim}$(( _dm / 60 ))г${reset}"; else line4+=" ${dim}·${reset} ⏲ ${dim}${_dm}хв${reset}"; fi
  fi
  # deputy monitor badge on the lead window's last line (role lines replace line1)
  if [ -n "${dm_seg:-}" ] && [ "$(tmux display -p -t "${TMUX_PANE:-}" '#I' 2>/dev/null)" = "1" ]; then line4="${dm_core} ${dim}·${reset} ${line4}"; fi
  printf '%s\n' "$role_lines"
  printf "%b" "$line4"
  exit 0
fi

# Output three lines
printf "%b\n%b\n%b" "$line1" "$line2" "$line3"

exit 0
