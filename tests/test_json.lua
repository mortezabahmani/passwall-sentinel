-- Unit tests for pwsentinel.json (run from the repo root; see scripts/check.sh)
package.path = package.path .. ";files/usr/share/?.lua"

local json = require("pwsentinel.json")

local function eq(got, want, msg)
    if got ~= want then
        error(string.format("ASSERT FAILED (%s):\n got: %s\nwant: %s", msg, tostring(got), tostring(want)))
    end
end

-- strings: quotes, backslash and control chars must be escaped, never raw
local enc = json.encode('a"b\\c\nd\te' .. string.char(1, 31))
assert(enc:find('\\"', 1, true), "quote not escaped: " .. enc)
assert(enc:find('\\\\', 1, true), "backslash not escaped: " .. enc)
assert(enc:find('\\n', 1, true), "newline not escaped: " .. enc)
assert(enc:find('\\u0001', 1, true), "ctrl-01 not escaped: " .. enc)
assert(enc:find('\\u001f', 1, true), "ctrl-1f not escaped: " .. enc)
assert(not enc:find(string.char(10), 1, true), "raw newline leaked")

-- shapes
eq(json.encode({ 1, 2, 3 }), "[1,2,3]", "array")
eq(json.encode({}), "[]", "empty table encodes as array")
eq(json.encode(true), "true", "boolean")
eq(json.encode(nil), "null", "nil")
local obj = json.encode({ a = 1 })
assert(obj:match('^{"a":1}$'), "object shape: " .. obj)

-- write_file round-trips through the atomic writer
local path = os.tmpname()
assert(json.write_file(path, { ok = true, rate = 83 }), "write_file failed")
local f = io.open(path, "r")
local content = f:read("*a")
f:close()
os.remove(path)
assert(content:find('"rate":83', 1, true), "written content wrong: " .. content)

print("test_json: OK")
