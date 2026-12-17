#!/usr/bin/env bash
# Launch Vesktop with a separate per-mode data directory (settings, cookies and
# Discord session) when the active desktop mode isolates Vesktop/all apps.
#
# Usage:
#   vesktop-mode.sh [ARGS ...]
#   vesktop-mode.sh --exec /path/to/vesktop [ARGS ...]
#
# Isolated data lives in:
#   ~/.local/share/redOpinion_IlogicalImpulse/<profile-id>/isolated/vesktop/
set -euo pipefail

PROFILES_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/illogical-impulse/profiles.json"
DATA_ROOT="${XDG_DATA_HOME:-$HOME/.local/share}/redOpinion_IlogicalImpulse"

vesktop_binary=""
vesktop_args=()

if [[ "${1:-}" == "--exec" ]]; then
    shift
    vesktop_binary="${1:-}"
    if [[ -z "$vesktop_binary" ]]; then
        echo "vesktop-mode: --exec requires a Vesktop path" >&2
        exit 2
    fi
    shift
    vesktop_args=("$@")
else
    vesktop_args=("$@")
    if command -v vesktop >/dev/null 2>&1; then
        vesktop_binary="$(command -v vesktop)"
    elif [[ -x /usr/bin/vesktop ]]; then
        vesktop_binary="/usr/bin/vesktop"
    elif [[ -x /opt/vesktop/vesktop ]]; then
        vesktop_binary="/opt/vesktop/vesktop"
    fi
fi

if [[ -z "$vesktop_binary" ]]; then
    echo "vesktop-mode: Vesktop was not found" >&2
    exit 1
fi

profile_id="-"
isolated="false"
if [[ -f "$PROFILES_FILE" ]] && command -v python3 >/dev/null 2>&1; then
    result="$(python3 - "$PROFILES_FILE" "vesktop" <<'PY'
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
        should_isolate = "all" in targets or target in targets
    print(active or "-", "true" if should_isolate else "false")
except Exception:
    print("- false")
PY
)"
    read -r profile_id isolated <<<"$result"
fi

if [[ "$isolated" != "true" || "$profile_id" == "-" || -z "$profile_id" ]]; then
    exec "$vesktop_binary" "${vesktop_args[@]}"
fi

session_dir="$DATA_ROOT/$profile_id/isolated/vesktop"
mkdir -p "$session_dir"

# Vesktop reads its data directory from VENCORD_USER_DATA_DIR; the Electron
# --user-data-dir switch also gives this instance its own single-instance lock
# so the normal and isolated Vesktop windows can run simultaneously.
exec env VENCORD_USER_DATA_DIR="$session_dir" \
    "$vesktop_binary" \
    "--user-data-dir=$session_dir" \
    "${vesktop_args[@]}"
