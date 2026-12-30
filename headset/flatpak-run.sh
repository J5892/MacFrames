#!/bin/sh
# What the Flatpak runs. It keeps a log: ~/.var/app/io.github.j5892.MacFrames/cache/macframes.log
log=$XDG_CACHE_HOME/macframes.log
if [ -z "$MACFRAMES_NO_LOG" ]; then
    [ "$(stat -c %s "$log" 2>/dev/null || echo 0)" -lt 1000000 ] || mv "$log" "$log.old"
    exec >>"$log" 2>&1
    echo "--- $(date '+%F %T') $*"
fi
exec /app/bin/macframes-app "$@"
