# Changelog

All notable engineering changes, bug fixes, and architectural improvements to **passwall-sentinel** are documented in this file.

---

## [1.1.0] — 2026-12-11 (Documentation sync)

- README (EN/FA), ARCHITECTURE (EN/FA) and TROUBLESHOOTING (EN/FA) brought up to date with the 1.0 refactor: installer preflight/config-backup/smoke test and tarball install, the shared `state`/`net`/`defaults`/`config_migrate` modules, the defaults-consistency check, and the local (no GitHub Actions) release flow. `scripts/release.sh` now also pushes a newly created tag. No functional change to the installed runtime behaviour from 1.0.
- LuCI: the domestic-resolvers table heading is English-only now (`Domestic Iranian Resolvers (Anti-Sanction Services - Reference Only)`).

---

## [1.0.0] — 2026-12-11 (Refactor: shared modules, hardened installer, tests & CI)

Structural release. First tagged release; supersedes today's 1.1.x development builds. No intended behaviour change beyond the fixes in 1.1.1/1.1.2, which are included. License unchanged (CC BY-NC-SA 4.0).

### Changed
- **Shared modules:** `state.lua` (paths, atomic writes), `net.lua` (TCP/curl probes and failure classification, previously copied in three modules), `defaults.lua` (single source of truth for UCI defaults, with `scripts/check.sh` verifying shipped UCI, LuCI form defaults and `failsafe.sh` fallbacks still agree), `config_migrate.lua` (upgrade-time UCI merge/prune, unit-tested with a fake cursor).
- **CLI:** the four background job launchers are one generic `start_job`/`job_status` pair (same pid files, log names and completion markers). `main.lua` actions are now a dispatch table over small functions instead of one if/elseif chain.
- **LuCI:** one `runBackgroundJob` helper replaces four copy-pasted modal/polling blocks. Apply success is now detected by `Verification SUCCESS!` specifically — the old `SUCCESS` substring also matched `Rollback SUCCESS!` and reported a rolled-back apply as successful.
- **Installer:** preflight syntax-checks every Lua/shell file before copying anything; backs up the existing UCI config to `/etc/pwsentinel/config-backup-<ts>.uci` before merging; fills missing options from `defaults.lua` and prunes dead ones; smoke-tests `pwsentinel version` on real systems; supports `PWS_INSTALL_ROOT` staging roots for CI (skips service/UCI steps there); version is read from the shipped `VERSION` file instead of a hardcoded string.

### Added
- `scripts/check.sh` (shell/Lua/JS syntax, Lua unit tests, ACL parse, defaults consistency), unit tests for `json.lua`, `net.lua` and `config_migrate.lua`, and `scripts/release.sh`, which builds the tagged release tarball + sha256 and publishes the GitHub Release locally (no GitHub Actions / billing involved). The installer can also be dry-run into a staging root (`PWS_INSTALL_ROOT`) for testing.
- `CONTRIBUTING.md` (including the rule that tests must never restart PassWall 2 through the connection you are using) and `SECURITY.md` (private reporting, what to redact).

---

## [1.1.2] — 2026-12-11 (Deep-test wait fix & Phase-2 ordering)

Regression in 1.1.1, caught by the first real benchmark after it: every deep test failed and the log filled with `sleep: invalid number '0.2'`. BusyBox `sleep` on this platform rejects fractional seconds, so the new listener-wait loop spun through all 15 probes in milliseconds and `curl` hit a port that was not listening yet (instant `ECONNREFUSED`, no 3 s connect wait on localhost). The wait now polls with whole-second sleeps (probe → `sleep 1` → probe, ~3 s max).

Also from the same benchmark log:

- **Phase 2 now deep-tests in ping + CPU-penalty order.** On CDN subscriptions every endpoint answers in ~115–125 ms, so pure ping order spent all 30 attempts on grpc/xhttp/h3 nodes before reaching any ws/raw node. Those heavy transports also fail structurally here: the config PassWall 2 generates for them is rejected by this sing-box build (`log.loglevel: unknown field`), so no listener ever comes up. Light transports are now tested first; the winner is still chosen by the unchanged composite score.
- **Stale winner cleared:** a benchmark with no deep-test winner now clears `best_node_id`/`best_node_name`, and the dashboard prefers the latest report (showing "No healthy node passed the deep test") instead of resurrecting the previous run's winner. `TCP_ONLY` rows no longer display a ping-based pseudo-score in the composite column.

Verified live on the router after the fix: benchmark completes, finds 5 deep-tested candidates (best: Rightel WS trojan), no `sleep` errors in the log.

---

## [1.1.1] — 2026-12-11 (Correctness audit fixes & documentation rewrite)

Found by a full read-through of the code after the 1.1.0 field report ("quality stuck at 75%"). Fixes are ordered by blast radius; nothing here changes a working PassWall 2 configuration by itself — scheduling and automatic actions stay opt-in, and a fresh install now ships with `enabled='0'`.

### Fixed
- **Failover could pick the worst node in the report (`health.lua`):** `pick_next_node` scanned for `"id"` … `"status":"OK"` in that order, but Lua `pairs()` order varies, so the pattern often never matched and the fallback returned the *last* id in the file. It now extracts both fields per object, requires `status="OK"`, and requires the node to still exist in PassWall 2 UCI.
- **Emergency bypass could outlive a reboot forever (`failsafe.sh`, `init.d`):** the bypass disabled PassWall 2 in persistent UCI, but its only recovery was a detached timer in tmpfs — a reboot inside the window left PassWall 2 off permanently, and the watchdog then no-opped on "already off". The bypass now writes `/etc/config/.pwsentinel_bypass` first; the init script re-enables PassWall 2 on start when it finds the marker.
- **Snapshot vanished on reboot (`apply.lua`):** the only backup lived in `/var/run` (tmpfs). Snapshots now go to `/etc/pwsentinel/backup_passwall2.uci` (mode 600, previous generation kept as `.prev.uci`, legacy path still read as fallback).
- **A busy health sample counted as healthy:** lock-skipped runs now exit `75` and the watchdog logs-and-skips instead of treating it as a pass (or, on the failover path, as a verified success). Concurrent runs were also made to return 75 instead of racing the lock file's pid write.
- **`LINK_DOWN` could override a perfect sample:** the verdict required the gateway to answer ICMP. A high probe success rate now wins; a gateway that simply does not answer ping no longer flips a healthy tunnel to `LINK_DOWN`.
- **Stale quality card after failover:** `health.json` is now written after any failover, with the new node/samples and the streak reset. `apply` also refreshes the sample (already true since 1.1.0-r2), and the LuCI card flags a sample taken on a non-active node.
- **`check` ignored a failed auto-apply:** the result is propagated and the process exits 1 after rolling back, instead of reporting success.
- **Unverified node could become the winner (`node_bench.lua`):** when no node passed the deep test, the top `TCP_ONLY` node was promoted to `best_node` and could be auto-applied. It stays visible in the table but is never the recommendation now.
- **Deep test collided with itself:** fixed port 48950 and flag `url_test_<id>` meant overlapping runs measured each other's proxy and cleaned up each other's processes. Port and flag are now per-process, and startup is waited on by polling instead of a fixed `sleep 1`.
- **Node filter dropped legitimate nodes:** remarks containing `Front`/`Game` anywhere were excluded (e.g. "Frontier EU"). The filter now only excludes the `examplenode` placeholder, traffic-info remarks, and `rulenode`.
- **`dns_bench` crashed on `io.popen` failure** before any report was saved; guarded now.
- **Disabling the app left its cron behind:** `init.d` returned early when disabled, so a scheduled benchmark kept running. Cron is now reconciled (and reloaded) on every start, and only lines invoking `/usr/bin/pwsentinel` are removed.
- **Unknown commands exited 0** and extra CLI arguments were dropped; both are fixed (`start-bench`/`start-health` forward arguments, unknown input exits 1).
- **Direct DNS was never applied:** it is now set (`direct_dns`/`direct_dns_protocol`) when — and only when — the winning resolver passed the UDP poison check; a TCP-only/DoH-only winner stays advisory instead of being silently dropped.

### Changed
- One shared JSON encoder (`json.lua`) with atomic writes replaces two divergent private copies (`%q` could emit invalid JSON for a remark containing a newline, blanking the dashboard).
- `verify_health` runs until its deadline instead of a decorative 25 s cap over a fixed 3 attempts.
- Numeric UCI values are clamped in Lua and shell (probe count 2–12, ordered percentages, watchdog numbers), so a typo degrades to a default instead of a false `BROKEN`.
- Shell injection surface reduced: probe targets, interface names, DoH URLs, node ids and the gateway are validated before interpolation; LuCI escapes every UCI/JSON value it renders as HTML (subscription remarks were previously injected raw).
- ACL narrowed: only the specific state files the page reads, write access to `pwsentinel` UCI only, and the PassWall 2 backup is no longer web-readable.
- Removed dead options `test_direct_dns`, `top_dns_count`, `bypass_mark` (never read by any code) from the shipped config, the LuCI form and the installer migration; `install.sh` now fills in options added since your install instead of preserving the old file forever, and fails clearly when run without a checkout.
- LuCI: the quality card polls `health.json` every 30 s and re-renders in place; sparkline colours follow the configured thresholds; rollback runs in the background with a live log; a failed scheduler reload after Save is reported instead of silent; `health_history_size` got its missing form field.

### Documentation
- README (EN/FA), `docs/ARCHITECTURE.*` and `docs/TROUBLESHOOTING.*` rewritten from the code: quick start first, reference tables after, known limits stated plainly (Phase-1 CDN illusion, single-upstream subscriptions, restart cost). Removed stale claims (4-probe default, `failsafe_count`, "failover at failure #2", 170-node example).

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
