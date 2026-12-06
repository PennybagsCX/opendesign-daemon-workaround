#!/usr/bin/env bash
# opendesign-supervisor.sh — control the standalone OpenDesign daemon sidecar
# that this workaround runs in ELECTRON_RUN_AS_NODE mode on a fixed port.
#
# Why: the packaged OpenDesign app can fail to start in GUI contexts
# (see nexu-io/open-design #8812 / #9261) while its Node daemon works fine.
# This keeps the daemon alive so MCP/CLI clients keep working.
#
# The launch environment (OD_DATA_DIR, OD_RESOURCE_ROOT, payload version) is owned
# by opendesign-launch.sh — see the header of that file. Do not start the daemon
# here with a hand-rolled env, or the two defects it fixes come straight back:
# data inside the versioned payload, and vela/AMR 503.
#
# Usage: opendesign-supervisor.sh {start|stop|status|restart|datadir}
# Env overrides: OD_DAEMON_PORT (default 7456)
set -u

PORT="${OD_DAEMON_PORT:-7456}"
NS="$HOME/Library/Application Support/Open Design/launcher/channels/stable/namespaces/release-stable"
LOG="${OD_DAEMON_LOG:-$HOME/Library/Logs/opendesign-daemon.log}"
LAUNCHER="$HOME/.local/share/opendesign-workaround/launch.sh"
[ -x "$LAUNCHER" ] || LAUNCHER="$(cd "$(dirname "$0")" && pwd)/opendesign-launch.sh"

alive()       { curl -s --max-time 2 -o /dev/null "http://127.0.0.1:$PORT/"; }
daemon_pids() { lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | sort -u; }

start() {
  if alive; then
    echo "daemon already alive on 127.0.0.1:$PORT (pids: $(daemon_pids | tr '\n' ' '))"
    return 0
  fi
  [ -x "$LAUNCHER" ] || { echo "error: launcher not executable: $LAUNCHER"; exit 1; }
  nohup "$LAUNCHER" >> "$LOG" 2>&1 &
  local pid=$! i
  for i in $(seq 1 30); do
    if alive; then
      echo "daemon up: pid $pid on 127.0.0.1:$PORT (log: $LOG)"
      return 0
    fi
    sleep 1
  done
  echo "error: daemon not ready after 30s — check $LOG"
  exit 1
}

stop() {
  local pids
  pids=$(daemon_pids)
  if [ -z "$pids" ]; then
    echo "no daemon listening on $PORT"
  else
    echo "$pids" | xargs kill 2>/dev/null
    echo "stopped daemon pids: $(echo "$pids" | tr '\n' ' ')"
  fi
}

status() {
  if alive; then
    echo "alive on 127.0.0.1:$PORT (pids: $(daemon_pids | tr '\n' ' '))"
    curl -s "http://127.0.0.1:$PORT/api/daemon/status" \
      | /usr/bin/python3 -c "import json,sys;d=json.load(sys.stdin);print('  version',d.get('version'));print('  dataDir',d.get('dataDir'))" 2>/dev/null
    curl -s -o /dev/null -w "  vela status http=%{http_code}\n" "http://127.0.0.1:$PORT/api/integrations/vela/status"
  else
    echo "down"
    exit 1
  fi
}

case "${1:-status}" in
  start)   start ;;
  stop)    stop ;;
  status)  status ;;
  restart) stop; sleep 1; start ;;
  datadir) echo "$NS/data" ;;
  *) echo "usage: $0 {start|stop|status|restart|datadir}"; exit 1 ;;
esac
