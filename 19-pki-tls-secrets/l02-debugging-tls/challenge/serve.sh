#!/usr/bin/env bash
# Runs the l02 endpoints: one `openssl s_server` per service, on 127.0.0.1 only, each
# serving the files in work/endpoints/<service>/:
#
#   tls.crt   the certificate the server sends, leaf first, then any intermediates
#   tls.key   the leaf's private key
#
#   ./serve.sh start | stop | restart | status
#
# This plays the part of the real servers (think nginx or an ingress controller): it reads
# the files once at start, so after changing them run ./serve.sh restart. Process IDs and
# logs are in .run/; teardown.sh stops everything.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="$HERE/.run"
EP="$HERE/work/endpoints"
SERVICES="billing:19401 search:19402 reports:19403 ledger:19404 inventory:19405 payments:19406"

alive() { [ -f "$RUN/$1.pid" ] && kill -0 "$(cat "$RUN/$1.pid")" 2>/dev/null; }

start_one() {
    local name=$1 port=$2 d n
    d="$RUN/$name"
    if alive "$name"; then echo "  $name: already running (pid $(cat "$RUN/$name.pid"))"; return 0; fi
    rm -rf "$d"; mkdir -p "$d"
    if [ ! -s "$EP/$name/tls.crt" ] || [ ! -s "$EP/$name/tls.key" ]; then
        echo "  $name: work/endpoints/$name/tls.crt or tls.key is missing; not started"; return 1
    fi
    # first certificate = the leaf, the rest = the chain sent after it
    n=$(awk -v dir="$d" '
        /-----BEGIN CERTIFICATE-----/ { f = (n == 0) ? dir "/leaf.pem" : dir "/chain.pem"; n++; inside = 1 }
        inside { print >> f }
        /-----END CERTIFICATE-----/ { inside = 0; close(f) }
        END { print n + 0 }' "$EP/$name/tls.crt")
    if [ "$n" -lt 1 ]; then echo "  $name: no certificate in work/endpoints/$name/tls.crt; not started"; return 1; fi
    local args=(s_server -quiet -www -accept "127.0.0.1:$port" -cert "$d/leaf.pem" -key "$EP/$name/tls.key")
    [ -s "$d/chain.pem" ] && args+=(-cert_chain "$d/chain.pem")
    if command -v setsid >/dev/null 2>&1; then
        setsid openssl "${args[@]}" </dev/null >"$RUN/$name.log" 2>&1 &
    else
        nohup openssl "${args[@]}" </dev/null >"$RUN/$name.log" 2>&1 &
    fi
    echo $! >"$RUN/$name.pid"
    sleep 0.5
    if alive "$name"; then
        echo "  $name: listening on 127.0.0.1:$port"
    else
        echo "  $name: FAILED to start; .run/$name.log says:"; sed 's/^/      /' "$RUN/$name.log" | head -5
        rm -f "$RUN/$name.pid"
        return 1
    fi
}

stop_all() {
    local s name
    for s in $SERVICES; do
        name=${s%%:*}
        if alive "$name"; then kill "$(cat "$RUN/$name.pid")" 2>/dev/null; fi
        rm -f "$RUN/$name.pid"
    done
    # anything this script started that lost its pid file (same command line, our ports)
    pkill -f 'openssl s_server -quiet -www -accept 127.0.0.1:194' 2>/dev/null || true
}

case "${1:-}" in
    start)
        command -v openssl >/dev/null || { echo "openssl is not installed" >&2; exit 2; }
        mkdir -p "$RUN"; rc=0
        for s in $SERVICES; do start_one "${s%%:*}" "${s##*:}" || rc=1; done
        exit $rc ;;
    stop) stop_all; echo "  all endpoints stopped" ;;
    restart) stop_all; sleep 0.5; exec "$0" start ;;
    status)
        for s in $SERVICES; do
            name=${s%%:*}
            if alive "$name"; then echo "  $name: running on 127.0.0.1:${s##*:} (pid $(cat "$RUN/$name.pid"))"
            else echo "  $name: not running"; fi
        done ;;
    *) echo "usage: $0 start|stop|restart|status" >&2; exit 2 ;;
esac
