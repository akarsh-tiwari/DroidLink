#!/bin/bash
# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title DroidLink Search Contacts
# @raycast.mode fullOutput
#
# Optional parameters:
# @raycast.icon ☎️
# @raycast.packageName DroidLink
# @raycast.argument1 { "type": "text", "placeholder": "Name or number" }
# @raycast.author Vaibhav Tripathi

set -euo pipefail
CLI="$(command -v droidlink-cli || echo "/Applications/DroidLink.app/Contents/Helpers/droidlink-cli")"
exec "$CLI" contacts "$1"
