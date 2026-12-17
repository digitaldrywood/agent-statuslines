#!/usr/bin/env bash
# Unified 2-line statusline for Antigravity CLI (agy) (Digital Drywood agent-statuslines)
# Features:
#   Line 1: Model (effort), directory, git branch/worktree, dirty indicator, clickable issue & PR + live CI status, account email
#   Line 2: Context % + tokens, prompt cache hit %, 5h & weekly quotas, non-blocking color-coded weather, active modes & subagents
#
# Environment variables (optional, e.g. sourced from ~/.secrets):
#   OPENWEATHERMAP_API_KEY  - OpenWeatherMap API key (enables weather)
#   STATUSLINE_LAT          - Latitude for weather (required with API key)
#   STATUSLINE_LON          - Longitude for weather (required with API key)

input=$(cat)

# Passively forward payload to aiu if installed (preserves AIU agy quota tracking)
for _aiu in "$HOME/.local/bin/aiu" "$(command -v aiu 2>/dev/null)"; do
  if [ -n "$_aiu" ] && [ -x "$_aiu" ]; then
    (printf '%s' "$input" | "$_aiu" hook agy >/dev/null 2>&1) </dev/null >/dev/null 2>&1 &
    break
  fi
done

if ! command -v jq >/dev/null 2>&1; then
  echo "jq not found"
  exit 0
fi

# Extract all fields from agy JSON payload in a single jq invocation
eval "$(
  printf '%s' "$input" | jq -r '
    (.model.display_name // .model.id // "Antigravity") as $model |
    (.model.effort // "") as $effort |
    (if ($model | test("claude|opus|sonnet|haiku|gpt|codex|^o[134]"; "i")) then "3p" else "gemini" end) as $qp |
    (.quota // {}) as $q |
    ($q["\($qp)-5h"] // ($q | to_entries | map(select(.key | endswith("-5h"))) | .[0].value) // null) as $q5h |
    ($q["\($qp)-weekly"] // ($q | to_entries | map(select(.key | endswith("-weekly"))) | .[0].value) // null) as $qwk |
    (.context_window.current_usage.cache_read_input_tokens // 0) as $cache_read |
    (.context_window.current_usage.cache_creation_input_tokens // 0) as $cache_create |
    (.context_window.current_usage.input_tokens // 0) as $raw_in |
    (if .context_window.current_usage != null then ($raw_in + $cache_create + $cache_read) else 0 end) as $ctx_cur |
    {
      raw_dir: (.workspace.current_dir // .cwd // ""),
      model_name: $model,
      model_effort: $effort,
      account_email: (.email // ""),
      cycle_mode: (.cycle_mode // ""),
      sandbox_enabled: (if .sandbox.enabled == true then "true" else "false" end),
      vim_mode: (.vim.mode // ""),
      task_count: ((.task_count // 0) | tostring),
      running_subagents: (([(.subagents // [])[] | select(.status == "running")] | length) | tostring),
      pre_pct: (if .context_window.used_percentage != null then (.context_window.used_percentage | tostring) else "" end),
      ctx_size: ((.context_window.context_window_size // 0) | tostring),
      ctx_current: ($ctx_cur | tostring),
      cache_read: ($cache_read | tostring),
      cache_denom: (($cache_read + $cache_create + $raw_in) | tostring),
      session_pct: (if ($q5h != null and $q5h.remaining_fraction != null) then
        (((1 - $q5h.remaining_fraction) * 100) | round | if . < 0 then 0 elif . > 100 then 100 else . end | tostring)
        else "" end),
      session_reset_raw: ($q5h.reset_time // ""),
      weekly_pct: (if ($qwk != null and $qwk.remaining_fraction != null) then
        (((1 - $qwk.remaining_fraction) * 100) | round | if . < 0 then 0 elif . > 100 then 100 else . end | tostring)
        else "" end),
      weekly_reset_raw: ($qwk.reset_time // "")
    }
    | to_entries[]
    | "\(.key)=\(.value | @sh)"
  ' 2>/dev/null
)"

[ -z "$model_name" ] && model_name="Antigravity"
if [ -n "$model_effort" ]; then
  model_lower=$(printf '%s' "$model_name" | tr '[:upper:]' '[:lower:]')
  effort_lower=$(printf '%s' "$model_effort" | tr '[:upper:]' '[:lower:]')
  case "$model_lower" in
    *"($effort_lower)"*) ;;
    *) model_name="$model_name ($model_effort)" ;;
  esac
fi

if [ -n "$raw_dir" ]; then
  case "$raw_dir" in
    "$HOME") current_dir="~" ;;
    "$HOME"/*) current_dir="~${raw_dir#"$HOME"}" ;;
    *) current_dir="$raw_dir" ;;
  esac
  case "$raw_dir" in
    "~") git_dir="$HOME" ;;
    "~"/*) git_dir="$HOME${raw_dir#\~}" ;;
    *) git_dir="$raw_dir" ;;
  esac
else
  current_dir="unknown"
  git_dir=""
fi

file_mtime() {
  if [ "$(uname -s)" = "Darwin" ]; then
    stat -f %m "$1" 2>/dev/null || echo 0
  else
    stat -c %Y "$1" 2>/dev/null || echo 0
  fi
}

osc8_link() {
  local url="$1"
  local label="$2"
  if [ -n "$url" ]; then
    printf '\033]8;;%s\033\\%s\033]8;;\033\\' "$url" "$label"
  else
    printf '%s' "$label"
  fi
}

remote_to_https() {
  local url="$1"
  url="${url%.git}"
  case "$url" in
    git@github.com:*) printf 'https://github.com/%s' "${url#git@github.com:}" ;;
    ssh://git@github.com/*) printf 'https://github.com/%s' "${url#ssh://git@github.com/}" ;;
    https://github.com/*) printf '%s' "$url" ;;
    *) printf '' ;;
  esac
}

git_branch=""
git_status=""
issue_number=""
branch_pr=""
remote_url=""
repo_https=""
is_worktree=false

if [ -n "$git_dir" ] && [ -d "$git_dir" ] && git -C "$git_dir" rev-parse --git-dir >/dev/null 2>&1; then
  git_branch=$(git -C "$git_dir" branch --show-current 2>/dev/null || git -C "$git_dir" rev-parse --short HEAD 2>/dev/null)

  if [[ "$git_branch" == worktree-/* ]]; then
    original_worktree="${git_branch#worktree-}"
    if [ -d "$original_worktree" ]; then
      git_dir="$original_worktree"
      git_branch=$(git -C "$git_dir" branch --show-current 2>/dev/null || git -C "$git_dir" rev-parse --short HEAD 2>/dev/null)
      case "$original_worktree" in
        "$HOME") current_dir="~" ;;
        "$HOME"/*) current_dir="~${original_worktree#"$HOME"}" ;;
        *) current_dir="$original_worktree" ;;
      esac
      is_worktree=true
    fi
  else
    gd=$(git -C "$git_dir" rev-parse --git-dir 2>/dev/null)
    gcd=$(git -C "$git_dir" rev-parse --git-common-dir 2>/dev/null)
    if [ -n "$gd" ] && [ -n "$gcd" ] && [ "$gd" != "$gcd" ]; then
      is_worktree=true
    fi
  fi

  remote_url=$(git -C "$git_dir" remote get-url origin 2>/dev/null)
  repo_https=$(remote_to_https "$remote_url")

  if [ -n "$git_branch" ]; then
    if ! git -C "$git_dir" diff-index --quiet HEAD -- 2>/dev/null || [ -n "$(git -C "$git_dir" ls-files --others --exclude-standard 2>/dev/null)" ]; then
      git_status="*"
    else
      git_status="✓"
    fi

    if [[ "$git_branch" =~ ^pr-([0-9]+) ]] || [[ "$git_branch" =~ /pr-([0-9]+) ]]; then
      branch_pr="${BASH_REMATCH[1]}"
    fi

    if [[ "$git_branch" =~ issue-([0-9]+) ]]; then
      issue_number="${BASH_REMATCH[1]}"
    elif [[ "$git_branch" =~ /([0-9]+)- ]]; then
      issue_number="${BASH_REMATCH[1]}"
    elif [[ "$git_branch" =~ -([0-9]+)$ ]]; then
      issue_number="${BASH_REMATCH[1]}"
    elif [[ "$git_branch" =~ ^([0-9]+)- ]]; then
      issue_number="${BASH_REMATCH[1]}"
    fi

    if [ -n "$branch_pr" ] && [ "$issue_number" = "$branch_pr" ]; then
      issue_number=""
    fi

    if [ -z "$issue_number" ]; then
      worktree_dir=$(basename "$(git -C "$git_dir" rev-parse --show-toplevel 2>/dev/null)")
      if [[ "$worktree_dir" =~ -([0-9]+)$ ]]; then
        issue_number="${BASH_REMATCH[1]}"
      fi
    fi
  fi
fi

# Context window calculation
pct=0
if [ -n "$pre_pct" ]; then
  pct=$(printf "%.0f" "$pre_pct" 2>/dev/null || echo 0)
fi
if [ -z "$pre_pct" ] && [ "${ctx_current:-0}" -gt 0 ] 2>/dev/null && [ "${ctx_size:-0}" -gt 0 ] 2>/dev/null; then
  pct=$((ctx_current * 100 / ctx_size))
fi
if [ "${ctx_current:-0}" -eq 0 ] 2>/dev/null && [ "$pct" -gt 0 ] 2>/dev/null && [ "${ctx_size:-0}" -gt 0 ] 2>/dev/null; then
  ctx_current=$((ctx_size * pct / 100))
fi

# Prompt cache hit ratio
cache_hit_pct=""
if [ "${cache_denom:-0}" -ge 1000 ] 2>/dev/null; then
  cache_hit_pct=$((cache_read * 100 / cache_denom))
fi

format_tokens() {
  local t=${1:-0}
  if [ "$t" -ge 1000000 ] 2>/dev/null; then
    awk -v t="$t" 'BEGIN { printf "%.1fM", t / 1000000 }'
  elif [ "$t" -ge 1000 ] 2>/dev/null; then
    printf "%dk" "$((t / 1000))"
  else
    printf "%d" "$t"
  fi
}

pct_color() {
  local p=${1:-0}
  if [ "$p" -ge 90 ] 2>/dev/null; then
    printf '\033[31m'
  elif [ "$p" -ge 70 ] 2>/dev/null; then
    printf '\033[33m'
  else
    printf '\033[32m'
  fi
}

RESET="\033[0m"

DAY_ICONS=(① ② ③ ④ ⑤ ⑥ ⑦ ⑧ ⑨ ⑩ ⑪ ⑫ ⑬ ⑭ ⑮ ⑯ ⑰ ⑱ ⑲ ⑳ ㉑ ㉒ ㉓ ㉔ ㉕ ㉖ ㉗ ㉘ ㉙ ㉚ ㉛)

today_icon() {
  local day
  day=$(date +%-d)
  if [ "$day" -le 20 ]; then
    printf '%s ' "${DAY_ICONS[$((day - 1))]}"
  else
    printf '%s' "${DAY_ICONS[$((day - 1))]}"
  fi
}

format_iso_local() {
  local raw="$1"
  local kind="$2"
  [ -z "$raw" ] && return

  local unix_ts=""
  if [[ "$raw" =~ ^([0-9]+)(\.[0-9]+)?$ ]]; then
    unix_ts="${BASH_REMATCH[1]}"
    raw="@$unix_ts"
  fi

  local clean
  clean=$(printf '%s' "$raw" | sed -E 's/\.[0-9]+//')

  if date --version >/dev/null 2>&1; then
    if [ "$kind" = "time" ]; then
      date -d "$raw" +'%-I:%M%P' 2>/dev/null
    else
      date -d "$raw" +'%b %-d' 2>/dev/null
    fi
    return
  fi

  if command -v gdate >/dev/null 2>&1; then
    if [ "$kind" = "time" ]; then
      gdate -d "$raw" +'%-I:%M%P' 2>/dev/null
    else
      gdate -d "$raw" +'%b %-d' 2>/dev/null
    fi
    return
  fi

  local epoch="$unix_ts"
  if [ -n "$epoch" ]; then
    :
  elif [[ "$clean" == *Z ]]; then
    epoch=$(date -j -u -f "%Y-%m-%dT%H:%M:%SZ" "$clean" +%s 2>/dev/null)
  else
    local tz_fixed
    tz_fixed=$(printf '%s' "$clean" | sed -E 's/([+-][0-9]{2}):([0-9]{2})$/\1\2/')
    epoch=$(date -j -f "%Y-%m-%dT%H:%M:%S%z" "$tz_fixed" +%s 2>/dev/null)
  fi

  if [ -n "$epoch" ]; then
    if [ "$kind" = "time" ]; then
      date -r "$epoch" +'%-I:%M%p' 2>/dev/null | tr '[:upper:]' '[:lower:]'
    else
      date -r "$epoch" +'%b %-d' 2>/dev/null
    fi
  fi
}

session_reset=$(format_iso_local "$session_reset_raw" "time")
weekly_reset=$(format_iso_local "$weekly_reset_raw" "date")

# Weather (env-driven, shares cache with Claude/Codex statusline)
WEATHER_CACHE="/tmp/claude-weather-cache.txt"
WEATHER_TTL=3600
weather=""
weather_temp=""

temp_color() {
  local t=$1
  local c
  if   [ "$t" -le -30 ]; then c=15
  elif [ "$t" -le -20 ]; then c=183
  elif [ "$t" -le -10 ]; then c=135
  elif [ "$t" -le   0 ]; then c=19
  elif [ "$t" -le  14 ]; then c=27
  elif [ "$t" -le  31 ]; then c=33
  elif [ "$t" -le  39 ]; then c=45
  elif [ "$t" -le  49 ]; then c=37
  elif [ "$t" -le  59 ]; then c=34
  elif [ "$t" -le  69 ]; then c=118
  elif [ "$t" -le  79 ]; then c=226
  elif [ "$t" -le  89 ]; then c=208
  elif [ "$t" -le  99 ]; then c=202
  else                        c=196
  fi
  printf '\033[38;5;%dm' "$c"
}

refresh_weather_cache() {
  local api_key="$1" lat="$2" lon="$3"
  local lock="/tmp/claude-weather-fetch.lock"
  if [ -f "$lock" ]; then
    local lock_age
    lock_age=$(($(date +%s) - $(file_mtime "$lock")))
    [ "$lock_age" -lt 60 ] && return
  fi
  touch "$lock" 2>/dev/null || true
  local response temp temp_int
  response=$(curl -sf --max-time 5 "https://api.openweathermap.org/data/2.5/weather?lat=${lat}&lon=${lon}&units=imperial&appid=${api_key}" 2>/dev/null)
  if [ -n "$response" ]; then
    temp=$(printf '%s' "$response" | jq -r '.main.temp // empty' 2>/dev/null)
    if [ -n "$temp" ] && [ "$temp" != "null" ]; then
      temp_int=$(printf "%.0f" "$temp")
      printf '%s°F\n' "$temp_int" > "${WEATHER_CACHE}.tmp.$$" && mv "${WEATHER_CACHE}.tmp.$$" "$WEATHER_CACHE"
    fi
  fi
}

get_weather() {
  local api_key="${OPENWEATHERMAP_API_KEY:-}"
  local lat="${STATUSLINE_LAT:-}"
  local lon="${STATUSLINE_LON:-}"
  if [ -z "$api_key" ] || [ -z "$lat" ] || [ -z "$lon" ]; then
    return
  fi

  if [ -f "$WEATHER_CACHE" ]; then
    weather=$(cat "$WEATHER_CACHE" 2>/dev/null)
    weather_temp="${weather%°F}"
    local cache_age
    cache_age=$(($(date +%s) - $(file_mtime "$WEATHER_CACHE")))
    if [ "$cache_age" -ge "$WEATHER_TTL" ]; then
      (refresh_weather_cache "$api_key" "$lat" "$lon") </dev/null >/dev/null 2>&1 &
    fi
    return
  fi

  (refresh_weather_cache "$api_key" "$lat" "$lon") </dev/null >/dev/null 2>&1 &
}

# GitHub PR + live CI status (shares cache with Claude/Codex statusline)
PR_CACHE_TTL=60
pr_number=""
pr_state=""
pr_url=""
pr_ci=""

is_default_branch() {
  local branch="$1"
  local dir="$2"
  case "$branch" in
    main|master|develop|trunk|HEAD) return 0 ;;
  esac
  local origin_head
  origin_head=$(git -C "$dir" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null)
  if [ -n "$origin_head" ] && [ "${origin_head#origin/}" = "$branch" ]; then
    return 0
  fi
  return 1
}

parse_pr_ci() {
  printf '%s' "$1" | jq -r '
    (.statusCheckRollup // []) as $checks |
    if ($checks | length) == 0 then ""
    elif ($checks | any((.conclusion // .state // "" | ascii_upcase) | IN("FAILURE","ERROR","TIMED_OUT","ACTION_REQUIRED","CANCELLED"))) then "fail"
    elif ($checks | any(((.status // .state // "" | ascii_upcase) | IN("IN_PROGRESS","QUEUED","PENDING","WAITING","EXPECTED")) or ((.conclusion // "") == "" and (.state // "") == ""))) then "pending"
    else "pass"
    end
  ' 2>/dev/null
}

get_pr_info() {
  if ! command -v gh >/dev/null 2>&1 || [ -z "$git_branch" ] || [ -z "$git_dir" ] || [ -z "$remote_url" ]; then
    return
  fi
  if is_default_branch "$git_branch" "$git_dir"; then
    return
  fi
  if ! git -C "$git_dir" symbolic-ref -q HEAD >/dev/null 2>&1; then
    return
  fi

  local cache_key PR_CACHE pr_json cache_age
  cache_key=$(printf '%s:%s' "$remote_url" "$git_branch" | md5 2>/dev/null || printf '%s:%s' "$remote_url" "$git_branch" | md5sum 2>/dev/null | cut -d' ' -f1)
  PR_CACHE="/tmp/claude-pr-cache-${cache_key}.json"

  if [ -f "$PR_CACHE" ]; then
    pr_json=$(cat "$PR_CACHE" 2>/dev/null)
    cache_age=$(($(date +%s) - $(file_mtime "$PR_CACHE")))

    if [ "$pr_json" != '{"state":"NONE"}' ]; then
      pr_number=$(printf '%s' "$pr_json" | jq -r '.number // empty' 2>/dev/null)
      pr_state=$(printf '%s' "$pr_json" | jq -r '.state // empty' 2>/dev/null)
      pr_url=$(printf '%s' "$pr_json" | jq -r '.url // empty' 2>/dev/null)
      pr_ci=$(parse_pr_ci "$pr_json")
    fi

    if [ "$cache_age" -lt "$PR_CACHE_TTL" ]; then
      return
    fi
  fi

  (
    result=$(cd "$git_dir" && gh pr view --json number,state,url,statusCheckRollup 2>/dev/null)
    if [ -n "$result" ]; then
      printf '%s\n' "$result" > "${PR_CACHE}.tmp.$$" && mv "${PR_CACHE}.tmp.$$" "$PR_CACHE"
    else
      printf '{"state":"NONE"}\n' > "${PR_CACHE}.tmp.$$" && mv "${PR_CACHE}.tmp.$$" "$PR_CACHE"
    fi
  ) </dev/null >/dev/null 2>&1 &
}

get_weather
get_pr_info

# ---- Line 1: Model, Directory, Git/Worktree/Issue/PR + CI, Email ----
line1="🤖 $model_name  📂 $current_dir"

if [ -n "$git_branch" ]; then
  if [ "$is_worktree" = true ]; then
    wt_indicator=$(printf '\033[36m⚟\033[0m')
    line1="$line1  $wt_indicator $git_branch"
  else
    line1="$line1  🌿 $git_branch"
  fi
  [ -n "$git_status" ] && line1="$line1 $git_status"
  if [ -n "$issue_number" ]; then
    issue_url=""
    [ -n "$repo_https" ] && issue_url="${repo_https}/issues/${issue_number}"
    line1="$line1 $(osc8_link "$issue_url" "(#${issue_number})")"
  fi
  effective_pr="${pr_number:-$branch_pr}"
  if [ -n "$effective_pr" ]; then
    link_url="$pr_url"
    [ -z "$link_url" ] && [ -n "$repo_https" ] && link_url="${repo_https}/pull/${effective_pr}"
    pr_label="PR #${effective_pr}"
    if [ "$pr_state" = "MERGED" ]; then
      pr_label="${pr_label} merged"
    elif [ "$pr_state" = "CLOSED" ]; then
      pr_label="${pr_label} closed"
    fi
    ci_badge=""
    case "$pr_ci" in
      pass)    ci_badge=" \033[32m✓${RESET}" ;;
      fail)    ci_badge=" \033[31m✗${RESET}" ;;
      pending) ci_badge=" \033[33m⏳${RESET}" ;;
    esac
    line1="$line1  🔗 $(osc8_link "$link_url" "$pr_label")${ci_badge}"
  fi
fi

[ -n "$account_email" ] && line1="$line1  👤 $account_email"

# ---- Line 2: Context, Cache Health, 5h/Weekly Quotas, Weather, Active Modes ----
line2=""
append_line2() {
  if [ -n "$line2" ]; then
    line2="$line2  $1"
  else
    line2="$1"
  fi
}

if [ "${ctx_size:-0}" -gt 0 ] 2>/dev/null && { [ "$pct" -gt 0 ] 2>/dev/null || [ "${ctx_current:-0}" -gt 0 ] 2>/dev/null; }; then
  ctx_color=$(pct_color "$pct")
  ctx_used=$(format_tokens "$ctx_current")
  ctx_total=$(format_tokens "$ctx_size")
  append_line2 "🧠 ${ctx_color}${pct}%${RESET} (${ctx_used}/${ctx_total})"
fi

if [ -n "$cache_hit_pct" ]; then
  if [ "$cache_hit_pct" -ge 70 ] 2>/dev/null; then
    append_line2 "🔥 \033[32m${cache_hit_pct}%${RESET}"
  elif [ "$cache_hit_pct" -ge 30 ] 2>/dev/null; then
    append_line2 "🔥 \033[33m${cache_hit_pct}%${RESET}"
  else
    append_line2 "🧊 \033[36m${cache_hit_pct}%${RESET}"
  fi
fi

if [ -n "$session_pct" ]; then
  s_color=$(pct_color "$session_pct")
  session_part="⏳ ${s_color}${session_pct}%${RESET}"
  [ -n "$session_reset" ] && session_part="$session_part $session_reset"
  append_line2 "$session_part"
fi

if [ -n "$weekly_pct" ]; then
  w_color=$(pct_color "$weekly_pct")
  weekly_part="$(today_icon) ${w_color}${weekly_pct}%${RESET}"
  [ -n "$weekly_reset" ] && weekly_part="$weekly_part $weekly_reset"
  append_line2 "$weekly_part"
fi

if [ -n "$weather" ] && [[ "$weather_temp" =~ ^-?[0-9]+$ ]]; then
  colored_weather=$(printf '%s%s\033[0m' "$(temp_color "$weather_temp")" "$weather")
  append_line2 "🌡 $colored_weather"
fi

case "$cycle_mode" in
  plan)         append_line2 "\033[36m📋 plan${RESET}" ;;
  auto)         append_line2 "\033[33m⚡ auto${RESET}" ;;
  accept-edits) append_line2 "\033[35m✏️ accept-edits${RESET}" ;;
  "")           ;;
  *)            append_line2 "$cycle_mode" ;;
esac

[ "$sandbox_enabled" = "true" ] && append_line2 "🔒 sandbox"
[ -n "$vim_mode" ] && append_line2 "[$vim_mode]"
[ "${running_subagents:-0}" -gt 0 ] 2>/dev/null && append_line2 "⚙ ${running_subagents} sub"
[ "${task_count:-0}" -gt 0 ] 2>/dev/null && append_line2 "⚡ ${task_count} bg"

printf '%b\n' "$line1"
[ -n "$line2" ] && printf '%b\n' "$line2"
