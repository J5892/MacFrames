#!/bin/bash
# What SteamVR's menu runs. A SteamOS update can bring newer libraries than the app was built with:
# then it's built again first.
cd "$(dirname "$0")" || exit 1
log=$HOME/.cache/macframes.log
[ "$(stat -c %s "$log" 2>/dev/null || echo 0)" -lt 1000000 ] || mv "$log" "$log.old"
exec >>"$log" 2>&1
echo "--- $(date '+%F %T') $*"
if [ ! -x macframes ] || ldd macframes | grep -q "not found"; then ./build.sh; fi
exec ./macframes "$@"
