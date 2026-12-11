-- passwall-sentinel - UCI defaults migration for upgrades
--
-- install.sh used to copy the shipped UCI file only when none existed, so
-- options added by later releases (health_*, best_direct_dns_protocol, ...)
-- never reached existing installs. merge() fills in missing keys from
-- defaults.lua without touching values the user already set; prune_dead()
-- removes options that no code reads any more.
--
-- Both take a uci cursor, which keeps them unit-testable with a fake cursor
-- (see tests/test_config_migrate.lua).

local M = {}

M.DEAD_OPTIONS = { "test_direct_dns", "top_dns_count", "bypass_mark" }

function M.merge(cursor, defaults)
    local added = 0
    for k, v in pairs(defaults) do
        if cursor:get("pwsentinel", "main", k) == nil then
            cursor:set("pwsentinel", "main", k, tostring(v))
            added = added + 1
        end
    end
    cursor:commit("pwsentinel")
    return added
end

function M.prune_dead(cursor)
    local removed = 0
    for _, k in ipairs(M.DEAD_OPTIONS) do
        if cursor:get("pwsentinel", "main", k) ~= nil then
            cursor:delete("pwsentinel", "main", k)
            removed = removed + 1
        end
    end
    if removed > 0 then
        cursor:commit("pwsentinel")
    end
    return removed
end

return M
