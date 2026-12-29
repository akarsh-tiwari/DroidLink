#!/bin/bash
# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title DroidLink Quick Action
# @raycast.mode compact
#
# Optional parameters:
# @raycast.icon ⚡
# @raycast.packageName DroidLink
# @raycast.argument1 { "type": "dropdown", "placeholder": "Action", "data": [{"title": "Ring Phone", "value": "ring_phone"}, {"title": "Send Clipboard", "value": "send_clipboard"}, {"title": "Lock Mac", "value": "lock_mac"}, {"title": "Scan Document", "value": "scan_document"}, {"title": "Toggle Privacy Blackout", "value": "toggle_blackout"}, {"title": "Toggle Hotspot", "value": "toggle_hotspot"}] }
# @raycast.author Vaibhav Tripathi

set -euo pipefail
CLI="$(command -v droidlink-cli || echo "/Applications/DroidLink.app/Contents/Helpers/droidlink-cli")"
exec "$CLI" action "$1"
