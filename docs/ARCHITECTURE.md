# Architecture

How the pieces fit together, what each module promises its callers, and where the sharp edges are. User-facing behaviour is in the [README](../README.md); this page is for reading the code.

## File map

| In the repo | On the router | Role |
| :--- | :--- | :--- |
| `files/usr/bin/pwsentinel` | `/usr/bin/pwsentinel` | CLI dispatcher; background job launchers (`start-*`/`*-status`) |
| `files/usr/share/pwsentinel/main.lua` | `/usr/share/pwsentinel/main.lua` | Entry point: `check`, `apply`, `rollback`, `status`, `test-nodes`, `test-dns`, `health`, `failsafe` |
| `files/usr/share/pwsentinel/json.lua` | `/usr/share/pwsentinel/json.lua` | The one JSON encoder (and atomic JSON writer) used by every module |
| `files/usr/share/pwsentinel/state.lua` | `/usr/share/pwsentinel/state.lua` | Shared state paths, atomic text writes, state-dir creation |
| `files/usr/share/pwsentinel/net.lua` | `/usr/share/pwsentinel/net.lua` | Shared TCP/curl probes and curl failure classification |
| `files/usr/share/pwsentinel/defaults.lua` | `/usr/share/pwsentinel/defaults.lua` | Single source of truth for UCI defaults |
| `files/usr/share/pwsentinel/config_migrate.lua` | `/usr/share/pwsentinel/config_migrate.lua` | Upgrade-time UCI merge (fill missing, prune dead options) |
| `files/usr/share/pwsentinel/node_bench.lua` | `/usr/share/pwsentinel/node_bench.lua` | Two-phase node tester (WAN TCP/jitter, then ephemeral SOCKS5 TTFB) |
| `files/usr/share/pwsentinel/dns_bench.lua` | `/usr/share/pwsentinel/dns_bench.lua` | 50-resolver WAN audit (UDP poison check, TCP 53, DoH timing) |
| `files/usr/share/pwsentinel/dns_list.lua` | `/usr/share/pwsentinel/dns_list.lua` | 40 foreign + 10 Iranian resolver table |
| `files/usr/share/pwsentinel/apply.lua` | `/usr/share/pwsentinel/apply.lua` | Snapshot, apply node/DoH/direct-DNS, restart, verify, rollback |
| `files/usr/share/pwsentinel/health.lua` | `/usr/share/pwsentinel/health.lua` | Active-tunnel quality sampler; optional guarded failover |
| `files/usr/share/pwsentinel/failsafe.sh` | `/usr/share/pwsentinel/failsafe.sh` | Rate-based watchdog with hysteresis and opt-in bypass |
| `files/etc/config/pwsentinel` | `/etc/config/pwsentinel` | UCI settings + last recommendations |
| `files/etc/init.d/pwsentinel` | `/etc/init.d/pwsentinel` | Cron maintenance + bypass recovery on start |
| `files/usr/share/luci/menu.d/luci-app-pwsentinel.json` | same path | LuCI menu entry (`Services → PassWall Sentinel`, order 55) |
| `files/usr/share/rpcd/acl.d/luci-app-pwsentinel.json` | same path | RPCD ACL for the page |
| `files/www/luci-static/resources/view/pwsentinel/overview.js` | same path | LuCI view |

## Module interfaces

Each module is small on purpose: a Lua file returning a table with one entry point. The test surface is that entry point — everything else is private.

### `main.lua` — dispatch and reporting

- Parses `arg` strictly: unknown actions, and unknown options for `check`/`health`, exit 1.
- `check` writes `latest_benchmark.json` atomically, persists `best_*` to UCI, optionally applies (only when a deep-tested winner exists), and samples health **last** so the card describes the node active at exit.
- `test-nodes`/`test-dns` honour `direct_interface` (and `max_nodes_to_test`) exactly like `check`.

### `json.lua` — one encoder

Exported: `encode(value)`, `write_file(path, value)`.

- Escapes quotes, backslash and all control characters (`\u00XX`). The previous private copies disagreed here: `main.lua` used `%q`, which emits `"\<newline>"` for an embedded newline — invalid JSON that blanked the whole dashboard card.
- `write_file` writes `path.tmp` then renames, so LuCI polling never reads a torn file. Empty tables encode as `[]`; the UI treats `errors` accordingly.

### `node_bench.lua`

`run({iface, max_candidates, quiet})` → `{best_node, candidates, total_nodes, reachable_nodes}` (or `nil, err`).

- Phase 1: two `nixio` non-blocking connects bound to `iface` (`bindtodevice`), 1500 ms poll, average RTT and `|Δ|` jitter.
- Phase 2 order is `tcp_rtt + cpu_penalty` (the same penalty as scoring), so light transports are deep-tested before grpc/xhttp/h3 instead of pure ping order — on CDN subscriptions every endpoint answers in ~115-125 ms and ping alone spends the whole attempt budget on heavy transports.
- Phase 2: for each candidate, `app.sh run_socks` on a **per-process** port (`48950 + pid % 10000`) with a per-process flag (`url_test_<id>_<pid>`), wait until the listener accepts (poll, max ~3 s — a fixed `sleep 1` mis-scored slow starts), curl for TTFB, then kill exactly that flag's processes. Per-process port+flag is what makes overlapping UI/cron/CLI runs safe: no shared listener to measure the wrong node through, no cross-run kills.
- Input filter: sections of type `nodes` with address/port/remarks, excluding the `examplenode` placeholder (by section name or `Example…` remark), traffic-info remarks (`…/1TB` style), and the `rulenode` shunt node. Legitimate names containing "Front"/"Game" are no longer dropped.
- If nothing passes Phase 2, candidates are returned as `TCP_ONLY` for display and `best_node` stays **nil** — an unverified node is never persisted as the recommendation or auto-applied.

### `dns_bench.lua`

`run({iface, allow_domestic_as_primary, quiet})` → `{results, best_doh, best_tcp, best_udp, best_domestic, best_direct}`.

- UDP 53: raw A-query for `example.com`, checks reply bytes for `188.114.98.*`, `10.10.34.*`, `10.10.35.*` → `POISONED`.
- TCP 53: non-blocking handshake, 800 ms poll. DoH 443: `curl --interface <iface>`.
- `io.popen` failures are guarded (a nil handle used to crash the whole `check` before anything was saved).
- `best_direct` = best foreign UDP, else TCP, else DoH (domestic only with the opt-in). Only a UDP winner is ever *applied* as direct DNS (see `apply.lua`); the rest stays advisory.

### `health.lua`

`run({json, quiet, failover})` → `{code, verdict, rate, failover, payload}`; `{skipped=true, code=75}` when the lock is held.

Sampling: `health_probe_count` HTTPS requests through the live tunnel, start target rotating by history length so the extra probe does not always hit the same endpoint. Curl exit codes map to `RESET`/`TLS_FAIL`/`TIMEOUT`/`DNS_FAIL`/…, with `_AT_PROXY` appended when the local connect was accepted in <100 ms and TLS never started.

Verdict, in order:

1. `rate >= health_min_success_pct` → `HEALTHY` (checked first: a high rate through the tunnel beats a silent ICMP gateway),
2. baseline down (`wan_up` false: WAN interface down, or both gateway and 1.1.1.1 ICMP silent) → `LINK_DOWN`,
3. `rate >= health_degrade_pct` → `DEGRADED`, else `BROKEN`.

Numbers from UCI are clamped (probes 2–12, percentages ordered, history 24–10000). Probe targets must be `https://` URLs without shell-significant characters; anything else is dropped and the built-in defaults are used.

Quarantine is cross-cycle: a target with zero successes in two consecutive cycles — while the overall rate is ≥60% and at least one other target works — is skipped for 30 minutes. At least two targets always remain in rotation. (The first version counted within-cycle probes; with 3 targets and 4 probes the middle target only ever got one probe, so a consistently filtered endpoint pinned the rate at 75% forever.)

Failover (`--failover` + `health_auto_failover='1'` + streak ≥ `health_confirm_cycles` + not in cooldown): pick the first node in `latest_benchmark.json` whose object has `status="OK"` and which still exists in PassWall 2 UCI. The scan extracts `id` and `status` independently per object — Lua `pairs()` order is not stable, so the old "id before status" regex could return the worst node in the report. Apply, re-sample, keep only if the new rate clears the healthy threshold; otherwise restore the snapshot and arm a 30-minute cooldown. `health.json` is written **after** failover (with the new node, samples and a zeroed streak), so the card never shows the node just switched away from.

Locking: `mkdir` lock in `/var/run/pwsentinel/health.lock` with pid+token; release removes it only if the token still matches. A contender that finds no pid yet waits a second instead of stealing a just-created lock. State writes (`health.json`, history, streak, quarantine) go through atomic temp+rename.

### `apply.lua`

`apply(node_id, doh_url, doh_ip, direct_dns)` → `true, msg` / `false, msg`. `direct_dns` is `{ip=…, protocol="udp"}` (a plain IPv4 string is also accepted and treated as UDP).

- Validates before touching anything: node id `^[%w_%-]+$`, DoH URL is `https://` without quotes/whitespace, direct IP is a real IPv4.
- Snapshot first: `/etc/config/passwall2` → `/etc/pwsentinel/backup_passwall2.uci` (tmp+rename, mode 600), previous snapshot rotated to `.prev.uci`, mirrored to the legacy `/var/run` path. The persistent location is the point: `/var/run` is tmpfs, so the old backup vanished on reboot while rollback still referenced it.
- Sets `rulenode.default_node`, `remote_dns_doh`/`remote_dns_protocol`, and — only for a verified UDP winner — `direct_dns`/`direct_dns_protocol`. (`get_direct_dns` in PassWall 2's `app.sh` reads exactly those two keys when the protocol is `udp`/`tcp`.)
- Restart, then verify until **two** HTTPS probes succeed or 25 s elapse. One probe on a 50%-lossy path is a coin flip; there is deliberately no plain-HTTP fallback, which would hide a broken TLS handshake.
- `restore_backup()` copies the snapshot back (persistent file first, legacy second) and restarts. PassWall 2's `reload` is a full restart; the code calls `restart` explicitly.

### `failsafe.sh` + init script

Rate-based watchdog. It takes its own `mkdir` lock, refuses to run while a benchmark/apply pid is alive or PassWall 2 is already off, validates/clamps every numeric UCI value, and reads the health exit code:

- `0` healthy → nothing. `75` skipped → nothing (a busy sampler is not evidence of health *or* of breakage; the old code treated it as healthy and reset nothing).
- `4` `LINK_DOWN` → log only; the LTE/WAN link is never blamed on the node.
- `2`/`3` with streak ≥ `health_confirm_cycles` and `health_auto_failover='1'` → `health --failover` (which re-verifies and can roll back; a 75 is reported as skipped, not as success).
- Streak ≥ `failsafe_loss_threshold` and `failsafe_emergency_disable='1'` → write `/etc/config/.pwsentinel_bypass`, disable PassWall 2, reload, and arm a detached timer that re-enables it after `failsafe_recover_after` minutes. `init.d/pwsentinel:start_service` checks the marker on every start (recovery runs even when the app is disabled) and re-enables PassWall 2 there, so a reboot inside the bypass window cannot leave the router proxy-less forever — the failure mode of the previous version, whose only recovery was the timer dying with the reboot.

The init script maintains cron only. `setup_cron` removes lines invoking `/usr/bin/pwsentinel` (not any line merely containing the word), writes the benchmark line (`check_interval`) and watchdog line (`failsafe_check_interval`), and reloads cron **including when disabled** — otherwise turning the app off in LuCI left a scheduled benchmark running. Unknown interval values fall back to the defaults with a log line.

### Shared modules: `state`, `net`, `defaults`, `config_migrate`

- `state.lua` owns every path under `/var/run/pwsentinel/` and `/etc/pwsentinel/` plus atomic text writes (temp file + rename). `main`, `health` and `apply` import their constants and helpers from it instead of re-declaring them.
- `net.lua` owns the probes: `probe_tcp_once` (used by both `node_bench` Phase 1 and the `dns_bench` TCP-53 check), `curl_fields` (timing fields for the health sampler) and `classify_curl` (curl exit code -> failure label). `nixio` is required lazily inside the probe so the pure classifier can be unit-tested without OpenWrt.
- `defaults.lua` is the single source of truth for UCI defaults. Lua fallbacks read from it, the installer fills missing UCI keys from it (`config_migrate.merge`), and `scripts/check.sh` fails if the shipped UCI file, the LuCI form defaults or the `failsafe.sh` fallback literals drift from it.
- `config_migrate.lua` takes a UCI cursor (so it is testable with a fake): `merge` adds missing keys without touching existing values, `prune_dead` removes `test_direct_dns`/`top_dns_count`/`bypass_mark`. The installer backs up the current config to `/etc/pwsentinel/config-backup-<timestamp>.uci` before running it, and syntax-checks every shipped Lua/shell file (preflight) before copying anything.

## Async LuCI model

Two hard limits shape the UI: `uhttpd` kills CGI after 60 s (`script_timeout`), and `rpcd` waits up to 30 s for a spawned child's pipes to close (`UBUS_STATUS_TIMEOUT`).

So every long action (benchmark, health, apply, rollback) goes through a `start-*` launcher that returns `OK` immediately:

```text
browser ──fs.exec──▶ pwsentinel start-bench ──▶ OK (~30 ms)
                        └─ (lua main.lua check …) </dev/null >/dev/null 2>&1 &
                           pid → /var/run/pwsentinel/benchmark.pid
browser ──fs.read──▶ benchmark.log   (every 1 s, into the modal)
browser ──fs.exec──▶ bench-status    (fallback: RUNNING / IDLE)
```

The subshell closes all three standard streams, `main.lua` disables stdout buffering (`setvbuf("no")`), and completion is detected by the `=== __*_COMPLETE__ ===` marker or the status fallback. The quality card also polls `health.json` every 30 s and re-renders in place when the timestamp changes (interval cleared when the view leaves the DOM).

## State files and JSON

Runtime state in `/var/run/pwsentinel/` (tmpfs): `latest_benchmark.json`, `health.json`, `health_history.tsv`, `health_streak`, `health_quarantine`, `health_cooldown`, `benchmark|apply|health|rollback.log/.pid`, `failsafe_triggered`. Persistent: `/etc/pwsentinel/backup_passwall2.uci{,.prev.uci}`, `/etc/config/.pwsentinel_bypass`.

`latest_benchmark.json`:

```json
{
  "timestamp": "2026-12-11 07:38:00",
  "total_nodes": 109, "reachable_nodes": 108,
  "best_node": { "id": "C5WG5tHp", "remarks": "…", "protocol": "vless", "transport": "ws",
                 "tcp_rtt": 119.1, "jitter": 8.2, "ttfb": 1213.6, "score": 646.6, "status": "OK" },
  "best_doh": { "name": "Cloudflare (1.1.1.1)", "ip": "1.1.1.1", "doh": "https://1.1.1.1/dns-query",
                "doh_time": 589.7, "doh_status": "OK" },
  "best_tcp": { }, "best_udp": { }, "best_direct": { }, "best_domestic": { },
  "nodes": [ ], "dns": [ ]
}
```

`health.json`:

```json
{
  "timestamp": "…", "node": { "id": "…", "name": "…" },
  "probe_count": 6, "success": 5, "success_rate": 83, "verdict": "HEALTHY",
  "consecutive_failures": 0, "thresholds": { "healthy": 80, "degraded": 50 },
  "link": { "wan_up": true, "wan_state": "up", "gateway": "192.168.0.1",
            "gateway_ok": true, "inet_ok": true },
  "errors": { "TLS_FAIL_AT_PROXY": 1 },
  "samples": [ { "url": "…", "code": "204", "connect_ms": 5, "tls_ms": 1063,
                 "total_ms": 1258, "rc": 0, "state": "OK", "ok": true } ],
  "history": [ { "time": "…", "ok": 5, "total": 6, "rate": 83,
                 "verdict": "HEALTHY", "node": "…" } ],
  "failover": { "from": "…", "to": "…", "rate_after": 100 }
}
```

`failover_attempt` (with `applied`/`rolled_back`) appears instead when an attempt was made and not kept.

## ACL

`luci-app-pwsentinel.json` grants read access to `pwsentinel` and `passwall2` UCI plus only the specific state files the page reads (benchmark/health JSON and the four job logs, under both `/var/run` and `/tmp/run`), and exec on `/usr/bin/pwsentinel*`. Write access covers `pwsentinel` UCI only — the page never writes PassWall 2 UCI (the root-side scripts do that), and `backup_passwall2.uci` is deliberately not readable through the ACL.
