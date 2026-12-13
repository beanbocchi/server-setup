#!/bin/bash
# Adds travelmate uplinks for every wifi network this machine or an attached Android phone
# has connected to before. Run from the workstation: bash openwrt/import-uplinks.sh [user@host]
#
# Sources, read at run time so no secret lands in the repo:
#   - NetworkManager profiles with connection.timestamp > 0 (SSID, key management, PSK)
#   - the phone over adb, networks with hasEverConnected: true, including ones the phone
#     has since disabled (dumpsys prefixes them with "- DSBLE"). Android does not give out
#     saved passwords without root, so a phone-only network with a password is skipped
#     and listed at the end; open phone networks are added.
# The home network (WIFI_SSID in .env) is left alone; router.sh base manages it.
# Each run replaces the uplinks added by the previous run.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
router=${1:-root@192.168.2.1}
[[ -f $here/.env ]] && . "$here/.env"
home_ssid=${WIFI_SSID:-}
adb=${ADB:-$(command -v adb || echo "$HOME/Android/Sdk/platform-tools/adb")}

q() { printf "'%s'" "$(printf %s "$1" | sed "s/'/'\\\\''/g")"; }

declare -A enc key
order=()
add() { # ssid enc key
    [[ -z $1 || $1 == "$home_ssid" ]] && return
    [[ -v "enc[$1]" ]] || order+=("$1")
    enc[$1]=$2; key[$1]=$3
}

# NetworkManager: profiles that have connected at least once
while IFS= read -r name; do
    [[ $(nmcli -g connection.timestamp connection show "$name") -gt 0 ]] || continue
    ssid=$(nmcli -g 802-11-wireless.ssid connection show "$name")
    case $(nmcli -g 802-11-wireless-security.key-mgmt connection show "$name") in
        wpa-psk) add "$ssid" psk2 "$(nmcli -s -g 802-11-wireless-security.psk connection show "$name")" ;;
        sae)     add "$ssid" sae  "$(nmcli -s -g 802-11-wireless-security.psk connection show "$name")" ;;
        '')      add "$ssid" none "" ;;
        *)       echo "skip (enterprise or WEP): $ssid" >&2 ;;
    esac
done < <(nmcli -t -f NAME,TYPE connection show | awk -F: '$2=="802-11-wireless"{print $1}')

# Phone: networks with hasEverConnected: true
skipped=()
if [[ -x $adb ]] && "$adb" get-state >/dev/null 2>&1; then
    while IFS='|' read -r ssid ever km; do
        [[ $ever == true ]] || continue
        if [[ $km == NONE* ]]; then
            [[ -v "enc[$ssid]" ]] || add "$ssid" none ""
        elif [[ ! -v "enc[$ssid]" && $ssid != "$home_ssid" ]]; then
            skipped+=("$ssid")
        fi
    done < <("$adb" shell dumpsys wifi | awk '
        /^(- [A-Z]+ )?ID: [0-9]+ SSID: "/ { if (s != "") print s "|" e "|" k
            match($0, /SSID: "[^"]*"/); s = substr($0, RSTART + 7, RLENGTH - 8); e = ""; k = "" }
        /hasEverConnected: / { match($0, /hasEverConnected: [a-z]+/); e = substr($0, RSTART + 18, RLENGTH - 18) }
        /KeyMgmt:/ && k == "" { sub(/.*KeyMgmt: */, ""); k = $0 }
        END { if (s != "") print s "|" e "|" k }' | sort -u)
else
    echo "no authorized phone on adb; using NetworkManager only" >&2
fi

# Radios: an SSID that names its band goes on that radio only, others on both.
radios() {
    shopt -s nocasematch
    if [[ $1 =~ (2\.4|2g) ]]; then echo radio0
    elif [[ $1 =~ (5g|5ghz) ]]; then echo radio1
    else echo "radio1 radio0"; fi
    shopt -u nocasematch
}

{
    echo 'set -eu'
    echo 'home=$(uci -q get wireless.wwan.ssid || true)'
    # drop the uplinks of the previous run: wireless trm_uplink* sections and travelmate
    # uplink sections whose ssid is not the home network
    echo 'for s in $(uci show wireless | sed -n "s/^wireless\.\(trm_uplink[0-9]*\)=wifi-iface$/\1/p"); do uci delete wireless.$s; done'
    echo 'i=0; while uci -q get travelmate.@uplink[$i] >/dev/null; do if [ "$(uci -q get travelmate.@uplink[$i].ssid)" = "$home" ]; then i=$((i+1)); else uci delete travelmate.@uplink[$i]; fi; done'
    n=0
    for ssid in "${order[@]}"; do
        for r in $(radios "$ssid"); do
            n=$((n + 1)); s=trm_uplink$n
            echo "uci set wireless.$s=wifi-iface"
            echo "uci set wireless.$s.device=$r"
            echo "uci set wireless.$s.mode=sta"
            echo "uci set wireless.$s.network=wwan"
            echo "uci set wireless.$s.disabled=1"
            echo "uci set wireless.$s.ssid=$(q "$ssid")"
            echo "uci set wireless.$s.encryption=${enc[$ssid]}"
            [[ ${enc[$ssid]} == none ]] || echo "uci set wireless.$s.key=$(q "${key[$ssid]}")"
            echo 'u=$(uci add travelmate uplink)'
            echo "uci set travelmate.\$u.device=$r"
            echo "uci set travelmate.\$u.ssid=$(q "$ssid")"
            echo "uci set travelmate.\$u.enabled=1"
        done
    done
    echo 'uci commit wireless; uci commit travelmate'
    echo "echo \"router: $n uplink entries for ${#order[@]} networks\""
} | ssh -o BatchMode=yes "$router" sh -s

for ssid in "${order[@]}"; do printf '  %-4s %-28s %s\n' "${enc[$ssid]}" "$ssid" "$(radios "$ssid")"; done
if ((${#skipped[@]})); then
    echo "phone-only networks with a password, skipped (password unknown):"
    printf '  %s\n' "${skipped[@]}"
fi
