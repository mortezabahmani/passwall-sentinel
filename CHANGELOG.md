# Changelog

All notable engineering changes, bug fixes, and architectural improvements to **passwall-sentinel** are documented in this file.

---

## [1.0.1] — 2026-12-03 (Documentation, Reliability & Async UI Hardening)

### Fixed
- **LuCI `Pending First Check` & `Unknown` Status Cards (`overview.js`, `luci-app-pwsentinel.json`):**
  - Replaced raw `fs.read('/etc/config/...')` calls (blocked by RPCD file ACLs) with native `uci.load('passwall2')` and `uci.load('pwsentinel')`, backed by fallback metadata from `/var/run/pwsentinel/latest_benchmark.json`.
  - Added `"uci": ["get"]` (`read`) and `"uci": ["get", "set", "commit"]` (`write`) under `ubus` in `luci-app-pwsentinel.json`.
- **Empty Node Ranking Table on Partial Proxy Filtering (`node_bench.lua`, `overview.js`):**
  - Expanded Phase 2 deep search attempts from `target_working * 3` (15) to `target_working * 6` (up to 30 candidates for top 5) so blocked initial nodes do not abort scanning prematurely.
  - Increased ephemeral curl probe timeouts from `2s/3s` to `3s/5s` to prevent false negatives on high-RTT TLS/WebSocket nodes.
  - Added `TCP_ONLY` visibility fallback if zero nodes pass Phase 2 HTTP verification, ensuring reachable Phase 1 candidates remain visible.
- **Documentation Alignment (`README.md`, `README.fa.md`, `docs/`):**
  - Removed broken 404 screenshot reference (`docs/dashboard-preview.png`) and corrected documented timings/mechanisms to match shipped implementation (`SO_BINDTODEVICE` / `--interface`, `/etc/init.d/passwall2 restart` + 4s warmup + 25s health check, exact CPU penalty table, and `git clone` installer workflow).
  - Added bilingual architecture deep dive (`docs/ARCHITECTURE*.md`), troubleshooting guide (`docs/TROUBLESHOOTING*.md`), and this `CHANGELOG.md`.

---

## [1.0.0-r3] — 2026-11-30 (Async Execution Engine & Timeout Elimination)

### Changed
- **Eliminated `uhttpd` 60s & `rpcd` 30s Timeout Aborts (`pwsentinel`, `overview.js`, `main.lua`, `apply.lua`):**
  - Added `start-bench` / `bench-status` and `start-apply` / `apply-status` CLI commands that spawn background workers with fully closed standard file descriptors (`</dev/null >/dev/null 2>&1 &`) so `rpcd` stdout/stderr pipes return in ~30 ms (`code: 0`) instead of hanging for 30s (`UBUS_STATUS_TIMEOUT`).
  - Migrated LuCI actions from `fs.exec_direct` (`/cgi-bin/cgi-exec`) to native `ubus` RPC (`fs.exec`) with 1-second log polling against `/var/run/pwsentinel/benchmark.log` and `apply.log` (detecting `__BENCHMARK_COMPLETE__` / `__APPLY_COMPLETE__` markers with `*-status` fallback).
  - Disabled stdout buffering in `main.lua` via `io.stdout:setvbuf("no")` for real-time modal streaming.
  - Updated `apply.lua` to call `/etc/init.d/passwall2 restart` (since PassWall 2 performs a full ~39s restart) followed by a 4-second warmup and 25-second `verify_health` check.
- **Reduced Probe Timeouts for Fast Screening (`dns_bench.lua`, `node_bench.lua`):**
  - Switched raw WAN probes to explicit `bindtodevice` (`direct_interface`, default `wan`) and `curl --interface`.
  - Tuned DoH curl timeout to `--connect-timeout 1 --max-time 1.5` and TCP 53 poll to 800 ms, significantly cutting dead wait time on blocked resolvers.
- **Cron & Watchdog Deduplication (`files/etc/init.d/pwsentinel`):**
  - Removed duplicate infinite `while true; sleep 120` loop from procd `start_service()`, relying solely on cron (`*/2 * * * * /usr/bin/pwsentinel failsafe`) to prevent race conditions on `failsafe_count`.

---

## [1.0.0-r2] — 2026-11-30 (5-Node Ranking, Multi-Vector DNS & Security Policy)

### Added
- Expanded dashboard node table and scoring target from 1 winner to **Top 5 candidate nodes** with jitter measurement (`|rtt2 - rtt1|`) and composite score `(ttfb * 0.5) + (tcp_rtt * 0.3) + (jitter * 0.5) + penalty`.
- Categorized 50 DNS providers into **40 Foreign International** vs **10 Iranian Domestic Reference** entries (`dns_list.lua`), computing separate category winners (`best_doh`, `best_tcp`, `best_udp`, `best_domestic`).
- Added `use_domestic_as_primary` safeguard (default `0`) forbidding domestic resolvers from system primary/direct DNS selection unless explicitly enabled by the user.
- Expanded DNS poisoning prefix signature detection (`188.114.98.*`, `10.10.34.*`, `10.10.35.*`).

### Fixed
- **LuCI ACL & Table Rendering (`luci-app-pwsentinel.json`, `overview.js`):**
  - Replaced invalid top-level `"exec"` ACL block with standard RPCD schema (`"cgi-io": ["exec"]`, `"file": { "...": ["exec"] }`), fixing `Benchmark failed: Permission denied`.
  - Added `ubus: { "file": ["read", "write", "exec"] }` and `/tmp/run/pwsentinel/*` paths (matching OpenWrt's `/var/run -> /tmp/run` symlink) so benchmark JSON tables load reliably.

---

## [1.0.0] — 2026-11-20 (Initial Release & Licensing)

### Added
- Core Lua benchmark orchestrator (`main.lua`, `node_bench.lua`, `dns_bench.lua`, `dns_list.lua`, `apply.lua`), failsafe watchdog (`failsafe.sh`), OpenWrt init service, universal `apk`/`opkg` installer (`install.sh`), and Modern LuCI JS UI (`overview.js`).
- Adopted **Creative Commons Attribution-NonCommercial-ShareAlike 4.0 International (CC BY-NC-SA 4.0)** license (`LICENSE`).
- Published initial bilingual documentation (`README.md`, `README.fa.md`).
