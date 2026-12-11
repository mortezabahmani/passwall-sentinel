-- Unit tests for pwsentinel.net curl classification (pure logic, no OpenWrt)
package.path = package.path .. ";files/usr/share/?.lua"

local net = require("pwsentinel.net")

local function eq(got, want, msg)
    if got ~= want then
        error(string.format("ASSERT FAILED (%s): got=%s want=%s", msg, tostring(got), tostring(want)))
    end
end

eq(net.classify_curl(0, "204", 0.12, 1.1), "OK", "success")
eq(net.classify_curl(0, "000", 0.12, 1.1), "ERR_0", "exit 0 with no HTTP code is not a success")
eq(net.classify_curl(35, "000", 0.005, 0), "TLS_FAIL_AT_PROXY", "local accept then TLS death")
eq(net.classify_curl(35, "000", 0.14, 0), "TLS_FAIL", "real WAN TLS failure is not at-proxy")
eq(net.classify_curl(56, "000", 0.005, 0), "RESET_AT_PROXY", "reset at proxy")
eq(net.classify_curl(56, "000", 0.2, 0), "RESET", "plain reset")
eq(net.classify_curl(28, "000", 0, 0), "TIMEOUT", "timeout")
eq(net.classify_curl(6, "000", 0, 0), "DNS_FAIL", "dns")
eq(net.classify_curl(7, "000", 0, 0), "CONNECT_REFUSED", "refused")
eq(net.classify_curl(52, "000", 0, 0), "EMPTY_REPLY", "empty reply")
eq(net.classify_curl(47, "000", 0, 0), "ERR_47", "unknown rc keeps its number")

print("test_net_classify: OK")
