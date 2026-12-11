-- passwall-sentinel - Main Lua Orchestrator
io.stdout:setvbuf("no")
package.path = package.path .. ";/usr/share/?.lua;/usr/share/pwsentinel/?.lua"

local uci = require("uci").cursor()
local json_mod = require("pwsentinel.json")
local state = require("pwsentinel.state")
local defaults = require("pwsentinel.defaults")
local node_bench = require("pwsentinel.node_bench")
local dns_bench = require("pwsentinel.dns_bench")
local apply_mod = require("pwsentinel.apply")

local action = arg[1] or "check"

local STATE_DIR = state.STATE_DIR
local BENCHMARK_JSON = state.BENCHMARK_JSON

local function ensure_state_dir()
    state.ensure_dir()
end

local function clamp_int(v, lo, hi, fallback)
    local n = tonumber(v)
    if not n then return fallback end
    n = math.floor(n)
    if n < lo then return lo end
    if n > hi then return hi end
    return n
end

-- Direct DNS is only applied when the UDP probe passed its poison check. A
-- TCP-only or DoH-only winner stays an advisory recommendation: PassWall 2's
-- direct_dns setting is a plain UDP/TCP server, not a DoH endpoint.
local function verified_direct_dns(entry)
    if entry and entry.udp_status == "OK" and entry.ip then
        return { ip = entry.ip, protocol = "udp" }
    end
    return nil
end


local function do_check()
    ensure_state_dir()
    local auto_apply = uci:get("pwsentinel", "main", "auto_apply") or "0"
    local max_candidates = clamp_int(uci:get("pwsentinel", "main", "max_nodes_to_test"), 1, 20, defaults.max_nodes_to_test)
    local iface = uci:get("pwsentinel", "main", "direct_interface") or defaults.direct_interface
    local use_dom = uci:get("pwsentinel", "main", "use_domestic_as_primary") or "0"

    local force_auto, quiet = false, false
    for i = 2, #arg do
        if arg[i] == "--auto" then
            force_auto = true
        elseif arg[i] == "--quiet" then
            quiet = true
        else
            io.stderr:write("Unknown check option: " .. tostring(arg[i]) .. "\n")
            os.exit(1)
        end
    end

    print("================================================================================")
    print("          PASSWALL-SENTINEL: FULL ISOLATED BENCHMARK & AUDIT                    ")
    print("================================================================================")
    print("All tests run strictly via DIRECT WAN traffic. Zero impact on active session.\n")

    print("--- [1/2] BENCHMARKING PASSWALL 2 NODES (LATENCY, JITTER & TTFB) ---")
    local node_res, err = node_bench.run({ iface = iface, max_candidates = max_candidates, quiet = quiet })
    if not node_res then
        print("Node benchmark error: " .. tostring(err))
        os.exit(1)
    end

    print("\n--- [2/2] BENCHMARKING 50 DIRECT DNS PROVIDERS ---")
    local dns_res = dns_bench.run({ iface = iface, allow_domestic_as_primary = (use_dom == "1"), quiet = quiet })

    print("\n================================================================================")
    print("                           BENCHMARK SUMMARY                                    ")
    print("================================================================================")
    if node_res.best_node then
        print(string.format("🏆 Best Node: %s (ID: %s)", node_res.best_node.remarks, node_res.best_node.id))
        print(string.format("   Ping: %.1fms | Jitter: %.1fms | TTFB: %.1fms | Score: %.1f",
            node_res.best_node.tcp_rtt, node_res.best_node.jitter or 0, node_res.best_node.ttfb or 0, node_res.best_node.score or 0))
    else
        print("❌ No healthy nodes found.")
    end

    if dns_res.best_doh then
        print(string.format("🛡️  Best Remote DoH: %s (%.1fms)", dns_res.best_doh.name, dns_res.best_doh.doh_time or 0))
    end
    if dns_res.best_direct then
        local d_time = dns_res.best_direct.udp_time or dns_res.best_direct.tcp_time or 0
        print(string.format("🌍 Best International Direct DNS: %s (%.1fms)", dns_res.best_direct.name, d_time))
    end
    if dns_res.best_tcp then
        print(string.format("🚀 Best International TCP: %s (%.1fms)", dns_res.best_tcp.name, dns_res.best_tcp.tcp_time or 0))
    end
    if dns_res.best_domestic then
        print(string.format("🇮🇷 Best Iranian Domestic DNS (Reference): %s (%.1fms)", dns_res.best_domestic.name, dns_res.best_domestic.udp_time or 0))
    end
    print("================================================================================")

    -- Save comprehensive results in JSON for the LuCI Web UI
    local full_report = {
        timestamp = os.date("%Y-%m-%d %H:%M:%S"),
        best_node = node_res.best_node,
        best_doh = dns_res.best_doh,
        best_tcp = dns_res.best_tcp,
        best_udp = dns_res.best_udp,
        best_domestic = dns_res.best_domestic,
        best_direct = dns_res.best_direct,
        nodes = node_res.candidates or {},
        total_nodes = node_res.total_nodes or 0,
        reachable_nodes = node_res.reachable_nodes or 0,
        dns = dns_res.results or {}
    }

    json_mod.write_file(BENCHMARK_JSON, full_report)

    -- Save latest recommendation in UCI state (Primary DNS is strictly international)
    if node_res.best_node then
        uci:set("pwsentinel", "main", "best_node_id", node_res.best_node.id)
        uci:set("pwsentinel", "main", "best_node_name", node_res.best_node.remarks)
    else
        -- No deep-test winner this run: clear a stale recommendation from an
        -- earlier benchmark instead of letting the dashboard keep showing it
        -- as the current winner.
        uci:set("pwsentinel", "main", "best_node_id", "")
        uci:set("pwsentinel", "main", "best_node_name", "")
    end
    if dns_res.best_doh then
        uci:set("pwsentinel", "main", "best_doh_url", dns_res.best_doh.doh)
        uci:set("pwsentinel", "main", "best_doh_ip", dns_res.best_doh.ip)
    end
    if dns_res.best_direct then
        uci:set("pwsentinel", "main", "best_direct_dns", dns_res.best_direct.ip)
        local vd = verified_direct_dns(dns_res.best_direct)
        uci:set("pwsentinel", "main", "best_direct_dns_protocol", vd and vd.protocol or "")
    end
    uci:set("pwsentinel", "main", "last_run_time", os.date("%Y-%m-%d %H:%M:%S"))
    uci:commit("pwsentinel")

    -- Check auto-apply
    local apply_ok = true
    if force_auto or auto_apply == "1" then
        print("\n[Auto-Apply Active] Applying recommendations to PassWall 2...")
        if node_res.best_node then
            local doh_url = dns_res.best_doh and dns_res.best_doh.doh
            local doh_ip = dns_res.best_doh and dns_res.best_doh.ip
            local ok, msg = apply_mod.apply(
                node_res.best_node.id, doh_url, doh_ip,
                verified_direct_dns(dns_res.best_direct))
            apply_ok = ok == true
            if not apply_ok then
                print("[Auto-Apply] " .. tostring(msg))
            end
        end
    else
        print("\n[Manual Mode] Recommendations saved. To apply, run: pwsentinel apply")
    end

    -- Quality reading of the ACTIVE path last, so it describes the node that is
    -- active when check exits (after an auto-apply, that is the new node).
    local health_mod = require("pwsentinel.health")
    local hres = health_mod.run({ quiet = true })
    if hres and hres.payload then
        print(string.format("\n--- ACTIVE PATH QUALITY: %d%% (%s) ---",
            hres.rate or 0, hres.verdict or "?"))
    end

    if not apply_ok then os.exit(1) end

end

local function do_status()
    local current_node = uci:get("passwall2", "rulenode", "default_node") or "None"
    local current_node_name = "Unknown"
    if current_node ~= "None" then
        current_node_name = uci:get("passwall2", current_node, "remarks") or current_node
    end
    local current_doh = uci:get("passwall2", "@global[0]", "remote_dns_doh") or "None"

    local best_node = uci:get("pwsentinel", "main", "best_node_name") or "None"
    local best_node_id = uci:get("pwsentinel", "main", "best_node_id") or "None"
    local best_doh = uci:get("pwsentinel", "main", "best_doh_url") or "None"
    local best_direct = uci:get("pwsentinel", "main", "best_direct_dns") or "None"
    local last_run = uci:get("pwsentinel", "main", "last_run_time") or "Never"
    local auto_apply = uci:get("pwsentinel", "main", "auto_apply") or "0"
    local use_dom = uci:get("pwsentinel", "main", "use_domestic_as_primary") or "0"

    print("--- PASSWALL-SENTINEL STATUS ---")
    print(string.format("Active PassWall 2 Node: %s (%s)", current_node_name, current_node))
    print(string.format("Active Remote DoH DNS:  %s", current_doh))
    print(string.format("Auto-Apply Mode:        %s", auto_apply == "1" and "ENABLED (Automatic)" or "DISABLED (Manual Approval)"))
    print(string.format("Primary DNS Policy:     %s", use_dom == "1" and "DOMESTIC PERMITTED" or "STRICT INTERNATIONAL ONLY"))
    print(string.format("Last Benchmark Time:    %s", last_run))
    print("---------------------------------")
    print(string.format("Latest Proposed Node:   %s (%s)", best_node, best_node_id))
    print(string.format("Latest Proposed DoH:    %s", best_doh))
    print(string.format("Latest Proposed Direct: %s", best_direct))

end

local function do_apply()
    local node_id = uci:get("pwsentinel", "main", "best_node_id")
    local doh_url = uci:get("pwsentinel", "main", "best_doh_url")
    local doh_ip = uci:get("pwsentinel", "main", "best_doh_ip")
    local direct_ip = uci:get("pwsentinel", "main", "best_direct_dns")
    local direct_proto = uci:get("pwsentinel", "main", "best_direct_dns_protocol") or ""
    local direct_dns = nil
    if direct_proto == "udp" and direct_ip and direct_ip ~= "" then
        direct_dns = { ip = direct_ip, protocol = direct_proto }
    end

    if not node_id or node_id == "" then
        print("Error: No recommended node found. Run 'pwsentinel check' first.")
        os.exit(1)
    end

    local ok, msg = apply_mod.apply(node_id, doh_url, doh_ip, direct_dns)
    if not ok then os.exit(1) end

    -- Refresh the quality card immediately: otherwise the dashboard keeps
    -- showing the pre-apply sample of the previous node.
    local health = require("pwsentinel.health")
    local hres = health.run({ quiet = true })
    if hres and hres.payload then
        print(string.format("Post-apply quality: %d%% (%s)", hres.rate or 0, hres.verdict or "?"))
    end

end

local function do_failsafe()
    os.execute("/usr/share/pwsentinel/failsafe.sh")

end

local function do_rollback()
    local ok = apply_mod.restore_backup()
    if ok then
        print("Successfully rolled back PassWall 2 to previous snapshot.")
    else
        print("Error: No backup snapshot found to rollback.")
        os.exit(1)
    end

end

local function do_test_nodes()
    local iface = uci:get("pwsentinel", "main", "direct_interface") or defaults.direct_interface
    local max_candidates = clamp_int(uci:get("pwsentinel", "main", "max_nodes_to_test"), 1, 20, defaults.max_nodes_to_test)
    local res, err = node_bench.run({ iface = iface, max_candidates = max_candidates })
    if not res then
        print("Node benchmark error: " .. tostring(err))
        os.exit(1)
    end

end

local function do_test_dns()
    local use_dom = uci:get("pwsentinel", "main", "use_domestic_as_primary") or "0"
    local iface = uci:get("pwsentinel", "main", "direct_interface") or defaults.direct_interface
    dns_bench.run({ iface = iface, allow_domestic_as_primary = (use_dom == "1") })

end

local function do_health()
    -- Active quality sampling of the live tunnel (read-only unless --failover).
    local hopts = { json = false, quiet = false, failover = false }
    for i = 2, #arg do
        if arg[i] == "--json" then hopts.json = true
        elseif arg[i] == "--quiet" then hopts.quiet = true
        elseif arg[i] == "--failover" then hopts.failover = true
        else
            io.stderr:write("Unknown health option: " .. tostring(arg[i]) .. "\n")
            os.exit(1)
        end
    end
    local health = require("pwsentinel.health")
    local res = health.run(hopts)
    if not res then os.exit(1) end
    if res.skipped then os.exit(75) end
    os.exit(res.code or 0)

end

local actions = {
    check = do_check,
    status = do_status,
    apply = do_apply,
    rollback = do_rollback,
    failsafe = do_failsafe,
    ["test-nodes"] = do_test_nodes,
    ["test-dns"] = do_test_dns,
    health = do_health
}

local fn = actions[action]
if fn then
    fn()
else
    io.stderr:write("Unknown action: " .. tostring(action) .. " (try: pwsentinel version)\n")
    os.exit(1)
end
