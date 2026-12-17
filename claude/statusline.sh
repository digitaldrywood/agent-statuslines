#!/usr/bin/env bash
# Unified 2-line statusline for Claude Code (Digital Drywood agent-statuslines)
# Features:
#   Line 1: Model, directory, git branch/worktree, dirty indicator, clickable issue & PR + live CI status
#   Line 2: Context % + tokens, prompt cache hit %, 5h & weekly rate limits (native stdin first),
#           session cost (optional), non-blocking color-coded weather, thinking indicator
#
# Environment variables (optional, e.g. sourced from ~/.secrets):
#   OPENWEATHERMAP_API_KEY  - OpenWeatherMap API key (enables weather)
#   STATUSLINE_LAT          - Latitude for weather (required with API key)
#   STATUSLINE_LON          - Longitude for weather (required with API key)
#   STATUSLINE_SHOW_COST    - Set to "1" to display session cost ($X.XX) when available

input=$(cat)

if ! command -v jq >/dev/null 2>&1; then
  echo "jq not found"
  exit 0
fi

# Extract core fields in a single jq call
eval "$(
  printf '%s' "$input" | jq -r '
    (if .context_window.current_usage != null then
      ((.context_window.current_usage.input_tokens // 0)
       + (.context_window.current_usage.cache_creation_input_tokens // 0)
       + (.context_window.current_usage.cache_read_input_tokens // 0))
     else 0 end) as $ctx_cur |
    (.context_window.current_usage.cache_read_input_tokens // 0) as $cache_read |
    (.context_window.current_usage.cache_creation_input_tokens // 0) as $cache_create |
    (.context_window.current_usage.input_tokens // 0) as $raw_in |
    {
      raw_dir: (.workspace.current_dir // .cwd // ""),
      model_name: (.model.display_name // .model.id // "Claude"),
      pre_pct: (if .context_window.used_percentage != null then (.context_window.used_percentage | tostring) else "" end),
      ctx_size: ((.context_window.context_window_size // 0) | tostring),
      ctx_current: ($ctx_cur | tostring),
      cache_read: ($cache_read | tostring),
      cache_denom: (($cache_read + $cache_create + $raw_in) | tostring),
      prompt_cache_hit: (if .prompt_cache.hit_ratio != null then ((.prompt_cache.hit_ratio * 100) | round | tostring) else "" end),
      cost_usd: (if .cost.total_cost_usd != null then (.cost.total_cost_usd | tostring) else "" end),
      native_5h_pct: (if .rate_limits.five_hour.used_percentage != null then (.rate_limits.five_hour.used_percentage | round | tostring) else "" end),
      native_5h_reset: (.rate_limits.five_hour.resets_at // ""),
      native_7d_pct: (if .rate_limits.seven_day.used_percentage != null then (.rate_limits.seven_day.used_percentage | round | tostring) else "" end),
      native_7d_reset: (.rate_limits.seven_day.resets_at // "")
    }
    | to_entries[]
    | "\(.key)=\(.value | @sh)"
  ' 2>/dev/null
)"

[ -z "$model_name" ] && model_name="Claude"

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

# Prompt cache hit ratio
cache_hit_pct=""
if [ -n "$prompt_cache_hit" ]; then
  cache_hit_pct="$prompt_cache_hit"
elif [ "${cache_denom:-0}" -ge 1000 ] 2>/dev/null; then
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

# Non-blocking weather (env-driven, shared cache across Claude/Codex/AGY)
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

# GitHub PR + live CI status (non-blocking, shared cache across Claude/Codex/AGY)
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

# Rate limits: prefer native stdin .rate_limits; fall back to OAuth cache only if absent
USAGE_CACHE="/tmp/claude-usage-cache.json"
USAGE_TTL=60
session_pct=""
session_reset=""
weekly_pct=""
weekly_reset=""

get_oauth_token() {
  if [ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]; then
    echo "$CLAUDE_CODE_OAUTH_TOKEN"
    return
  fi
  if command -v security >/dev/null 2>&1; then
    local creds
    creds=$(security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null)
    if [ -n "$creds" ]; then
      printf '%s' "$creds" | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null
      return
    fi
  fi
  if [ -f "$HOME/.claude/.credentials.json" ]; then
    jq -r '.claudeAiOauth.accessToken // empty' "$HOME/.claude/.credentials.json" 2>/dev/null
  fi
}

parse_usage_fallback() {
  local data="$1"
  session_pct=$(printf '%s' "$data" | jq -r '.five_hour.utilization // empty' 2>/dev/null)
  local session_reset_raw
  session_reset_raw=$(printf '%s' "$data" | jq -r '.five_hour.resets_at // empty' 2>/dev/null)
  weekly_pct=$(printf '%s' "$data" | jq -r '.seven_day.utilization // empty' 2>/dev/null)
  local weekly_reset_raw
  weekly_reset_raw=$(printf '%s' "$data" | jq -r '.seven_day.resets_at // empty' 2>/dev/null)

  [ -n "$session_pct" ] && session_pct=$(printf "%.0f" "$session_pct")
  [ -n "$weekly_pct" ] && weekly_pct=$(printf "%.0f" "$weekly_pct")
  session_reset=$(format_iso_local "$session_reset_raw" "time")
  weekly_reset=$(format_iso_local "$weekly_reset_raw" "date")
}

get_rate_limits() {
  if [ -n "$native_5h_pct" ] || [ -n "$native_7d_pct" ]; then
    session_pct="$native_5h_pct"
    session_reset=$(format_iso_local "$native_5h_reset" "time")
    weekly_pct="$native_7d_pct"
    weekly_reset=$(format_iso_local "$native_7d_reset" "date")
    return
  fi

  if [ -f "$USAGE_CACHE" ]; then
    local cache_age
    cache_age=$(($(date +%s) - $(file_mtime "$USAGE_CACHE")))
    if [ "$cache_age" -lt "$USAGE_TTL" ]; then
      parse_usage_fallback "$(cat "$USAGE_CACHE")"
      return
    fi
  fi

  local token
  token=$(get_oauth_token)
  [ -z "$token" ] && return

  local resp
  resp=$(curl -sf --max-time 3 "https://api.anthropic.com/api/oauth/usage" \
    -H "Authorization: Bearer $token" \
    -H "anthropic-beta: oauth-2025-04-20" 2>/dev/null)
  if [ -n "$resp" ]; then
    printf '%s\n' "$resp" > "$USAGE_CACHE"
    parse_usage_fallback "$resp"
  fi
}

thinking_enabled=false
if [ -f "$HOME/.claude/settings.json" ]; then
  val=$(jq -r '.alwaysThinkingEnabled // false' "$HOME/.claude/settings.json" 2>/dev/null)
  [ "$val" = "true" ] && thinking_enabled=true
fi

get_weather
get_pr_info
get_rate_limits

# ---- Line 1: Model, Directory, Git/Worktree, Issue, PR + CI ----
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

# ---- Line 2: Context, Cache Health, 5h/Weekly Quotas, Cost, Weather, Thinking ----
line2=""
append_line2() {
  if [ -n "$line2" ]; then
    line2="$line2  $1"
  else
    line2="$1"
  fi
}

if [ "$pct" -gt 0 ] 2>/dev/null; then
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

if [ -n "$session_pct" ] && [ "$session_pct" != "0" ]; then
  s_color=$(pct_color "$session_pct")
  session_part="⏳ ${s_color}${session_pct}%${RESET}"
  [ -n "$session_reset" ] && session_part="$session_part $session_reset"
  append_line2 "$session_part"
fi

if [ -n "$weekly_pct" ] && [ "$weekly_pct" != "0" ]; then
  w_color=$(pct_color "$weekly_pct")
  weekly_part="$(today_icon) ${w_color}${weekly_pct}%${RESET}"
  [ -n "$weekly_reset" ] && weekly_part="$weekly_part $weekly_reset"
  append_line2 "$weekly_part"
fi

if [ "${STATUSLINE_SHOW_COST:-0}" = "1" ] && [ -n "$cost_usd" ]; then
  cost_fmt=$(awk -v c="$cost_usd" 'BEGIN { if (c > 0) printf "$%.2f", c }')
  [ -n "$cost_fmt" ] && append_line2 "💵 $cost_fmt"
fi

if [ -n "$weather" ] && [[ "$weather_temp" =~ ^-?[0-9]+$ ]]; then
  colored_weather=$(printf '%s%s\033[0m' "$(temp_color "$weather_temp")" "$weather")
  append_line2 "🌡 $colored_weather"
fi

if [ "$thinking_enabled" = true ]; then
  append_line2 "💭"
fi

printf '%b\n' "$line1"
[ -n "$line2" ] && printf '%b\n' "$line2"
