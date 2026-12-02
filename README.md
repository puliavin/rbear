# RBear

A full-device VPN for macOS that runs over plain SSH, with a fail-closed kill
switch and a menu bar app. The server needs nothing but a stock `sshd`: no
packages and no daemons.

## Emergency: no internet?

```bash
sudo rbear-off
```

This works from any folder, even if the app or the helper is broken. It stops
the helper, removes the kill switch and restores DNS. When the helper is down
but the kill switch is still on, the app also shows an emergency-off button
that runs the same script. If even that is gone:

```bash
for L in com.rbear.daemon com.rbear.tunnel; do sudo launchctl bootout system/$L; sudo rm -f /Library/LaunchDaemons/$L.plist; done
sudo pfctl -a com.apple/rbear -F all
networksetup -listallnetworkservices | tail -n +2 | sed 's/^\*//' | while IFS= read -r s; do sudo networksetup -setdnsservers "$s" Empty; done
```

## Install

On any Mac running macOS 14 or newer, with the Xcode command line tools
installed:

```bash
git clone https://github.com/puliavin/rbear.git
cd rbear
make install                  # checks deps (installs mihomo via Homebrew), builds, installs /Applications/RBear.app
open /Applications/RBear.app
```

Other `make` targets:

| Target | |
|---|---|
| `make app` | build `.build/app/RBear.app` without installing |
| `make test` | run the unit tests |
| `make deps` | check prerequisites only |

On first launch the app asks for your administrator password once, to
install its helper. Then add your server(s).

- **Servers.** Add, remove and rename SSH servers in the app.
  - The default server is the one "Включить" uses, and you can switch servers
    while the VPN is on.
  - Each server is set up once: the app installs a forwarding-only tunnel key
    on it and pins its host keys.
- **SSH key.** Setup uses your own SSH key: either the one in your agent or
  keychain (`ssh-add --apple-use-keychain ~/.ssh/id_rsa`), or a key file you
  pick in Settings.
- **Launching the app** turns the VPN on with the default server.
- **Quit** turns the VPN off and restores direct internet.

## Architecture

```
RBear.app (menu bar, runs as you)  ⇄  /var/run/rbear.sock (root:admin 0660)  ⇄  rbeard (root, launchd)
                                                                                   ├─ mihomo: TUN + SSH pool (API on a root-only Unix socket)
                                                                                   ├─ pf kill switch (anchor com.apple/rbear)
                                                                                   ├─ system DNS → tunnel
                                                                                   └─ watchdog + stats (/var/db/rbear/history)
```

- **Helper daemon (`rbeard`).** It always runs (launchd, KeepAlive) and owns
  everything that needs root. It remembers whether the VPN should be on, so a
  reboot or a helper restart keeps the VPN on, fail-closed. The app never
  runs as root.
- **Tunnel.** mihomo runs a TUN device and sends every TCP connection over a
  pool of parallel SSH connections (default 6, round-robin).
  - Zoom and Google Meet get dedicated connections (default 2).
  - UDP is refused instantly, so calls and QUIC switch to TCP at once.
- **Kill switch.** Only these may leave the Mac: the tunnel, SSH to the
  server, DHCP and, optionally, the LAN.
  - The daemon re-applies the kill switch if anything removes it.
  - It restarts mihomo after waking from sleep, and whenever no SSH connection
    has been healthy for 30 s.
- **Fail-closed.** While the VPN is on but the server is unreachable, the
  internet is blocked and the icon turns red. Turn the VPN off in the menu, or
  run `sudo rbear-off`.
  - The icon is never green unless the kill switch is verifiably active.
  - Turning the VPN on from the app never blocks the internet if the tunnel
    can't even be built (for example, mihomo is missing).
- **DNS.** Every network service, including ones added later, uses the tunnel.
  Port 53 is blocked everywhere else.
- **Keys.** The tunnel uses its own root-only key. The server restricts it to
  `restrict,port-forwarding,command="/bin/false"`, so it cannot open a shell.
  The server's host keys are pinned.
- **Stats.** A sample every 10 s, kept for 7 days. Outages, with their cause,
  are kept for 30 days.

## Layout

| Path | |
|---|---|
| `Sources/RBearCore` | shared models, paths, and the app ⇄ daemon protocol |
| `Sources/rbeard` | daemon: `Controller` (state machine, watchdog, stats), `KillSwitch`, `DNS`, `Mihomo`, `Probes`, `Store`, `Server` |
| `Sources/RBear` | SwiftUI menu bar app and dashboard |
| `Resources/install.sh` | helper installer/upgrader (run by the app via the admin prompt) |
| `rbear-off` | standalone emergency switch, also used for uninstall |
| `scripts/` | `build-app.sh`, `make-icon.swift` |

Logs:
- Events: `/var/log/rbear.log` (the "Лог" tab).
- Crashes: `/var/log/rbear.stderr.log`.
- The speed-test history is kept per user, in the app's preferences.

## Limits

- **TCP only.** SSH carries only TCP, so calls use the TCP mode of Zoom and
  Meet, which copes with packet loss worse than UDP. Other UDP, including NTP,
  is blocked while the VPN is on.
- **No IPv6.** IPv6 internet is blocked while the VPN is on.
- **Boot window.** pf rules don't survive a reboot. At boot the helper restores
  them when it starts, and anything that connects before then goes out
  directly.
- **Captive portals.** To log in to a hotel Wi-Fi page, turn the VPN off, log
  in, then turn it back on.
