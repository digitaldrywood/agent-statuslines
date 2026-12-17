#!/usr/bin/env python3
"""Custom Codex CLI MCP statusline provider (Digital Drywood agent-statuslines).

Matches the unified Claude Code / Antigravity CLI 2-line cockpit:
  - Model + reasoning effort, directory, git branch/worktree, dirty indicator, issue & PR + live CI status, account email
  - Context % + tokens, 5h & weekly rate limits, non-blocking color-coded weather, fast/sandbox/raw modes

Environment variables (optional, e.g. sourced from ~/.secrets):
  OPENWEATHERMAP_API_KEY  - OpenWeatherMap API key (enables weather)
  STATUSLINE_LAT          - Latitude for weather (required with API key)
  STATUSLINE_LON          - Longitude for weather (required with API key)
"""

import base64
from datetime import datetime
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
import urllib.request

URI = "ui://agent-statuslines/footer"
TOOL = {
    "name": "statusline",
    "title": "Unified Agent Statusline",
    "description": "Two-line statusline with model, dir, git/worktree/issue/PR+CI, context, 5h/weekly quotas, and weather.",
    "inputSchema": {"type": "object", "properties": {}},
    "_meta": {
        "openai/ui": {"entrypoints": [{"type": "statusline", "resourceUri": URI}]}
    },
}

HOME = os.path.expanduser("~")
WEATHER_CACHE = "/tmp/claude-weather-cache.txt"
WEATHER_LOCK = "/tmp/claude-weather-fetch.lock"
WEATHER_TTL = 3600

PR_CACHE_TTL = 60
GIT_CACHE_TTL = 3.0
DEFAULT_BRANCHES = {"main", "master", "develop", "trunk", "HEAD"}

_git_cache = {}
_pr_inflight = set()
_weather_inflight = False
_auth_email_cache = (None, "")  # (mtime, email)
_lock = threading.Lock()


def get_account_email() -> str:
    global _auth_email_cache
    codex_home = os.environ.get("CODEX_HOME") or os.path.join(HOME, ".codex")
    auth_path = os.path.join(codex_home, "auth.json")
    try:
        mtime = os.path.getmtime(auth_path)
    except OSError:
        return ""
    if _auth_email_cache[0] == mtime:
        return _auth_email_cache[1]

    email = ""
    try:
        with open(auth_path, "r", encoding="utf-8") as f:
            data = json.load(f)
        id_token = (data.get("tokens") or {}).get("id_token") or ""
        if id_token.count(".") == 2:
            payload = id_token.split(".")[1]
            payload += "=" * (-len(payload) % 4)
            claims = json.loads(base64.urlsafe_b64decode(payload).decode("utf-8"))
            email = str(claims.get("email") or "").strip()
    except Exception:
        pass
    _auth_email_cache = (mtime, email)
    return email


def shorten_home(path: str) -> str:
    if not path:
        return "unknown"
    if path == HOME:
        return "~"
    if path.startswith(HOME + "/"):
        return "~" + path[len(HOME) :]
    return path


def expand_home(path: str) -> str:
    if not path:
        return ""
    if path == "~":
        return HOME
    if path.startswith("~/"):
        return HOME + path[1:]
    return path


def format_tokens(count: int) -> str:
    if count >= 1_000_000:
        return f"{count / 1_000_000:.1f}M"
    if count >= 1_000:
        return f"{count // 1_000}k"
    return str(count)


def pct_color(pct: int) -> str:
    if pct >= 90:
        return "red"
    if pct >= 70:
        return "yellow"
    return "green"


def temp_color_hex(temp: int) -> str:
    if temp <= -30:
        return "#ffffff"
    if temp <= -20:
        return "#d7afff"
    if temp <= -10:
        return "#af5fff"
    if temp <= 0:
        return "#0000af"
    if temp <= 14:
        return "#005fff"
    if temp <= 31:
        return "#0087ff"
    if temp <= 39:
        return "#00d7ff"
    if temp <= 49:
        return "#00afaf"
    if temp <= 59:
        return "#00af00"
    if temp <= 69:
        return "#87ff00"
    if temp <= 79:
        return "#ffff00"
    if temp <= 89:
        return "#ff8700"
    if temp <= 99:
        return "#ff5f00"
    return "#ff0000"


def today_icon() -> str:
    day = datetime.now().day
    if day <= 20:
        return chr(0x2460 + day - 1) + " "
    return chr(0x3251 + day - 21)


def format_reset_time(unix_ts) -> str:
    if unix_ts is None:
        return ""
    try:
        dt = datetime.fromtimestamp(float(unix_ts)).astimezone()
        hour = dt.hour % 12 or 12
        ampm = "am" if dt.hour < 12 else "pm"
        return f"{hour}:{dt.minute:02d}{ampm}"
    except (ValueError, TypeError, OSError):
        return ""


def format_reset_date(unix_ts) -> str:
    if unix_ts is None:
        return ""
    try:
        dt = datetime.fromtimestamp(float(unix_ts)).astimezone()
        return f"{dt.strftime('%b')} {dt.day}"
    except (ValueError, TypeError, OSError):
        return ""


def run_git(git_dir: str, *args: str) -> tuple[int, str]:
    try:
        proc = subprocess.run(
            ["git", "-C", git_dir, *args],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=1.5,
            check=False,
        )
        return proc.returncode, proc.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return 1, ""


def extract_issue_and_branch_pr(git_branch: str, git_dir: str) -> tuple[str, str]:
    branch_pr = ""
    m = re.search(r"(?:^|/)pr-([0-9]+)", git_branch)
    if m:
        branch_pr = m.group(1)

    issue_number = ""
    for pattern in (
        r"issue-([0-9]+)",
        r"/([0-9]+)-",
        r"-([0-9]+)$",
        r"^([0-9]+)-",
    ):
        m = re.search(pattern, git_branch)
        if m:
            issue_number = m.group(1)
            break

    if branch_pr and issue_number == branch_pr:
        issue_number = ""

    if not issue_number:
        rc, toplevel = run_git(git_dir, "rev-parse", "--show-toplevel")
        if rc == 0 and toplevel:
            wt_dir = os.path.basename(toplevel)
            m = re.search(r"-([0-9]+)$", wt_dir)
            if m:
                issue_number = m.group(1)

    return issue_number, branch_pr


def get_git_info(raw_dir: str) -> dict:
    git_dir = expand_home(raw_dir)
    if not git_dir or not os.path.isdir(git_dir):
        return {
            "display_dir": shorten_home(raw_dir),
            "branch": "",
            "status": "",
            "issue": "",
            "branch_pr": "",
            "is_worktree": False,
            "remote_url": "",
            "git_dir": git_dir,
        }

    now = time.monotonic()
    cached = _git_cache.get(git_dir)
    if cached and (now - cached[0]) < GIT_CACHE_TTL:
        return cached[1]

    info = {
        "display_dir": shorten_home(git_dir),
        "branch": "",
        "status": "",
        "issue": "",
        "branch_pr": "",
        "is_worktree": False,
        "remote_url": "",
        "git_dir": git_dir,
    }

    rc, _ = run_git(git_dir, "rev-parse", "--git-dir")
    if rc == 0:
        rc_br, branch = run_git(git_dir, "branch", "--show-current")
        if rc_br != 0 or not branch:
            _, branch = run_git(git_dir, "rev-parse", "--short", "HEAD")

        effective_dir = git_dir
        if branch.startswith("worktree-/"):
            original_wt = branch[len("worktree-") :]
            if os.path.isdir(original_wt):
                effective_dir = original_wt
                rc_br, branch = run_git(effective_dir, "branch", "--show-current")
                if rc_br != 0 or not branch:
                    _, branch = run_git(effective_dir, "rev-parse", "--short", "HEAD")
                info["display_dir"] = shorten_home(original_wt)
                info["is_worktree"] = True
        else:
            rc_gd, gd = run_git(effective_dir, "rev-parse", "--git-dir")
            rc_gcd, gcd = run_git(effective_dir, "rev-parse", "--git-common-dir")
            if rc_gd == 0 and rc_gcd == 0 and gd and gcd and gd != gcd:
                info["is_worktree"] = True

        info["git_dir"] = effective_dir
        info["branch"] = branch

        if branch:
            rc_diff, _ = run_git(effective_dir, "diff-index", "--quiet", "HEAD", "--")
            _, untracked = run_git(
                effective_dir, "ls-files", "--others", "--exclude-standard"
            )
            info["status"] = "*" if (rc_diff != 0 or bool(untracked)) else "✓"
            issue_number, branch_pr = extract_issue_and_branch_pr(branch, effective_dir)
            info["issue"] = issue_number
            info["branch_pr"] = branch_pr
            _, remote_url = run_git(effective_dir, "remote", "get-url", "origin")
            info["remote_url"] = remote_url

    _git_cache[git_dir] = (now, info)
    return info


def _summarize_ci(rollup) -> str:
    if not isinstance(rollup, list) or not rollup:
        return ""
    fail_states = {"FAILURE", "ERROR", "TIMED_OUT", "ACTION_REQUIRED", "CANCELLED"}
    pending_states = {"IN_PROGRESS", "QUEUED", "PENDING", "WAITING", "EXPECTED"}
    has_pending = False
    for chk in rollup:
        if not isinstance(chk, dict):
            continue
        concl = str(chk.get("conclusion") or "").upper()
        state = str(chk.get("state") or "").upper()
        status = str(chk.get("status") or "").upper()
        if concl in fail_states or state in fail_states:
            return "fail"
        if status in pending_states or state in pending_states or (not concl and not state):
            has_pending = True
    return "pending" if has_pending else "pass"


def _refresh_pr_worker(cache_key: str, cache_path: str, git_dir: str) -> None:
    try:
        proc = subprocess.run(
            ["gh", "pr", "view", "--json", "number,state,url,statusCheckRollup"],
            cwd=git_dir,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=10,
            check=False,
        )
        payload = proc.stdout.strip() if proc.returncode == 0 and proc.stdout.strip() else '{"state":"NONE"}'
        tmp_path = f"{cache_path}.tmp.{os.getpid()}.{threading.get_ident()}"
        with open(tmp_path, "w", encoding="utf-8") as f:
            f.write(payload + "\n")
        os.replace(tmp_path, cache_path)
    except (OSError, subprocess.SubprocessError):
        pass
    finally:
        with _lock:
            _pr_inflight.discard(cache_key)


def is_default_branch(git_dir: str, git_branch: str) -> bool:
    if git_branch in DEFAULT_BRANCHES:
        return True
    rc, origin_head = run_git(
        git_dir, "symbolic-ref", "--short", "refs/remotes/origin/HEAD"
    )
    if rc == 0 and origin_head:
        default_name = origin_head[len("origin/") :] if origin_head.startswith("origin/") else origin_head
        if git_branch == default_name:
            return True
    return False


def get_pr_info(git_dir: str, git_branch: str, remote_url: str) -> tuple[str, str, str]:
    if not git_branch or not git_dir or not remote_url:
        return "", "", ""
    if is_default_branch(git_dir, git_branch):
        return "", "", ""
    rc_head, _ = run_git(git_dir, "symbolic-ref", "-q", "HEAD")
    if rc_head != 0:
        return "", "", ""
    if not shutil.which("gh"):
        return "", "", ""

    cache_key = hashlib.md5(f"{remote_url}:{git_branch}".encode("utf-8")).hexdigest()
    cache_path = f"/tmp/claude-pr-cache-{cache_key}.json"

    pr_number = ""
    pr_state = ""
    pr_ci = ""
    need_refresh = True

    try:
        st = os.stat(cache_path)
        with open(cache_path, "r", encoding="utf-8") as f:
            raw = f.read().strip()
        if raw and raw != '{"state":"NONE"}':
            data = json.loads(raw)
            if isinstance(data, dict):
                num = data.get("number")
                if num is not None:
                    pr_number = str(num)
                pr_state = str(data.get("state") or "")
                pr_ci = _summarize_ci(data.get("statusCheckRollup"))
        if (time.time() - st.st_mtime) < PR_CACHE_TTL:
            need_refresh = False
    except (OSError, json.JSONDecodeError):
        pass

    if need_refresh:
        with _lock:
            if cache_key not in _pr_inflight:
                _pr_inflight.add(cache_key)
                t = threading.Thread(
                    target=_refresh_pr_worker,
                    args=(cache_key, cache_path, git_dir),
                    daemon=True,
                )
                t.start()

    return pr_number, pr_state, pr_ci


def _refresh_weather_worker(api_key: str, lat: str, lon: str) -> None:
    global _weather_inflight
    try:
        try:
            lock_age = time.time() - os.path.getmtime(WEATHER_LOCK)
            if lock_age < 60:
                return
        except OSError:
            pass
        try:
            with open(WEATHER_LOCK, "w", encoding="utf-8"):
                pass
        except OSError:
            pass

        url = (
            f"https://api.openweathermap.org/data/2.5/weather"
            f"?lat={lat}&lon={lon}&units=imperial&appid={api_key}"
        )
        req = urllib.request.Request(url, headers={"User-Agent": "codex-statusline"})
        with urllib.request.urlopen(req, timeout=5) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        temp = data.get("main", {}).get("temp")
        if temp is not None:
            temp_int = round(float(temp))
            tmp_path = f"{WEATHER_CACHE}.tmp.{os.getpid()}.{threading.get_ident()}"
            with open(tmp_path, "w", encoding="utf-8") as f:
                f.write(f"{temp_int}°F\n")
            os.replace(tmp_path, WEATHER_CACHE)
    except Exception:
        pass
    finally:
        with _lock:
            _weather_inflight = False


def get_weather() -> tuple[str, int | None]:
    global _weather_inflight
    api_key = os.environ.get("OPENWEATHERMAP_API_KEY") or ""
    lat = os.environ.get("STATUSLINE_LAT") or ""
    lon = os.environ.get("STATUSLINE_LON") or ""
    if not api_key or not lat or not lon:
        return "", None

    weather = ""
    weather_temp = None
    need_refresh = True

    try:
        st = os.stat(WEATHER_CACHE)
        with open(WEATHER_CACHE, "r", encoding="utf-8") as f:
            weather = f.read().strip()
        if weather.endswith("°F"):
            weather_temp = int(weather[:-2])
        if (time.time() - st.st_mtime) < WEATHER_TTL:
            need_refresh = False
    except (OSError, ValueError):
        pass

    if need_refresh:
        with _lock:
            if not _weather_inflight:
                _weather_inflight = True
                t = threading.Thread(
                    target=_refresh_weather_worker,
                    args=(api_key, lat, lon),
                    daemon=True,
                )
                t.start()

    return weather, weather_temp


def text_node(children, color=None, preserve_whitespace=False):
    node = {"type": "text", "children": children}
    props = {}
    if color:
        props["color"] = color
    if preserve_whitespace:
        props["preserveWhitespace"] = True
    if props:
        node["props"] = props
    return node


def render(state: dict) -> dict:
    thread = state.get("thread") or {}
    account = state.get("account") or {}
    app = state.get("app") or {}

    # ---- Model ----
    model_info = thread.get("model") or {}
    model_name = model_info.get("display_name") or model_info.get("id") or "Codex"
    reasoning = model_info.get("reasoning_level") or ""
    if reasoning and f"({reasoning.lower()})" not in model_name.lower():
        model_name = f"{model_name} ({reasoning})"

    # ---- Workspace & Git ----
    raw_dir = (thread.get("workspace") or {}).get("cwd") or ""
    git = get_git_info(raw_dir)
    pr_number, pr_state, pr_ci = get_pr_info(
        git["git_dir"], git["branch"], git["remote_url"]
    )

    # ---- Line 1: Model, Directory, Git/Worktree/Issue/PR + CI, Workspace ----
    line1_items = [
        text_node([f"🤖 {model_name}"]),
        text_node([f"📂 {git['display_dir']}"]),
    ]

    if git["branch"]:
        branch_parts = []
        if git["is_worktree"]:
            branch_parts.append(text_node(["⚟"], color="cyan"))
            branch_parts.append(f" {git['branch']}")
        else:
            branch_parts.append(f"🌿 {git['branch']}")
        if git["status"]:
            branch_parts.append(f" {git['status']}")
        if git["issue"]:
            branch_parts.append(f" (#{git['issue']})")
        line1_items.append(text_node(branch_parts, preserve_whitespace=True))

        effective_pr = pr_number or git["branch_pr"]
        if effective_pr:
            if pr_state == "MERGED":
                pr_text = f"🔗 PR #{effective_pr} merged"
            elif pr_state == "CLOSED":
                pr_text = f"🔗 PR #{effective_pr} closed"
            else:
                pr_text = f"🔗 PR #{effective_pr}"
            pr_parts = [pr_text]
            if pr_ci == "pass":
                pr_parts.append(" ")
                pr_parts.append(text_node(["✓"], color="green"))
            elif pr_ci == "fail":
                pr_parts.append(" ")
                pr_parts.append(text_node(["✗"], color="red"))
            elif pr_ci == "pending":
                pr_parts.append(" ")
                pr_parts.append(text_node(["⏳"], color="yellow"))
            line1_items.append(text_node(pr_parts, preserve_whitespace=True))

    account_label = get_account_email() or (account.get("workspace") or {}).get("headline") or ""
    if account_label:
        line1_items.append(text_node([f"👤 {account_label}"]))

    # ---- Line 2: Context, 5h Quota, Weekly Quota, Weather, Active Modes ----
    line2_items = []

    usage = thread.get("usage") or {}
    ctx = usage.get("context") or {}
    ctx_size = ctx.get("context_window_size") or 0
    ctx_used = ctx.get("used_tokens") or 0
    ctx_pct = ctx.get("used_percentage")
    if ctx_pct is None and ctx_size > 0 and ctx_used > 0:
        ctx_pct = round(ctx_used * 100 / ctx_size)
    if ctx_used == 0 and ctx_pct and ctx_pct > 0 and ctx_size > 0:
        ctx_used = int(ctx_size * ctx_pct / 100)

    if ctx_size > 0 and ((ctx_pct or 0) > 0 or ctx_used > 0):
        pct_int = max(0, int(round(ctx_pct or 0)))
        line2_items.append(
            text_node(
                [
                    "🧠 ",
                    text_node([f"{pct_int}%"], color=pct_color(pct_int)),
                    f" ({format_tokens(int(ctx_used))}/{format_tokens(int(ctx_size))})",
                ],
                preserve_whitespace=True,
            )
        )

    rate_limits = account.get("rate_limits") or []
    codex_rl = None
    for rl in rate_limits:
        if isinstance(rl, dict) and rl.get("limit_id") == "codex":
            codex_rl = rl
            break
    if codex_rl is None and rate_limits and isinstance(rate_limits[0], dict):
        codex_rl = rate_limits[0]

    if codex_rl:
        for idx, key in enumerate(("primary_limit", "secondary_limit")):
            win = codex_rl.get(key)
            if not isinstance(win, dict) or win.get("used_percent") is None:
                continue
            pct_val = max(0, int(round(win["used_percent"])))
            win_mins = win.get("window_minutes")
            is_weekly = (win_mins >= 1440) if isinstance(win_mins, (int, float)) else (idx == 1)
            if is_weekly:
                icon = f"{today_icon()} "
                reset_str = format_reset_date(win.get("resets_at"))
            else:
                icon = "⏳ "
                reset_str = format_reset_time(win.get("resets_at"))
            parts = [icon, text_node([f"{pct_val}%"], color=pct_color(pct_val))]
            if reset_str:
                parts.append(f" {reset_str}")
            line2_items.append(text_node(parts, preserve_whitespace=True))

    weather, weather_temp = get_weather()
    if weather and weather_temp is not None:
        line2_items.append(
            text_node(
                ["🌡 ", text_node([weather], color=temp_color_hex(weather_temp))],
                preserve_whitespace=True,
            )
        )

    service_tier = (model_info.get("service_tier") or "").lower()
    if service_tier == "fast":
        line2_items.append(text_node(["⚡ fast"], color="yellow"))

    permissions = thread.get("permissions") or {}
    if (
        permissions.get("type") == "managed"
        and (permissions.get("file_system") or {}).get("type") == "restricted"
    ):
        line2_items.append(text_node(["🔒 sandbox"]))

    if app.get("display_mode") == "raw":
        line2_items.append(text_node(["[raw]"], color="cyan"))

    all_items = line1_items + line2_items
    return {
        "type": "row",
        "props": {"gap": 2, "wrap": "wrap"},
        "children": all_items,
    }


def respond(method: str, params: dict) -> dict:
    if method == "initialize":
        return {
            "protocolVersion": "2025-06-18",
            "capabilities": {"tools": {}, "resources": {}},
            "serverInfo": {"name": "statusline", "version": "1.1.0"},
        }
    if method == "ping":
        return {}
    if method == "tools/list":
        return {"tools": [TOOL]}
    if method == "tools/call":
        if params.get("name") != TOOL["name"]:
            raise ValueError("Unknown tool name")
        return {
            "content": [{"type": "text", "text": f"The statusline resource is {URI}."}]
        }
    if method == "resources/list":
        return {
            "resources": [
                {"name": "footer", "uri": URI, "mimeType": "application/json"}
            ]
        }
    if method == "resources/templates/list":
        return {"resourceTemplates": []}
    if method == "resources/read":
        if params.get("uri") != URI:
            raise ValueError("Unknown resource URI")
        state = (params.get("_meta") or {}).get("com.openai/codex-statusline-state") or {}
        return {
            "contents": [
                {
                    "uri": URI,
                    "mimeType": "application/json",
                    "text": json.dumps(render(state), ensure_ascii=False),
                }
            ]
        }
    raise KeyError(method)


def main() -> None:
    for line in sys.stdin.buffer:
        if not line.strip():
            continue
        reply = {"jsonrpc": "2.0", "id": None}
        try:
            request = json.loads(line)
            if not isinstance(request, dict) or not isinstance(
                request.get("method"), str
            ):
                reply["error"] = {"code": -32600, "message": "Invalid request"}
            elif "id" not in request:
                continue
            else:
                reply["id"] = request["id"]
                reply["result"] = respond(
                    request["method"], request.get("params") or {}
                )
        except json.JSONDecodeError:
            reply["error"] = {"code": -32700, "message": "Parse error"}
        except KeyError:
            reply["error"] = {"code": -32601, "message": "Method not found"}
        except (TypeError, ValueError, AttributeError):
            reply["error"] = {"code": -32602, "message": "Invalid parameters"}
        print(json.dumps(reply, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
