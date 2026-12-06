#!/usr/bin/env bash
# install.sh — set up the OpenDesign daemon workaround (see README.md)
#
#   ./install.sh                install + start the launchd daemon agent
#   ./install.sh --dry-run      print the plan, touch nothing
#   ./install.sh --no-migrate   do NOT adopt legacy in-payload data (see below)
#   ./install.sh --disable-broken-agent
#                               ALSO disable the stock desktop LaunchAgent
#                               (ai.open-design.desktop.stable) if it keeps
#                               failing at login. Reversible: see uninstall.sh
#
# The daemon runs headless in ELECTRON_RUN_AS_NODE mode on 127.0.0.1:7456.
# It does NOT start or fix the OpenDesign UI.
#
# DATA MIGRATION: earlier versions of this workaround (and any hand-rolled launch)
# started the daemon without OD_DATA_DIR, so the daemon kept projects/, runs/ and
# app.sqlite inside the versioned payload at
#   <app>/Contents/Resources/app/prebundled/.od
# Installing a new OpenDesign version would then boot an empty workspace. This
# script now pins OD_DATA_DIR to the launcher's own namespace data root and, on
# first run, copies any legacy .od it finds there (checksum-verified, source left
# in place as .od.pre-migration-<date>). Skip with --no-migrate.
set -u

DRY_RUN=0
DISABLE_BROKEN=0
MIGRATE=1
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --no-migrate) MIGRATE=0 ;;
    --disable-broken-agent) DISABLE_BROKEN=1 ;;
    *) echo "unknown flag: $arg"; exit 1 ;;
  esac
done

LABEL="com.opendesign-workaround.daemon"
PORT="${OD_DAEMON_PORT:-7456}"
NS="$HOME/Library/Application Support/Open Design/launcher/channels/stable/namespaces/release-stable"
BASE="$NS/versions"
DATA_DIR="$NS/data"
AGENT_SRC="$(cd "$(dirname "$0")" && pwd)/com.opendesign-workaround.daemon.plist.tpl"
AGENT_DST="$HOME/Library/LaunchAgents/$LABEL.plist"
LAUNCH_SRC="$(cd "$(dirname "$0")" && pwd)/opendesign-launch.sh"
LAUNCH_DIR="$HOME/.local/share/opendesign-workaround"
LAUNCH_DST="$LAUNCH_DIR/launch.sh"
SUPERVISOR_SRC="$(cd "$(dirname "$0")" && pwd)/opendesign-supervisor.sh"

latest_app() { ls -d "$BASE"/[0-9]*/payload/Open\ Design.app 2>/dev/null | sort -V | tail -1; }

# Prefer the launcher's live pointer, exactly like opendesign-launch.sh does, so the
# preflight below describes the payload that will actually run.
APP="$BASE/current/payload/Open Design.app"
[ -d "$APP" ] || APP="$(latest_app)"
[ -n "$APP" ] || { echo "error: no Open Design payload found under $BASE"; exit 1; }
[ -x "$APP/Contents/Frameworks/Open Design Helper.app/Contents/MacOS/Open Design Helper" ] || {
  echo "error: Helper binary missing in the newest payload"; exit 1; }
[ -x "$APP/Contents/Resources/open-design/bin/vela" ] || {
  echo "warning: newest payload has no bundled vela at Contents/Resources/open-design/bin/vela;"
  echo "         AMR/cloud runs will still report 503 amr-runtime-unavailable."; }

LEGACY=""
for c in "$BASE"/[0-9]*/payload/Open\ Design.app/Contents/Resources/app/prebundled/.od; do
  [ -d "$c" ] && LEGACY="$c"
done

echo "plan:"
echo "  payload    : $APP"
echo "  agent      : $AGENT_DST (label $LABEL, port $PORT)"
echo "  launcher   : $LAUNCH_DST"
echo "  data dir   : $DATA_DIR   (OD_DATA_DIR — outside every payload)"
echo "  resources  : …/Open Design.app/Contents/Resources/open-design  (OD_RESOURCE_ROOT)"
echo "  supervisor : $SUPERVISOR_SRC"
if [ "$MIGRATE" -eq 1 ] && [ -n "$LEGACY" ] && [ ! -f "$DATA_DIR/app.sqlite" ]; then
  echo "  migrate    : copy legacy data from $LEGACY"
elif [ -n "$LEGACY" ]; then
  echo "  migrate    : skipped (data dir already populated, or --no-migrate)"
fi
[ "$DISABLE_BROKEN" -eq 1 ] && echo "  also       : disable LaunchAgent ai.open-design.desktop.stable"

if [ "$DRY_RUN" -eq 1 ]; then
  echo "dry-run: nothing was written or loaded."
  exit 0
fi

# 1) stop any daemon already holding the port before touching its data
if pgrep -f "daemon-cli.mjs --no-open" >/dev/null 2>&1 || lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t >/dev/null 2>&1; then
  echo "stopping the running daemon (data migration needs a quiescent sqlite)…"
  launchctl unload "$AGENT_DST" 2>/dev/null || true
  pkill -f "daemon-cli.mjs --no-open" 2>/dev/null || true
  sleep 2
fi

# 2) migrate legacy in-payload data ONCE, checksum-verified, source preserved
if [ "$MIGRATE" -eq 1 ] && [ -n "$LEGACY" ] && [ ! -f "$DATA_DIR/app.sqlite" ]; then
  echo "migrating legacy data: $LEGACY -> $DATA_DIR"
  mkdir -p "$DATA_DIR"
  # fold the WAL into the main db so the copy is self-contained
  sqlite3 "$LEGACY/app.sqlite" "PRAGMA wal_checkpoint(TRUNCATE);" >/dev/null 2>&1 || true
  rsync -a --exclude 'app.sqlite-shm' "$LEGACY/" "$DATA_DIR/" || { echo "error: rsync failed"; exit 1; }
  echo "checksums:"
  ( cd "$LEGACY" && find . -type f ! -name 'app.sqlite-shm' -print0 | sort -z | xargs -0 shasum -a 256 ) > /tmp/odw-src.sha
  ( cd "$DATA_DIR" && find . -type f ! -name 'app.sqlite-shm' -print0 | sort -z | xargs -0 shasum -a 256 ) > /tmp/odw-dst.sha
  diff -q /tmp/odw-src.sha /tmp/odw-dst.sha >/dev/null || { echo "error: migrated copy does not match source — aborting"; exit 1; }
  echo "  ok: $(wc -l < /tmp/odw-dst.sha | tr -d ' ') files byte-identical"
  sqlite3 "$DATA_DIR/app.sqlite" "PRAGMA integrity_check;" | grep -qx ok || { echo "error: sqlite integrity_check failed"; exit 1; }
  echo "  ok: sqlite integrity_check"
  mv "$LEGACY" "$LEGACY.pre-migration-$(date +%Y%m%d)" && echo "  legacy payload data frozen as .od.pre-migration-$(date +%Y%m%d)"
fi
mkdir -p "$DATA_DIR"

# 3) install the launcher (owns OD_DATA_DIR + OD_RESOURCE_ROOT) and the agent
mkdir -p "$LAUNCH_DIR" "$HOME/Library/Logs"
cp "$LAUNCH_SRC" "$LAUNCH_DST" && chmod 755 "$LAUNCH_DST" || { echo "error: cannot install launcher"; exit 1; }

LAUNCH_ESC=$(printf '%s' "$LAUNCH_DST" | sed 's/[&/\]/\\&/g')
sed "s|__HOME__|$HOME|g; s|__LAUNCHER__|$LAUNCH_ESC|g; s|__PORT__|$PORT|g" "$AGENT_SRC" > "$AGENT_DST"
chmod 644 "$AGENT_DST"
plutil -lint "$AGENT_DST" >/dev/null || { echo "error: generated plist failed lint"; exit 1; }

launchctl unload "$AGENT_DST" 2>/dev/null
launchctl load "$AGENT_DST"

sleep 8
if curl -s --max-time 3 -o /dev/null "http://127.0.0.1:$PORT/"; then
  echo "ok: daemon is listening on 127.0.0.1:$PORT"
  echo "preflight:"
  curl -s "http://127.0.0.1:$PORT/api/daemon/status" \
    | /usr/bin/python3 -c "import json,sys;d=json.load(sys.stdin);print('  version  ',d.get('version'));print('  dataDir  ',d.get('dataDir'));print('  inside a payload?','/versions/' in (d.get('dataDir') or ''))" 2>/dev/null
  curl -s -o /dev/null -w "  vela status http=%{http_code}\n" "http://127.0.0.1:$PORT/api/integrations/vela/status"
else
  echo "warning: daemon did not answer within 8s — check ~/Library/Logs/opendesign-daemon-launchd.log"
fi

if [ "$DISABLE_BROKEN" -eq 1 ]; then
  launchctl disable "gui/$(id -u)/ai.open-design.desktop.stable" 2>/dev/null
  launchctl bootout "gui/$(id -u)/ai.open-design.desktop.stable" 2>/dev/null
  echo "disabled the stock desktop LaunchAgent (re-enable later: see uninstall.sh)"
fi

echo
echo "next: $(dirname "$0")/opendesign-supervisor.sh status"
