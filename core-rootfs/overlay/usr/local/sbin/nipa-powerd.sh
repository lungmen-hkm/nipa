#!/bin/sh
# Nipa powerd: battery charge limiting and critical power safety daemon.
CONF=/etc/nipa/power.conf
[ -r "$CONF" ] && . "$CONF"
BATTERY_MAX_PERCENT=${BATTERY_MAX_PERCENT:-60}
BATTERY_MIN_PERCENT=${BATTERY_MIN_PERCENT:-45}
BATTERY_CRITICAL_PERCENT=${BATTERY_CRITICAL_PERCENT:-10}
BATTERY_TEMP_MAX_C=${BATTERY_TEMP_MAX_C:-45}
BATTERY_TEMP_SHUTDOWN_C=${BATTERY_TEMP_SHUTDOWN_C:-50}
CHECK_INTERVAL=${CHECK_INTERVAL:-10}
STATE_DIR=/run/nipa
STATE_FILE="$STATE_DIR/power.state"
LIMIT_ORIG_FILE="$STATE_DIR/charge_limit_orig"

log() { logger -t nipa-powerd "$*" 2>/dev/null || echo "nipa-powerd: $*" >&2; }

find_battery() {
    for p in /sys/class/power_supply/*; do
        [ -d "$p" ] || continue
        if [ "$(cat "$p/type" 2>/dev/null)" = "Battery" ]; then
            printf '%s' "$p"
            return 0
        fi
    done
    return 1
}

# Strict non-negative integer read; returns 1 on missing/malformed value.
read_uint() {
    [ -r "$1" ] || return 1
    v="$(cat "$1" 2>/dev/null)"
    case "$v" in ''|*[!0-9]*) return 1 ;; esac
    printf '%s' "$v"
}

external_power() {
    for p in /sys/class/power_supply/*; do
        [ -d "$p" ] || continue
        t="$(cat "$p/type" 2>/dev/null)"
        case "$t" in Mains|USB|USB_C|USB_PD|Wireless) ;; *) continue ;; esac
        [ "$(cat "$p/online" 2>/dev/null)" = "1" ] && return 0
    done
    return 1
}

mode="none"

detect_control() {
    if [ -w "$BAT/charge_behaviour" ]; then
        mode="behaviour"
    elif [ -w "$BAT/charge_control_start_threshold" ] && [ -w "$BAT/charge_control_end_threshold" ]; then
        mode="thresholds"
        echo "$BATTERY_MIN_PERCENT" > "$BAT/charge_control_start_threshold" 2>/dev/null || true
        echo "$BATTERY_MAX_PERCENT" > "$BAT/charge_control_end_threshold" 2>/dev/null || true
    elif [ -w "$BAT/charge_control_end_threshold" ]; then
        mode="end_threshold"
        echo "$BATTERY_MAX_PERCENT" > "$BAT/charge_control_end_threshold" 2>/dev/null || true
    elif [ -w "$BAT/charge_control_limit" ]; then
        mode="limit"
        mkdir -p "$STATE_DIR" 2>/dev/null || true
        if [ ! -r "$LIMIT_ORIG_FILE" ]; then
            read_uint "$BAT/charge_control_limit" > "$LIMIT_ORIG_FILE" 2>/dev/null || echo 0 > "$LIMIT_ORIG_FILE"
        fi
    fi
}

# Returns 0 only when the requested state is active (or already active).
set_charge() {
    want="$1"
    case "$mode" in
        behaviour)
            cur="$(cat "$BAT/charge_behaviour" 2>/dev/null)"
            if [ "$want" = "off" ]; then
                case "$cur" in *"[inhibit-charge]"*) return 0 ;; esac
                echo inhibit-charge > "$BAT/charge_behaviour" 2>/dev/null || return 1
                grep -q '\[inhibit-charge\]' "$BAT/charge_behaviour" 2>/dev/null
                return $?
            else
                case "$cur" in *"[auto]"*) return 0 ;; esac
                echo auto > "$BAT/charge_behaviour" 2>/dev/null || return 1
                grep -q '\[auto\]' "$BAT/charge_behaviour" 2>/dev/null
                return $?
            fi
            ;;
        thresholds)
            if [ "$want" = "off" ]; then
                echo 0 > "$BAT/charge_control_start_threshold" 2>/dev/null || return 1
                echo 0 > "$BAT/charge_control_end_threshold" 2>/dev/null || return 1
            else
                echo "$BATTERY_MIN_PERCENT" > "$BAT/charge_control_start_threshold" 2>/dev/null || return 1
                echo "$BATTERY_MAX_PERCENT" > "$BAT/charge_control_end_threshold" 2>/dev/null || return 1
            fi
            return 0
            ;;
        end_threshold)
            if [ "$want" = "off" ]; then
                echo 0 > "$BAT/charge_control_end_threshold" 2>/dev/null || return 1
            else
                echo "$BATTERY_MAX_PERCENT" > "$BAT/charge_control_end_threshold" 2>/dev/null || return 1
            fi
            return 0
            ;;
        limit)
            orig="$(cat "$LIMIT_ORIG_FILE" 2>/dev/null)"
            case "$orig" in ''|*[!0-9]*) orig=0 ;; esac
            if [ "$want" = "off" ]; then
                echo 0 > "$BAT/charge_control_limit" 2>/dev/null || return 1
            else
                echo "$orig" > "$BAT/charge_control_limit" 2>/dev/null || return 1
            fi
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

mkdir -p "$STATE_DIR" 2>/dev/null || true
BAT=""
i=0
while [ "$i" -lt 30 ]; do
    BAT="$(find_battery)" && break
    BAT=""
    i=$((i + 1))
    sleep 1
done
if [ -z "$BAT" ]; then
    log "battery power supply not found after 30s; requesting restart"
    exit 1
fi

detect_control
charge_enabled=1
[ -r "$STATE_FILE" ] && . "$STATE_FILE" 2>/dev/null
log "started (battery=$BAT mode=$mode max=${BATTERY_MAX_PERCENT}% min=${BATTERY_MIN_PERCENT}% temp_max=${BATTERY_TEMP_MAX_C}C)"

while :; do
    cap="$(read_uint "$BAT/capacity")" || {
        sleep "$CHECK_INTERVAL"
        continue
    }
    status="$(cat "$BAT/status" 2>/dev/null || echo Unknown)"
    temp_raw="$(read_uint "$BAT/temp")" || temp_raw=""
    temp_c=""
    if [ -n "$temp_raw" ]; then
        temp_c=$((temp_raw / 10))
    fi

    # Overtemperature protection
    if [ -n "$temp_c" ] && [ "$temp_c" -ge "$BATTERY_TEMP_MAX_C" ] && [ "$charge_enabled" = 1 ]; then
        if set_charge off; then
            charge_enabled=0
            log "battery temperature ${temp_c}C >= ${BATTERY_TEMP_MAX_C}C; charging inhibited"
        else
            log "battery temperature ${temp_c}C high; charge inhibit unsupported/failed"
        fi
    fi
    if [ -n "$temp_c" ] && [ "$temp_c" -ge "$BATTERY_TEMP_SHUTDOWN_C" ]; then
        log "battery temperature ${temp_c}C >= ${BATTERY_TEMP_SHUTDOWN_C}C; graceful shutdown"
        sync
        systemctl poweroff 2>/dev/null || poweroff
        exit 0
    fi

    # Charge limiting hysteresis
    if [ "$cap" -ge "$BATTERY_MAX_PERCENT" ] && [ "$charge_enabled" = 1 ]; then
        if set_charge off; then
            charge_enabled=0
            log "battery ${cap}% >= ${BATTERY_MAX_PERCENT}%; charging inhibited"
        fi
    elif [ "$cap" -le "$BATTERY_MIN_PERCENT" ] && [ "$charge_enabled" = 0 ] && \
         { [ -z "$temp_c" ] || [ "$temp_c" -lt "$BATTERY_TEMP_MAX_C" ]; }; then
        if set_charge on; then
            charge_enabled=1
            log "battery ${cap}% <= ${BATTERY_MIN_PERCENT}%; charging resumed"
        fi
    fi

    # Critical battery without external power -> clean poweroff
    if [ "$cap" -le "$BATTERY_CRITICAL_PERCENT" ] && ! external_power && \
       [ "$status" != "Charging" ] && [ "$status" != "Full" ]; then
        log "battery critical (${cap}%, ${status}); syncing and powering off"
        sync
        systemctl poweroff 2>/dev/null || poweroff
        exit 0
    fi

    printf 'charge_enabled=%s\n' "$charge_enabled" > "$STATE_FILE" 2>/dev/null || true
    sleep "$CHECK_INTERVAL"
done
