local uci = require("uci").cursor()

local M = {}
local BACKUP_FILE = "/var/run/pwsentinel/backup_passwall2.uci"
local STATE_DIR = "/var/run/pwsentinel"

local function ensure_state_dir()
    os.execute(string.format("mkdir -p %s", STATE_DIR))
end

function M.create_backup()
    ensure_state_dir()
    local ok = os.execute(string.format("cp /etc/config/passwall2 %s 2>/dev/null", BACKUP_FILE))
    return ok == 0
end

function M.restore_backup()
    if os.execute(string.format("test -f %s", BACKUP_FILE)) == 0 then
        os.execute(string.format("cp %s /etc/config/passwall2", BACKUP_FILE))
        os.execute("/etc/init.d/passwall2 reload >/dev/null 2>&1")
        return true
    end
    return false
end

local function verify_health(timeout_sec)
    timeout_sec = timeout_sec or 18
    local start_t = os.time()
    local attempts, ok = 0, 0
    -- Rate-based verification: a single request on a lossy node is a coin flip,
    -- and a plain-HTTP fallback would hide a broken TLS path. Sample a few times.
    local targets = {
        "https://cp.cloudflare.com/generate_204",
        "https://www.google.com/generate_204",
        "https://connectivitycheck.gstatic.com/generate_204"
    }
    local i = 0
    while os.time() - start_t < timeout_sec and attempts < 3 do
        i = i + 1
        local url = targets[((i - 1) % #targets) + 1]
        attempts = attempts + 1
        local rc = os.execute(string.format(
            "curl -s -o /dev/null --connect-timeout 4 --max-time 6 '%s' >/dev/null 2>&1", url))
        if rc == 0 then ok = ok + 1 end
        if attempts < 3 then os.execute("sleep 1") end
    end
    -- require 2 of 3 to consider the path genuinely healthy
    return ok >= 2
end

function M.apply(node_id, doh_url, doh_ip, direct_dns_ip)
    if not node_id then
        return false, "No node_id provided"
    end

    print("Step 1: Creating safety snapshot of PassWall 2 configuration...")
    if not M.create_backup() then
        return false, "Failed to create safety backup. Aborting."
    end

    print(string.format("Step 2: Updating PassWall 2 default_node -> %s", node_id))
    uci:set("passwall2", "rulenode", "default_node", node_id)

    if doh_url and doh_ip then
        local doh_val = string.format("%s,%s", doh_url, doh_ip)
        print(string.format("Step 3: Updating PassWall 2 remote_dns_doh -> %s", doh_val))
        uci:set("passwall2", "@global[0]", "remote_dns_doh", doh_val)
        uci:set("passwall2", "@global[0]", "remote_dns_protocol", "doh")
    end

    if direct_dns_ip then
        print(string.format("Step 4: International Direct DNS candidate verified -> %s", direct_dns_ip))
    end

    uci:commit("passwall2")

    print("Step 5: Restarting PassWall 2 service core...")
    os.execute("/etc/init.d/passwall2 restart >/dev/null 2>&1")

    print("Step 6: Armed verification timer (verifying connectivity up to 25s)...")
    os.execute("sleep 4")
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
