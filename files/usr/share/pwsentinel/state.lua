-- passwall-sentinel - Shared state paths and small file helpers
--
-- STATE_DIR and friends used to be re-declared (with occasional drift) in
-- main.lua, health.lua, apply.lua and failsafe.sh. One module now owns the
-- paths and the two operations every caller needs: reading a small state
-- file and writing one atomically (temp file + rename, so a polling reader
-- such as LuCI never sees a half-written file).

local M = {}

M.STATE_DIR = "/var/run/pwsentinel"
M.BACKUP_DIR = "/etc/pwsentinel"

M.BENCHMARK_JSON = M.STATE_DIR .. "/latest_benchmark.json"
M.HEALTH_JSON = M.STATE_DIR .. "/health.json"
M.HEALTH_HISTORY = M.STATE_DIR .. "/health_history.tsv"
M.HEALTH_STREAK = M.STATE_DIR .. "/health_streak"
M.HEALTH_QUARANTINE = M.STATE_DIR .. "/health_quarantine"
M.HEALTH_LOCK_DIR = M.STATE_DIR .. "/health.lock"
M.HEALTH_COOLDOWN = M.STATE_DIR .. "/health_cooldown"

M.BACKUP_FILE = M.BACKUP_DIR .. "/backup_passwall2.uci"
M.BACKUP_PREV = M.BACKUP_DIR .. "/backup_passwall2.prev.uci"
M.LEGACY_BACKUP = M.STATE_DIR .. "/backup_passwall2.uci"

function M.ensure_dir()
    local rc = os.execute("mkdir -p " .. M.STATE_DIR)
    return rc == 0 or rc == true
end

function M.read_file(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

function M.write_text(path, data)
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

return M
