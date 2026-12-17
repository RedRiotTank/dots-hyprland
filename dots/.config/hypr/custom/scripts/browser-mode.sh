#!/usr/bin/env bash
# Launch a browser, using a separate browser profile when the active desktop
# mode enables isolation for this browser (or for all apps).
#
# Usage:
#   browser-mode.sh [URL ...]
#   browser-mode.sh --exec /path/to/browser [ARGS ...]
#
# The isolated browser data lives inside the desktop mode's resource folder:
#   ~/.local/share/redOpinion_IlogicalImpulse/<profile-id>/isolated/browser/<browser>/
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
    for candidate in google-chrome-stable zen-browser firefox brave-browser brave chromium microsoft-edge-stable opera librewolf vivaldi-stable floorp; do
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

binary_name="$(basename "$browser_binary")"
slug=""
family=""

case "$binary_name" in
    zen-bin|zen-browser|zen)
        slug="zen"; family="firefox" ;;
    firefox|firefox-bin)
        slug="firefox"; family="firefox" ;;
    librewolf|librewolf-bin)
        slug="librewolf"; family="firefox" ;;
    floorp|floorp-bin)
        slug="floorp"; family="firefox" ;;
    waterfox*)
        slug="waterfox"; family="firefox" ;;
    google-chrome*|chrome)
        slug="chrome"; family="chromium" ;;
    chromium*)
        slug="chromium"; family="chromium" ;;
    brave*)
        slug="brave"; family="chromium" ;;
    microsoft-edge*|msedge*)
        slug="edge"; family="chromium" ;;
    opera*)
        slug="opera"; family="chromium" ;;
    vivaldi*)
        slug="vivaldi"; family="chromium" ;;
    *)
        case "$binary_name" in
            *chrom*|*chrome*|*edge*|*brave*|*opera*|*vivaldi*) family="chromium" ;;
            *) family="firefox" ;;
        esac
        slug="$(printf '%s' "$binary_name" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9._-' '-')"
        ;;
esac

profile_id="-"
isolated="false"
if [[ -f "$PROFILES_FILE" ]] && command -v python3 >/dev/null 2>&1; then
    result="$(python3 - "$PROFILES_FILE" "browser:$slug" <<'PY'
import json
import sys

try:
    with open(sys.argv[1], "r", encoding="utf-8") as handle:
        data = json.load(handle)
    active = str(data.get("active") or "")
    profile = data.get("profiles", {}).get(active, {})
    target = sys.argv[2]
    should_isolate = bool(profile.get("isolated", False))
    if should_isolate and not profile.get("isolateAll", True):
        raw_targets = profile.get("isolatedTargets")
        if raw_targets is None:
            targets = ["browsers", "vesktop"]
        elif isinstance(raw_targets, list):
            targets = [str(item).strip() for item in raw_targets if str(item).strip()]
        else:
            targets = ["browsers", "vesktop"]
        should_isolate = (
            "all" in targets
            or target in targets
            or (target.startswith("browser:") and "browsers" in targets)
        )
    print(active or "-", "true" if should_isolate else "false")
except Exception:
    print("- false")
PY
)"
    read -r profile_id isolated <<<"$result"
fi

# Regular profiles (and the missing-profile case) use the normal browser
# instance and the user's usual cookies/logins.
if [[ "$isolated" != "true" || "$profile_id" == "-" || -z "$profile_id" ]]; then
    exec "$browser_binary" "${browser_args[@]}"
fi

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
