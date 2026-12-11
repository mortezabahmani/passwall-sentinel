-- passwall-sentinel - Shared JSON encoder
--
-- One encoder for every report the router writes. The benchmark report and the
-- health report used to each carry a private copy, and the copies disagreed:
-- main.lua used Lua %q (which emits "\<newline>" for an embedded newline,
-- invalid JSON that made the whole LuCI card fall back to empty), while
-- health.lua escaped only four characters. Keeping one implementation means a
-- node remark with a quote or a newline can no longer blank the dashboard.

local M = {}

local escapes = {
    ['"'] = '\\"',
    ['\\'] = '\\\\',
    ['\n'] = '\\n',
    ['\r'] = '\\r',
    ['\t'] = '\\t',
    ['\b'] = '\\b',
    ['\f'] = '\\f'
}

local function escape_string(s)
    local out = { '"' }
    for i = 1, #s do
        local c = s:sub(i, i)
        local e = escapes[c]
        if e then
            out[#out + 1] = e
        elseif c:byte() < 32 then
            out[#out + 1] = string.format('\\u%04x', c:byte())
        else
            out[#out + 1] = c
        end
    end
    out[#out + 1] = '"'
    return table.concat(out)
end

function M.encode(val)
    local t = type(val)

    if t == "table" then
        local count, is_array = 0, true
        for k, _ in pairs(val) do
            count = count + 1
            if type(k) ~= "number" then is_array = false end
        end
        if is_array and count == #val then
            local parts = {}
            for i = 1, #val do
                parts[#parts + 1] = M.encode(val[i])
            end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        local parts = {}
        for k, v in pairs(val) do
            parts[#parts + 1] = escape_string(tostring(k)) .. ":" .. M.encode(v)
        end
        return "{" .. table.concat(parts, ",") .. "}"
    elseif t == "string" then
        return escape_string(val)
    elseif t == "number" then
        if val ~= val or val == math.huge or val == -math.huge then
            return "null"
        end
        return tostring(val)
    elseif t == "boolean" then
        return val and "true" or "false"
    end

    return "null"
end

-- Write a value as JSON without a reader ever seeing a half-written file:
-- write to a sibling temp file, then rename over the target.
function M.write_file(path, val)
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return false end
    f:write(M.encode(val))
    f:write("\n")
    f:close()
    if os.rename(tmp, path) ~= true then
        os.remove(tmp)
        return false
    end
    return true
end

return M
