#!/bin/sh
# passwall-sentinel - Installer
#
# Run from a cloned checkout (or an extracted release tarball) on the router:
#   git clone https://github.com/mortezabahmani/passwall-sentinel.git
#   cd passwall-sentinel && sh install.sh
#
# Behaviour:
#   - Preflight first: every Lua module must parse and every shell script
#     must pass `sh -n` before anything is copied.
#   - Existing /etc/config/pwsentinel values are kept. Missing keys are
#     filled from defaults.lua (config_migrate), dead keys are removed, and
#     the previous config is backed up next to the new one first.
#   - PWS_INSTALL_ROOT=/some/dir installs into a staging root instead of /
#     and skips the service/UCI steps. CI uses this; it changes nothing on
#     the host. (Never point it at a live rootfs expecting a running system.)

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
NC='\033[0m'

ROOT="${PWS_INSTALL_ROOT:-}"
TEST_MODE=""
[ -n "$ROOT" ] && TEST_MODE=1

dest() { printf '%s%s' "$ROOT" "$1"; }

fail() {
    echo -e "${RED}[!] $1${NC}" >&2
    exit 1
}

echo -e "${BLUE}======================================================${NC}"
echo -e "${BLUE}       passwall-sentinel Installation Script         ${NC}"
echo -e "${BLUE}======================================================${NC}"
[ -n "$TEST_MODE" ] && echo -e "${YELLOW}[*] Test mode: installing into $ROOT (no service/UCI changes)${NC}"

# --- 0. Must run inside the repository ---------------------------------------
if [ ! -d "./files" ]; then
    fail "Error: ./files not found. Run this from a cloned checkout:
    git clone https://github.com/mortezabahmani/passwall-sentinel.git && cd passwall-sentinel && sh install.sh"
fi

LUA_BIN=$(command -v lua || command -v lua5.1 || true)
[ -n "$LUA_BIN" ] || fail "lua not found. Install the LuCI Lua stack (lua, luci-lib-nixio, uci) first."

# --- 1. Preflight: syntax-check everything before copying anything ----------
echo -e "${BLUE}[+] Preflight: syntax-checking Lua and shell files...${NC}"
for f in ./files/usr/share/pwsentinel/*.lua; do
    "$LUA_BIN" -e "assert(loadfile(\"$f\"))" 2>/dev/null || fail "Lua syntax error in $f - aborting, nothing was installed."
done
for f in ./files/usr/bin/pwsentinel ./files/usr/share/pwsentinel/failsafe.sh ./files/etc/init.d/pwsentinel ./install.sh; do
    sh -n "$f" || fail "Shell syntax error in $f - aborting, nothing was installed."
done
echo -e "${GREEN}[+] Preflight OK${NC}"

# --- 2. Dependencies (real systems only) --------------------------------------
if [ -z "$TEST_MODE" ]; then
    echo -e "${BLUE}[+] Checking runtime dependencies...${NC}"
    command -v uci >/dev/null 2>&1 || fail "uci not found. This installer expects a running OpenWrt system."
    if ! command -v curl >/dev/null 2>&1; then
        echo -e "${YELLOW}[*] curl missing, trying to install it...${NC}"
        if command -v apk >/dev/null 2>&1; then
            apk update || true; apk add curl || true
        elif command -v opkg >/dev/null 2>&1; then
            opkg update || true; opkg install curl || true
        fi
    fi
    command -v curl >/dev/null 2>&1 || fail "curl is required (health probes, DoH audit). Install it manually and re-run."
    echo -e "${GREEN}[+] Dependencies OK${NC}"
fi

# --- 3. Directories ------------------------------------------------------------
echo -e "${BLUE}[+] Creating directories under ${ROOT:-/}...${NC}"
for d in /usr/bin /usr/share/pwsentinel /etc/config /etc/pwsentinel /etc/init.d \
         /usr/share/rpcd/acl.d /usr/share/luci/menu.d \
         /www/luci-static/resources/view/pwsentinel /var/run/pwsentinel; do
    mkdir -p "$(dest "$d")"
done

# --- 4. Back up existing config before merging --------------------------------
if [ -z "$TEST_MODE" ] && [ -f "$(dest /etc/config/pwsentinel)" ]; then
    BK="/etc/pwsentinel/config-backup-$(date +%Y%m%d-%H%M%S).uci"
    cp "$(dest /etc/config/pwsentinel)" "$(dest "$BK")" && echo -e "${GREEN}[+] Existing config backed up to $BK${NC}"
fi

# --- 5. Copy files --------------------------------------------------------------
echo -e "${BLUE}[+] Installing files...${NC}"
cp -r ./files/usr/bin/* "$(dest /usr/bin)/"
cp -r ./files/usr/share/pwsentinel/* "$(dest /usr/share/pwsentinel)/"
if [ ! -f "$(dest /etc/config/pwsentinel)" ]; then
    cp ./files/etc/config/pwsentinel "$(dest /etc/config)/"
fi
cp ./files/etc/init.d/pwsentinel "$(dest /etc/init.d)/"
[ -d ./files/usr/share/rpcd/acl.d ] && cp -r ./files/usr/share/rpcd/acl.d/* "$(dest /usr/share/rpcd/acl.d)/"
[ -d ./files/usr/share/luci/menu.d ] && cp -r ./files/usr/share/luci/menu.d/* "$(dest /usr/share/luci/menu.d)/"
[ -d ./files/www/luci-static/resources/view/pwsentinel ] && cp -r ./files/www/luci-static/resources/view/pwsentinel/* "$(dest /www/luci-static/resources/view/pwsentinel)/"
[ -f ./VERSION ] && cp ./VERSION "$(dest /usr/share/pwsentinel/VERSION)"

chmod +x "$(dest /usr/bin/pwsentinel)" "$(dest /usr/share/pwsentinel/failsafe.sh)" "$(dest /etc/init.d/pwsentinel)"

# --- 6. UCI migration + service (real systems only) -----------------------------
if [ -z "$TEST_MODE" ]; then
    echo -e "${BLUE}[+] Merging UCI defaults (existing values are kept)...${NC}"
    "$LUA_BIN" -e '
        package.path = package.path .. ";/usr/share/?.lua"
        local uci = require("uci").cursor()
        local defaults = require("pwsentinel.defaults")
        local migrate = require("pwsentinel.config_migrate")
        local added = migrate.merge(uci, defaults)
        local removed = migrate.prune_dead(uci)
        print("added=" .. added .. " removed_dead=" .. removed)
    ' || fail "UCI migration failed (config backup is in /etc/pwsentinel/)."

    echo -e "${BLUE}[+] Enabling service and refreshing LuCI...${NC}"
    /etc/init.d/pwsentinel enable
    /etc/init.d/pwsentinel restart
    /etc/init.d/rpcd reload >/dev/null 2>&1 || true
    rm -rf /tmp/luci-indexcache /tmp/luci-modulecache/ >/dev/null 2>&1 || true

    echo -e "${BLUE}[+] Smoke test...${NC}"
    /usr/bin/pwsentinel version || fail "Installed binary does not run. Check the Lua syntax preflight output above."
fi

VER=$(cat "$(dest /usr/share/pwsentinel/VERSION)" 2>/dev/null || echo "?")
echo -e "${GREEN}======================================================${NC}"
echo -e "${GREEN}       passwall-sentinel v${VER} installed successfully!     ${NC}"
echo -e "${GREEN}======================================================${NC}"
if [ -n "$TEST_MODE" ]; then
    echo "Test-mode install into $ROOT complete (no service or UCI changes made)."
else
    echo "Web Interface: LuCI -> Services -> PassWall Sentinel"
    echo "Scheduling is OFF until you enable it (fresh installs ship enabled=0):"
    echo -e "  ${YELLOW}uci set pwsentinel.main.enabled='1' && uci commit pwsentinel && /etc/init.d/pwsentinel restart${NC}"
    echo "CLI: pwsentinel check | health | status | apply | rollback"
fi
