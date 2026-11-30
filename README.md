# PassWall Sentinel 🛡️⚡
> **Autonomous Failsafe Watchdog & Isolated Benchmark Engine for OpenWrt & PassWall 2**  
> *Self-healing network co-pilot featuring raw WAN isolated probing, active DNS poisoning detection, hardware-conscious protocol scoring, and zero-downtime armed rollback.*

[![OpenWrt](https://img.shields.io/badge/OpenWrt-19.07%20--%2025.x%2B-blue.svg?logo=openwrt&logoColor=white)](https://openwrt.org)
[![Architecture](https://img.shields.io/badge/Architecture-Universal%20(ARM%20%7C%20MIPS%20%7C%20x86)-orange.svg)]()
[![Interface](https://img.shields.io/badge/LuCI-Modern%20JS%20Web%20UI-green.svg)]()
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-red.svg)](LICENSE)

[**نسخه فارسی (Persian Documentation)**](README.fa.md)

---

## 🎯 The Real-World Problem

When running an OpenWrt router powered by **PassWall 2** (sing-box / Xray core) to serve an entire household or office without client-side VPN apps, real-world operation inevitably encounters four major friction points:

1. **The 3 AM Sudden Outage:**  
   Your active proxy node or CDN IP gets blocked or throttled by DPI firewalls in the middle of the night. Every connected smart TV, phone, and laptop loses internet connectivity until someone logs into LuCI with a computer to manually test and select an alternative node.
2. **The 3-Second DNS Lag (Poisoning & Slow DoH):**  
   Websites feel sluggish to begin loading. Unencrypted UDP port 53 packets are silently intercepted by ISP middleboxes and injected with fake IPs (DNS poisoning), while misconfigured foreign DoH resolvers suffer from TCP resets or 1.5+ second timeouts.
3. **The Low-Power Router CPU Trap:**  
   Imported subscriptions often default to heavy protocols like gRPC multiplexing or userspace QUIC/Hysteria2. Typical home routers (such as quad-core 716 MHz ARMv7 or MIPS chips) lack the cryptographic throughput to handle these without overheating, spiking load averages, and dropping packets.
4. **Fear of Router Lockout:**  
   One wrong click in proxy or firewall routing tables can disconnect you from the router completely, leaving factory reset as the only recovery option.

---

## 💡 What is PassWall Sentinel?

**PassWall Sentinel** is a lightweight, zero-dependency background engine written in pure Lua and POSIX shell designed specifically for OpenWrt. It operates as an autonomous network co-pilot that continually benchmarks your subscription nodes and DNS resolvers **completely outside the active proxy tunnel**, selects the healthiest low-jitter configuration, applies it with an automated safety rollback timer, and guards against lockouts with an emergency bypass watchdog.

---

## ⚙️ How It Works (Deep Technical Breakdown)

```
                       [ Physical WAN Interface ]
                                    │ (SO_MARK = 255 / Raw WAN Routing)
                                    ▼
       ┌────────────────────────────────────────────────────────┐
       │             PassWall Sentinel Audit Engine             │
       ├────────────────────────────┬───────────────────────────┤
       │  1. Direct WAN DNS Audit   │  2. Two-Phase Node Probe  │
       │     • UDP 53 Poison Detect │     • Phase 1: TCP/Jitter │
       │     • TCP 53 Fallback      │     • Phase 2: Real TTFB  │
       │     • DoH 443 Resolution   │       (Ephemeral Port)    │
       └────────────────────────────┴───────────────────────────┘
                                    │
                                    ▼
                     [ Hardware-Conscious Scoring ]
                                    │
              ┌─────────────────────┴─────────────────────┐
              ▼                                           ▼
       [ Manual Review ]                         [ Auto-Apply Mode ]
    (Dashboard & LuCI Modal)                  (60-Second Armed Rollback)
                                                          │
                                          ┌───────────────┴───────────────┐
                                          ▼                               ▼
                                  [ Verified Healthy ]         [ Emergency Rollback ]
                                   (Internet Active)           (Reverts to Snapshot)
```

### 1. 100% Isolated WAN Benchmarking (`SO_MARK 255`)
Testing a proxy node *through* an active proxy creates a recursive dependency loop and gives false readings. Sentinel forces all benchmark probes directly out the physical WAN interface using Linux socket firewall marks (`SO_MARK = 255`) and `SO_BINDTODEVICE`. This completely bypasses PassWall's `PREROUTING` transparent proxy tables (tproxy/redirect), ensuring zero interference with active user sessions.

### 2. Two-Phase Node Screening
* **Phase 1: Rapid TCP Ping & Jitter Screen:** Probes all nodes in your subscription using non-blocking asynchronous TCP sockets. Measures raw round-trip latency and network jitter in milliseconds, filtering out dead or unreachable endpoints in seconds.
* **Phase 2: Ephemeral Sandbox Deep Test (Real TTFB):** Takes the top candidates and launches an isolated, temporary SOCKS5 proxy on `127.0.0.1:48950` via PassWall’s native backend. It executes a direct HTTP test to global endpoints (`apple.com` / `google.com`) to measure genuine **Time-to-First-Byte (TTFB)** through the tunnel, then tears down the temporary worker.

### 3. Hardware-Aware Composite Scoring
Raw ping does not reflect real-world performance on resource-constrained routers. Sentinel computes a composite score:
$$\text{Score} = (\text{TTFB} \times 0.5) + (\text{TCP Ping} \times 0.3) + (\text{Jitter} \times 0.5) + \text{Penalty}_{\text{CPU}}$$
* **Lightweight protocols** (VLESS-Reality, Trojan-TCP) incur 0 penalty.
* **Heavy multiplexing protocols** (gRPC, VMess encryption, user-space QUIC) receive dynamic penalties scaled for low-power ARMv7/MIPS CPUs to prevent thermal throttling and kernel packet drops.

### 4. Direct DNS Auditor & Poisoning Detection
Directly queries 50 curated international and domestic resolvers across three vectors:
* **UDP 53 (Direct):** Detects GFW/ISP fake IP injection (e.g. `188.114.98.x`, `10.10.34.x`). Flagged poisoned resolvers are strictly excluded from system use.
* **TCP 53 (Direct):** Evaluates TCP fallback resolution when UDP is corrupted.
* **DoH 443 (Direct HTTPS):** Measures wire-format TLS query latencies to identify low-latency Anycast endpoints.

> [!NOTE]
> **Domestic Anti-Sanction Resolvers (Shecan, Electro, Begzar, etc.):** Benchmarked solely as an informational reference. By default, Sentinel strictly prohibits applying domestic resolvers as primary DNS to avoid ISP surveillance, MITM tampering, and broken SSL certificates.

### 5. Safe Configuration Apply & Armed Rollback
When a new winner is applied (manually or automatically):
1. **Safety Snapshot:** Creates an atomic backup of `/etc/config/passwall2`.
2. **UCI Commit:** Updates `passwall2.rulenode.default_node` and `passwall2.@global[0].remote_dns_doh`.
3. **Core Reload:** Restarts the proxy core without dropping router OS management.
4. **Armed Health Verification:** Runs active internet health checks for up to 25 seconds. If external connectivity fails, it automatically reverts to the backup snapshot, preventing network blackouts.

### 6. Emergency Watchdog (Anti-Brick Protection)
A background daemon verifies internet reachability every 2 minutes. If consecutive health checks fail and reach the threshold, it immediately disables PassWall transparent redirection, restoring raw direct WAN access so you can always access your router.

---

## 🔍 UCI Integration: Where Nodes Come From & Where Changes Go

Sentinel adheres strictly to OpenWrt's native **UCI (Unified Configuration Interface)** standards:

* **Node Source:** Sentinel reads directly from `/etc/config/passwall2`. You enter your subscription links in PassWall 2 as usual (`Services -> PassWall 2 -> Node Subscribe`); Sentinel parses and benchmarks them without requiring duplicate links.
* **Configuration Targets:**
  * `passwall2.rulenode.default_node`: Main proxy node ID.
  * `passwall2.@global[0].remote_dns_doh`: Remote DoH resolver URL and IP.
  * `pwsentinel.main.*`: Sentinel settings and audit results.

---

## 📊 Real-World Case Study (Google WiFi AC-1304 / IPQ4019)

Real-world benchmark conducted on a quad-core ARM Cortex-A7 (716 MHz) router with 512 MB RAM under an Iranian ISP environment:

| Metric | Before Optimization | After Sentinel Optimization | Real-World Impact |
| :--- | :--- | :--- | :--- |
| **Active Protocol** | Trojan via gRPC (Heavy multiplexing) | VLESS via WebSocket + TLS | **Router CPU load dropped significantly** |
| **Time-to-First-Byte (TTFB)** | 3,543 ms (~3.5s waiting) | **712 ms** | **~5x faster initial page loading** |
| **Network Jitter / Ping** | Erratic: 230 ms – 429 ms | **118 ms** (stable) | **>2x lower and rock-solid latency** |
| **Download Throughput** | 11.7 Mbps | **22.8 Mbps** | **~2x bandwidth throughput increase** |
| **Remote DoH Resolution** | 1,711 ms (throttled endpoint) | **665 ms** (Cloudflare Anycast) | **Over 1 second saved on every DNS lookup** |
| **DNS Poisoning Audit** | Unaware of corrupted UDP 53 | **Flagged poisoned servers automatically** | **Zero connection drops due to fake IPs** |

---

## 🚀 Installation & Quick Start

### 1. One-Liner Quick Install (Recommended)

Connect to your OpenWrt router via SSH and execute:

```sh
curl -sSL https://raw.githubusercontent.com/mortezabahmani/passwall-sentinel/main/install.sh | sh
```

### 2. Manual Git Clone

```sh
git clone https://github.com/mortezabahmani/passwall-sentinel.git
cd passwall-sentinel
sh install.sh
```

---

## 🖥️ LuCI Web Interface

Access the dashboard in your browser at:  
`http://192.168.1.1/cgi-bin/luci/admin/services/pwsentinel`  
*(Or navigate to **Services ➔ PassWall Sentinel** in LuCI)*

![PassWall Sentinel LuCI Interface](https://raw.githubusercontent.com/mortezabahmani/passwall-sentinel/main/docs/dashboard-preview.png)

### Dashboard Features:
* **Live Status Overview:** Real-time summary cards displaying active PassWall 2 node, active DoH server, latest benchmark winner, and last audit timestamp.
* **`⚡ Run Benchmark Now`:** Spawns an asynchronous background benchmark with a live, real-time terminal modal. Completely immune to web-server timeout limits.
* **`✅ Apply Recommendation`:** Applies the top-ranked node and DoH server with animated live logs and safety snapshot verification.
* **`⏪ Rollback Snapshot`:** Instantly restores the previous working configuration with one click.
* **Top Candidate Nodes Table:** Displays rank, node remarks, protocol, direct TCP latency, jitter, real TTFB, and composite score.
* **50 Direct DNS Table:** Categorized foreign and domestic resolvers showing raw UDP latency, poisoning flags, TCP 53 status, and DoH performance.

---

## 💻 CLI Commands (`pwsentinel`)

| Command | Description |
| :--- | :--- |
| `pwsentinel check` | Execute full isolated benchmark (Nodes + 50 DNS) and save report |
| `pwsentinel status` | Print current active PassWall state and latest recommendations |
| `pwsentinel apply` | Apply recommended node and DNS with armed rollback |
| `pwsentinel rollback` | Revert PassWall 2 to previous safety snapshot |
| `pwsentinel test-nodes` | Run isolated node benchmark only |
| `pwsentinel test-dns` | Run isolated 50 DNS benchmark only |
| `pwsentinel failsafe` | Trigger emergency connectivity verification |

---

## ⚙️ Configuration (`/etc/config/pwsentinel`)

```uci
config settings 'main'
    option enabled '1'                     # Enable background scheduling daemon
    option auto_apply '0'                  # 0: Manual review | 1: Automatic apply
    option check_interval '6h'             # Periodic schedule: 1h, 2h, 6h, 12h, 1d, 1w
    option max_nodes_to_test '5'           # Candidate nodes to test deeply via ephemeral port
    option failsafe_enabled '1'            # Enable emergency anti-brick watchdog
    option failsafe_loss_threshold '3'     # Consecutive failures before emergency bypass
    option bypass_mark '255'               # Socket mark used to route direct WAN traffic
    option direct_interface 'wan'          # Physical raw WAN interface
```

---

## 📄 License

This project is licensed under the **Creative Commons Attribution-NonCommercial-ShareAlike 4.0 International (CC BY-NC-SA 4.0)** license.

* **✅ Free to Use & Modify:** Personal, community, and educational use and modification are warmly welcomed.
* **🚫 Strictly Non-Commercial:** Selling, licensing, or packaging this software or derivative works for commercial gain is strictly prohibited.
* **🔗 Attribution Required:** Any redistribution or reuse must clearly cite the original creator (**Morteza Bahmani**) and link to this repository.
* **🔄 ShareAlike:** Any modified derivative works must be distributed under the exact same CC BY-NC-SA 4.0 terms.

See the full [LICENSE](LICENSE) file for complete legal terms.
