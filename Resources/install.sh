#!/bin/bash
# install.sh — installs/upgrades the rbear helper daemon. Run as root (the app
# runs it through the macOS administrator prompt). Idempotent.
set -u
PATH=/usr/bin:/bin:/usr/sbin:/sbin
SRC="$(cd "$(dirname "$0")" && pwd)"
LABEL=com.rbear.daemon
LEGACY=com.rbear.tunnel
DIR=/usr/local/libexec/rbear
STATE=/var/db/rbear
PLIST=/Library/LaunchDaemons/$LABEL.plist

fail() { echo "install: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || fail "must run as root"
[ -x "$SRC/rbeard" ] && [ -f "$SRC/rbear-off" ] || fail "rbeard / rbear-off missing next to install.sh"

unload() {
    launchctl bootout "system/$1" 2>/dev/null
    i=0; while [ $i -lt 40 ] && launchctl print "system/$1" >/dev/null 2>&1; do sleep 0.25; i=$((i + 1)); done
}

step() { "$@" || fail "step failed: $*"; }

# 1. The emergency switch goes in first, before any service is touched, so
#    `sudo rbear-off` always exists from here on.
step install -d -o root -g wheel -m 755 "$DIR" /usr/local/bin
step install -o root -g wheel -m 755 "$SRC/rbear-off" "$DIR/rbear-off"
step install -o root -g wheel -m 755 "$SRC/rbear-off" /usr/local/bin/rbear-off
rm -f /usr/local/sbin/rbear-off /etc/newsyslog.d/rbear.conf
step install -d -o root -g wheel -m 700 "$STATE"

# From here on, any failure restores direct internet rather than leaving a
# kill switch with no helper behind it.
fail() { echo "install: $*" >&2; "$DIR/rbear-off" >/dev/null 2>&1; echo "install: rolled back, direct internet restored" >&2; exit 1; }

# 2. Migrate the bash-era service: keep its settings and on/off state. Its
#    kill switch stays loaded meanwhile (fail closed); the new daemon takes over.
LPLIST=/Library/LaunchDaemons/$LEGACY.plist
if [ -f "$LPLIST" ] || launchctl print "system/$LEGACY" >/dev/null 2>&1; then
    if [ ! -f "$STATE/rbear.conf" ] && [ -f "$LPLIST" ]; then
        script="$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:1' "$LPLIST" 2>/dev/null)"
        conf="$(dirname "$script")/rbear.conf"
        [ -f "$conf" ] && install -o root -g wheel -m 600 "$conf" "$STATE/rbear.conf"
    fi
    if launchctl print "system/$LEGACY" >/dev/null 2>&1 && [ ! -f "$STATE/desired" ]; then
        echo on > "$STATE/desired"
    fi
    unload "$LEGACY"
    rm -f "$LPLIST"
fi

# 3. Upgrade: stop the running daemon (kill switch stays up meanwhile).
unload "$LABEL"
rm -f /var/run/rbear.sock
rm -rf "$DIR/rbear" "$DIR/rbear.sh"          # bash-era files
step install -o root -g wheel -m 755 "$SRC/rbeard" "$DIR/rbeard"

cat > "$PLIST" <<PL || fail "cannot write $PLIST"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key><array><string>$DIR/rbeard</string><string>--daemon</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>ThrottleInterval</key><integer>5</integer>
    <key>StandardOutPath</key><string>/dev/null</string>
    <key>StandardErrorPath</key><string>/var/log/rbear.stderr.log</string>
</dict>
</plist>
PL
chown root:wheel "$PLIST"; chmod 644 "$PLIST"

launchctl bootstrap system "$PLIST" 2>/dev/null || { sleep 1; launchctl bootstrap system "$PLIST"; } || fail "launchctl bootstrap failed"

# 4. Healthy only when the NEW daemon has created its socket.
i=0; while [ $i -lt 60 ] && [ ! -S /var/run/rbear.sock ]; do sleep 0.25; i=$((i + 1)); done
[ -S /var/run/rbear.sock ] || fail "helper did not start (see /var/log/rbear.log and /var/log/rbear.stderr.log)"
echo "rbear helper installed"
