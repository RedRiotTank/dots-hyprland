#!/usr/bin/env bash
# Launch a browser, using a separate browser profile when the active desktop
# mode has the "isolated" flag enabled. Otherwise, behave like a normal launch.
#
# Usage:
#   browser-mode.sh [URL ...]
#   browser-mode.sh --exec /path/to/browser [ARGS ...]
#
# The "isolated" profile data lives inside the desktop mode's resource folder:
#   ~/.local/share/redOpinion_IlogicalImpulse/<profile-id>/isolated/browser/
set -euo pipefail

PROFILES_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/illogical-impulse/profiles.json"
DATA_ROOT="${XDG_DATA_HOME:-$HOME/.local/share}/redOpinion_IlogicalImpulse"

browser_binary=""
browser_args=()

if [[ "${1:-}" == "--exec" ]]; then
    shift
    browser_binary="${1:-}"
    if [[ -z "$browser_binary" ]]; then
        echo "browser-mode: --exec requires a browser path" >&2
        exit 2
    fi
    shift
    browser_args=("$@")
else
    browser_args=("$@")
    for candidate in google-chrome-stable zen-browser firefox brave chromium microsoft-edge-stable opera librewolf; do
        if command -v "$candidate" >/dev/null 2>&1; then
            browser_binary="$(command -v "$candidate")"
            break
        fi
    done
fi

if [[ -z "$browser_binary" ]]; then
    echo "browser-mode: no supported browser found" >&2
    exit 1
fi

if [[ ! -x "$browser_binary" ]]; then
    resolved="$(command -v "$browser_binary" 2>/dev/null || true)"
    if [[ -n "$resolved" ]]; then
        browser_binary="$resolved"
    fi
fi

profile_id="-"
isolated="false"
if [[ -f "$PROFILES_FILE" ]] && command -v python3 >/dev/null 2>&1; then
    pair="$(python3 - "$PROFILES_FILE" <<'PY'
import json
import sys

try:
    with open(sys.argv[1], "r", encoding="utf-8") as handle:
        data = json.load(handle)
    active = str(data.get("active") or "")
    profile = data.get("profiles", {}).get(active, {})
    print(active or "-", "true" if profile.get("isolated") else "false")
except Exception:
    print("- false")
PY
)"
    read -r profile_id isolated <<<"$pair"
fi

# Regular profiles (and the missing-profile case) use the normal browser
# instance and the user's usual cookies/logins.
if [[ "$isolated" != "true" || "$profile_id" == "-" || -z "$profile_id" ]]; then
    exec "$browser_binary" "${browser_args[@]}"
fi

binary_name="$(basename "$browser_binary")"
case "$binary_name" in
    google-chrome*|chrome*|chromium*|brave*|microsoft-edge*|msedge*|opera*|vivaldi*)
        family="chromium"
        ;;
    *)
        family="firefox"
        ;;
esac

slug="$(printf '%s' "$binary_name" | tr -c 'A-Za-z0-9._-' '-')"
session_dir="$DATA_ROOT/$profile_id/isolated/browser/$slug"
mkdir -p "$session_dir"

if [[ "$family" == "chromium" ]]; then
    exec "$browser_binary" \
        "--user-data-dir=$session_dir" \
        --no-first-run \
        --no-default-browser-check \
        "${browser_args[@]}"
fi

# Firefox-family browsers (Zen, Firefox, LibreWolf...) accept --profile.
# If an instance for this isolated profile is already running, let it handle
# the request; otherwise start a fresh instance so it cannot attach to the
# normal profile's running instance.
if pgrep -f -- "--profile ${session_dir}" >/dev/null 2>&1; then
    exec "$browser_binary" --profile "$session_dir" "${browser_args[@]}"
else
    exec "$browser_binary" --new-instance --no-remote --profile "$session_dir" "${browser_args[@]}"
fi
