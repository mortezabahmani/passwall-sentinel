# PassWall Sentinel 🛡️⚡

> **Autonomous Failsafe Watchdog & Isolated Benchmark Engine for OpenWrt & PassWall 2**  
> *Self-healing router co-pilot with direct WAN interface-bound probing, active DNS poisoning detection, CPU-aware protocol scoring, async LuCI streaming, and armed rollback.*

[![OpenWrt](https://img.shields.io/badge/OpenWrt-19.07%20--%2025.x%2B-blue.svg?logo=openwrt&logoColor=white)](https://openwrt.org)
[![Architecture](https://img.shields.io/badge/Architecture-Universal%20(ARM%20%7C%20MIPS%20%7C%20x86)-orange.svg)]()
[![Interface](https://img.shields.io/badge/LuCI-Modern%20JS%20Web%20UI-green.svg)]()
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-red.svg)](LICENSE)

[**نسخه فارسی (Persian README)**](README.fa.md) • [**Architecture Deep Dive**](docs/ARCHITECTURE.md) • [**Troubleshooting Guide**](docs/TROUBLESHOOTING.md) • [**Changelog**](CHANGELOG.md)

---

## 🎯 Why PassWall Sentinel?

Running **PassWall 2** (`Xray` / `sing-box`) directly on an OpenWrt router gives every phone, TV, and laptop on your LAN seamless access without client apps—until real-world ISP conditions break it:

1. **Midnight Node Blackouts:**  
   Your active proxy node or CDN IP gets blocked or throttled overnight. Every device on the network drops offline until someone logs into LuCI and tests nodes one by one.
2. **DNS Poisoning & Multi-Second Lag:**  
   Plaintext UDP port 53 queries get hijacked with fake IPs by ISP middleboxes, while blocked or slow DoH resolvers add 1.5–2 seconds of stall before a page starts loading.
3. **Low-Power Router CPU Bottlenecks:**  
   Subscriptions often pick heavy protocols (gRPC multiplexing, userspace QUIC/Hysteria, or double-layered encryption). A modest 716 MHz ARMv7 or MIPS router overheats, throttles, and drops packets.
4. **Fear of Locking Yourself Out:**  
   Applying a broken node or DNS configuration can leave PassWall redirecting traffic into a dead tunnel, cutting off router internet access entirely.

**PassWall Sentinel** solves this cleanly in pure **Lua + POSIX Shell** (zero compilation, zero Python/Node overhead on the router). It benchmarks nodes and DNS servers **outside the active tunnel**, picks the lowest-latency CPU-friendly winner, verifies connectivity after applying changes with automatic snapshot rollback, and watches connection health in the background.

---

## ⚙️ How It Works

```
                        [ Physical WAN Interface ]
                        (SO_BINDTODEVICE / --interface)
                                     │
                                     ▼
        ┌─────────────────────────────────────────────────────────┐
        │              PassWall Sentinel Audit Engine             │
        ├─────────────────────────────┬───────────────────────────┤
        │  1. Direct WAN DNS Auditor  │  2. Two-Phase Node Probe  │
        │     • UDP 53 Poison Detect  │     • Phase 1: TCP +      │
        │     • TCP 53 Connect Check  │       Jitter (Non-block)  │
        │     • DoH 443 Query Timing  │     • Phase 2: Real TTFB  │
        │       (40 Foreign + 10 IR)  │       (Ephemeral SOCKS5)  │
        └─────────────────────────────┴───────────────────────────┘
                                     │
                                     ▼
                    [ Hardware-Conscious Composite Score ]
                                     │
             ┌───────────────────────┴───────────────────────┐
             ▼                                               ▼
      [ Manual Review ]                             [ Auto-Apply / UI Apply ]
   (LuCI Dashboard & Logs)                      (Backup Snapshot + Restart + 25s Probe)
                                                             │
                                            ┌────────────────┴────────────────┐
                                            ▼                                 ▼
                                   [ Verified Online ]               [ Auto-Rollback ]
                                    (Keep Settings)               (Restores UCI Backup)
```

### 1. Direct WAN Isolation (Zero Interference with Active Users)
Testing candidates *through* the currently active proxy creates false latency numbers and breaks if the current tunnel is dead. Sentinel forces direct Phase 1 TCP/DNS socket probes onto the physical WAN interface using `SO_BINDTODEVICE` (`direct_interface`, default `wan`) via `nixio`, and runs DoH `curl` probes with `--interface`. Active user sessions stay untouched.

### 2. Two-Phase Node Screening + `TCP_ONLY` Visibility Fallback
* **Phase 1 — Rapid TCP & Jitter Screen (`node_bench.lua`):** Sends two rapid non-blocking TCP probes (1500 ms timeout) to every subscription node in `/etc/config/passwall2`. Measures average handshake RTT and jitter (`|rtt2 - rtt1|`), sorting reachable endpoints fastest-first.
* **Phase 2 — Ephemeral SOCKS5 Deep Test:** Spawns an isolated temporary SOCKS5 listener on `127.0.0.1:48950` via PassWall 2's own backend (`NO_REC_PROCESS=1 /usr/share/passwall2/app.sh run_socks`). Tests genuine proxy **Time-to-First-Byte (TTFB)** against `http://www.apple.com/library/test/success.html` (with `https://www.google.com/generate_204` fallback, 3s connect / 5s max timeout), then cleans up the ephemeral worker and `/tmp/etc/passwall2/*url_test_*`.
* **Resilient Search & Fallback:** Continues testing up to `max_nodes_to_test * 6` reachable candidates (default up to 30 attempts to collect 5 working nodes). If all deep HTTP probes fail during severe ISP filtering, Sentinel still preserves the top `max_nodes_to_test` Phase 1 nodes marked as `TCP_ONLY` so the dashboard table stays informative.

### 3. Hardware-Aware Composite Scoring
On embedded ARMv7/MIPS CPUs, raw ping is only half the story—transport overhead can choke a router under load:

$$\text{Score} = (\text{TTFB} \times 0.5) + (\text{TCP Ping} \times 0.3) + (\text{Jitter} \times 0.5) + \text{Penalty}_{\text{CPU}}$$

| Protocol / Transport | CPU Penalty | Why |
| :--- | :---: | :--- |
| `VLESS` / `Trojan` (`raw`, `tcp`, `ws`, `httpupgrade`) | `0` | Lightweight framing, minimal userspace overhead |
| `VMess` protocol | `+80` | Additional symmetric encryption/AEAD header layer (stacks with transport) |
| `xhttp` / `splithttp` | `+100` | Split HTTP connection state overhead |
| `gRPC` | `+120` | HTTP/2 frame multiplexing overhead on single-thread/low-clock cores |
| `QUIC` / `h3` / `Hysteria` | `+180` | High userspace UDP packet processing load without kernel GSO/GRO |

### 4. 50-Provider Direct DNS Auditor & Poisoning Detection
Audits 40 international resolvers and 10 Iranian anti-sanction resolvers across three vectors:
* **UDP 53 (Direct):** Sends a raw DNS A-record query (`example.com`, 2s timeout) and inspects response payload bytes for well-known Iranian censorship fake-IP injection prefixes (`188.114.98.*`, `10.10.34.*`, `10.10.35.*`). Matches are flagged `POISONED` and excluded from selection.
* **TCP 53 (Direct):** Non-blocking TCP handshake check (800 ms poll) to verify fallback resolution when UDP 53 is throttled or poisoned.
* **DoH 443 (Direct):** Wire-format DNS-over-HTTPS query via `curl` (1s connect / 1.5s max timeout) to measure true direct DoH availability and latency.

> [!NOTE]
> **Strict Primary DNS Policy (`use_domestic_as_primary '0'`):** Iranian domestic resolvers (Shecan, Electro, 403.online, Begzar, Radar Game) are audited in a dedicated **Reference Only** table. Unless you explicitly enable `use_domestic_as_primary`, Sentinel strictly refuses to set domestic resolvers as primary or direct DNS, preventing ISP tampering and SSL breakage.

### 5. Safe Apply, Armed Rollback & Anti-Brick Failsafe
* **Safe Apply (`apply.lua`):** Snapshots `/etc/config/passwall2` to `/var/run/pwsentinel/backup_passwall2.uci`, updates `passwall2.rulenode.default_node` and `passwall2.@global[0].remote_dns_doh`, runs `/etc/init.d/passwall2 restart`, waits 4 seconds, and actively checks external HTTP connectivity for up to **25 seconds**. If health verification fails, it automatically restores the UCI snapshot and reloads PassWall 2.
* **Emergency Watchdog (`failsafe.sh`):** Runs every 2 minutes via cron (`*/2 * * * *`) when `enabled='1'` and `failsafe_enabled='1'`. On **failure #2**, it triggers a proactive auto-failover (`pwsentinel check --auto`). On reaching `failsafe_loss_threshold` (default `3` consecutive failures), it sets `passwall2.@global[0].enabled='0'` and reloads PassWall 2 to restore direct WAN access so you are never locked out.

---

## 🔍 UCI Integration: Node Source & Target Settings

Sentinel integrates natively with OpenWrt's UCI system so you never maintain duplicate node lists:

* **Where Nodes Come From:**  
  Manage your subscriptions as usual in **PassWall 2** (`LuCI -> Services -> PassWall 2 -> Node Subscribe`). PassWall stores decoded nodes in `/etc/config/passwall2`, and Sentinel reads `config nodes` sections directly from there.
* **Where Approved Changes Are Applied:**
  * `passwall2.rulenode.default_node` ➔ Winning node ID (`Services -> PassWall 2 -> Basic Settings -> Main Node`)
  * `passwall2.@global[0].remote_dns_doh` ➔ `<doh_url>,<doh_ip>` (`Services -> PassWall 2 -> DNS Settings -> Remote DNS`)
  * `passwall2.@global[0].remote_dns_protocol` ➔ `'doh'`
  * `pwsentinel.main.*` ➔ Audit metadata (`best_node_id`, `best_node_name`, `best_doh_url`, `best_doh_ip`, `best_direct_dns`, `last_run_time`)

---

## 📊 Real-World Benchmark Example (Embedded ARMv7 Router)

Measured on a quad-core 716 MHz ARM Cortex-A7 OpenWrt router with 512 MB RAM:

| Metric | Unoptimized Setup | After PassWall Sentinel | Observed Improvement |
| :--- | :--- | :--- | :--- |
| **Active Node Transport** | Trojan via `gRPC` | VLESS / Trojan via `WebSocket + TLS` | Lower CPU load, zero thermal throttling |
| **Time-to-First-Byte (TTFB)** | ~3,543 ms | **712 ms** | **~5x faster page start** |
| **Ping / Jitter** | 230–429 ms (erratic) | **118 ms** (stable) | **>2x lower latency & stable jitter** |
| **Throughput** | 11.7 Mbps | **22.8 Mbps** | **~2x faster sustained throughput** |
| **Remote DoH Resolution** | 1,711 ms (slow endpoint) | **600–665 ms** (Cloudflare Anycast) | **Over 1s saved per cold DNS lookup** |
| **UDP 53 Safety** | Unaudited ISP fake IPs | Poisoned servers flagged & rejected | Prevents broken TLS & wrong routes |

---

## 🚀 Installation

### Clone & Install on OpenWrt (ARM / MIPS / x86)
Requires OpenWrt 19.07–25.x+ (`opkg` or modern `apk`), `passwall2`, `curl`, and `tcping`:

```sh
git clone https://github.com/mortezabahmani/passwall-sentinel.git
cd passwall-sentinel
sh install.sh
```

What [`install.sh`](install.sh) does:
1. Auto-detects `apk` (OpenWrt 25.x+) or `opkg` (OpenWrt 19.07–24.x) and installs missing dependencies (`curl`, `tcping`).
2. Copies binaries, Lua modules, failsafe script, default UCI config (if absent), init script, RPCD ACL, LuCI menu entry, and LuCI JS view from `./files/` into system paths.
3. Enables and starts `/etc/init.d/pwsentinel`, reloads `rpcd`, and clears `/tmp/luci-indexcache` and `/tmp/luci-modulecache/`.

> [!TIP]
> If your browser uses a theme with versioned static caching (such as `Proton2025`), hard-refresh (**Ctrl+F5**) after installation or updates, or run `touch /lib/apk/db/installed` on APK systems to bump LuCI's asset version tag.

---

## 🖥️ LuCI Web Interface

Navigate to **Services ➔ PassWall Sentinel** in OpenWrt LuCI (`http://<router-ip>/cgi-bin/luci/admin/services/pwsentinel`).

### Dashboard & Asynchronous Streaming
Because a full 170+ node & 50-DNS audit takes ~90–120 seconds—and a full `/etc/init.d/passwall2 restart` takes ~39 seconds—both exceed OpenWrt's default **60s `uhttpd` script timeout** and **30s `rpcd` pipe timeout**. Sentinel avoids browser aborts (`XHR request aborted by browser`) by launching decoupled background workers via native `ubus` (`fs.exec`) and streaming live log files (`/var/run/pwsentinel/benchmark.log`, `apply.log`) every 1 second into the interactive modal.

* **Live Status Cards:** Shows active PassWall 2 node, active remote DoH, latest benchmark winner, proposed direct DNS, last check time, and approval mode badge (`Automatic` vs `Manual Approval`).
* **`⚡ Run Benchmark Now`:** Triggers `pwsentinel start-bench` and streams real-time Phase 1/2 and DNS progress.
* **`✅ Apply Recommendation`:** Triggers `pwsentinel start-apply` with live step-by-step logs through snapshot backup, UCI update, PassWall restart, and 25s health check.
* **`⏪ Rollback Snapshot`:** Instantly restores `/var/run/pwsentinel/backup_passwall2.uci`.
* **Top 5 Candidate Nodes Table:** Displays Rank, Remarks/ID, Protocol/Transport, Direct TCP Ping, Jitter, Real TTFB, Composite Score, and Status (`OK` / `TCP_ONLY` / `FAIL`).
* **DNS Audit Tables (Foreign & Domestic Reference):** Highlights 🏆 `Best Remote DoH`, 🚀 `Best International TCP`, ⚡ `Best International UDP`, 🇮🇷 `Domestic (Reference Only)`, and 🚫 `Censored / Poisoned`.

---

## 💻 CLI Reference (`pwsentinel`)

| Command | Description |
| :--- | :--- |
| `pwsentinel check [--auto\|--quiet]` | Run full benchmark (Nodes + 50 DNS), save JSON report & UCI state |
| `pwsentinel test-nodes` | Benchmark PassWall 2 nodes only |
| `pwsentinel test-dns` | Benchmark 50 DNS providers over direct WAN only |
| `pwsentinel status` | Show current PassWall 2 state, DNS policy, and saved recommendations |
| `pwsentinel apply` | Apply saved recommendations with UCI backup & 25s health check |
| `pwsentinel rollback` | Restore `/var/run/pwsentinel/backup_passwall2.uci` and reload PassWall 2 |
| `pwsentinel failsafe` | Execute one watchdog connectivity check cycle |
| `pwsentinel start-bench` / `bench-status` | Detached background benchmark runner & PID status (`RUNNING`/`IDLE`) |
| `pwsentinel start-apply` / `apply-status` | Detached background apply runner & PID status (`RUNNING`/`IDLE`) |
| `pwsentinel version` | Print version string |

---

## ⚙️ Configuration (`/etc/config/pwsentinel`)

```uci
config settings 'main'
    option enabled '1'                     # Enable cron scheduler & failsafe checks
    option auto_apply '0'                  # 0: Manual approval | 1: Auto-apply winners
    option check_interval '6h'             # Cron interval: 1h, 2h, 6h, 12h, 1d, 1w
    option max_nodes_to_test '5'           # Top working candidate target (searches up to 6x)
    option test_direct_dns '1'             # Enable direct WAN 50-DNS benchmark
    option top_dns_count '50'              # Curated resolver list size
    option direct_interface 'wan'          # Physical WAN interface for bindtodevice/--interface
    option bypass_mark '255'               # Reserved firewall mark option
    option failsafe_enabled '1'            # Enable anti-brick watchdog recovery
    option failsafe_check_interval '2m'    # Failsafe interval metadata
    option failsafe_loss_threshold '3'     # Consecutive failures before disabling PassWall 2
    option use_domestic_as_primary '0'     # Keep 0 to block domestic DNS as primary
```

---

## 📚 Further Documentation

* [**Architecture & Developer Reference (`docs/ARCHITECTURE.md`)**](docs/ARCHITECTURE.md) — Module internals, UBUS/RPCD ACL model, JSON schema, and async IPC flow.
* [**Troubleshooting Guide (`docs/TROUBLESHOOTING.md`)**](docs/TROUBLESHOOTING.md) — Real-world fixes for `Permission denied`, `XHR request aborted`, empty tables, and Proton2025 theme caching.
* [**Changelog (`CHANGELOG.md`)**](CHANGELOG.md) — Chronological engineering log of releases and fixes.

---

## 📄 License

Licensed under **Creative Commons Attribution-NonCommercial-ShareAlike 4.0 International (CC BY-NC-SA 4.0)**.

* **Free to Use & Modify:** Personal, community, and educational usage/modification permitted.
* **Non-Commercial Only:** Commercial sale, monetization, or paid bundling is strictly prohibited.
* **Attribution Required:** Derivative works and code reuse must credit **Morteza Bahmani** and link to [`mortezabahmani/passwall-sentinel`](https://github.com/mortezabahmani/passwall-sentinel).
* **ShareAlike:** Adaptations must be distributed under the same CC BY-NC-SA 4.0 license.

See [`LICENSE`](LICENSE) for the complete legal text.
