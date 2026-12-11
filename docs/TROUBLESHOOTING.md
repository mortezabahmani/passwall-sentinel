# Troubleshooting

Symptom first, then the check that proves it, then the fix.

## `Benchmark failed: Permission denied` (or apply/rollback)

**Check:** the ACL really is the shipped one and rpcd has reloaded:

```sh
cat /usr/share/rpcd/acl.d/luci-app-pwsentinel.json | head -5
/etc/init.d/rpcd restart
rm -rf /tmp/luci-indexcache /tmp/luci-modulecache/
```

**Cause:** on current OpenWrt, a top-level `"exec"` block in an ACL file is ignored. Permissions must sit under `read`/`write` as `"cgi-io": ["exec"]`, `"file": { "/path": ["exec"] }`, and `ubus`. The shipped ACL grants exactly the state files the page reads and exec on `/usr/bin/pwsentinel*`.

## `XHR request aborted by browser` after ~30–60 s

**Cause:** a synchronous CGI/RPC call hitting `uhttpd`'s 60 s `script_timeout` or rpcd's 30 s pipe wait. A full benchmark takes 90–120 s and a PassWall 2 restart ~40 s, so they must run detached.

**Fix/check:** use a current build — LuCI calls `start-bench`/`start-health`/`start-apply`/`start-rollback` through `fs.exec` (returns in ~30 ms) and polls the log file. Verify on the router:

```sh
pwsentinel start-bench    # prints OK immediately
pwsentinel bench-status   # RUNNING while it works, IDLE when done
```

If you see this on rollback specifically, you are on a pre-1.1.1 build: rollback is background since 1.1.1.

## Cards say `Pending First Check` / `Unknown`, or the quality % looks stale

**Checks:**

```sh
ubus call uci get '{"config": "pwsentinel", "section": "main", "option": "best_node_name"}'
ls -l /var/run/pwsentinel/latest_benchmark.json /var/run/pwsentinel/health.json
```

**Causes, in order of likelihood:**

1. **Browser cache.** Themes like Proton2025 cache JS by package timestamp. Hard-refresh (Ctrl+F5 / Cmd+Shift+R), or on the router `touch /lib/apk/db/installed` (apk builds) / `touch /usr/lib/opkg/status` (opkg), clear `/tmp/luci-*cache`, restart rpcd.
2. **The quality card is showing an older sample.** The card header says which node was sampled (`sampled on …`). If it also says *not the active node*, the sample predates your last apply — run **🩺 Health Check**. Since 1.1.1 apply refreshes the sample itself and the card polls `health.json` every 30 s, a stuck % after apply should not happen.
3. **RPCD blocked a read.** Config must load via `uci.load()`, not `fs.read('/etc/config/…')`, and the ACL must include the `ubus.uci` grants.

## Health stuck at the same percentage (e.g. always 75%)

**Check what the samples actually look like:**

```sh
pwsentinel health
tail -5 /var/run/pwsentinel/health_history.tsv
cat /var/run/pwsentinel/health_quarantine
```

**Causes:**

- **Too few probes.** With 4 probes the only possible rates are 0/25/50/75/100, and with 3 targets the middle target always got exactly one probe — a filtered endpoint (e.g. TLS resets to `google.com/generate_204`) pinned the rate at 75% forever. Defaults are now 6 probes with a rotating start target, and such a target earns a quarantine strike per failed cycle (30 min after two).
- **The rate is real.** Run the same URL by hand a dozen times through the tunnel. If you get `ok=7 fail=5`, the node really is dropping ~40% of new connections and 60–75% is the honest number. Switching between nodes on the same broken upstream will not move it.
- **Every candidate is the same CDN family.** Phase 1 measures the CDN edge, so the top-5 can look identical while all failing in Phase 2/health. Raise `max_nodes_to_test` (e.g. to 10) so a non-CDN node in the subscription gets deep-tested too.

## `LINK_DOWN` vs `BROKEN` — which one is it?

`pwsentinel health` prints the baseline line (`wan_up`, gateway, inet). Read it before changing nodes:

- `LINK_DOWN`: WAN interface down, or gateway *and* 1.1.1.1 both silent on ICMP, **and** probes failed. This is the LTE/ISP side. Restarting nodes will not help; check the modem/signal first.
- `BROKEN`/`DEGRADED` with `wan_up=true`: the direct link is fine, the loss is on the proxy path. Failover territory (if enabled).
- A silent gateway alone does **not** produce `LINK_DOWN` any more: if probes succeed at ≥ the healthy threshold the verdict is `HEALTHY`, because traffic through the tunnel outranks an ICMP ping. Some CPEs simply do not answer ping.

## Health exits 75 / "another sampler run is in progress"

Exit 75 means the sampler lock was held — a concurrent cron cycle, a UI Health Check, an `apply` post-sample, or a `check` tail sample. It is deliberately *not* treated as healthy (the watchdog logs and does nothing). If it happens constantly, something is re-triggering samples: check `crontab -l` for duplicate lines, and note the watchdog and a manual Health Check overlapping is normal and harmless.

## Tables empty, or "No healthy nodes found" after a benchmark

- Phase 2 gives up after `max_nodes_to_test × 6` candidates. During heavy filtering the first candidates by ping may all fail the deep test. Modern builds keep testing up to 30 nodes (default) and fall back to showing `TCP_ONLY` rows — but with no deep-test winner, `best_node` is intentionally empty and **nothing is applied**. Raise `max_nodes_to_test`, or check whether the subscription's nodes are reachable at all from the WAN side (`pwsentinel test-nodes` shows Phase 1 output).
- If the tables are empty *after* a successful modal run, the page could not read `latest_benchmark.json` — see the ACL/cache item above and confirm the `/var/run/pwsentinel/*` grants (both `/var/run` and `/tmp/run` paths are listed).

## Foreign DoH shows `ERR_000` on direct WAN

Expected on filtered networks: the DNS audit runs `curl` on the raw WAN interface, and DPI resets/drops TLS to known DoH hostnames (`dns.google`, `dns.quad9.net`, …). Sentinel picks whichever clean DoH actually answers directly (`best_doh`); IP-based endpoints such as `https://1.1.1.1/dns-query` often survive. `ERR_000` in the *direct* audit says nothing about that resolver through the tunnel.

## Apply says verification failed and rolled back

Read `apply.log` step by step. The usual causes:

- The new node is genuinely dead from this router (Phase-2 winner, but the full tunnel with the new DoH does not come up within 25 s + 4 s warmup). The snapshot is restored automatically; pick the next candidate or re-run the benchmark.
- `Failed to create safety backup` — `/etc/pwsentinel/` is not writable (should not happen on a normal install; the snapshot dir is created by `install.sh`/`apply.lua`).
- Direct DNS is only written when the winner passed the UDP poison check (`best_direct_dns_protocol='udp'`). A TCP-only/DoH-only direct winner is logged as advisory and skipped on purpose.

## Failsafe bypassed PassWall 2 (proxy off, direct internet works)

Expected only if you opted in (`failsafe_emergency_disable='1'`). Recovery is automatic twice over: a timer re-enables PassWall 2 after `failsafe_recover_after` minutes, and the persistent marker `/etc/config/.pwsentinel_bypass` makes the init script re-enable it on next start (including after a reboot). To end it now:

```sh
uci set passwall2.@global[0].enabled='1' && uci commit passwall2
/etc/init.d/passwall2 reload
rm -f /etc/config/.pwsentinel_bypass
```

If this keeps happening, the tunnel really is broken at the threshold you set — read `logread | grep pwsentinel` and the health history before raising thresholds.

## Rollback says no snapshot found

Snapshots live at `/etc/pwsentinel/backup_passwall2.uci` (previous generation: `.prev.uci`); pre-1.1.1 builds kept the only copy in `/var/run` (tmpfs), so after a reboot it was simply gone. `restore_backup()` falls back to the legacy path if present. If neither exists, there is nothing to restore — the last `apply` before the reboot is the configuration you are on; re-run a benchmark to get a fresh recommendation. Note only the latest snapshot is used by rollback; `.prev.uci` is a manual last resort (`cp /etc/pwsentinel/backup_passwall2.prev.uci /etc/config/passwall2`).

## SSH `Permission denied` during scripts

That's Dropbear rate-limiting rapid connections, not bad credentials. Batch commands into one session or space them a few seconds apart.

---

## Installer stops at Preflight, or `./files not found`

**Symptoms:** `Lua syntax error in ... - aborting, nothing was installed`, `lua not found`, `uci not found`, `curl is required`, or a failed smoke test (`Installed binary does not run`) right after copying.

**Meaning:** preflight runs *before* anything is copied, so a syntax failure leaves the previous install untouched — fix the file and re-run. `./files not found` means you ran `install.sh` outside the extracted tree (a bare downloaded script is not an installer); run it from inside a clone or a release tarball.

**Checks on the router:**

```sh
lua -v; command -v lua uci curl
uci -q get pwsentinel.main.enabled
ls /etc/pwsentinel/config-backup-*.uci   # installer backup of the previous config
```

Missing `curl` is the only dependency the installer tries to install itself (`apk add curl` / `opkg install curl`); if that fails because the router has no route yet, install it manually and re-run. Restoring the previous `pwsentinel` UCI is just copying the newest `config-backup-*.uci` back to `/etc/config/pwsentinel`.
