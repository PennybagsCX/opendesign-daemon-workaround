# opendesign-daemon-workaround

![banner](banner.png)

Keep the OpenDesign daemon sidecar alive on a fixed port so MCP / CLI clients
keep working — even when the OpenDesign desktop app itself cannot start.

This is an **interim, community workaround** for the startup failures tracked
upstream in [nexu-io/open-design#8812](https://github.com/nexu-io/open-design/issues/8812)
and [#9261](https://github.com/nexu-io/open-design/issues/9261). It is not
affiliated with or endorsed by the OpenDesign project. When upstream ships a
fix, remove this and go back to the normal app.

## The failure modes (why this exists)

On macOS (observed on macOS 27.2, OpenDesign 0.26.1 → 0.27.3, launcher `channels/stable`):

1. **launchd LaunchAgent cold start** — the app dies with a controlled exit 1:
   `sandbox_extension_issue_file_to_process failed … (Operation not permitted)`
   for the launcher payload, the daemon sidecar's unix socket is never created,
   and `waitForBootstrappedSidecarReady` gives up. With `KeepAlive=false` the
   app then stays down until the next login.
2. **Interactive launch** — `open -a "Open Design"` returns 0, the launcher
   stamps its run, but the UI shuts down cleanly within ~10 s (exit 0) while
   the run's daemon API port never serves.

Both are **Electron-initialization failures**. The Node daemon underneath
(`daemon-cli.mjs` / `daemon-sidecar.mjs`) is unaffected: run in
`ELECTRON_RUN_AS_NODE` mode it binds and serves HTTP normally, with no sandbox
extension, no GPU process, and no helper-app resolution.

## How this workaround works

A launchd agent runs `opendesign-launch.sh`, which resolves ONE installed payload
version from the `versions/current` symlink and starts that payload's daemon in
pure-Node mode:

```
ELECTRON_RUN_AS_NODE=1 OD_DATA_DIR=<ns>/data OD_RESOURCE_ROOT=<app>/Contents/Resources/open-design \
  "Open Design Helper" daemon-cli.mjs --no-open --host 127.0.0.1 --port 7456
```

- `RunAtLoad` + `KeepAlive` → survives reboots and restarts on crashes.
- Fixed port → MCP clients can bind to it (or discover it by process scan).
- The desktop UI is **not** started and **not** fixed — this is an MCP-only
  interim path until [#8812](https://github.com/nexu-io/open-design/issues/8812)
  is resolved upstream.

## Two env vars you must not drop (data loss + AMR 503)

The packaged launcher normally injects three managed variables when it spawns the
daemon (`createPackagedDaemonManagedPathEnv` in `packaged-main.mjs`). Any
out-of-launcher start — this workaround included — inherits none of them, and that
causes two failures that look like product bugs:

### 1. `OD_DATA_DIR` — otherwise every upgrade wipes your workspace

Without it the daemon falls back to `<app>/Contents/Resources/app/prebundled/.od`,
i.e. `projects/`, `runs/`, `app.sqlite` and `memory/` live **inside the versioned
payload**. Install a new OpenDesign version and the daemon boots an empty
workspace; the old data is orphaned in the old version directory. This is not
hypothetical — it was reproduced here: version 0.27.3 shipped with no `.od` at all,
so switching `versions/current` to it produced an empty workspace until the data
dir was pinned.

Pin it to the launcher's own namespace data root:

```
<ns>/data          # <ns> = ~/Library/Application Support/Open Design/launcher/channels/stable/namespaces/release-stable
```

Use exactly that path, not an arbitrary folder: it is namespace-scoped, so when
the launcher runs again later (`resolvePackagedDataRoot`) it resolves the *same*
directory instead of `$OD_DATA_DIR/namespaces/<ns>/data`. `install.sh` migrates
existing in-payload data there once, checksum-verified, and freezes the source as
`.od.pre-migration-<date>`.

### 2. `OD_RESOURCE_ROOT` — otherwise Vela/AMR is "not on PATH" and cloud 503s

The packaged app already ships the AMR runtime:
`<app>/Contents/Resources/open-design/bin/vela` (plus its `libexec/opencode`
companion). The daemon only looks there when `OD_RESOURCE_ROOT` points at
`<app>/Contents/Resources/open-design`; without it `packagedBuiltInExecutable()`
returns null for agent `amr`, the agent reports `bin: vela` "not-on-path", and
`/api/integrations/vela/status`, cloud login, wallet, message-center and cloud runs
all answer `503 amr-runtime-unavailable`.

So: **do not install vela from npm or the internet** — point the daemon at the
copy that ships with app. (`npm i -g @powerformer/vela-cli` also provides `vela`,
but bundling your own binary into a workaround that is supposed to change nothing
outside the app is a worse trade, and version skew with the packaged app is real.)

`OD_INSTALLATION_DIR` is deliberately left unset so the daemon keeps its
`installation.json` / `installationId` inside `OD_DATA_DIR`.

### Version rule

One version for helper + CLI + resource root, from `versions/current` (falling
back to the newest installed). Pinning the helper from `current` while taking the
CLI from the newest install can pair a mismatched helper/CLI and makes
`OD_RESOURCE_ROOT` fail its "must be under the app resources path" check.

## Requirements

- macOS with the OpenDesign launcher layout
  (`~/Library/Application Support/Open Design/launcher/channels/stable/…`)
  and at least one installed payload version.
- `bash`, `curl`, `lsof`, `rsync`, `sqlite3` (all stock macOS).

## Install

```bash
git clone https://github.com/PennybagsCX/opendesign-daemon-workaround.git
cd opendesign-daemon-workaround
./install.sh --dry-run        # preview the plan, touches nothing
./install.sh                  # migrate data if needed, install + load the agent
```

`install.sh` stops any daemon already holding the port before it touches sqlite,
migrates legacy in-payload `.od` (unless `--no-migrate`), installs the launcher to
`~/.local/share/opendesign-workaround/launch.sh`, generates the launchd agent and
prints a preflight: resolved version, `dataDir` (and whether it still points
inside a payload), and the Vela status HTTP code.

If the stock desktop app keeps failing at every login and you want it to stop
trying (its `LaunchAgent` uses `KeepAlive=false`, so each failure leaves it
down anyway):

```bash
./install.sh --disable-broken-agent
```

## Start / stop / status

```bash
./opendesign-supervisor.sh status     # version, dataDir, vela status + pids
./opendesign-supervisor.sh restart
./opendesign-supervisor.sh stop
./opendesign-supervisor.sh datadir    # prints the pinned data dir
```

The launchd agent owns the daemon in normal operation (auto-start at login,
auto-restart on crash); the supervisor is for manual control and works with it
(both target the same fixed port, default `7456`, override with
`OD_DAEMON_PORT`).

## Verify both fixes

```bash
curl -s localhost:7456/api/daemon/status | python3 -m json.tool
#   "dataDir" must NOT contain "/versions/"   -> B1 fixed
curl -s -o /dev/null -w '%{http_code}\n' localhost:7456/api/integrations/vela/status
#   200, not 503                              -> B2 fixed
curl -s 'localhost:7456/api/agents?includeUnavailable=1' \
  | python3 -c "import json,sys;print([a['available'] for a in json.load(sys.stdin)['agents'] if a['id']=='amr'])"
#   [True]
```

Upgrade safety check (what a version switch looks like when it is fixed): flip
`versions/current` to another installed version, restart, and confirm
`dataDir` is unchanged, `od project list` still returns your projects, and
`od daemon db verify --json` says `ok: true`.

An AMR run with a funded account should then start; with a free/zero-balance
account it still runs, and fails with
`failureCategory: insufficient_balance` (`failureAction: recharge`) instead of
`503 amr-runtime-unavailable`. That difference is the proof the runtime resolved.

## Uninstall / restore

```bash
./uninstall.sh                            # stop + remove the workaround agent
./uninstall.sh --reenable-stock-agent     # also re-enable the stock LaunchAgent
```

Restoring the stock desktop agent manually:

```bash
launchctl enable gui/$(id -u)/ai.open-design.desktop.stable
launchctl load ~/Library/LaunchAgents/ai.open-design.desktop.stable.plist
```

Your data stays in `<ns>/data` after uninstall (that is the point); the stock app
will use the same directory once it starts, because it computes it from the same
namespace.

## Notes and caveats

- `GET /` on the daemon returns an HTML error page — the API lives on specific
  routes; use your MCP bridge or the documented daemon API instead.
- This runs a third-party app's bundled daemon outside its supported launch
  path. It changes nothing inside the app payload, and `uninstall.sh` removes
  everything it added.
- Verified against OpenDesign 0.27.2 and 0.27.3 on macOS 27.2 (Dec 2026), twice
  round-tripped through a `versions/current` switch with the same data dir.
- If upstream changes the launcher layout (`channels/stable/namespaces/release-stable`),
  `install.sh` will tell you it cannot find the payload.

## License

MIT — see [LICENSE](LICENSE).

---

Maintained by [@PennybagsCX](https://github.com/PennybagsCX). If this helped
you, a 👍 on
[#8812](https://github.com/nexu-io/open-design/issues/8812) helps the upstream
fix land faster.
