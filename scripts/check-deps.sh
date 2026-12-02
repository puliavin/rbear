#!/bin/bash
# Checks everything RBear needs to build and run; installs mihomo via Homebrew if missing.
set -euo pipefail

MIN_MIHOMO="1.19.0"   # needs ssh proxies with host-key, external-controller-unix, disable-icmp-forwarding

ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
fail() { printf '  \033[31m✗\033[0m %s\n' "$*"; exit 1; }
vge()  { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" = "$2" ]; }   # $1 >= $2

echo "==> Checking prerequisites"
ver="$(sw_vers -productVersion)"
[[ "${ver%%.*}" -ge 14 ]] || fail "macOS 14 or newer required (found $ver)"
ok "macOS $ver"

xcode-select -p >/dev/null 2>&1 || fail "Xcode command line tools missing — run: xcode-select --install"
command -v swift >/dev/null || fail "swift not found — install Xcode or the command line tools"
ok "$(swift --version 2>&1 | head -1)"

MIHOMO=""
for m in /opt/homebrew/bin/mihomo /usr/local/bin/mihomo; do [[ -x "$m" ]] && { MIHOMO="$m"; break; }; done
if [[ -z "$MIHOMO" ]]; then
    BREW=""
    for b in /opt/homebrew/bin/brew /usr/local/bin/brew "$(command -v brew 2>/dev/null || true)"; do
        [[ -n "$b" && -x "$b" ]] && { BREW="$b"; break; }
    done
    [[ -n "$BREW" ]] || fail "Homebrew missing — install it from https://brew.sh, then re-run"
    echo "  … installing mihomo ($BREW install mihomo)"
    "$BREW" install mihomo
    for m in /opt/homebrew/bin/mihomo /usr/local/bin/mihomo; do [[ -x "$m" ]] && { MIHOMO="$m"; break; }; done
    [[ -n "$MIHOMO" ]] || fail "mihomo installation failed"
fi
mv="$("$MIHOMO" -v 2>/dev/null | head -1 | awk '{print $3}' | sed 's/^v//')"
vge "$mv" "$MIN_MIHOMO" || fail "mihomo $mv is too old (need $MIN_MIHOMO or newer) — run: brew upgrade mihomo"
ok "mihomo $mv"
