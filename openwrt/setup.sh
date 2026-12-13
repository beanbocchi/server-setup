#!/bin/bash
# Configures the X5000R after a clean OpenWrt flash. Run from a machine wired to a LAN port:
#   bash openwrt/setup.sh base [root@192.168.1.1]
#   (renew DHCP on the wired interface: the LAN is now 192.168.2.0/24)
#   bash openwrt/setup.sh packages [root@192.168.2.1]
# Reads WIFI_SSID, WIFI_PSK and NEXTDNS_PROFILE from openwrt/.env (see .env.example).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
phase=${1:?usage: setup.sh base|packages [user@host]}
[[ -f $here/.env ]] && . "$here/.env"

# Each flash makes new host keys, so do not pin them.
ssh_opts=(-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)

# Quote a value for the router's POSIX shell.
q() { printf "'%s'" "$(printf %s "$1" | sed "s/'/'\\\\''/g")"; }

case $phase in
base)
    router=${2:-root@192.168.1.1}
    : "${WIFI_SSID:?set WIFI_SSID in openwrt/.env}" "${WIFI_PSK:?set WIFI_PSK in openwrt/.env}"
    read -ra keys <<< "${AUTHORIZED_KEYS:-$HOME/.ssh/openwrt_x5000r.pub $HOME/.ssh/id_ed25519.pub}"
    # A fresh flash has no root password, so this first login needs no key.
    cat "${keys[@]}" | ssh "${ssh_opts[@]}" "$router" \
        'cat > /etc/dropbear/authorized_keys && chmod 600 /etc/dropbear/authorized_keys'
    echo "authorized_keys: ${#keys[@]} keys"
    { echo "WIFI_SSID=$(q "$WIFI_SSID")"; echo "WIFI_PSK=$(q "$WIFI_PSK")"; cat "$here/router.sh"; } |
        ssh "${ssh_opts[@]}" "$router" sh -s base
    ;;
packages)
    router=${2:-root@192.168.2.1}
    : "${NEXTDNS_PROFILE:?set NEXTDNS_PROFILE in openwrt/.env}"
    { echo "NEXTDNS_PROFILE=$(q "$NEXTDNS_PROFILE")"; cat "$here/router.sh"; } |
        ssh "${ssh_opts[@]}" "$router" sh -s packages
    ;;
*)
    echo "usage: setup.sh base|packages [user@host]" >&2; exit 1 ;;
esac
