<p align="center">
  <img src="docs/images/mascot-light.png" width="640" alt="The rbear mascot">
</p>

<h1 align="center">rbear 🐻</h1>

<p align="center">
  <b>A fast and safe VPN for your Mac.</b><br>
  It works with any server that has SSH, and you do not need to install anything on the server.
</p>

<p align="center">
  <img src="docs/images/popover-connected-light.png" width="300" alt="The rbear menu: connected">
  &nbsp;&nbsp;
  <img src="docs/images/popover-off-light.png" width="300" alt="The rbear menu: off">
</p>

---

## What is rbear?

rbear sends **all** the internet traffic from your Mac through **your own
server**. Websites see the IP address of your server, not your home IP.

- 🧸 **Easy.** It is a small bear in the menu bar. Click it, then click **Turn on**.
- ⚡ **Fast.** It uses several SSH connections at the same time, so it is fast:
  usually tens or hundreds of Mbit/s.
- 🔒 **Safe.** It has a *kill switch*. If the tunnel breaks, your Mac does not
  use the normal internet. Nothing leaks.
- 🖥️ **Nothing on the server.** The server only needs normal SSH, the same
  SSH you use to log in.
- 📞 **Calls work.** Zoom and Google Meet get their own SSH connections, so
  calls stay smooth.

---

## What you need

- A Mac with **macOS 14** or newer.
- **Xcode Command Line Tools**. To install them, open Terminal and run
  `xcode-select --install`.
- **Homebrew** (https://brew.sh).
- A **server with SSH**, for example a cheap Linux VPS, and an SSH key that
  can log in to it.
  - Use the server's **IPv4 address** (not a host name).
  - The server needs **OpenSSH 7.2 or newer** with TCP forwarding allowed
    (`AllowTcpForwarding yes`, which is the default).

  **Log in to the server once by hand before you add it to rbear.** This saves
  the server's fingerprint on your Mac, so rbear can be sure it talks to the
  right server:
  ```bash
  ssh root@YOUR.SERVER.IP
  ```
  If your key has a password, add it to the macOS keychain once:
  ```bash
  ssh-add --apple-use-keychain ~/.ssh/id_rsa
  ```

---

## Install

Open Terminal and run:

```bash
git clone https://github.com/puliavin/rbear.git
cd rbear
make install
open /Applications/RBear.app
```

`make install` checks everything, installs `mihomo` (the tunnel engine) with
Homebrew, builds the app and copies it to **Applications**.

### First start

1. A **bear appears in the menu bar** at the top of the screen. Click it.
2. Click **Install VPN service**. macOS asks for
   your Mac password. You do this **only once**. The VPN service is the
   background part of rbear. It turns the tunnel and the protection on and off.
3. Click **Add server**. Type the server IP, the SSH user
   (often `root`) and, if you want, a name like "London".
4. rbear sets up the server for you. It:
   - checks that SSH works;
   - adds a special tunnel key to the server. This key can only make
     tunnels: it cannot open a shell, so it is safe;
   - saves the server's fingerprint, so nobody can pretend to be your server
     later. rbear shows the fingerprint: you can compare it with the one your
     hosting provider shows.

<p align="center">
  <img src="docs/images/setup-light.png" width="520" alt="Server setup steps">
</p>

5. Click **Turn on**. The bear turns **green**. Done! 🎉

---

## How to use it

### The bear in the menu bar

The bear's colour shows what is happening:

| Bear | What it means |
|---|---|
| 😴 grey, sleeping | VPN is **off**. You use the normal internet. |
| 🟡 yellow | VPN is **connecting**. |
| 🟢 green | VPN is **on**. You are protected. |
| 🟢 green with a yellow dot | VPN is on, but some SSH connections are down. It still works. |
| 🔴 red | VPN **cannot reach the server**. The internet is **blocked** to keep you safe. |

<p align="center">
  <img src="docs/images/popover-error-light.png" width="300" alt="Error: no connection to the server">
</p>

Click the bear to open the menu. You can:

- turn the VPN **on or off**;
- **lock the VPN on** with the padlock next to the button (see below);
- see the **latency** and the **download** and **upload** speed;
- see which **server** you use, and change it with **Switch**;
- open the **Dashboard**;
- **Quit**. **Quitting turns the VPN off.** (Logging out, restarting or
  shutting down the Mac does **not** turn it off: the VPN comes back on
  after the restart.)

### The lock: always on

Connect the VPN, then click the **padlock** next to **Turn off**. A window shows
what will change; click **OK**. rbear saves your settings first and puts them
back when you open the lock. While it is closed:

- the VPN **cannot be turned off** until you open the lock. **Quit** only closes
  the app; the VPN keeps running;
- **Wi-Fi and Location Services are off**, the time zone is the one of your
  server's country, and the country that macOS saved is deleted. You need a
  **cable** (or a phone over USB) for the internet;
- with no cable the internet stays **blocked**. rbear connects by itself as soon
  as there is a network;
- the **local network is blocked too** (printers, file sharing, AirDrop), even
  if it is allowed in **Settings**;
- the lock survives sleep, restarts and crashes. If the app crashes, it opens
  again by itself; the protection does not depend on it.

Open the lock at any time to go back to the normal rules. Then you can turn the
VPN off as usual.

You can still switch servers. The padlock is grey until the VPN is connected.
**Emergency VPN off**, `sudo rbear-off` and uninstalling still work: they ask
for your Mac password.

Opening the app turns the VPN on. If you open the app again while it already
runs, the menu pops up.

### The dashboard

Click **Dashboard** to open the big window.

<p align="center">
  <img src="docs/images/dash-overview-light.png" width="760" alt="Dashboard: overview">
</p>

| Tab | What you find there |
|---|---|
| **Overview** | status, your public IP, speed, latency chart |
| **Servers** | your servers: add, edit, delete, choose the default one ⭐ |
| **Connections** | each SSH connection and its delay; which apps use the internet now |
| **Speed** | run a speed test and see old results |
| **Stability** | uptime and a list of breaks (when, how long, why) for 1 hour, 24 hours or 7 days |
| **Protection** | kill switch, DNS and a **leak test** |
| **Exposure** | which country other apps think you are in, and everything they can read about you |
| **Settings** | number of SSH connections, local network, start at login, uninstall |
| **Log** | a technical log, useful when something goes wrong |

### Many servers

You can add as many servers as you like (up to 20).

- The server with the ⭐ **star** is the **default**. **Turn on** uses it.
- To use another server **right now**, click **Connect** next to it, or
  choose it with **Switch** in the bear menu. The VPN switches without
  turning off.

<p align="center">
  <img src="docs/images/popover-servers-light.png" width="300" alt="Switching servers in the bear menu">
</p>

<p align="center">
  <img src="docs/images/dash-servers-light.png" width="760" alt="Dashboard: servers">
</p>

### Speed and stability

<p align="center">
  <img src="docs/images/dash-stability-light.png" width="760" alt="Dashboard: stability">
</p>

### Leak test

Open **Protection** and click **Check for leaks**.
Six different websites tell you which IP they see. All of them must show
**your server**. Sometimes a website shows the server's **IPv6** address. That
is fine and is not a leak. The last line, **Direct connection**, tries to go
around the tunnel on purpose: it must say **blocked**.

<p align="center">
  <img src="docs/images/dash-protection-light.png" width="760" alt="Dashboard: protection">
</p>

### What other apps can see

A VPN hides your IP address, but apps on your Mac can find your country in
other ways. The main one: the Wi-Fi routers around you broadcast their country
code, macOS saves it, and any app can read it.

The bear menu shows two **flags**: the country of your VPN, and the country apps
can see. The row is red when something doesn't match. Click it to open
**Exposure**:

- which sources name a country, and why rbear chose this one;
- the routers around you, your local network and the Wi-Fi names you used before;
- your time zone, languages, computer name, serial number and more;
- what you can do about it.

You can open each file and command to see exactly what it tells apps, delete
saved Wi-Fi names, and delete the file where macOS keeps your country (macOS
writes it again when it hears routers).

rbear **cannot hide** the rest from other apps. The list stays on
your Mac. To learn the country of your IP address, rbear asks Cloudflare.

---

## Help! I have no internet

This can happen when the VPN is on but the server does not answer. The kill
switch blocks the internet on purpose, so your real IP never leaks.

1. **Easy way:** click the bear, then **Turn off** (open the lock first if it
   is closed).
2. **If the VPN service does not answer:** the menu shows a red button,
   **Emergency VPN off**. Click it.
3. **If nothing works:** open Terminal and run:
   ```bash
   sudo rbear-off
   ```
   This always works. It turns everything off and gives you the normal
   internet back. It also stops the VPN service, so after that the bear
   asks you to install the VPN service again.

<p align="center">
  <img src="docs/images/popover-emergency-light.png" width="300" alt="Emergency off button">
</p>

**Hotel or airport Wi-Fi with a login page?** Open the lock (it keeps Wi-Fi
off), but keep the VPN on. Connect to the Wi-Fi, click the bear, then
**Log in…**. A small window opens with the login page. Only this window can use
the network; all other apps stay blocked. After you log in, the window closes
and the VPN connects by itself.

---

## Update

```bash
cd rbear
git pull
make install
```

After an update, the bear menu says **RBear was updated**. Click **Update VPN
service** and enter your Mac password. The VPN stays on (the internet pauses
for a few seconds). If the update fails, rbear puts the old version back.

<p align="center">
  <img src="docs/images/popover-outdated-light.png" width="300" alt="RBear was updated">
</p>

## Uninstall

Go to **Settings** and click **Uninstall rbear**, or run `sudo rbear-off --uninstall` in Terminal. Then delete
`/Applications/RBear.app`.

---

## Good to know

- **Only TCP goes through SSH.** Zoom and Meet still work well, because they
  switch to TCP automatically. Other UDP traffic (for example online games) is
  blocked while the VPN is on.
- **IPv6 is blocked** while the VPN is on. Apps use IPv4 instead.
- **When the Mac starts,** there are a few seconds before rbear starts. During
  this time the protection is not active yet.
- **Your servers and keys stay on your Mac.** The app never sends them anywhere.
- **Other services rbear talks to** (always through the tunnel):
  - Google and Cloudflare test pages to check that the tunnel works;
  - ipify, to show your public IP;
  - Cloudflare, for the speed test;
  - six "what is my IP" sites, for the leak test;
  - the Cloudflare and Google DNS servers, for some name lookups.
- **Who can control rbear:** any program that runs as an administrator
  account on this Mac can turn the VPN on or off. rbear protects you from
  accidental leaks, not from harmful programs that already run on your Mac.

---

## For developers

<details>
<summary>How it works inside</summary>

```
RBear.app (menu bar, runs as you)  ⇄  /var/run/rbear.sock (root:admin 0660)  ⇄  rbeard (root, launchd)
                                                                                   ├─ mihomo: TUN + pool of SSH connections
                                                                                   ├─ pf kill switch (anchor com.apple/rbear)
                                                                                   ├─ system DNS → tunnel
                                                                                   └─ watchdog + stats (/var/db/rbear/history)
```

- **`rbeard`** is a root launchd daemon (KeepAlive). It remembers whether the
  VPN should be on, so a reboot keeps the VPN on and fail-closed.
  - It re-applies the kill switch if something removes it.
  - While locked (`/var/db/rbear/locked`), it refuses to turn off, whoever asks.
  - It reconnects after sleep, and restarts mihomo when no SSH connection has
    been healthy for 30 s.
- **mihomo** runs a TUN device and sends every TCP connection over a pool of
  SSH connections (default 6, round-robin). Zoom and Meet use 2 extra
  connections. UDP is rejected at once, so QUIC and WebRTC fall back to TCP.
  The mihomo API listens only on a root-only Unix socket.
- **The kill switch** lets out only these:
  - the tunnel (states bound to utun225);
  - SSH and ICMP to your set-up servers;
  - DHCP to the local network;
  - during a Wi-Fi login, a local password-protected proxy (its own uid 61573)
    used only by the login window;
  - optionally, the subnets the Mac is attached to, plus link-local multicast.

  DNS (53) and DNS-over-TLS (853) are blocked outside the tunnel. The icon is
  green only when the kill switch is really active. Every 30 s a test
  connection forced onto Wi-Fi/Ethernet must fail.
- **mihomo** runs as a root-owned copy that the installer places in
  `/usr/local/libexec/rbear`. Run `brew upgrade mihomo`, then reinstall the
  VPN service, to update it.
- **Keys.** One root-only tunnel key is installed on each server as
  `restrict,port-forwarding,command="/bin/false"`. Host keys are pinned per
  server.
- **`rbear-off`** is a standalone emergency script. It needs no app and no
  daemon.

| Path | What it is |
|---|---|
| `Sources/RBearCore` | shared models, paths, and the app ⇄ daemon protocol |
| `Sources/rbeard` | the daemon: `Controller`, `KillSwitch`, `DNS`, `Mihomo`, `Probes`, `PlaceGuard`, `Store`, `Server` |
| `Sources/RBear` | the SwiftUI app: menu bar popover and dashboard |
| `Resources/install.sh` | installs or updates the daemon, with rollback |
| `rbear-off` | emergency off and uninstall |
| `scripts/` | `build-app.sh`, `check-deps.sh`, `make-icon.swift` |

`make app` builds without installing. `make test` runs the tests.
Logs are in `/var/log/rbear.log` (root only), and crashes go to
`/var/log/rbear.stderr.log`. Debug builds can render every screen to PNG:
`.build/debug/RBear --render-ui <folder>` (this is how the screenshots are made).

</details>
