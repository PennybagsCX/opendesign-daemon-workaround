#!/usr/bin/env bash
# opendesign-launch.sh — the ONE place the workaround daemon's launch environment
# is defined. Installed by install.sh to
#   ~/.local/share/opendesign-workaround/launch.sh
# and exec'd by the launchd agent (com.opendesign-workaround.daemon).
#
# Why this file exists (do not fold it back into the plist):
#
# The packaged OpenDesign launcher normally spawns the daemon with three managed
# env vars (createPackagedDaemonManagedPathEnv in packaged-main.mjs):
#
#   OD_DATA_DIR      = <namespaceBaseRoot>/<namespace>/data
#   OD_RESOURCE_ROOT = <Open Design.app>/Contents/Resources/open-design
#   OD_INSTALLATION_DIR = <namespaceBaseRoot>/..
#
# Any out-of-launcher start (this workaround included) inherits NONE of them, and
# that produces two failures that look like product bugs:
#
#  1. DATA LOSS ON UPGRADE. Without OD_DATA_DIR the daemon falls back to
#     <app>/Contents/Resources/app/prebundled/.od — i.e. projects/, runs/,
#     app.sqlite live INSIDE the versioned payload. Install a new version and the
#     daemon boots an empty workspace; the old data stays orphaned in the old
#     version dir.
#
#  2. VELA "NOT ON PATH" -> 503 amr-runtime-unavailable. Without OD_RESOURCE_ROOT
#     the daemon's packagedBuiltInExecutable() cannot find the bundled agent
#     runtimes at <resourceRoot>/bin, so agent def "amr" reports bin "vela"
#     not-on-path even though Contents/Resources/open-design/bin/vela ships with
#     the app. Cloud login, wallet, message-center and cloud runs then 503.
#
# Version rule: ONE payload version for helper + CLI + resource root, resolved
# from the versions/current symlink (the launcher's pointer to the live payload).
# Mixing "current" (helper) with "newest installed" (CLI) can pair a mismatched
# helper/CLI and makes OD_RESOURCE_ROOT fail its under-the-app-resources check.
#
# OD_INSTALLATION_DIR is intentionally NOT exported: the daemon then keeps
# installation.json (installationId) inside OD_DATA_DIR, where it belongs.
set -u

PORT="${OD_DAEMON_PORT:-7456}"
NS="$HOME/Library/Application Support/Open Design/launcher/channels/stable/namespaces/release-stable"

VER=""
CUR="$(/usr/bin/readlink "$NS/versions/current" 2>/dev/null)"
[ -n "$CUR" ] && VER="${CUR##*/}"
if [ -z "$VER" ] || [ ! -d "$NS/versions/$VER" ]; then
  VER=$(ls "$NS/versions" 2>/dev/null | sort -V | tail -1)
fi
[ -n "$VER" ] || { echo "opendesign-launch: no installed versions under $NS/versions" >&2; exit 1; }

APP="$NS/versions/$VER/payload/Open Design.app"
HELPER="$APP/Contents/Frameworks/Open Design Helper.app/Contents/MacOS/Open Design Helper"
CLI="$APP/Contents/Resources/app/prebundled/daemon/daemon-cli.mjs"
RES="$APP/Contents/Resources/open-design"

[ -x "$HELPER" ] || { echo "opendesign-launch: helper not executable: $HELPER" >&2; exit 1; }
[ -f "$CLI" ]    || { echo "opendesign-launch: daemon CLI missing: $CLI" >&2; exit 1; }
[ -d "$RES" ]    || { echo "opendesign-launch: resource root missing: $RES" >&2; exit 1; }
if [ ! -x "$RES/bin/vela" ]; then
  echo "opendesign-launch: warning: no bundled vela at $RES/bin/vela (AMR/cloud runs will 503)" >&2
fi

mkdir -p "$NS/data" || { echo "opendesign-launch: cannot create $NS/data" >&2; exit 1; }

export ELECTRON_RUN_AS_NODE=1
export OD_DATA_DIR="$NS/data"
export OD_RESOURCE_ROOT="$RES"
export OD_APP_VERSION="$VER"

echo "opendesign-launch: version=$VER dataDir=$OD_DATA_DIR resourceRoot=$OD_RESOURCE_ROOT"
exec "$HELPER" "$CLI" --no-open --host 127.0.0.1 --port "$PORT"
