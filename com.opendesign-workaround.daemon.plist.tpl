<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- Template: install.sh replaces __LAUNCHER__ with the absolute path of the
     installed launcher (…/opendesign-workaround/launch.sh) and writes the result
     to ~/Library/LaunchAgents/. The launcher — not this plist — owns the daemon's
     environment (OD_DATA_DIR, OD_RESOURCE_ROOT, version resolution); see the
     comments in opendesign-launch.sh for why. -->
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.opendesign-workaround.daemon</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>__LAUNCHER__</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>ELECTRON_RUN_AS_NODE</key>
        <string>1</string>
        <key>PATH</key>
        <string>/usr/bin:/bin:/usr/sbin:/sbin</string>
        <key>OD_DAEMON_PORT</key>
        <string>__PORT__</string>
    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>30</integer>
    <key>StandardOutPath</key>
    <string>__HOME__/Library/Logs/opendesign-daemon-launchd.log</string>
    <key>StandardErrorPath</key>
    <string>__HOME__/Library/Logs/opendesign-daemon-launchd.log</string>
</dict>
</plist>
