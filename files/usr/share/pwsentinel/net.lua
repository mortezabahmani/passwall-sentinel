-- passwall-sentinel - Shared network probes
--
-- The TCP-connect probe and the curl timing probe used to exist in three
-- slightly different copies (node_bench, dns_bench, health). They now live
-- here with identical semantics; nixio is required lazily inside the probe
-- so pure helpers (classify_curl) can be unit-tested without OpenWrt.

local M = {}

local function trim(s)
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

-- One non-blocking TCP connect. Returns the handshake time in ms, or nil.
function M.probe_tcp_once(host, port, iface, timeout_ms)
    local nixio = require("nixio")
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

-- Map a curl run onto the failure classes the health sampler reports.
-- `conn_s`/`tls_s` are curl's time_connect/time_appconnect in seconds.
-- A sub-100ms connect followed by no TLS means the connection was accepted
-- locally (PassWall 2 redirect) and the outbound dial died.
function M.classify_curl(rc, code, conn_s, tls_s)
    rc = tonumber(rc) or -1
    if rc == 0 and code ~= "000" and code ~= "" then
        return "OK"
    end

    local labels = {
        ["6"] = "DNS_FAIL",
        ["7"] = "CONNECT_REFUSED",
        ["28"] = "TIMEOUT",
        ["35"] = "TLS_FAIL",
        ["52"] = "EMPTY_REPLY",
        ["55"] = "SEND_FAIL",
        ["56"] = "RESET"
    }
    local label = labels[tostring(rc)] or ("ERR_" .. tostring(rc))

    local conn = tonumber(conn_s) or 0
    local tls = tonumber(tls_s) or 0
    if tls == 0 and conn > 0 and conn < 0.1 then
        label = label .. "_AT_PROXY"
    end

    return label
end

-- One curl with curl's timing fields. Returns
-- { code=string, connect=number(sec), appconnect=number(sec),
--   total=number(sec), rc=number }.
-- Callers must validate `url` first (it is single-quoted into the command).
function M.curl_fields(url, max_time, connect_timeout)
    max_time = max_time or 6
    connect_timeout = connect_timeout or 4
    local cmd = string.format(
        "out=$(curl -s -o /dev/null -m %d --connect-timeout %d " ..
        "-w '%%{http_code}|%%{time_connect}|%%{time_appconnect}|%%{time_total}' '%s' 2>/dev/null); " ..
        "rc=$?; echo \"$out|$rc\"",
        max_time, connect_timeout, url)

    local f = io.popen(cmd)
    local raw = f and f:read("*a") or ""
    if f then f:close() end
    raw = trim(raw:gsub("[\r\n]+", ""))

    local p = split(raw, "|")
    return {
        code = trim(p[1] or ""),
        connect = tonumber(p[2]) or 0,
        appconnect = tonumber(p[3]) or 0,
        total = tonumber(p[4]) or 0,
        rc = tonumber(p[5]) or -1
    }
end

return M
