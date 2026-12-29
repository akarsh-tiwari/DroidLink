#!/bin/bash
# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title DroidLink Status
# @raycast.mode compact
#
# Optional parameters:
# @raycast.icon 📱
# @raycast.packageName DroidLink
# @raycast.author Vaibhav Tripathi

set -euo pipefail
CLI="$(command -v droidlink-cli || echo "/Applications/DroidLink.app/Contents/Helpers/droidlink-cli")"
exec "$CLI" status
