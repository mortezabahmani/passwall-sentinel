local nixio = require("nixio")
local uci = require("uci").cursor()

local M = {}

local function probe_tcp_once(host, port, iface, timeout_ms)
    timeout_ms = timeout_ms or 1500
    local s = nixio.socket("inet", "stream")
    if not s then return nil end
    if iface then pcall(function() s:setopt("socket", "bindtodevice", iface) end) end
    s:setblocking(false)

    local t0, u0 = nixio.gettimeofday()
    s:connect(host, tonumber(port) or 443)
    local fds = { { fd = s, events = nixio.poll_flags("out") } }
    local poll_res = nixio.poll(fds, timeout_ms)
    local err = s:getopt("socket", "error")
    local t1, u1 = nixio.gettimeofday()
    s:close()

    if poll_res and poll_res > 0 and (err == 0 or err == nil) then
        return ((t1 - t0) * 1000) + ((u1 - u0) / 1000)
    end
    return nil
end

local function test_tcp_and_jitter(host, port, iface)
    local rtt1 = probe_tcp_once(host, port, iface, 1500)
    if not rtt1 then return nil, nil end

    -- Second rapid probe to measure network jitter
    local rtt2 = probe_tcp_once(host, port, iface, 1500)
    if not rtt2 then
        return rtt1, 0
    end

    local avg_rtt = (rtt1 + rtt2) / 2
    local jitter = math.abs(rtt2 - rtt1)
    return avg_rtt, jitter
end

local function self_pid()
    local f = io.open("/proc/self/stat", "r")
    if not f then return 0 end
    local line = f:read("*l") or ""
    f:close()
    return tonumber(line:match("^(%d+)")) or 0
end

local function wait_for_listen(port)
    -- app.sh needs a moment to bring the ephemeral SOCKS listener up; a fixed
    -- sleep scored healthy nodes as FAIL on slow ARM starts. BusyBox sleep on
    -- this platform rejects fractional seconds ("sleep: invalid number"), so
    -- poll with whole-second sleeps: probe, sleep 1, probe, sleep 1, probe.
    for _ = 1, 3 do
        if probe_tcp_once("127.0.0.1", port, nil, 250) then return true end
        os.execute("sleep 1")
    end
    return probe_tcp_once("127.0.0.1", port, nil, 250) ~= nil
end

local function deep_test_node(node_id)
    if type(node_id) ~= "string" or not node_id:match("^[%w_%-]+$") then
        return nil, "FAIL"
    end
    -- Per-process port and flag: overlapping UI/cron/CLI benchmarks must not
    -- share a listener (one run's curl measured another run's node) or kill
    -- each other's ephemeral processes during cleanup.
    local pid = self_pid()
    local test_port = 48950 + (pid % 10000)
    local flag = string.format("url_test_%s_%d", node_id, pid)
    local cfg_file = string.format("%s.json", flag)

    -- Ephemeral socks5 launcher via PassWall 2 runtime
    local start_cmd = string.format(
        "NO_REC_PROCESS=1 /usr/share/passwall2/app.sh run_socks flag='%s' node='%s' bind=127.0.0.1 socks_port=%d config_file='%s' >/dev/null 2>&1",
        flag, node_id, test_port, cfg_file
    )
    os.execute(start_cmd)
    wait_for_listen(test_port)

    local curl_cmd = string.format(
        "curl --connect-timeout 3 --max-time 5 -s -w '%%{http_code}:%%{time_starttransfer}' -x socks5h://127.0.0.1:%d 'http://www.apple.com/library/test/success.html' 2>/dev/null",
        test_port
    )
    local f = io.popen(curl_cmd)
    local out = f and f:read("*a") or ""
    if f then f:close() end

    local code, pre = out:match("(%d+):([%d%.]+)")
    if code ~= "200" and code ~= "204" then
        -- Fallback secondary probe to Google generate_204
        local curl_fb = string.format(
            "curl --connect-timeout 3 --max-time 5 -s -w '%%{http_code}:%%{time_starttransfer}' -x socks5h://127.0.0.1:%d 'https://www.google.com/generate_204' 2>/dev/null",
            test_port
        )
        local f_fb = io.popen(curl_fb)
        local out_fb = f_fb and f_fb:read("*a") or ""
        if f_fb then f_fb:close() end
        code, pre = out_fb:match("(%d+):([%d%.]+)")
    end

    -- Clean up ephemeral test process and config
    local cleanup_cmd = string.format(
        "busybox pgrep -af '%s' | awk '!/grep/{print $1}' | xargs kill -9 >/dev/null 2>&1; rm -f /tmp/etc/passwall2/*%s*.*",
        flag, flag
    )
    os.execute(cleanup_cmd)

    if code == "200" or code == "204" then
        return tonumber(pre) * 1000, "OK"
    elseif code and code ~= "000" then
        return nil, "HTTP_" .. code
    else
        return nil, "FAIL"
    end
end

-- Hardware penalty scoring for low-power ARMv7 CPUs (Google Wifi AC-1304)
local function calculate_protocol_penalty(node)
    local penalty = 0
    local proto = (node.protocol or ""):lower()
    local trans = (node.transport or ""):lower()

    if trans:find("grpc") then
        penalty = penalty + 120 -- gRPC multiplexing overhead
    elseif trans:find("xhttp") or trans:find("splithttp") then
        penalty = penalty + 100
    elseif trans:find("quic") or trans:find("h3") or proto:find("hysteria") then
        penalty = penalty + 180 -- High userspace UDP packet processing load
    end

    if proto:find("vmess") then
        penalty = penalty + 80 -- Extra encryption layer
    end

    return penalty
end

function M.run(opts)
    opts = opts or {}
    local iface = opts.iface or "wan"
    local max_candidates = opts.max_candidates or 5
    local nodes = {}

    -- 1. Read all valid proxy nodes from PassWall 2 UCI
    uci:foreach("passwall2", "nodes", function(s)
        local remarks = s.remarks or ""
        local remarks_l = remarks:lower()
        local is_example = (s[".name"] == "examplenode") or remarks_l:match("^example") ~= nil
        local is_traffic_info = remarks:find("/1TB", 1, true) or remarks_l:find("/%d+%.?%d*tb") or remarks:find("/1024", 1, true)
        if s.address and s.port and s.remarks and not is_example and not is_traffic_info
           and remarks_l ~= "rulenode" then
            table.insert(nodes, {
                id = s[".name"],
                remarks = s.remarks,
                protocol = s.protocol or "vless",
                transport = s.transport or "raw",
                address = s.address,
                port = s.port,
                type = s.type or "Xray"
            })
        end
    end)

    if #nodes == 0 then
        return nil, "No valid proxy nodes found in /etc/config/passwall2"
    end

    if not opts.quiet then
        print(string.format("Loaded %d nodes from PassWall 2.", #nodes))
        print("Phase 1: Rapid direct WAN TCP & Jitter reachability test...")
    end

    -- 2. Phase 1: Test TCP ping and jitter directly through WAN
    local active_nodes = {}
    for _, n in ipairs(nodes) do
        local rtt, jitter = test_tcp_and_jitter(n.address, n.port, iface)
        if rtt then
            n.tcp_rtt = rtt
            n.jitter = jitter or 0
            table.insert(active_nodes, n)
        end
    end

    -- Sort reachable nodes by ping, then deep-test in ping+penalty order.
    -- All CDN endpoints answer in roughly the same RTT range, so sorting by
    -- ping alone spends the attempt budget on heavy transports (grpc/xhttp/h3)
    -- that dominate the top of the list. Adding the same CPU penalty used in
    -- scoring tests light transports first; the winner is still chosen by the
    -- composite score below.
    local function phase2_order_key(n)
        return n.tcp_rtt + calculate_protocol_penalty(n)
    end
    table.sort(active_nodes, function(a, b)
        return phase2_order_key(a) < phase2_order_key(b)
    end)

    -- 3. Phase 2: Deep test candidates until we reach target working nodes
    local target_working = math.min(max_candidates, #active_nodes)
    local max_attempts = math.min(target_working * 6, #active_nodes)
    local candidates = {}
    local tested_count = 0

    if not opts.quiet then
        print(string.format("Phase 1 completed: %d/%d nodes reachable.", #active_nodes, #nodes))
        print(string.format("Phase 2: Deep censorship bypass test (seeking top %d working candidates)...", target_working))
        print(string.format("%-36s | %-10s | %-8s | %-11s | %-8s", "Node Name", "Ping", "Jitter", "TTFB (Real)", "Score"))
        print(string.rep("-", 82))
    end

    for _, n in ipairs(active_nodes) do
        if #candidates >= target_working then break end
        tested_count = tested_count + 1
        if tested_count > max_attempts then break end

        local ttfb, status = deep_test_node(n.id)
        n.ttfb = ttfb
        n.status = status

        if status == "OK" and ttfb then
            local penalty = calculate_protocol_penalty(n)
            -- Composite Score: prioritizes low latency, low jitter, and low CPU load
            n.score = (ttfb * 0.5) + (n.tcp_rtt * 0.3) + ((n.jitter or 0) * 0.5) + penalty
            table.insert(candidates, n)
            if not opts.quiet then
                print(string.format("%-36s | %-8.1fms | %-6.1fms | %-9.1fms | %-8.1f",
                    n.remarks:sub(1, 36), n.tcp_rtt, n.jitter or 0, ttfb, n.score))
            end
        else
            if not opts.quiet then
                print(string.format("%-36s | %-8.1fms | %-6.1fms | %-11s | N/A",
                    n.remarks:sub(1, 36), n.tcp_rtt, n.jitter or 0, status or "FAIL"))
            end
        end
    end

    -- Pick winner with lowest composite score
    table.sort(candidates, function(a, b) return a.score < b.score end)
    local best_node = candidates[1]

    -- If no candidates passed deep test, include top TCP reachable nodes for visibility
    local result_nodes = {}
    for _, c in ipairs(candidates) do
        table.insert(result_nodes, c)
    end
    if #result_nodes == 0 then
        for i = 1, math.min(max_candidates, #active_nodes) do
            local an = active_nodes[i]
            an.status = an.status or "TCP_ONLY"
            an.score = an.tcp_rtt + ((an.jitter or 0) * 0.5)
            table.insert(result_nodes, an)
        end
        -- Deliberately no winner here: a node that never passed the deep test
        -- must not be saved as best_node_id or auto-applied. It stays visible
        -- in the table as TCP_ONLY for manual inspection.
    end

    return {
        best_node = best_node,
        candidates = result_nodes,
        total_nodes = #nodes,
        reachable_nodes = #active_nodes
    }
end

return M
