# PassWall Sentinel

A Lua + POSIX shell package for OpenWrt routers running PassWall 2. It benchmarks the nodes and DNS servers in your subscription from the WAN interface, measures how many new connections actually succeed through the tunnel that is active right now, and applies a new node/DNS only behind a backup with automatic rollback.

Use it when PassWall 2 picks a node by ping alone and you keep getting "the first attempt fails, the second works" behaviour — that pattern is a node that drops a large share of new connections, and a single `curl` will call it healthy half the time.

[Architecture](docs/ARCHITECTURE.md) · [Troubleshooting](docs/TROUBLESHOOTING.md) · [نسخه فارسی](README.fa.md) · [Changelog](CHANGELOG.md)

## Requirements

- OpenWrt 19.07–25.x with PassWall 2 (`Xray` or `sing-box` backend) already installed and working.
- `curl` — the installer installs it with `apk`/`opkg` if missing.
- The usual LuCI Lua stack (`uci`, `nixio`) that ships with OpenWrt.

Nothing is compiled and no Python or Node runs on the router.

## Quick start

Install from a cloned checkout or an extracted release tarball on the router. `install.sh` must run inside the extracted tree — running the script on its own, without `./files`, fails with a message instead of half-installing. No git? Download the tarball from the [latest release](https://github.com/mortezabahmani/passwall-sentinel/releases/latest), extract it on the router, and run the same command inside it.

```sh
git clone https://github.com/mortezabahmani/passwall-sentinel.git
cd passwall-sentinel
sh install.sh
```

What it does, in order: preflight syntax-checks every Lua module and shell script before copying anything; backs up an existing `/etc/config/pwsentinel` to `/etc/pwsentinel/config-backup-<timestamp>.uci`; copies the CLI, Lua modules, init script, RPCD ACL and LuCI view into place and creates `/etc/pwsentinel/` for persistent backups; keeps any UCI values you already have and only fills in options that are missing (from `defaults.lua`, via `config_migrate.lua`); removes three options that never had an effect (`test_direct_dns`, `top_dns_count`, `bypass_mark`); enables the service, clears the LuCI caches, and smoke-tests `pwsentinel version`.

A fresh install has `pwsentinel.main.enabled='0'`, so nothing is scheduled yet. Open **Services → PassWall Sentinel** in LuCI and:

1. **⚡ Run Benchmark Now** — tests every node and 50 DNS servers without touching the active tunnel. The result is a recommendation, nothing is switched.
2. **🩺 Health Check** — measures the node that is active *right now* (see [Health](#health-the-active-tunnel)).
3. **✅ Apply Recommendation** — only when the ranking looks right. This restarts PassWall 2, so every client on the LAN drops for roughly 40 seconds. The previous `/etc/config/passwall2` is saved first; if the new path does not verify, the snapshot is restored automatically.

If you close LuCI and come back later, the **⏪ Rollback Snapshot** button restores that saved snapshot (also in the background, with a live log).

From the CLI the same sequence is:

```sh
pwsentinel check
pwsentinel health
pwsentinel apply
pwsentinel rollback
```

### Turning on scheduling

Scheduling is opt-in. In the LuCI **General Settings** tab, tick **Enable Sentinel**, or from SSH:

```sh
uci set pwsentinel.main.enabled='1'
uci commit pwsentinel
/etc/init.d/pwsentinel restart
```

That installs two cron lines: the benchmark every `check_interval`, and the watchdog every `failsafe_check_interval`. Even then, the watchdog only *reports* unless you separately enable automatic failover or the emergency bypass (both default off — see [Watchdog](#watchdog-and-scheduling)).

## How the pieces fit

The top half is the recommend-then-apply path. The bottom half measures whatever tunnel is live right now; sampling is independent of that order (button, CLI, or cron), and an opted-in failover loops back into `apply.lua` along the right edge.

```text
  ┌────────────────────────────────────────────┐
  │  check (node_bench + dns_bench)            │
  │  WAN iface, outside the active tunnel      │
  └────────────────────────────────────────────┘
                         │ ranking + best_*
                         ▼
  ┌────────────────────────────────────────────┐
  │  latest_benchmark.json + UCI best_*        │
  └────────────────────────────────────────────┘
                         │ apply: manual, or auto_apply
                         ▼
  ┌────────────────────────────────────────────┐
  │  apply.lua                                 │
  │  snapshot first; set node / DoH /          │◀─────────────┐
  │  direct DNS (UDP-verified only)            │              │
  └────────────────────────────────────────────┘              │
                         │ commit UCI, restart                │
                         ▼                                    │
  ┌────────────────────────────────────────────┐              │
  │  restart PassWall 2, then verify           │              │
  │  ok: keep new node · fail: rollback        │              │
  └────────────────────────────────────────────┘              │
                         │ fail: restore snapshot             │
                         ▼                                    │
  ┌────────────────────────────────────────────┐              │
  │  on verify fail: restore snapshot          │              │
  │  + restart                                 │              │
  └────────────────────────────────────────────┘              │
                         │ previous node live again           │ failover (opt-in)
                         ▼                                    │ reuses apply path
  ┌────────────────────────────────────────────┐              │
  │  active tunnel (live node now)             │              │
  └────────────────────────────────────────────┘              │
                         │ probed by                          │
                         ▼                                    │
  ┌────────────────────────────────────────────┐              │
  │  health.lua                                │              │
  │  N HTTPS probes, success rate, verdict     │              │
  │  HEALTHY / DEGRADED / BROKEN / LINK_DOWN   │              │
  └────────────────────────────────────────────┘              │
                         │ health.json; exit 0/2/3/4/75       │
                         ▼                                    │
  ┌────────────────────────────────────────────┐              │
  │  failsafe.sh (cron watchdog)               │              │
  │  hysteresis on confirmed low rate          │──────────────┘
  │  LINK_DOWN or exit 75: log only            │
  └────────────────────────────────────────────┘
```

Component flow, not a required sequence — health sampling can run before or after any step above. Based on the current code in `main.lua`, `apply.lua`, `health.lua` and `failsafe.sh`.

### Benchmark

`node_bench.lua` runs in two phases:

- **Phase 1** opens two non-blocking TCP connections to every node endpoint, bound to `direct_interface` (default `wan`) with `SO_BINDTODEVICE`, and records average RTT and jitter (`|rtt2 − rtt1|`).
- **Phase 2** deep-tests the fastest candidates through a temporary SOCKS5 listener that PassWall 2 itself starts (`app.sh run_socks` on `127.0.0.1`, per-process port), and measures real time-to-first-byte. It keeps going until `max_nodes_to_test` working nodes are found or `max_nodes_to_test × 6` candidates have been tried. Candidates are deep-tested in ping-plus-CPU-penalty order, so light transports (ws/raw/httpupgrade) are tested before grpc/xhttp/h3 — on CDN subscriptions ping alone would burn the whole budget on heavy transports.

Each working candidate gets a composite score. Lower is better.

```text
score = TTFB×0.5 + tcp_rtt×0.3 + jitter×0.5 + cpu_penalty
```

| Transport/protocol | Penalty |
| :--- | ---: |
| `raw` / `tcp` / `ws` / `httpupgrade` (VLESS, Trojan) | 0 |
| `vmess` | +80 |
| `xhttp` / `splithttp` | +100 |
| `grpc` | +120 |
| `quic` / `h3` / `hysteria` | +180 |

The penalty exists because on a 716 MHz ARMv7 router a low ping on a heavy transport still melts the CPU under load.

Two behaviours worth knowing:

- If **no** node passes the deep test, the Phase-1 survivors are still shown with status `TCP_ONLY` so the table is not empty — but they are never saved as the recommended node and never auto-applied. A `TCP_ONLY` row means "TCP connects; the proxy path itself was not verified".
- Phase 1 measures the *endpoint*, which for CDN-fronted nodes is the CDN edge near you. That makes every CDN node look fast and similar. The ranking is a shortlist, not a verdict — the health sampler below is the verdict, and it runs through the real tunnel.

`dns_bench.lua` tests the 50 resolvers in `dns_list.lua` (40 foreign, 10 Iranian) three ways, all on the WAN interface: raw UDP 53 (the reply payload is checked for the known fake-IP prefixes `188.114.98.*`, `10.10.34.*`, `10.10.35.*` and flagged `POISONED`), TCP 53 handshake, and DoH 443 timing. Domestic resolvers are tested for reference only and are not selected as primary unless `use_domestic_as_primary='1'`.

### Health: the active tunnel

`health.lua` sends `health_probe_count` HTTPS requests (default 6) through the tunnel that is active at that moment and reports the success rate. Each failure is classified from the curl exit code and timings:

| Label | Meaning |
| :--- | :--- |
| `RESET` | connection reset (curl 56) |
| `TLS_FAIL` | TLS handshake failed (35) |
| `TIMEOUT` | connect/total timeout (28) |
| `DNS_FAIL` | name resolution failed (6) |
| `CONNECT_REFUSED`, `EMPTY_REPLY`, `SEND_FAIL`, `ERR_<n>` | the matching curl failure |
| `..._AT_PROXY` | the TCP connect was accepted locally in under 100 ms and then died — the "first attempt fails" signature |

Verdicts: `HEALTHY` at or above `health_min_success_pct` (default 80), `DEGRADED` at or above `health_degrade_pct` (default 50), otherwise `BROKEN`. If the WAN interface/gateway/ICMP baseline is down *and* the probes failed, the verdict is `LINK_DOWN` instead — a dead LTE link is never reported as a bad node. Note the ordering: a high probe success rate wins over a silent ICMP gateway, because traffic actually flowing through the tunnel is stronger evidence than a ping.

Every cycle is appended to `/var/run/pwsentinel/health_history.tsv`; the LuCI card shows the last 20 samples as a sparkline and refreshes itself every 30 seconds when a new sample lands, so you do not have to reload the page. If a probe target fails two cycles in a row while the others succeed, it is quarantined for 30 minutes — one filtered endpoint should not drag the rate down (at least two targets always stay in rotation).

Exit codes: `0` healthy, `2` degraded, `3` broken, `4` link down, `75` skipped because another sampler run holds the lock.

### Apply and rollback

`apply.lua` validates its inputs, snapshots `/etc/config/passwall2` to `/etc/pwsentinel/backup_passwall2.uci` (mode 600, previous generation kept as `backup_passwall2.prev.uci`, mirrored to the old `/var/run` path for continuity), sets `passwall2.rulenode.default_node`, the remote DoH, and the direct DNS **only if** the winning direct resolver passed the UDP poison check (stored as `best_direct_dns_protocol`; a TCP-only or DoH-only winner stays advisory), commits, restarts PassWall 2, and probes until two HTTPS requests succeed or 25 seconds pass. On failure it restores the snapshot and restarts again.

`pwsentinel rollback` copies the snapshot back and restarts. In LuCI it runs in the background like apply, so the ~40 second restart does not trip the rpcd timeout.

### Watchdog and scheduling

`/etc/init.d/pwsentinel` only maintains `/etc/crontabs/root`: one benchmark line (`check_interval`) and one watchdog line (`failsafe_check_interval` 1m/2m/5m/10m). Turning the app off removes both lines and reloads cron.

`failsafe.sh` runs `pwsentinel health` and acts on the verdict with hysteresis (`health_confirm_cycles` consecutive low-quality cycles):

1. `LINK_DOWN` or a lock-skipped sample (exit 75): log only, no action.
2. Confirmed low quality and `health_auto_failover='1'`: switch to the next node from the last benchmark that both passed the deep test *and* still exists in PassWall 2, re-sample the new path, and roll back if it does not clear the healthy threshold. A failed attempt arms a 30-minute cooldown so a dead upstream cannot restart PassWall 2 every cycle.
3. Still broken past `failsafe_loss_threshold` and `failsafe_emergency_disable='1'` (both gates are off by default): PassWall 2 is disabled temporarily. Before that happens a persistent marker is written to `/etc/config/.pwsentinel_bypass`; a detached timer re-enables PassWall 2 after `failsafe_recover_after` minutes, and if the router reboots inside that window the init script sees the marker on start and re-enables it. The bypass therefore cannot outlive a reboot.

## CLI reference

| Command | What it does |
| :--- | :--- |
| `pwsentinel check [--auto\|--quiet]` | Full benchmark + DNS audit; saves the report and recommendations. `--auto` also applies. `--quiet` suppresses the per-node/per-DNS tables (the summary and apply steps still print). |
| `pwsentinel health [--json\|--quiet\|--failover]` | One quality sample of the active tunnel. `--failover` only acts when `health_auto_failover='1'`. |
| `pwsentinel status` | Active node/DoH, mode, last run, latest recommendations. |
| `pwsentinel apply` | Apply the saved recommendation with snapshot, restart, verification, rollback. |
| `pwsentinel rollback` | Restore the snapshot and restart PassWall 2. |
| `pwsentinel test-nodes` | Node benchmark only (honours `direct_interface` and `max_nodes_to_test`). |
| `pwsentinel test-dns` | DNS audit only. |
| `pwsentinel failsafe` | One watchdog cycle. |
| `pwsentinel start-bench` / `bench-status` | Background benchmark for LuCI; prints `OK`/`ALREADY_RUNNING`, status `RUNNING`/`IDLE`. |
| `pwsentinel start-health` / `health-status` | Background health sample. |
| `pwsentinel start-apply` / `apply-status` | Background apply. |
| `pwsentinel start-rollback` / `rollback-status` | Background rollback. |
| `pwsentinel version` | Version string. |

Unknown commands and options exit with code 1.

## Configuration (`/etc/config/pwsentinel`)

```uci
config settings 'main'
    option enabled '0'                  # 1: cron benchmark + watchdog scheduling
    option auto_apply '0'               # 1: check applies the winner itself
    option check_interval '6h'          # benchmark cron: 1h 2h 6h 12h 1d 1w
    option max_nodes_to_test '5'        # deep-test until this many working nodes
    option direct_interface 'wan'       # interface for direct probes
    option failsafe_enabled '1'         # watchdog on/off
    option failsafe_check_interval '2m' # watchdog cron: 1m 2m 5m 10m
    option failsafe_loss_threshold '3'  # confirmed cycles before optional bypass
    option failsafe_emergency_disable '0' # 1: allow temporary bypass (see above)
    option failsafe_recover_after '15'  # minutes until a bypass re-enables itself
    option health_probe_count '6'       # probes per health cycle (2-12)
    option health_min_success_pct '80'  # >= is HEALTHY
    option health_degrade_pct '50'      # >= is DEGRADED, below is BROKEN
    option health_confirm_cycles '2'    # hysteresis before any action
    option health_history_size '720'    # samples kept (720 ≈ 1 day at 2 min)
    option health_auto_failover '0'     # 1: allow health --failover to switch nodes
    option health_targets 'https://cp.cloudflare.com/generate_204,https://www.google.com/generate_204,https://connectivitycheck.gstatic.com/generate_204'
    option use_domestic_as_primary '0'  # 1: domestic DNS may become primary (not advised)
    # state written by check (do not edit by hand):
    option last_run_time ''
    option best_node_id ''
    option best_node_name ''
    option best_doh_url ''
    option best_doh_ip ''
    option best_direct_dns ''
    option best_direct_dns_protocol ''
```

Values are clamped to sane ranges in code (probe count 2–12, percentages ordered degrade < healthy, and so on), so a typo in UCI degrades to a default instead of a false `BROKEN` verdict. The shipped defaults live in `files/usr/share/pwsentinel/defaults.lua` (`scripts/check.sh` verifies they, this file, the LuCI form defaults and the `failsafe.sh` fallbacks all agree).

## State files

Runtime state lives in `/var/run/pwsentinel/` (tmpfs — gone on reboot, by design):

| File | Contents |
| :--- | :--- |
| `latest_benchmark.json` | benchmark report read by LuCI |
| `health.json` | latest quality sample (verdict, rate, errors, last 20 history rows, link baseline) |
| `health_history.tsv` | one row per sample: time, ok, total, rate, verdict, node |
| `health_streak`, `health_quarantine`, `health_cooldown` | sampler bookkeeping |
| `benchmark.log/.pid`, `apply.log/.pid`, `health.log/.pid`, `rollback.log/.pid` | background job logs and LuCI polling |
| `failsafe_triggered` | marker while an emergency bypass is active |

Persistent files: `/etc/pwsentinel/backup_passwall2.uci` (+ `.prev.uci`), `/etc/config/.pwsentinel_bypass` (only while a bypass is active), and `/etc/pwsentinel/config-backup-<timestamp>.uci` (the installer's backup of your previous pwsentinel UCI).

## Limits worth knowing

- The health sampler measures **new** connections. Existing sessions keep working on a bad node until they reconnect, which is exactly the failure users feel as "works after a retry".
- Phase 1 of the benchmark measures the node *endpoint*. For CDN-fronted subscriptions all endpoints sit on nearby CDN edges, so Phase 1 cannot separate them — Phase 2 and the health rate can.
- If every candidate in the subscription shares the same broken upstream (for example one CDN worker), no amount of switching inside that set will fix the rate. The sampler will say `DEGRADED`/`BROKEN` honestly; the fix is a different upstream, not more failover.
- PassWall 2 restarts take ~40 s and drop every client. That is the cost of apply, failover and rollback, and the reason automatic failover is opt-in.
- `9999`-style scoring is a ranking heuristic for weak CPUs, not a capacity model. On a strong router it mostly reorders by TTFB.

## More docs

- [Architecture](docs/ARCHITECTURE.md) — module interfaces, JSON schemas, locks, ACL.
- [Troubleshooting](docs/TROUBLESHOOTING.md) — permission errors, stale cards, `LINK_DOWN` vs `BROKEN`, bypass recovery, rollback problems.
- [Contributing](CONTRIBUTING.md) — `scripts/check.sh` and the unit tests, how releases are cut locally (no GitHub Actions), and router-testing cautions.

## License

CC BY-NC-SA 4.0 — personal, community and educational use; no commercial sale or paid bundling; credit and link back to `mortezabahmani/passwall-sentinel`. See [LICENSE](LICENSE).
