# Changelog

All notable engineering changes, bug fixes, and architectural improvements to **passwall-sentinel** are documented in this file.

---

## [1.1.0] — 2026-12-11 (Active Path Quality Sampler & Rate-Based Watchdog)

Field finding that motivated this release: on a single CDN-fronted node, **50–75% of new connections died 0.2 s after a successful TCP connect** (`Recv failure: Connection reset by peer`), while the LTE link itself was perfect (0% ICMP loss, 14 h uptime, MTU 1500). Sentinel reported "healthy" because every check was single-shot, and a plain-HTTP fallback masked the broken TLS path.

### Added
- **`health.lua` — Active Path Quality Sampler:**
  - Sends `health_probe_count` HTTPS probes per cycle through the **live** tunnel (not a direct-WAN handshake), so it measures client experience.
  - Classifies failures as `RESET`, `TLS_FAIL`, `TIMEOUT`, `DNS_FAIL`, `EMPTY_REPLY`, and appends `_AT_PROXY` when the TCP connect was accepted locally in under 100 ms — the exact "first attempt fails" signature.
  - Verdicts: `HEALTHY` (≥ `health_min_success_pct`), `DEGRADED` (≥ `health_degrade_pct`), `BROKEN`, and `LINK_DOWN` when the WAN/gateway itself is down (so a dead LTE link is never blamed on the node).
  - Sliding history (`health_history.tsv`, `health_history_size` samples) plus a consecutive-failure streak for hysteresis; `/var/run/pwsentinel/health.json` feeds the UI.
  - Target quarantine with a 30-minute TTL: an endpoint that is filtered regardless of node health cannot masquerade as a broken tunnel, and at least two targets always stay in rotation.
  - CLI: `pwsentinel health [--json|--quiet|--failover]`, exit codes `0`/`2`/`3`/`4`; `start-health`/`health-status` background runner.
- **LuCI Quality card (`overview.js`):** success-rate gauge, verdict badge, link status, failure breakdown, and a sparkline of the last 20 samples; plus a new **Quality & Failover** tab and a `🩺 Health Check` button.

### Changed
- **`failsafe.sh` rewritten to be rate-based with hysteresis:** acts only after `health_confirm_cycles` confirmed low-quality cycles, verifies a failover by re-sampling and rolls back if it does not clear the healthy threshold, and is a no-op while `enabled='0'`, while PassWall 2 is already disabled, or while a benchmark/apply PID is alive.
- **Watchdog cadence now honours `failsafe_check_interval`** (`1m`/`2m`/`5m`/`10m`) instead of the previously hardcoded `*/2`.
- `check` now also records one quality sample so a benchmark run reports the active path's real success rate.

### Fixed
- **`apply.lua` health verification:** replaced the single request (with a plain-HTTP fallback that hid TLS breakage) with a rate-based 2-of-3 HTTPS check against reliable endpoints.
- **Permanent lockout risk:** the old watchdog set `passwall2.@global[0].enabled='0'` and never re-enabled it. The bypass is now opt-in (`failsafe_emergency_disable`, default `0`) and always arms a detached timer that restores proxying after `failsafe_recover_after` minutes.
- Running the full benchmark from the 2-minute watchdog is gone (it was slow and overlapped itself); failover now reuses the last ranking.

### Fixed in 1.1.0-r2 (metric accuracy)
- **Stale post-apply reading:** `pwsentinel apply` now samples the new path immediately, and the LuCI card flags a sample taken on a different node than the active one.
- **Pinned 75% / coarse granularity:** with 4 probes over 3 targets the middle target received exactly one probe per cycle, so a consistently filtered endpoint (TLS reset on `www.google.com/generate_204`) pinned the rate at 3/4 forever — and the within-cycle quarantine needed 2 samples, so it never fired. Probe count now defaults to 6, the starting target rotates each cycle, and quarantine counts **cross-cycle strikes** (2 consecutive zero-success cycles) with a 30-minute TTL.
- **Failover storm guard:** a failed failover now arms a 30-minute cooldown, so a dead upstream cannot restart PassWall 2 every cycle.
- Defaults tuned: `health_probe_count=6`, `health_min_success_pct=80` (5/6 passes) since a 4-probe sample can only express 0/25/50/75/100%.

### Safety
- The sampler takes a PID lock, so cron and UI runs cannot overlap.
- Default configuration is **report-only**: `health_auto_failover='0'` and `failsafe_emergency_disable='0'`.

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
