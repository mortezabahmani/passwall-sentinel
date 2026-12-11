#!/bin/sh
# passwall-sentinel Rate-Based Watchdog
#
# Replaces the old single-shot "one curl decides everything" logic. A node that
# fails 50-75% of new connections cannot be judged by one request, so this
# watchdog reads the success-rate verdict produced by `pwsentinel health`.
#
# Safety rules (deliberate):
#   1. It never touches PassWall 2 unless the operator opted in.
#   2. It never leaves PassWall 2 disabled: any emergency bypass arms a timer
#      that re-enables it.
#   3. It never runs while a benchmark or an apply is in progress.
#   4. A dead LTE/WAN link is reported as a link problem, not "blame the node".

STATE_DIR="/var/run/pwsentinel"
STREAK_FILE="${STATE_DIR}/health_streak"
mkdir -p "${STATE_DIR}"

ENABLED=$(uci -q get pwsentinel.main.failsafe_enabled || echo "1")
[ "$ENABLED" = "0" ] && exit 0

# Do not act when the whole app is disabled.
APP_ENABLED=$(uci -q get pwsentinel.main.enabled || echo "0")
[ "$APP_ENABLED" != "1" ] && exit 0

# Do not fight with a benchmark or an apply run.
for f in benchmark.pid apply.pid; do
    [ -f "${STATE_DIR}/${f}" ] || continue
    pid=$(cat "${STATE_DIR}/${f}" 2>/dev/null)
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && exit 0
done

# Be a no-op if PassWall 2 is already intentionally off.
PW_ENABLED=$(uci -q get passwall2.@global[0].enabled || echo "1")
[ "$PW_ENABLED" = "0" ] && exit 0

THRESHOLD=$(uci -q get pwsentinel.main.failsafe_loss_threshold || echo "3")
CONFIRM=$(uci -q get pwsentinel.main.health_confirm_cycles || echo "2")
AUTO_FAILOVER=$(uci -q get pwsentinel.main.health_auto_failover || echo "0")
EMERGENCY=$(uci -q get pwsentinel.main.failsafe_emergency_disable || echo "0")
RECOVER_MIN=$(uci -q get pwsentinel.main.failsafe_recover_after || echo "15")

logger -t pwsentinel "Sampling active path quality..."

/usr/bin/pwsentinel health --quiet
RC=$?

case "$RC" in
    0)
        # HEALTHY: health.lua already reset the streak.
        exit 0
        ;;
    4)
        logger -t pwsentinel "LINK_DOWN: LTE/WAN link or gateway unreachable - not a node fault, no action."
        exit 0
        ;;
    2|3)
        ;;
    *)
        logger -t pwsentinel "Quality sampler exited unexpectedly (rc=$RC); no action."
        exit 0
        ;;
esac

STREAK=$(cat "$STREAK_FILE" 2>/dev/null || echo "0")
[ -z "$STREAK" ] && STREAK=0

if [ "$RC" = "3" ]; then
    logger -t pwsentinel "BROKEN: proxy path mostly failing (streak=${STREAK}/${CONFIRM})."
else
    logger -t pwsentinel "DEGRADED: proxy path lossy (streak=${STREAK}/${CONFIRM})."
fi

# --- Stage 1: controlled failover (opt-in) ---
if [ "$STREAK" -ge "$CONFIRM" ] && [ "$AUTO_FAILOVER" = "1" ]; then
    logger -t pwsentinel "Attempting controlled failover to the next healthy candidate..."
    if /usr/bin/pwsentinel health --failover --quiet; then
        logger -t pwsentinel "Failover finished; path re-verified healthy."
        exit 0
    fi
    logger -t pwsentinel "Failover did not improve quality; previous config restored."
fi

# --- Stage 2: temporary bypass (opt-in, always reversible) ---
if [ "$STREAK" -lt "$THRESHOLD" ] || [ "$EMERGENCY" != "1" ]; then
    exit 0
fi

logger -t pwsentinel "EMERGENCY: threshold ${THRESHOLD} reached. Temporarily bypassing PassWall 2 for ${RECOVER_MIN}m."

uci set passwall2.@global[0].enabled='0'
uci commit passwall2
/etc/init.d/passwall2 reload >/dev/null 2>&1
echo "0" > "$STREAK_FILE"
echo "bypassed at $(date)" > "${STATE_DIR}/failsafe_triggered"

# Guaranteed recovery: a detached timer always restores proxying.
(
    sleep $((RECOVER_MIN * 60))
    if [ "$(uci -q get passwall2.@global[0].enabled)" = "0" ]; then
        uci set passwall2.@global[0].enabled='1'
        uci commit passwall2
        /etc/init.d/passwall2 reload >/dev/null 2>&1
        logger -t pwsentinel "Recovery timer: PassWall 2 re-enabled after ${RECOVER_MIN}m bypass."
    fi
    rm -f "${STATE_DIR}/failsafe_triggered"
) </dev/null >/dev/null 2>&1 &

logger -t pwsentinel "Emergency bypass active; re-enable armed for ${RECOVER_MIN}m."
exit 0
