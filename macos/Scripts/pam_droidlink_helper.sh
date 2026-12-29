#!/bin/bash
# Built with DroidLink by Vaibhav Tripathi.
#
# pam_droidlink_helper.sh — Safe opt-in macOS sudo approval helper for DroidLink v3.1.0 ([FEAT-8]).
#
# Sends the exact sudo command summary over the 0600 UID-verified local Unix socket
# (~/Library/Application Support/DroidLink/auth.sock) for 30-second Android fingerprint approval.
#
# SAFE FALLBACK GUARANTEE:
# - Never modifies /etc/pam.d/sudo automatically.
# - If DroidLink is offline, phone is away, user cancels, or 30s expires, falls back cleanly
#   to standard macOS `sudo` (Touch ID / login password) so you are NEVER locked out.
#
# Usage:
#   ./pam_droidlink_helper.sh <command> [args...]
#   # Optional shell alias: alias dsudo='/path/to/pam_droidlink_helper.sh'
#   # Or dry-run verify mode: ./pam_droidlink_helper.sh --verify-only "brew services restart"

set -euo pipefail

SOCK_PATH="${DROIDLINK_AUTH_SOCK:-$HOME/Library/Application Support/DroidLink/auth.sock}"
VERIFY_ONLY=0

if [ "${1:-}" = "--verify-only" ]; then
    VERIFY_ONLY=1
    shift
fi

if [ "$#" -eq 0 ]; then
    echo "Usage: $0 [--verify-only] <command> [args...]" >&2
    exit 2
fi

CMD_SUMMARY="sudo $*"

request_android_approval() {
    if [ ! -S "$SOCK_PATH" ] || [ ! -O "$SOCK_PATH" ]; then
        return 1
    fi
    local perm
    perm="$(stat -f '%Lp' "$SOCK_PATH" 2>/dev/null || echo "")"
    if [ "$perm" != "600" ]; then
        echo "DroidLink: refusing auth.sock with permissions $perm (expected 600)." >&2
        return 1
    fi

    python3 - "$SOCK_PATH" "$CMD_SUMMARY" <<'PYEOF'
import json
import os
import socket
import sys

sock_path = sys.argv[1]
cmd_summary = sys.argv[2][:220]

payload = {
    "kind": "sudo",
    "commandSummary": cmd_summary,
    "hostName": socket.gethostname(),
    "userName": os.environ.get("USER", ""),
}

s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(33.0)
try:
    s.connect(sock_path)
    s.sendall((json.dumps(payload) + "\n").encode("utf-8"))
    chunks = []
    while True:
        chunk = s.recv(4096)
        if not chunk:
            break
        chunks.append(chunk)
        if b"\n" in chunk:
            break
    raw = b"".join(chunks).split(b"\n", 1)[0]
    resp = json.loads(raw.decode("utf-8"))
    if resp.get("approved") is True:
        sys.exit(0)
    reason = resp.get("reason", "Denied")
    sys.stderr.write(f"DroidLink sudo approval not granted: {reason}\n")
    sys.exit(1)
except Exception as exc:
    sys.stderr.write(f"DroidLink sudo bridge unavailable ({exc}); falling back to standard sudo.\n")
    sys.exit(1)
finally:
    s.close()
PYEOF
}

if request_android_approval; then
    if [ "$VERIFY_ONLY" -eq 1 ]; then
        echo "DroidLink: Android biometric approval verified."
        exit 0
    fi
    # Invoke sudo cleanly; if an opt-in Keychain sudo credential exists, supply it via -S,
    # otherwise fall through to normal interactive sudo (Touch ID / password).
    if [ -n "${DROIDLINK_SUDO_KEYCHAIN_SERVICE:-}" ] && \
       SECRET="$(security find-generic-password -s "$DROIDLINK_SUDO_KEYCHAIN_SERVICE" -a "$USER" -w 2>/dev/null)"; then
        printf '%s\n' "$SECRET" | /usr/bin/sudo -S -p "" -- "$@"
        exit $?
    fi
    exec /usr/bin/sudo -- "$@"
else
    if [ "$VERIFY_ONLY" -eq 1 ]; then
        exit 1
    fi
    # Clean standard fallback — never locks the user out of sudo.
    exec /usr/bin/sudo -- "$@"
fi
