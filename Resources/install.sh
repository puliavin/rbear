#!/bin/bash
# install.sh — installs or upgrades the rbear VPN service (rbeard). Run as root:
# the app runs it through the macOS administrator prompt. Idempotent.
# On failure it restores the previous working service; if there was none, it
# turns everything off so the Mac is never left blocked without a service.
set -u
PATH=/usr/bin:/bin:/usr/sbin:/sbin
SRC="$(cd "$(dirname "$0")" && pwd)"
LABEL=com.rbear.daemon
LEGACY=com.rbear.tunnel
DIR=/usr/local/libexec/rbear
STATE=/var/db/rbear
PLIST=/Library/LaunchDaemons/$LABEL.plist
BACKUP="$DIR/.previous"

say()  { echo "install: $*"; }
fail() { echo "install: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || fail "must run as root"
[ -x "$SRC/rbeard" ] && [ -f "$SRC/rbear-off" ] || fail "rbeard / rbear-off missing next to install.sh"

MIHOMO_SRC=""
for m in /opt/homebrew/bin/mihomo /usr/local/bin/mihomo; do [ -x "$m" ] && { MIHOMO_SRC="$m"; break; }; done
[ -n "$MIHOMO_SRC" ] || fail "mihomo not found — run: brew install mihomo"

unload() {
    launchctl bootout "system/$1" 2>/dev/null
    i=0; while [ $i -lt 40 ] && launchctl print "system/$1" >/dev/null 2>&1; do sleep 0.25; i=$((i + 1)); done
}
step() { "$@" || fail "step failed: $*"; }

# 1. The emergency switch goes in first, before any service is touched, so
#    `sudo rbear-off` always exists from here on.
[ -d "$DIR" ] || step install -d -o root -g wheel -m 755 "$DIR"
[ -d /usr/local/bin ] || step install -d -o root -g wheel -m 755 /usr/local/bin   # never chown an existing (Homebrew) dir
step install -o root -g wheel -m 755 "$SRC/rbear-off" "$DIR/rbear-off"
step install -o root -g wheel -m 755 "$SRC/rbear-off" /usr/local/bin/rbear-off
rm -f /usr/local/sbin/rbear-off /etc/newsyslog.d/rbear.conf
[ -d "$STATE" ] || step install -d -o root -g wheel -m 700 "$STATE"
chmod 700 "$STATE"

# Logs name the sites you visit: root-only.
for f in /var/log/rbear.log /var/log/rbear.log.0 /var/log/rbear.stderr.log; do
    [ -e "$f" ] || : > "$f"
    chown root:wheel "$f"; chmod 600 "$f"
done

# 2. Keep the current service to roll back to.
rm -rf "$BACKUP"
if [ -x "$DIR/rbeard" ] && [ -f "$PLIST" ]; then
    mkdir -p "$BACKUP" && cp -p "$DIR/rbeard" "$PLIST" "$BACKUP/" && { [ -x "$DIR/mihomo" ] && cp -p "$DIR/mihomo" "$BACKUP/" || true; }
fi
rollback() {
    echo "install: $*" >&2
    unload "$LABEL"
    if [ -x "$BACKUP/rbeard" ]; then
        cp -p "$BACKUP/rbeard" "$DIR/rbeard"
        [ -x "$BACKUP/mihomo" ] && cp -p "$BACKUP/mihomo" "$DIR/mihomo"
        cp -p "$BACKUP/$LABEL.plist" "$PLIST"
        launchctl bootstrap system "$PLIST" 2>/dev/null && { echo "install: restored the previous VPN service" >&2; exit 1; }
    fi
    # Fail closed: never open direct internet behind the user's back. If the
    # VPN was on, its kill switch stays loaded and blocks traffic until the
    # user chooses "Emergency VPN off" (sudo rbear-off).
    if [ "$(cat "$STATE/desired" 2>/dev/null)" = on ]; then
        echo "install: the VPN service is not running; the kill switch still blocks the internet (nothing leaks). For direct internet run: sudo rbear-off" >&2
    fi
    exit 1
}

# 3. Migrate the bash-era service (≤ 1.x): keep its settings and on/off state.
#    Its kill switch stays loaded meanwhile (fail closed); the new service takes over.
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

# 4. Upgrade: stop the running service (its kill switch stays up meanwhile).
unload "$LABEL"
rm -f /var/run/rbear.sock
rm -rf "$DIR/rbear" "$DIR/rbear.sh"          # bash-era files
install -o root -g wheel -m 755 "$SRC/rbeard" "$DIR/rbeard" || rollback "cannot install rbeard"
# The service runs a root-owned copy of mihomo: the Homebrew binary is
# writable by your user account, and root must never run user-writable code.
install -o root -g wheel -m 755 "$MIHOMO_SRC" "$DIR/mihomo" || rollback "cannot install mihomo"

cat > "$PLIST" <<PL || rollback "cannot write $PLIST"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key><array><string>$DIR/rbeard</string><string>--daemon</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>ThrottleInterval</key><integer>5</integer>
    <key>Umask</key><integer>63</integer>
    <key>StandardOutPath</key><string>/dev/null</string>
    <key>StandardErrorPath</key><string>/var/log/rbear.stderr.log</string>
</dict>
</plist>
PL
chown root:wheel "$PLIST"; chmod 644 "$PLIST"

launchctl bootstrap system "$PLIST" 2>/dev/null || { sleep 1; launchctl bootstrap system "$PLIST"; } || rollback "launchctl bootstrap failed"

# 5. Healthy only when the NEW service has created its socket.
i=0; while [ $i -lt 60 ] && [ ! -S /var/run/rbear.sock ]; do sleep 0.25; i=$((i + 1)); done
[ -S /var/run/rbear.sock ] || rollback "the VPN service did not start (see /var/log/rbear.log and /var/log/rbear.stderr.log)"
rm -rf "$BACKUP"
say "VPN service installed"
