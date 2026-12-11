# PassWall Sentinel Architecture & Developer Reference

This document provides a technical breakdown of every module, OpenWrt integration point, asynchronous IPC contract, and runtime file used by **passwall-sentinel**.

---

## 1. Repository & Target Filesystem Map

| Repository Path | OpenWrt Target Path | Purpose |
| :--- | :--- | :--- |
| [`files/usr/bin/pwsentinel`](../files/usr/bin/pwsentinel) | `/usr/bin/pwsentinel` | CLI orchestrator, async subshell launcher (`start-bench`, `start-apply`), PID checks |
| [`files/usr/share/pwsentinel/main.lua`](../files/usr/share/pwsentinel/main.lua) | `/usr/share/pwsentinel/main.lua` | Lua entrypoint coordinating benchmarks, JSON report generation, UCI reads/writes |
| [`files/usr/share/pwsentinel/node_bench.lua`](../files/usr/share/pwsentinel/node_bench.lua) | `/usr/share/pwsentinel/node_bench.lua` | Two-phase PassWall 2 node tester (TCP/Jitter via `bindtodevice` + ephemeral SOCKS5 TTFB) |
| [`files/usr/share/pwsentinel/dns_bench.lua`](../files/usr/share/pwsentinel/dns_bench.lua) | `/usr/share/pwsentinel/dns_bench.lua` | Direct WAN 50-DNS auditor (UDP 53 poison check, TCP 53 poll, DoH 443 curl) |
| [`files/usr/share/pwsentinel/dns_list.lua`](../files/usr/share/pwsentinel/dns_list.lua) | `/usr/share/pwsentinel/dns_list.lua` | Curated Lua table of 40 foreign + 10 Iranian domestic resolvers |
| [`files/usr/share/pwsentinel/apply.lua`](../files/usr/share/pwsentinel/apply.lua) | `/usr/share/pwsentinel/apply.lua` | Atomic UCI snapshot backup, PassWall 2 config update/restart, rate-based health verifier (2-of-3 HTTPS probes), rollback |
| [`files/usr/share/pwsentinel/health.lua`](../files/usr/share/pwsentinel/health.lua) | `/usr/share/pwsentinel/health.lua` | Active-path quality sampler: N HTTPS probes through the live tunnel, RST/TLS/timeout classification, sliding success-rate history, optional guarded failover |
| [`files/usr/share/pwsentinel/failsafe.sh`](../files/usr/share/pwsentinel/failsafe.sh) | `/usr/share/pwsentinel/failsafe.sh` | Rate-based watchdog with hysteresis: acts only on confirmed low success-rate, never leaves PassWall 2 disabled |
| [`files/etc/config/pwsentinel`](../files/etc/config/pwsentinel) | `/etc/config/pwsentinel` | OpenWrt UCI configuration & latest saved winner metadata |
| [`files/etc/init.d/pwsentinel`](../files/etc/init.d/pwsentinel) | `/etc/init.d/pwsentinel` | Procd trigger & cron job installer (`/etc/crontabs/root`) |
| [`files/usr/share/luci/menu.d/luci-app-pwsentinel.json`](../files/usr/share/luci/menu.d/luci-app-pwsentinel.json) | `/usr/share/luci/menu.d/luci-app-pwsentinel.json` | Registers `Services -> PassWall Sentinel` in LuCI (`order: 55`) |
| [`files/usr/share/rpcd/acl.d/luci-app-pwsentinel.json`](../files/usr/share/rpcd/acl.d/luci-app-pwsentinel.json) | `/usr/share/rpcd/acl.d/luci-app-pwsentinel.json` | RPCD/UBUS ACL rules for UCI access, file read/write, and command execution |
| [`files/www/luci-static/resources/view/pwsentinel/overview.js`](../files/www/luci-static/resources/view/pwsentinel/overview.js) | `/www/luci-static/resources/view/pwsentinel/overview.js` | Modern LuCI JS view (`view.extend`) with live status cards, tables, and async log modals |

---

## 2. Asynchronous Web UI & RPCD Execution Model

On OpenWrt routers, synchronous HTTP execution via CGI/RPC faces two hard limits:
1. **`uhttpd` `script_timeout` (`60s`):** Long-running `/cgi-bin/cgi-exec` calls are killed at 60 seconds, dropping the browser XHR socket (`XHR request aborted by browser`).
2. **`rpcd` pipe wait (`30s`):** Calling a script via `ubus call file exec` blocks until the child closes stdout and stderr pipes. If a background subshell inherits those file descriptors (`( cmd ) &` without closing FDs), `rpcd` stalls for 30 seconds and returns `UBUS_STATUS_TIMEOUT` (code `7`).

### How Sentinel Solves Both Cleanly

```
[LuCI Browser JS]                                 [OpenWrt Router]
      │                                                   │
      ├── fs.exec('/usr/bin/pwsentinel', ['start-bench'])─┤ (returns "OK" in ~30ms via UBUS)
      │                                                   ├── forks subshell with FDs closed:
      │                                                   │   (lua main.lua check ... ) </dev/null >/dev/null 2>&1 &
      │                                                   └── writes PID to /var/run/pwsentinel/benchmark.pid
      │                                                       (Lua sets io.stdout:setvbuf("no"))
      │
      ├── setInterval(1000ms) ───────────────────────────► fs.read('/var/run/pwsentinel/benchmark.log')
      │     └── appends live terminal output into <pre>
      │
      └── sees "=== __BENCHMARK_COMPLETE__ ===" ──────────► renders "Refresh View & Show Tables" button
            (or every 5s after 10s polls bench-status == IDLE)
```

Both **Run Benchmark Now** (`start-bench` / `bench-status` / `benchmark.log`) and **Apply Recommendation** (`start-apply` / `apply-status` / `apply.log`) use this exact decoupled pattern, eliminating timeouts even when benchmarking 170+ nodes (90–120s) or restarting PassWall 2 (~39s).

---

## 3. RPCD ACL & LuCI State Loading

In [`overview.js`](../files/www/luci-static/resources/view/pwsentinel/overview.js):
- UCI configurations (`passwall2` and `pwsentinel`) are loaded via LuCI's native `uci.load()` API rather than raw `fs.read('/etc/config/...')`, because RPCD strictly protects `/etc/config/` from raw file reads.
- Benchmark results are read from `/var/run/pwsentinel/latest_benchmark.json`, with a catch fallback to `/tmp/run/pwsentinel/latest_benchmark.json` because OpenWrt mounts `/var/run` as a symlink to `/tmp/run`.
- [`luci-app-pwsentinel.json`](../files/usr/share/rpcd/acl.d/luci-app-pwsentinel.json) grants:
  - `read`: `cgi-io: ["exec"]`, `uci: ["pwsentinel", "passwall2"]`, `ubus.file: ["read", "exec"]`, `ubus.uci: ["get"]`, plus read/exec paths on `/var/run/pwsentinel/*`, `/tmp/run/pwsentinel/*`, and `/usr/bin/pwsentinel*`.
  - `write`: adds write access on `/var/run/pwsentinel/*` & `/tmp/run/pwsentinel/*`, exec on `/etc/init.d/pwsentinel*`, and `ubus.uci: ["get", "set", "commit"]`.

---

## 4. Node Benchmarking Internals (`node_bench.lua`)

### Filtering Input Nodes
Iterates over `passwall2` sections of type `nodes` that contain `address`, `port`, and `remarks`, excluding placeholder entries whose `remarks` match `"rulenode"`, `"Example"`, `"Front"`, `"Game"`, or `"1TB"`.

### Phase 1: Raw Interface-Bound TCP & Jitter
`test_tcp_and_jitter(host, port, iface)` runs `probe_tcp_once()` twice per node:
- Creates a non-blocking `nixio.socket("inet", "stream")`.
- Binds directly to the physical WAN interface (`s:setopt("socket", "bindtodevice", iface)`).
- Polls write readiness (`nixio.poll(fds, 1500)`).
- Computes `avg_rtt = (rtt1 + rtt2) / 2` and `jitter = math.abs(rtt2 - rtt1)`.
- Sorts reachable nodes ascending by `tcp_rtt`.

### Phase 2: Ephemeral SOCKS5 Proxy Test & Scoring
Up to `max_attempts = math.min(target_working * 6, #active_nodes)` (default max `30` nodes for `max_candidates = 5`) are deeply tested:
1. Launches `NO_REC_PROCESS=1 /usr/share/passwall2/app.sh run_socks flag='url_test_<id>' node='<id>' bind=127.0.0.1 socks_port=48950 config_file='url_test_<id>.json'`.
2. Sleeps `1` second, then curls `http://www.apple.com/library/test/success.html` (and falls back to `https://www.google.com/generate_204`) via `-x socks5h://127.0.0.1:48950` (`--connect-timeout 3 --max-time 5`), extracting `%{http_code}:%{time_starttransfer}`.
3. Kills any ephemeral process matching `url_test_<id>` via `busybox pgrep -af` and deletes `/tmp/etc/passwall2/*url_test_<id>*.*`.
4. Calculates composite score for `200`/`204` responses:
   $$\text{Score} = (\text{ttfb} \times 0.5) + (\text{tcp\_rtt} \times 0.3) + (\text{jitter} \times 0.5) + \text{Penalty}_{\text{CPU}}$$
5. **Fallback:** If zero nodes pass HTTP/HTTPS verification, Sentinel preserves the top `max_candidates` reachable Phase 1 nodes with `status = "TCP_ONLY"` and `score = tcp_rtt + (jitter * 0.5)`.

---

## 5. Direct DNS Auditor Internals (`dns_bench.lua`)

Tests all 50 resolvers in [`dns_list.lua`](../files/usr/share/pwsentinel/dns_list.lua) (`40` `foreign`, `10` `domestic`):
1. **UDP 53 (`test_udp_direct`):** Sends a 29-byte DNS A-record query for `example.com` via `nixio.socket("inet", "dgram")` bound to `iface` (`rcvtimeo`/`sndtimeo = 2`). Checks raw response payload bytes (`string.char(...)`) for hijacked fake-IP prefixes:
   - `188.114.98.*`
   - `10.10.34.*`
   - `10.10.35.*`
   If found, returns `POISONED`.
2. **TCP 53 (`test_tcp_direct`):** Non-blocking TCP handshake on port `53` bound to `iface` with `800 ms` poll timeout.
3. **DoH 443 (`test_doh_direct`):** Runs `curl -s --connect-timeout 1 --max-time 1.5 --interface <iface>` against `?dns=AAABAAABAAAAAAAAA3d3dwdleGFtcGxlA2NvbQAAAQAB`.

### Primary Selection Policy
- `best_doh`, `best_tcp`, `best_udp` are chosen exclusively from clean (`OK`, unpoisoned) `foreign` entries.
- `best_domestic` tracks the fastest clean Iranian resolver for reference display.
- `best_direct` comes from `best_foreign_udp or best_foreign_tcp or best_foreign_doh` unless `use_domestic_as_primary` is explicitly `'1'`.

---

## 6. Runtime State Files (`/var/run/pwsentinel/`)

| File | Description |
| :--- | :--- |
| `latest_benchmark.json` | Complete JSON report read by LuCI (`timestamp`, `best_*`, `nodes`, `dns`, counts) |
| `benchmark.log` / `benchmark.pid` | Live output stream and PID for async `start-bench` jobs |
| `apply.log` / `apply.pid` | Live output stream and PID for async `start-apply` jobs |
| `backup_passwall2.uci` | Snapshot of `/etc/config/passwall2` captured immediately before applying changes |
| `failsafe_count` | Counter tracking consecutive connectivity failures by `failsafe.sh` |
| `failsafe_triggered` | Timestamp marker written when emergency PassWall bypass engages |

### JSON Schema (`latest_benchmark.json`)
```json
{
  "timestamp": "YYYY-MM-DD HH:MM:SS",
  "total_nodes": 174,
  "reachable_nodes": 162,
  "best_node": { "id": "...", "remarks": "...", "protocol": "vless", "transport": "ws", "tcp_rtt": 50.4, "jitter": 23.4, "ttfb": 1248.7, "score": 651.1, "status": "OK" },
  "best_doh": { "name": "Cloudflare (1.1.1.1)", "ip": "1.1.1.1", "doh": "https://1.1.1.1/dns-query", "doh_time": 600.6, "doh_status": "OK" },
  "best_tcp": { "..." },
  "best_udp": { "..." },
  "best_direct": { "..." },
  "best_domestic": { "..." },
  "nodes": [ /* up to 5 ranked candidates */ ],
  "dns": [ /* 50 audited DNS records */ ]
}
```

---

## 7. Scheduler, Quality Sampler & Anti-Brick Watchdog (`init.d` + `health.lua` + `failsafe.sh`)

- [`/etc/init.d/pwsentinel`](../files/etc/init.d/pwsentinel) configures `/etc/crontabs/root` cleanly without spawning a competing procd polling loop (preventing race conditions):
  - Periodic benchmark per `check_interval` (`1h`, `2h`, `6h`, `12h`, `1d` at 04:00, `1w` Sunday 04:00).
  - Watchdog per `failsafe_check_interval` (`1m`, `2m` default, `5m`, `10m`).
- [`health.lua`](../files/usr/share/pwsentinel/health.lua) is the sampling engine:
  - Sends `health_probe_count` HTTPS probes (default 6, start target rotates each cycle) through the **live** tunnel, so it measures what clients actually experience rather than a direct-WAN TCP handshake.
  - Classifies every failure: `RESET`, `TLS_FAIL`, `TIMEOUT`, `DNS_FAIL`, `EMPTY_REPLY`, and appends `_AT_PROXY` when the TCP connect was accepted locally in <100 ms (the "first attempt fails" signature).
  - Computes a **success rate**, mapped to `HEALTHY` (≥ `health_min_success_pct`, default 80), `DEGRADED` (≥ `health_degrade_pct`, default 50), `BROKEN`, or `LINK_DOWN` when the WAN/gateway itself is unreachable.
  - Keeps a sliding history (`/var/run/pwsentinel/health_history.tsv`, up to `health_history_size` samples) and a consecutive-failure streak used for hysteresis.
  - Quarantines a probe target that fails while others succeed (TTL 30 min), so one filtered endpoint cannot masquerade as a broken tunnel; at least two targets always stay in rotation.
  - Writes `/var/run/pwsentinel/health.json` for the LuCI quality card. Exit codes: `0` healthy, `2` degraded, `3` broken, `4` link down.
- [`failsafe.sh`](../files/usr/share/pwsentinel/failsafe.sh) consumes that verdict:
  - `LINK_DOWN` is logged as an ISP/LTE fault and **never** blamed on the node.
  - Failover (`health --failover`) only runs when `health_auto_failover='1'` **and** the low-quality streak reaches `health_confirm_cycles` (default 2); the new node is re-sampled and rolled back if it does not clear the healthy threshold.
  - The optional last-resort bypass (`failsafe_emergency_disable='1'`, default **off**) disables PassWall 2 only when the tunnel stays broken while the direct link is fine, and always arms a detached timer that re-enables it after `failsafe_recover_after` minutes.
  - It is a no-op when `pwsentinel.main.enabled='0'`, when PassWall 2 is already disabled, or while a benchmark/apply run holds its PID file.
