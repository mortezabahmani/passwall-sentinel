-- Unit tests for pwsentinel.config_migrate with a fake UCI cursor.
package.path = package.path .. ";files/usr/share/?.lua"

local migrate = require("pwsentinel.config_migrate")

local function fake_cursor(initial)
    local store = {}
    for k, v in pairs(initial or {}) do store[k] = v end
    local committed = false
    local cur = {}
    function cur:get(cfg, sec, key) return store[cfg .. "." .. sec .. "." .. key] end
    function cur:set(cfg, sec, key, v) store[cfg .. "." .. sec .. "." .. key] = v end
    function cur:delete(cfg, sec, key) store[cfg .. "." .. sec .. "." .. key] = nil end
    function cur:commit() committed = true end
    return cur, store, function() return committed end
end

-- merge: missing keys added (numbers stringified), existing values kept
local cur, store, was_committed = fake_cursor({ ["pwsentinel.main.a"] = "keep" })
local added = migrate.merge(cur, { a = "1", b = 2, c = "x" })
assert(added == 2, "expected 2 added, got " .. added)
assert(store["pwsentinel.main.a"] == "keep", "existing value overwritten")
assert(store["pwsentinel.main.b"] == "2", "numeric default not stringified: " .. tostring(store["pwsentinel.main.b"]))
assert(store["pwsentinel.main.c"] == "x", "string default missing")
assert(was_committed(), "merge did not commit")

-- merge is idempotent
local cur2, store2 = fake_cursor(store)
assert(migrate.merge(cur2, { a = "1", b = 2, c = "x" }) == 0, "second merge added keys")

-- prune_dead: only the dead keys go away, commit only when something changed
local cur3, store3, committed3 = fake_cursor({
    ["pwsentinel.main.test_direct_dns"] = "1",
    ["pwsentinel.main.bypass_mark"] = "255",
    ["pwsentinel.main.enabled"] = "0"
})
local removed = migrate.prune_dead(cur3)
assert(removed == 2, "expected 2 removed, got " .. removed)
assert(store3["pwsentinel.main.enabled"] == "0", "live key removed")
assert(committed3(), "prune did not commit")

local cur4, _, committed4 = fake_cursor({ ["pwsentinel.main.enabled"] = "1" })
assert(migrate.prune_dead(cur4) == 0, "nothing to prune but removed something")
assert(not committed4(), "prune committed with no changes")

print("test_config_migrate: OK")
