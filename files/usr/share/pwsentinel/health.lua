-- passwall-sentinel - Active Quality Sampler
--
-- The existing modules answer "which node looks fastest?" (node_bench) and
-- "is there any connectivity at all?" (single curl in apply/failsafe). Both are
-- single-shot: on a flaky node a single probe is a coin flip, so the watchdog
-- either misses a broken tunnel or trips on a transient failure.
--
-- This module answers a different question: "what share of NEW connections
-- through the ACTIVE PassWall 2 path actually succeed right now?".
--
-- It samples N HTTPS requests through the live tunnel, classifies every failure
-- (RST / TLS / timeout / DNS) and keeps a short sliding history so decisions can
-- be made on a rate with hysteresis instead of one request.
--
-- Read-only by default: it never touches PassWall 2 unless --failover is passed
-- AND pwsentinel.main.health_auto_failover='1'.

local uci = require("uci").cursor()
local json_mod = require("pwsentinel.json")

local M = {}

local STATE_DIR   = "/var/run/pwsentinel"
local HEALTH_JSON = STATE_DIR .. "/health.json"
local HISTORY     = STATE_DIR .. "/health_history.tsv"
local STREAK_FILE = STATE_DIR .. "/health_streak"
local QUARANTINE  = STATE_DIR .. "/health_quarantine"
local LOCK_DIR    = STATE_DIR .. "/health.lock"

local CONNECT_TIMEOUT = 4
local MAX_TIME        = 6
local QUARANTINE_TTL  = 1800   -- seconds a flaky target stays out of the sample

-- Endpoints chosen to be reachable through the tunnel from this region; a
-- target that is filtered regardless of node health would otherwise be
-- mistaken for a broken tunnel (quarantine handles the rest).
local DEFAULT_TARGETS = {
    "https://cp.cloudflare.com/generate_204",
    "https://www.google.com/generate_204",
    "https://connectivitycheck.gstatic.com/generate_204"
}

-- ---------------------------------------------------------------------------
-- small helpers
-- ---------------------------------------------------------------------------

local function sh_ok(cmd)
    local rc = os.execute(cmd)
    return rc == 0 or rc == true
end

local function read_file(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function write_file(path, data)
    -- Atomic replace: a reader (LuCI polling health.json) never sees a
    -- half-written file.
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return false end
    f:write(data)
    f:close()
    if os.rename(tmp, path) ~= true then
        os.remove(tmp)
        return false
    end
    return true
end

local function trim(s)
    -- note: the extra parentheses drop gsub's second return value (match count),
    -- otherwise tonumber(trim(x)) would receive it as a numeric base.
    return ((s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function split(s, sep)
    local out = {}
    if not s or s == "" then return out end
    for part in (s .. sep):gmatch("(.-)" .. sep) do
        out[#out + 1] = part
    end
    return out
end

-- ---------------------------------------------------------------------------
-- lock (avoids two cron cycles / a UI run overlapping each other)
-- ---------------------------------------------------------------------------

local function pid_alive(pid)
    local n = tonumber(tostring(pid or ""):match("^(%d+)"))
    if not n or n <= 0 then return false end
    return sh_ok(string.format("kill -0 %d 2>/dev/null", n))
end

local lock_token = nil

local function self_pid()
    local f = io.open("/proc/self/stat", "r")
    if not f then return nil end
    local line = f:read("*l") or ""
    f:close()
    return line:match("^(%d+)")
end

local function acquire_lock()
    sh_ok("mkdir -p " .. STATE_DIR)
    local pid = self_pid()
    lock_token = tostring(pid or "?") .. "-" .. tostring(os.time())

    if not sh_ok("mkdir " .. LOCK_DIR .. " 2>/dev/null") then
        local holder = trim(read_file(LOCK_DIR .. "/pid") or "")
        if not pid_alive(holder) then
            -- The holder may have created the directory but not written its
            -- pid yet. Give it a moment instead of deleting a live lock.
            os.execute("sleep 1")
            holder = trim(read_file(LOCK_DIR .. "/pid") or "")
        end
        if pid_alive(holder) or holder == "" then
            return false, "busy"
        end
        sh_ok("rm -rf " .. LOCK_DIR)
        if not sh_ok("mkdir " .. LOCK_DIR .. " 2>/dev/null") then
            return false, "busy"
        end
    end

    write_file(LOCK_DIR .. "/pid", (pid or os.time()) .. "\t" .. lock_token .. "\n")
    return true
end

local function release_lock()
    -- Only remove the lock if it is still ours (it may have been re-acquired
    -- by a successor after a steal).
    local raw = read_file(LOCK_DIR .. "/pid") or ""
    local token = raw:match("\t([^\n]+)")
    if lock_token and token == lock_token then
        sh_ok("rm -rf " .. LOCK_DIR)
    end
end

-- ---------------------------------------------------------------------------
-- probing
-- ---------------------------------------------------------------------------

local function classify(rc, code, conn_s, tls_s)
    rc = tonumber(rc) or -1
    if rc == 0 and code ~= "000" and code ~= "" then
        return "OK"
    end

    local labels = {
        ["6"]  = "DNS_FAIL",
        ["7"]  = "CONNECT_REFUSED",
        ["28"] = "TIMEOUT",
        ["35"] = "TLS_FAIL",
        ["52"] = "EMPTY_REPLY",
        ["55"] = "SEND_FAIL",
        ["56"] = "RESET"
    }
    local label = labels[tostring(rc)] or ("ERR_" .. tostring(rc))

    -- A sub-100ms TCP connect followed by an immediate failure means the
    -- connection was accepted locally (PassWall 2 redirect) and the outbound
    -- dial died. That is the "first attempt fails" signature.
    local conn = tonumber(conn_s) or 0
    local tls = tonumber(tls_s) or 0
    if tls == 0 and conn > 0 and conn < 0.1 then
        label = label .. "_AT_PROXY"
    end

    return label
end

local function probe(url)
    local cmd = string.format(
        "out=$(curl -s -o /dev/null -m %d --connect-timeout %d " ..
        "-w '%%{http_code}|%%{time_connect}|%%{time_appconnect}|%%{time_total}' '%s' 2>/dev/null); " ..
        "rc=$?; echo \"$out|$rc\"",
        MAX_TIME, CONNECT_TIMEOUT, url)

    local f = io.popen(cmd)
    local raw = f and f:read("*a") or ""
    if f then f:close() end
    raw = trim(raw:gsub("[\r\n]+", ""))

    local p = split(raw, "|")
    local code  = trim(p[1] or "")
    local conn  = tonumber(p[2]) or 0
    local tls   = tonumber(p[3]) or 0
    local total = tonumber(p[4]) or 0
    local rc    = tonumber(p[5]) or -1

    return {
        url = url,
        code = code,
        connect_ms = math.floor(conn * 1000 + 0.5),
        tls_ms = math.floor(tls * 1000 + 0.5),
        total_ms = math.floor(total * 1000 + 0.5),
        rc = rc,
        state = classify(rc, code, conn, tls),
        ok = (rc == 0 and code ~= "000" and code ~= "")
    }
end

-- ---------------------------------------------------------------------------
-- direct-WAN baseline (separates "my LTE/ISP is down" from "the node is bad")
-- ---------------------------------------------------------------------------

local function baseline()
    local gw = ""
    local f = io.popen("ip -4 route show default 2>/dev/null | awk 'NR==1{print $3}'")
    if f then gw = trim(f:read("*a") or ""); f:close() end

    local wan_state = "unknown"
    local g = io.popen("ubus call network.interface.wan status 2>/dev/null")
    if g then
        local s = g:read("*a") or ""
        g:close()
        if s:find('"up"%s*:%s*true') then wan_state = "up"
        elseif s:find('"up"%s*:%s*false') then wan_state = "down" end
    end

    local gw_ok = false
    if gw:match("^%d+%.%d+%.%d+%.%d+$") then
        gw_ok = sh_ok(string.format("ping -c 2 -W 2 %s >/dev/null 2>&1", gw))
    end

    -- ICMP is not redirected by PassWall 2 (accept_icmp=0), so this is a real
    -- link-level check, independent of the tunnel.
    local inet_ok = sh_ok("ping -c 2 -W 2 1.1.1.1 >/dev/null 2>&1")

    local link_up
    if wan_state == "down" then
        link_up = false
    else
        -- Either signal is enough: some CPE gateways do not answer ICMP, and
        -- ubus can be unavailable. Only "both silent" means the link is down.
        link_up = gw_ok or inet_ok
    end

    return {
        wan_up = link_up,
        wan_state = wan_state,
        gateway = gw,
        gateway_ok = gw_ok,
        inet_ok = inet_ok
    }
end

-- ---------------------------------------------------------------------------
-- target quarantine: a target that fails while others work is a bad target,
-- not a bad tunnel. Skipped for one cycle, then re-evaluated.
-- ---------------------------------------------------------------------------

local function load_qstate()
    local st = {}
    for _, line in ipairs(split(read_file(QUARANTINE) or "", "\n")) do
        local url, strikes, until_ts = line:match("^(.-)\t(%d+)\t(%d+)$")
        if url then
            st[url] = { strikes = tonumber(strikes) or 0, until_ts = tonumber(until_ts) or 0 }
        end
    end
    return st
end

local function save_qstate(st)
    local now_ts = os.time()
    local lines = {}
    for url, e in pairs(st) do
        if e.strikes > 0 or e.until_ts > now_ts then
            lines[#lines + 1] = string.format("%s\t%d\t%d", url, e.strikes, e.until_ts)
        end
    end
    table.sort(lines)
    write_file(QUARANTINE, #lines > 0 and (table.concat(lines, "\n") .. "\n") or "")
end

-- ---------------------------------------------------------------------------
-- history
-- ---------------------------------------------------------------------------

local function load_history(max)
    local rows = {}
    for _, line in ipairs(split(read_file(HISTORY) or "", "\n")) do
        line = trim(line)
        if line ~= "" then
            local c = split(line, "\t")
            if #c >= 6 then
                rows[#rows + 1] = {
                    time = c[1], ok = tonumber(c[2]) or 0, total = tonumber(c[3]) or 0,
                    rate = tonumber(c[4]) or 0, verdict = c[5], node = c[6]
                }
            end
        end
    end
    while #rows > max do table.remove(rows, 1) end
    return rows
end

local function save_history(rows, max)
    while #rows > max do table.remove(rows, 1) end
    local out = {}
    for _, r in ipairs(rows) do
        out[#out + 1] = string.format("%s\t%d\t%d\t%d\t%s\t%s",
            r.time, r.ok, r.total, r.rate, r.verdict, r.node or "-")
    end
    write_file(HISTORY, table.concat(out, "\n") .. "\n")
end

-- ---------------------------------------------------------------------------
-- failover (only on explicit request)
-- ---------------------------------------------------------------------------

local function pick_next_node(current_id)
    local raw = read_file(STATE_DIR .. "/latest_benchmark.json")
    if not raw then return nil, "no benchmark report" end

    -- The report is written by our own encoder, but Lua table iteration order
    -- is not stable, so field order inside a node object varies between runs.
    -- Extract id and status independently per object instead of assuming
    -- "id" appears before "status". Only nodes that passed the deep test
    -- (status OK) and still exist in PassWall 2 are eligible; falling back to
    -- an untested node is how a failover lands on a worse node than the one
    -- it is leaving.
    local function field(obj, name)
        return obj:match('"' .. name .. '"%s*:%s*"([^"]+)"')
    end

    for obj in raw:gmatch("{[^{}]-}") do
        local id = field(obj, "id")
        local status = field(obj, "status")
        if id and id ~= current_id and status == "OK"
            and id:match("^[%w_%-]+$") and uci:get("passwall2", id, "remarks") then
            return id, nil
        end
    end
    return nil, "no verified OK candidate in benchmark report"
end

local function sample(probe_count, targets, offset)
    local qstate = load_qstate()
    local now_ts = os.time()

    local usable = {}
    for _, t in ipairs(targets) do
        local q = qstate[t]
        if not q or q.until_ts <= now_ts then usable[#usable + 1] = t end
    end
    if #usable == 0 then usable = targets end

    -- Rotate the starting target every cycle so the extra probe does not always
    -- land on the same endpoint (very low probe counts are otherwise biased).
    offset = math.floor((offset or 0) % #usable)

    local samples = {}
    local ok_n, total_n = 0, 0
    for i = 1, probe_count do
        local url = usable[((i - 1 + offset) % #usable) + 1]
        local r = probe(url)
        samples[#samples + 1] = r
        total_n = total_n + 1
        if r.ok then ok_n = ok_n + 1 end
    end

    local per_target = {}
    for _, s in ipairs(samples) do
        local e = per_target[s.url] or { ok = 0, total = 0 }
        e.total = e.total + 1
        if s.ok then e.ok = e.ok + 1 end
        per_target[s.url] = e
    end

    local working = 0
    for _, e in pairs(per_target) do
        if e.ok > 0 then working = working + 1 end
    end
    local global_rate = total_n > 0 and ((ok_n * 100) / total_n) or 0

    -- Cross-cycle strikes: a target that fails two cycles in a row while the
    -- path as a whole is mostly working is a filtered/mikbehaving endpoint, not
    -- a broken tunnel. (A within-cycle count is not enough: with 3 targets and
    -- 4 probes the middle target only ever gets one probe.)
    for url, e in pairs(per_target) do
        local qs = qstate[url] or { strikes = 0, until_ts = 0 }
        if e.ok == 0 then
            qs.strikes = qs.strikes + 1
            if qs.strikes >= 2 and working > 0 and global_rate >= 60 then
                qs.until_ts = now_ts + QUARANTINE_TTL
                qs.strikes = 0
            end
        else
            qs.strikes = 0
            qs.until_ts = 0
        end
        qstate[url] = qs
    end

    -- Always keep at least two targets in rotation.
    local function active_count()
        local n = 0
        for _, t in ipairs(targets) do
            local q = qstate[t]
            if not q or q.until_ts <= now_ts then n = n + 1 end
        end
        return n
    end
    while active_count() < 2 do
        local pick, pick_ts
        for url, q in pairs(qstate) do
            if q.until_ts > now_ts and (not pick_ts or q.until_ts < pick_ts) then
                pick, pick_ts = url, q.until_ts
            end
        end
        if not pick then break end
        qstate[pick].until_ts = 0
        qstate[pick].strikes = 0
    end

    save_qstate(qstate)

    return samples, ok_n, total_n
end

-- ---------------------------------------------------------------------------
-- main entry
-- ---------------------------------------------------------------------------

local function clamp_int(v, lo, hi, fallback)
    local n = tonumber(v)
    if not n then return fallback end
    n = math.floor(n)
    if n < lo then return lo end
    if n > hi then return hi end
    return n
end

local function valid_target(u)
    if type(u) ~= "string" then return false end
    if u:sub(1, 8) ~= "https://" or #u < 12 or #u > 300 then return false end
    -- The URL is interpolated into a single-quoted shell argument by probe().
    if u:find("[%s'\"`;$|<>\\]") then return false end
    return true
end

function M.run(opts)
    opts = opts or {}

    local probe_count = clamp_int(uci:get("pwsentinel", "main", "health_probe_count"), 2, 12, 6)
    local min_ok      = clamp_int(uci:get("pwsentinel", "main", "health_min_success_pct"), 50, 100, 80)
    local deg_ok      = clamp_int(uci:get("pwsentinel", "main", "health_degrade_pct"), 1, 99, 50)
    if deg_ok >= min_ok then deg_ok = min_ok - 1 end
    local hist_max    = clamp_int(uci:get("pwsentinel", "main", "health_history_size"), 24, 10000, 720)

    local targets_raw = uci:get("pwsentinel", "main", "health_targets")
    local targets = {}
    if targets_raw and trim(targets_raw) ~= "" then
        for _, t in ipairs(split(targets_raw, ",")) do
            t = trim(t)
            if valid_target(t) then targets[#targets + 1] = t end
        end
    end
    if #targets == 0 then targets = DEFAULT_TARGETS end

    local locked, why = acquire_lock()
    if not locked then
        if opts.json then
            print(json_mod.encode({ ok = false, skipped = true, reason = why or "busy" }))
        elseif not opts.quiet then
            print("health: another sampler run is in progress, skipping.")
        end
        return { ok = false, skipped = true, code = 75 }
    end

    local node_id = uci:get("passwall2", "rulenode", "default_node") or "None"
    local node_name = node_id ~= "None" and (uci:get("passwall2", node_id, "remarks") or node_id) or "None"

    local history = load_history(hist_max)
    local samples, ok_n, total_n = sample(probe_count, targets, #history)
    local base = baseline()

    local rate = total_n > 0 and math.floor((ok_n * 100) / total_n + 0.5) or 0

    local verdict
    if rate >= min_ok then
        verdict = "HEALTHY"
    elseif not base.wan_up then
        -- Only blame the link when probes also failed: a high success rate
        -- through the tunnel is stronger evidence than a silent ICMP gateway.
        verdict = "LINK_DOWN"
    elseif rate >= deg_ok then
        verdict = "DEGRADED"
    else
        verdict = "BROKEN"
    end

    local prev_streak = tonumber(trim(read_file(STREAK_FILE) or "0")) or 0
    local streak = 0
    if verdict == "HEALTHY" then
        streak = 0
    elseif verdict == "LINK_DOWN" then
        streak = prev_streak               -- link outages are counted by the link, not here
    else
        streak = prev_streak + 1
    end
    write_file(STREAK_FILE, tostring(streak) .. "\n")

    local errors = {}
    for _, s in ipairs(samples) do
        if not s.ok then
            errors[s.state] = (errors[s.state] or 0) + 1
        end
    end

    local now = os.date("%Y-%m-%d %H:%M:%S")
    history[#history + 1] = {
        time = now, ok = ok_n, total = total_n, rate = rate,
        verdict = verdict, node = node_id
    }
    save_history(history, hist_max)

    local recent = {}
    for i = math.max(1, #history - 19), #history do
        recent[#recent + 1] = history[i]
    end

    local payload = {
        ok = true,
        timestamp = now,
        node = { id = node_id, name = node_name },
        probe_count = total_n,
        success = ok_n,
        success_rate = rate,
        verdict = verdict,
        consecutive_failures = streak,
        thresholds = { healthy = min_ok, degraded = deg_ok },
        link = base,
        errors = errors,
        samples = samples,
        history = recent
    }

    local code = 0
    if verdict == "DEGRADED" then code = 2
    elseif verdict == "BROKEN" then code = 3
    elseif verdict == "LINK_DOWN" then code = 4 end

    -- Optional automatic failover: explicit request and explicit config gate.
    local auto_ok = (uci:get("pwsentinel", "main", "health_auto_failover") or "0") == "1"
    local confirm = clamp_int(uci:get("pwsentinel", "main", "health_confirm_cycles"), 1, 10, 2)
    local did_failover = false

    -- Cooldown after a failed failover, so a genuinely dead upstream cannot make
    -- the watchdog restart PassWall 2 every cycle.
    local cooldown_file = STATE_DIR .. "/health_cooldown"
    local cooldown_until = tonumber(trim(read_file(cooldown_file) or "0")) or 0

    if opts.failover and auto_ok and (verdict == "BROKEN" or verdict == "DEGRADED")
       and streak >= confirm and base.wan_up
       and os.time() >= cooldown_until then
        local apply_mod = require("pwsentinel.apply")
        local next_id, err = pick_next_node(node_id)
        if next_id then
            if not opts.json then
                print(string.format(
                    "[health] quality %d%% (%s) on %s -> switching to %s",
                    rate, verdict, node_id, next_id))
            end
            local applied, apply_msg = apply_mod.apply(next_id, nil, nil, nil)
            if not applied then
                if not opts.json then
                    print("[health] failover apply failed: " .. tostring(apply_msg))
                end
                payload.failover_attempt = { from = node_id, to = next_id, applied = false, message = tostring(apply_msg) }
                write_file(cooldown_file, tostring(os.time() + 1800) .. "\n")
            else
                -- re-sample on the new path to decide whether to keep it
                local s2, ok2, tot2 = sample(probe_count, targets, #history + 1)
                local rate2 = tot2 > 0 and math.floor((ok2 * 100) / tot2 + 0.5) or 0
                if rate2 < min_ok then
                    if not opts.json then
                        print(string.format("[health] new path only %d%% -> rolling back", rate2))
                    end
                    apply_mod.restore_backup()
                    payload.failover_attempt = { from = node_id, to = next_id, rate_after = rate2, rolled_back = true }
                    write_file(cooldown_file, tostring(os.time() + 1800) .. "\n")
                else
                    did_failover = true
                    local next_name = uci:get("passwall2", next_id, "remarks") or next_id
                    local errs2 = {}
                    for _, s in ipairs(s2) do
                        if not s.ok then errs2[s.state] = (errs2[s.state] or 0) + 1 end
                    end
                    payload.failover = { from = node_id, to = next_id, rate_after = rate2 }
                    payload.node = { id = next_id, name = next_name }
                    payload.success = ok2
                    payload.probe_count = tot2
                    payload.success_rate = rate2
                    payload.verdict = rate2 >= min_ok and "HEALTHY" or (rate2 >= deg_ok and "DEGRADED" or "BROKEN")
                    payload.consecutive_failures = 0
                    payload.errors = errs2
                    payload.samples = s2
                    streak = 0
                    write_file(STREAK_FILE, "0\n")
                    history[#history + 1] = {
                        time = os.date("%Y-%m-%d %H:%M:%S"), ok = ok2, total = tot2,
                        rate = rate2, verdict = payload.verdict, node = next_id
                    }
                    save_history(history, hist_max)
                    local recent2 = {}
                    for i = math.max(1, #history - 19), #history do
                        recent2[#recent2 + 1] = history[i]
                    end
                    payload.history = recent2
                    code = 0
                    write_file(cooldown_file, "0\n")
                end
            end
        elseif not opts.json then
            print("[health] failover skipped: " .. tostring(err))
        end
    end

    -- Persist after any failover, so the UI card describes the path that is
    -- active now rather than the node we just switched away from.
    json_mod.write_file(HEALTH_JSON, payload)

    if opts.json then
        print(json_mod.encode(payload))
    elseif not opts.quiet then
        print("--- PASSWALL SENTINEL: ACTIVE PATH QUALITY ---")
        print(string.format("Node:        %s (%s)", node_name, node_id))
        print(string.format("Probes:      %d/%d succeeded (%d%%)", ok_n, total_n, rate))
        print(string.format("Verdict:     %s%s", verdict,
            streak > 0 and string.format(" (consecutive: %d)", streak) or ""))
        print(string.format("Link:        wan_up=%s gateway=%s(%s) inet=%s",
            tostring(base.wan_up), base.gateway ~= "" and base.gateway or "?",
            tostring(base.gateway_ok), tostring(base.inet_ok)))
        if next(errors) then
            local parts = {}
            for k, v in pairs(errors) do parts[#parts + 1] = string.format("%s=%d", k, v) end
            table.sort(parts)
            print("Failures:    " .. table.concat(parts, " "))
        end
        for _, s in ipairs(samples) do
            print(string.format("  %-4s %-18s conn=%4dms tls=%5dms  %s",
                s.ok and "OK" or "FAIL", s.state, s.connect_ms, s.tls_ms,
                s.url:gsub("^https?://", "")))
        end
        if verdict == "LINK_DOWN" then
            print("Note: the LTE/WAN link itself is down - this is not a node problem.")
        elseif verdict ~= "HEALTHY" then
            print("Note: direct WAN is fine, so the loss is on the proxy path.")
        end
    end

    release_lock()
    return { code = code, verdict = verdict, rate = rate, failover = did_failover, payload = payload }
end

return M
