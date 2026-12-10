#!/usr/bin/env bash
# Runs ledger (app/ledger.py with work/ledger.json) on 127.0.0.1. It reads its
# configuration and certificates once at start: after changing them, ./serve.sh restart.
#
#   ./serve.sh start | stop | restart | status
#
# PID and log in .run/; teardown.sh stops it.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="$HERE/.run"
cd "$HERE"

alive() { [ -f "$RUN/ledger.pid" ] && kill -0 "$(cat "$RUN/ledger.pid")" 2>/dev/null; }

case "${1:-}" in
    start)
        command -v python3 >/dev/null || { echo "python3 is not installed" >&2; exit 2; }
        mkdir -p "$RUN"
        if alive; then echo "  ledger: already running (pid $(cat "$RUN/ledger.pid"))"; exit 0; fi
        if command -v setsid >/dev/null 2>&1; then
            setsid python3 app/ledger.py work/ledger.json </dev/null >"$RUN/ledger.log" 2>&1 &
        else
            nohup python3 app/ledger.py work/ledger.json </dev/null >"$RUN/ledger.log" 2>&1 &
        fi
        echo $! >"$RUN/ledger.pid"
        sleep 1
        if alive; then
            echo "  $(head -1 "$RUN/ledger.log")"
        else
            echo "  ledger FAILED to start; .run/ledger.log says:"; sed 's/^/      /' "$RUN/ledger.log" | tail -5
            rm -f "$RUN/ledger.pid"; exit 1
        fi ;;
    stop)
        alive && kill "$(cat "$RUN/ledger.pid")" 2>/dev/null
        rm -f "$RUN/ledger.pid"
        # one started by this script whose pid file was lost
        pkill -f '^python3 app/ledger.py work/ledger.json$' 2>/dev/null || true
        echo "  ledger stopped" ;;
    restart) "$0" stop >/dev/null; sleep 0.5; exec "$0" start ;;
    status) if alive; then echo "  ledger: running (pid $(cat "$RUN/ledger.pid")), log in .run/ledger.log"; else echo "  ledger: not running"; fi ;;
    *) echo "usage: $0 start|stop|restart|status" >&2; exit 2 ;;
esac
