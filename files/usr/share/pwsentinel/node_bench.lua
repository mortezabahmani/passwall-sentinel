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

local function deep_test_node(node_id)
    local test_port = 48950
    local flag = "url_test_" .. node_id
    local cfg_file = string.format("%s.json", flag)

    -- Ephemeral socks5 launcher via PassWall 2 runtime
    local start_cmd = string.format(
        "NO_REC_PROCESS=1 /usr/share/passwall2/app.sh run_socks flag='%s' node='%s' bind=127.0.0.1 socks_port=%d config_file='%s' >/dev/null 2>&1",
        flag, node_id, test_port, cfg_file
    )
    os.execute(start_cmd)
    os.execute("sleep 1")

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
        if s.address and s.port and s.remarks and
           not s.remarks:match("rulenode") and
           not s.remarks:match("Example") and
           not s.remarks:match("Front") and
           not s.remarks:match("Game") and
           not s.remarks:match("1TB") then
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

    -- Sort active nodes by TCP RTT
    table.sort(active_nodes, function(a, b) return a.tcp_rtt < b.tcp_rtt end)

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
        if #result_nodes > 0 and not best_node then
            best_node = result_nodes[1]
        end
    end

    return {
        best_node = best_node,
        candidates = result_nodes,
        total_nodes = #nodes,
        reachable_nodes = #active_nodes
    }
end

return M
