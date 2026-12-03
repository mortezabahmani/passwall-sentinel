# PassWall Sentinel Troubleshooting Guide

This guide covers every real-world OpenWrt, LuCI, RPCD, and network issue diagnosed during development and production testing, along with exact verification commands.

---

## 1. `Benchmark failed: Permission denied` (or Rollback/Apply Permission Error)

### Symptom
Clicking **`⚡ Run Benchmark Now`** or other action buttons immediately pops up a red notification with `Permission denied`.

### Cause
On modern OpenWrt (`rpcd` + `cgi-io`), top-level `"exec"` JSON blocks inside ACL files are ignored. Permissions must be explicitly declared under `"read"` and `"write"` using `"cgi-io": ["exec"]`, `"file": { "/path": ["exec"] }`, and `"ubus"`.

### Verification & Fix
Verify [`/usr/share/rpcd/acl.d/luci-app-pwsentinel.json`](../files/usr/share/rpcd/acl.d/luci-app-pwsentinel.json) is installed cleanly and reload `rpcd`:
```sh
/etc/init.d/rpcd restart
rm -rf /tmp/luci-indexcache /tmp/luci-modulecache/
```

---

## 2. `XHR request aborted by browser` on Benchmark or Apply

### Symptom
Wait cursor spins for 30 or 60 seconds, then fails with `Benchmark failed: XHR request aborted by browser` or `Apply failed: XHR request aborted by browser`.

### Root Cause
1. **`uhttpd` 60-second `script_timeout`:** Full node + 50-DNS benchmarks run ~90–120 seconds, exceeding CGI limits.
2. **`rpcd` 30-second pipe hang (`UBUS_STATUS_TIMEOUT` code 7):** Background commands spawned without closing standard file descriptors keep `rpcd` pipes open until timeout.
3. **PassWall 2 Full Restart (~39s):** `/etc/init.d/passwall2 reload` triggers a full restart (~38.8s) and resets active firewall/socket tables.

### Fix
Ensure you are running the latest async [`pwsentinel`](../files/usr/bin/pwsentinel) (`start-bench` / `start-apply` with `</dev/null >/dev/null 2>&1 &`) and [`overview.js`](../files/www/luci-static/resources/view/pwsentinel/overview.js) (which calls `fs.exec` cleanly in ~30 ms and polls `/var/run/pwsentinel/*.log`).

Verify async invocation directly via UBUS on the router:
```sh
/usr/bin/pwsentinel start-bench
# Must return "OK" immediately
/usr/bin/pwsentinel bench-status
# Shows "RUNNING" while active, "IDLE" when complete
```

---

## 3. Status Card Shows `Pending First Check` / `Unknown` After Benchmark

### Symptom
Tables appear or finish in the log modal, yet the top summary cards still display `Active PassWall 2 Node: Unknown` and `Latest Benchmark Winner: Pending First Check`.

### Cause
- RPCD blocks `fs.read('/etc/config/...')` raw reads.
- Status cards must load configuration through OpenWrt's native `uci.load('passwall2')` and `uci.load('pwsentinel')`, which requires `"ubus": { "uci": ["get", "set", "commit"] }` in the ACL file.
- Alternatively, browser cache may still be serving an older `overview.js`!

### Fix
1. Verify ACL includes `"uci": ["get"]` (and `"set", "commit"` under write) and restart `rpcd`:
   ```sh
   ubus call uci get '{"config": "pwsentinel", "section": "main", "option": "best_node_name"}'
   ```
2. Bust browser theme cache (especially **Proton2025**, which caches JS modules by `pkgs_update_time`):
   ```sh
   # On APK-based OpenWrt 25.x+:
   touch /lib/apk/db/installed
   # Or on OPKG-based OpenWrt:
   touch /usr/lib/opkg/status
   rm -rf /tmp/luci-indexcache /tmp/luci-modulecache/
   ```
   Then hard-refresh the browser with **Ctrl+F5** (or **Cmd+Shift+R**).

---

## 4. Tables Remain Empty After Refresh

### Symptom
Benchmark completes in the terminal modal, you click **Refresh View & Show Tables**, and no DNS or node tables show up—or the Node Ranking table says `No active candidate nodes recorded.`

### Causes & Solutions
1. **No `ubus file:read` permission or `/var/run` symlink mismatch:**  
   LuCI needs `"ubus": { "file": ["read", ...] }` and `/tmp/run/pwsentinel/*` in the ACL because OpenWrt links `/var/run -> /tmp/run`. Check:
   ```sh
   ls -l /var/run/pwsentinel/latest_benchmark.json
   ```
2. **All First 15 Nodes Failed HTTP Probe:**  
   If many top-ping nodes are blocked by DPI firewalls, Phase 2 can fail before reaching working CDN nodes. Modern versions test up to **30 nodes** (`target_working * 6`) with `3s/5s` curl timeouts and fall back to showing `TCP_ONLY` reachable nodes so the table is never blank.

---

## 5. Why Do Foreign DoH Servers Show `ERR_000` Over Direct WAN?

### Explanation (Expected Behavior)
In restricted networks where DPI middleboxes drop or TCP-reset TLS connections to foreign DoH endpoints (`dns.google`, `dns.quad9.net`, `dns.adguard-dns.com`, etc.), raw WAN `curl` queries return `ERR_000`. Wait—notice `Cloudflare (1.1.1.1)` often succeeds (`~600ms`) because its IP-based DoH endpoint stays reachable directly over WAN. Sentinel highlights whichever clean international DoH server actually responds over your physical WAN (`best_doh`).

---

## 6. Failsafe Triggered and PassWall 2 Turned Off

### Symptom
Internet works without proxy, and PassWall 2 shows disabled in LuCI. Logs (`logread | grep pwsentinel`) show `Emergency Recovery ACTIVATED`.

### Explanation & Recovery
Your primary proxy node failed 3 consecutive 2-minute watchdog probes (including an attempted failover at check #2), so Sentinel safely disabled `passwall2.@global[0].enabled` to prevent a router lockout.

To recover:
1. Run `pwsentinel check` or click **`⚡ Run Benchmark Now`** in LuCI to find an active healthy node.
2. Re-enable PassWall 2 (`uci set passwall2.@global[0].enabled='1' && uci commit passwall2`) or click **`✅ Apply Recommendation`** and verify PassWall is enabled.

---

## 7. SSH `Permission denied` During Rapid Scripts (Dropbear Rate Limiting)

If running multiple rapid `ssh` / `scp` commands from automation scripts against the router triggers sudden `Permission denied` errors even with valid credentials, OpenWrt's Dropbear SSH daemon rate-limiter has temporarily throttled connections. Space SSH commands by 4–5 seconds or combine them into a single SSH session.
