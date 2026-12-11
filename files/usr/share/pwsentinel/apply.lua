local uci = require("uci").cursor()

local M = {}

local STATE_DIR = "/var/run/pwsentinel"
-- The snapshot must survive a reboot: /var/run is tmpfs, so a backup kept
-- there is gone exactly when rollback is most likely to be needed.
local BACKUP_DIR  = "/etc/pwsentinel"
local BACKUP_FILE = BACKUP_DIR .. "/backup_passwall2.uci"
local BACKUP_PREV = BACKUP_DIR .. "/backup_passwall2.prev.uci"
local LEGACY_BACKUP = STATE_DIR .. "/backup_passwall2.uci"

local function sh_ok(cmd)
    local rc = os.execute(cmd)
    return rc == 0 or rc == true
end

local function ensure_dirs()
    sh_ok("mkdir -p " .. STATE_DIR .. " " .. BACKUP_DIR)
end

local function file_exists(path)
    return sh_ok("test -f " .. path)
end

local function valid_ipv4(ip)
    if type(ip) ~= "string" then return false end
    local a, b, c, d = ip:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if not a then return false end
    for _, part in ipairs({ tonumber(a), tonumber(b), tonumber(c), tonumber(d) }) do
        if not part or part < 0 or part > 255 then return false end
    end
    return true
end

-- Accepts the new table form { ip=..., protocol="udp" } and, for any external
-- caller still using the old signature, a plain IPv4 string (treated as UDP).
local function normalize_direct_dns(direct_dns)
    if type(direct_dns) == "table" then
        if direct_dns.protocol == "udp" and valid_ipv4(direct_dns.ip) then
            return direct_dns.ip, "udp"
        end
        return nil, nil
    end
    if type(direct_dns) == "string" and valid_ipv4(direct_dns) then
        return direct_dns, "udp"
    end
    return nil, nil
end

function M.create_backup()
    ensure_dirs()
    -- Keep one previous generation so a bad apply cannot destroy the only
    -- known-good snapshot.
    if file_exists(BACKUP_FILE) then
        sh_ok("cp " .. BACKUP_FILE .. " " .. BACKUP_PREV .. ".tmp 2>/dev/null && mv " .. BACKUP_PREV .. ".tmp " .. BACKUP_PREV)
    end
    local tmp = BACKUP_FILE .. ".tmp"
    if not sh_ok("cp /etc/config/passwall2 " .. tmp .. " 2>/dev/null") then
        return false
    end
    sh_ok("chmod 600 " .. tmp)
    if not sh_ok("mv " .. tmp .. " " .. BACKUP_FILE) then
        sh_ok("rm -f " .. tmp)
        return false
    end
    -- Mirror into the state dir for continuity with older tooling/logs.
    sh_ok("cp " .. BACKUP_FILE .. " " .. LEGACY_BACKUP .. " 2>/dev/null && chmod 600 " .. LEGACY_BACKUP)
    return true
end

function M.restore_backup()
    ensure_dirs()
    local src = nil
    if file_exists(BACKUP_FILE) then
        src = BACKUP_FILE
    elseif file_exists(LEGACY_BACKUP) then
        src = LEGACY_BACKUP
    end
    if not src then return false end

    if not sh_ok("cp " .. src .. " /etc/config/passwall2 2>/dev/null") then
        return false
    end
    -- PassWall 2's `reload` is a full restart; use restart explicitly so the
    -- behaviour does not depend on that alias.
    sh_ok("/etc/init.d/passwall2 restart >/dev/null 2>&1")
    return true
end

local function verify_health(timeout_sec)
    timeout_sec = timeout_sec or 25
    local start_t = os.time()
    local attempts, ok = 0, 0
    -- Rate-based verification: a single request on a lossy node is a coin flip,
    -- and a plain-HTTP fallback would hide a broken TLS path. Keep probing
    -- until the deadline; two successes are enough to trust the path.
    local targets = {
        "https://cp.cloudflare.com/generate_204",
        "https://www.google.com/generate_204",
        "https://connectivitycheck.gstatic.com/generate_204"
    }
    local i = 0
    while os.time() - start_t < timeout_sec and ok < 2 do
        i = i + 1
        local url = targets[((i - 1) % #targets) + 1]
        attempts = attempts + 1
        local rc = os.execute(string.format(
            "curl -s -o /dev/null --connect-timeout 4 --max-time 6 '%s' >/dev/null 2>&1", url))
        if rc == 0 or rc == true then ok = ok + 1 end
        if ok < 2 and os.time() - start_t < timeout_sec then os.execute("sleep 1") end
    end
    return ok >= 2
end

function M.apply(node_id, doh_url, doh_ip, direct_dns)
    if type(node_id) ~= "string" or not node_id:match("^[%w_%-]+$") then
        return false, "Invalid node_id"
    end
    if doh_url and (type(doh_url) ~= "string" or doh_url:sub(1, 8) ~= "https://" or doh_url:find("[%s'\"]")) then
        return false, "Invalid DoH URL"
    end
    local direct_ip, direct_proto = normalize_direct_dns(direct_dns)

    print("Step 1: Creating safety snapshot of PassWall 2 configuration...")
    if not M.create_backup() then
        return false, "Failed to create safety backup. Aborting."
    end

    print(string.format("Step 2: Updating PassWall 2 default_node -> %s", node_id))
    uci:set("passwall2", "rulenode", "default_node", node_id)

    local step = 3
    if doh_url and doh_ip then
        local doh_val = string.format("%s,%s", doh_url, doh_ip)
        print(string.format("Step %d: Updating PassWall 2 remote_dns_doh -> %s", step, doh_val))
        uci:set("passwall2", "@global[0]", "remote_dns_doh", doh_val)
        uci:set("passwall2", "@global[0]", "remote_dns_protocol", "doh")
        step = step + 1
    end

    if direct_ip then
        print(string.format("Step %d: Updating PassWall 2 direct_dns -> %s (%s)", step, direct_ip, direct_proto))
        uci:set("passwall2", "@global[0]", "direct_dns", direct_ip)
        uci:set("passwall2", "@global[0]", "direct_dns_protocol", direct_proto)
        step = step + 1
    end

    uci:commit("passwall2")

    print(string.format("Step %d: Restarting PassWall 2 service core...", step))
    sh_ok("/etc/init.d/passwall2 restart >/dev/null 2>&1"); step = step + 1

    print(string.format("Step %d: Armed verification timer (verifying connectivity up to 25s)...", step))
    sh_ok("sleep 4")
    if verify_health(25) then
        print("Verification SUCCESS! Internet connection is healthy and responsive.")
        return true, "Successfully applied and verified."
    else
        print("WARNING: Health check failed! Initiating automatic emergency rollback...")
        if M.restore_backup() then
            print("Rollback SUCCESS! Restored previous working configuration safely.")
            return false, "Rollback triggered due to failed health check."
        else
            return false, "Critical: Rollback failed."
        end
    end
end

return M
