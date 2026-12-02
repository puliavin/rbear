#!/bin/bash
# Checks everything RBear needs to build and run; installs mihomo via Homebrew if missing.
set -euo pipefail

ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
fail() { printf '  \033[31m✗\033[0m %s\n' "$*"; exit 1; }

echo "==> Checking prerequisites"
ver="$(sw_vers -productVersion)"
[[ "${ver%%.*}" -ge 14 ]] || fail "macOS 14 or newer required (found $ver)"
ok "macOS $ver"

xcode-select -p >/dev/null 2>&1 || fail "Xcode command line tools missing — run: xcode-select --install"
command -v swift >/dev/null || fail "swift not found — install Xcode or the command line tools"
ok "$(swift --version 2>&1 | head -1)"

if [[ -x /opt/homebrew/bin/mihomo || -x /usr/local/bin/mihomo ]]; then
    ok "mihomo $( (/opt/homebrew/bin/mihomo -v 2>/dev/null || /usr/local/bin/mihomo -v) | head -1 | awk '{print $3}')"
else
    command -v brew >/dev/null || fail "Homebrew missing — install it from https://brew.sh, then re-run"
    echo "  … installing mihomo (brew install mihomo)"
    brew install mihomo
    ok "mihomo installed"
fi
