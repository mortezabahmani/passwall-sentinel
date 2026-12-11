#!/bin/sh
# passwall-sentinel - Local/CI sanity checks. Run from anywhere:
#   sh scripts/check.sh
# Checks syntax of every shipped script/module, runs the Lua unit tests
# when a lua interpreter is available, parses the LuCI JS and the RPCD ACL,
# and verifies that UCI defaults agree across the shipped config,
# defaults.lua, the LuCI form and failsafe.sh fallbacks.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

echo "== shell syntax =="
for f in files/usr/bin/pwsentinel files/usr/share/pwsentinel/failsafe.sh \
         files/etc/init.d/pwsentinel install.sh scripts/check.sh; do
    sh -n "$f"
    echo "  ok $f"
done

echo "== ACL JSON =="
if command -v python3 >/dev/null 2>&1; then
    python3 -c "import json; json.load(open('files/usr/share/rpcd/acl.d/luci-app-pwsentinel.json'))" && echo "  ok"
else
    echo "  skipped (no python3)"
fi

echo "== LuCI JS parse =="
if command -v node >/dev/null 2>&1; then
    node --check files/www/luci-static/resources/view/pwsentinel/overview.js && echo "  ok"
else
    echo "  skipped (no node)"
fi

LUA_BIN=$(command -v lua || command -v lua5.1 || true)
if [ -n "$LUA_BIN" ]; then
    echo "== Lua syntax + unit tests ($LUA_BIN) =="
    for f in files/usr/share/pwsentinel/*.lua; do
        "$LUA_BIN" -e "assert(loadfile(\"$f\"))"
    done
    echo "  syntax ok"
    for t in tests/test_*.lua; do
        "$LUA_BIN" "$t"
    done
else
    echo "== Lua checks skipped (no lua/lua5.1 found) =="
fi

echo "== defaults consistency (UCI vs defaults.lua vs LuCI vs failsafe.sh) =="
if command -v python3 >/dev/null 2>&1; then
    python3 - <<'PYEOF'
import re, sys

def uci_opts(path):
    return dict(re.findall(r"option\s+([\w_]+)\s+'([^']*)'", open(path).read()))

def lua_defaults(path):
    out = {}
    for k, v in re.findall(r'^\s*([\w_]+)\s*=\s*("[^"]*"|\d+)', open(path).read(), re.M):
        out[k] = v.strip('"')
    return out

ship = uci_opts("files/etc/config/pwsentinel")
lua = lua_defaults("files/usr/share/pwsentinel/defaults.lua")
js = open("files/www/luci-static/resources/view/pwsentinel/overview.js").read()
shell = open("files/usr/share/pwsentinel/failsafe.sh").read()

errors = []
for k, v in ship.items():
    if k not in lua:
        errors.append(f"{k}: in shipped UCI but missing from defaults.lua")
    elif str(lua[k]) != v:
        errors.append(f"{k}: UCI={v!r} defaults.lua={lua[k]!r}")
for k in lua:
    if k not in ship:
        errors.append(f"{k}: in defaults.lua but missing from shipped UCI")

# LuCI form defaults (only for options that have a form field)
for k, v in re.findall(r"taboption\('(?:general|failsafe|quality)',\s*form\.\w+,\s*'([\w_]+)'.*?o\.default = '([^']*)'", js, re.S):
    if k == "health_targets":  # placeholder only, no o.default in the form
        continue
    if k in ship and ship[k] != v:
        errors.append(f"{k}: UCI={ship[k]!r} overview.js default={v!r}")

# failsafe.sh fallback literals
for key, pat in [
    ("failsafe_loss_threshold", r'num_or "\$\(uci -q get pwsentinel\.main\.failsafe_loss_threshold\)" (\d+)'),
    ("health_confirm_cycles", r'num_or "\$\(uci -q get pwsentinel\.main\.health_confirm_cycles\)" (\d+)'),
    ("failsafe_recover_after", r'num_or "\$\(uci -q get pwsentinel\.main\.failsafe_recover_after\)" (\d+)'),
]:
    m = re.search(pat, shell)
    if not m:
        errors.append(f"{key}: no numeric fallback found in failsafe.sh")
    elif str(lua.get(key)) != m.group(1):
        errors.append(f"{key}: defaults.lua={lua.get(key)!r} failsafe.sh fallback={m.group(1)!r}")

if errors:
    print("\n".join("  MISMATCH " + e for e in errors))
    sys.exit(1)
print("  ok: shipped UCI == defaults.lua, LuCI defaults and failsafe.sh fallbacks agree")
PYEOF
else
    echo "  skipped (no python3)"
fi

echo "== check complete =="
