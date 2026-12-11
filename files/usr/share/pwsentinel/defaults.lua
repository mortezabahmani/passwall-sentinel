-- passwall-sentinel - Single source of truth for UCI defaults
--
-- Every fallback literal used to live in three places at once (the shipped
-- UCI file, Lua fallbacks scattered through main/health, and LuCI form
-- defaults). When they drifted, the shipped config silently won or lost
-- depending on which file happened to be read first.
--
-- Now: this table is what the Lua code falls back to, config_migrate.lua
-- fills missing UCI keys from it during install, and scripts/check.sh
-- verifies that the shipped UCI file and the LuCI form defaults still
-- match it. Values are strings (as UCI stores them) except counters,
-- which callers tonumber() anyway.

return {
    enabled = "0",
    auto_apply = "0",
    check_interval = "6h",
    max_nodes_to_test = 5,
    direct_interface = "wan",
    failsafe_enabled = "1",
    failsafe_check_interval = "2m",
    failsafe_loss_threshold = 3,
    failsafe_emergency_disable = "0",
    failsafe_recover_after = 15,
    health_probe_count = 6,
    health_min_success_pct = 80,
    health_degrade_pct = 50,
    health_confirm_cycles = 2,
    health_history_size = 720,
    health_auto_failover = "0",
    health_targets = "https://cp.cloudflare.com/generate_204,https://www.google.com/generate_204,https://connectivitycheck.gstatic.com/generate_204",
    use_domestic_as_primary = "0",

    -- state written by `check` (kept here so a fresh install has sane keys)
    last_run_time = "",
    best_node_id = "",
    best_node_name = "",
    best_doh_url = "",
    best_doh_ip = "",
    best_direct_dns = "",
    best_direct_dns_protocol = ""
}
