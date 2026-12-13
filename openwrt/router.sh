#!/bin/sh
# Runs on the router (BusyBox ash), piped in by setup.sh. See README.md.
#   base      wifi client, LAN subnet, firewall, offload; restarts the network
#   packages  nextdns, irqbalance, travelmate (needs the internet, so it runs after base)
set -eu
phase=${1:?usage: router.sh base|packages}

base() {
    : "${WIFI_SSID:?}" "${WIFI_PSK:?}"

    # Stock wifi-ifaces are open APs named "OpenWrt"; delete them before radio1 goes up.
    uci -q delete wireless.default_radio0 || true
    uci -q delete wireless.default_radio1 || true
    uci -q delete dhcp.lan.ra_flags || true

    # Values with spaces must be quoted inside uci batch, or it fails with "Too many arguments".
    uci batch <<'EOF'
set system.@system[0].hostname='X5000R'
set system.@system[0].zonename='Asia/Ho_Chi_Minh'
set system.@system[0].timezone='<+07>-7'
set attendedsysupgrade.client.login_check_for_upgrades='1'
set network.lan.ipaddr='192.168.2.1/24'
set network.wwan=interface
set network.wwan.proto='dhcp'
set network.wwan6=interface
set network.wwan6.proto='dhcpv6'
set network.wwan6.device='@wwan'
set network.wwan6.reqaddress='try'
set network.wwan6.reqprefix='auto'
set firewall.@defaults[0].flow_offloading='1'
set firewall.@defaults[0].flow_offloading_hw='1'
set dhcp.lan.ra='disabled'
set dhcp.lan.dhcpv6='disabled'
set dhcp.lan.ndp='disabled'
set wireless.radio0.country='VN'
set wireless.radio1.country='VN'
set wireless.radio1.disabled='0'
set wireless.radio1.htmode='HE80'
set wireless.radio1.channel='auto'
set wireless.wwan=wifi-iface
set wireless.wwan.device='radio1'
set wireless.wwan.mode='sta'
set wireless.wwan.network='wwan'
set wireless.wwan.encryption='psk2'
set wireless.radio0.disabled='0'
set wireless.radio0.channel='auto'
set wireless.wwan2g=wifi-iface
set wireless.wwan2g.device='radio0'
set wireless.wwan2g.mode='sta'
set wireless.wwan2g.network='wwan'
set wireless.wwan2g.encryption='psk2'
EOF
    uci set wireless.wwan.ssid="$WIFI_SSID"
    uci set wireless.wwan.key="$WIFI_PSK"
    # 2.4 GHz fallback uplink to the same network. travelmate (packages phase) turns
    # the two station sections on and off; until then only the 5 GHz one runs.
    uci set wireless.wwan2g.ssid="$WIFI_SSID"
    uci set wireless.wwan2g.key="$WIFI_PSK"
    [ -n "$(uci -q get wireless.wwan2g.disabled)" ] || uci set wireless.wwan2g.disabled='1'

    wan=$(uci show firewall | sed -n "s/^firewall\.\(@zone\[[0-9]*\]\)\.name='wan'$/\1/p")
    [ -n "$wan" ] || { echo "no firewall zone named wan" >&2; exit 1; }
    for n in wwan wwan6; do
        uci del_list "firewall.$wan.network=$n" || true
        uci add_list "firewall.$wan.network=$n"
    done

    uci commit
    echo "base: committed; the LAN moves to 192.168.2.1 in a few seconds"
    # The LAN address changes, so this SSH session drops. Restart in the background.
    (sleep 2
     /etc/init.d/system reload
     /etc/init.d/network restart
     /etc/init.d/firewall restart
     /etc/init.d/dnsmasq restart
     /etc/init.d/odhcpd restart) >/dev/null 2>&1 </dev/null &
}

packages() {
    : "${NEXTDNS_PROFILE:?}"

    # The first apk update after a flash often fails on some feeds with
    # "unexpected end of file"; a retry gets them.
    i=0
    until apk update 2>&1 | tail -n1 | grep -q '^OK:'; do
        i=$((i + 1)); [ "$i" -lt 5 ] || { echo "apk update keeps failing" >&2; exit 1; }
        sleep 3
    done
    apk add nextdns luci-app-nextdns irqbalance luci-app-travelmate

    # travelmate: 5 GHz home uplink first, 2.4 GHz second. On this board radio0 is 2.4 GHz
    # and travelmate walks radios in config order, so trm_revradio puts radio1 first.
    # trm_maxretry 0: never disable an uplink. With the default (3) a failed uplink is
    # disabled, and 'revive' did not bring it back in testing.
    home=$(uci get wireless.wwan.ssid)
    uci batch <<'EOF'
set travelmate.global.trm_enabled='1'
set travelmate.global.trm_iface='wwan'
set travelmate.global.trm_revradio='1'
set travelmate.global.trm_proactive='1'
set travelmate.global.trm_maxretry='0'
set travelmate.home_5g=uplink
set travelmate.home_5g.device='radio1'
set travelmate.home_5g.enabled='1'
set travelmate.home_2g=uplink
set travelmate.home_2g.device='radio0'
set travelmate.home_2g.enabled='1'
EOF
    uci set travelmate.home_5g.ssid="$home"
    uci set travelmate.home_2g.ssid="$home"

    uci batch <<'EOF'
set nextdns.main=nextdns
set nextdns.main.enabled='1'
set nextdns.main.setup_router='1'
set nextdns.main.report_client_info='1'
set nextdns.main.hardened_privacy='0'
set nextdns.main.log_queries='0'
set irqbalance.irqbalance.enabled='1'
EOF
    uci set nextdns.main.config="$NEXTDNS_PROFILE"
    uci commit

    /etc/init.d/irqbalance enable
    /etc/init.d/irqbalance restart
    /etc/init.d/travelmate enable
    /etc/init.d/travelmate restart
    /etc/init.d/nextdns enable
    # Restart nextdns on its own: if dnsmasq restarts while nextdns sets up the
    # router, the setup fails with "context canceled" and dnsmasq never forwards to it.
    /etc/init.d/nextdns restart
    sleep 15
    url=$(uclient-fetch -qO- https://test.nextdns.io 2>/dev/null | grep -o 'https://[a-z0-9]*\.test\.nextdns\.io/' || true)
    uclient-fetch -qO- "${url:-https://test.nextdns.io}" | grep -E '"(status|protocol|server)"'
}

"$phase"
