#!/bin/bash
# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title DroidLink Launch Phone App in Mirror
# @raycast.mode silent
#
# Optional parameters:
# @raycast.icon 🪞
# @raycast.packageName DroidLink
# @raycast.argument1 { "type": "text", "placeholder": "Android package (e.g. com.whatsapp)", "optional": true }
# @raycast.author Vaibhav Tripathi

set -euo pipefail
CLI="$(command -v droidlink-cli || echo "/Applications/DroidLink.app/Contents/Helpers/droidlink-cli")"
if [ -n "${1:-}" ]; then
    exec "$CLI" mirror --app "$1"
else
    exec "$CLI" mirror
fi
