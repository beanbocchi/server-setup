# openwrt

A TOTOLINK X5000R (MT7621, MT7915 wifi) on OpenWrt 25.12.6. It joins the ISP modem's 5 GHz wifi as a client and routes a separate LAN, `192.168.2.0/24`, to its four LAN ports. travelmate falls back to the modem's 2.4 GHz wifi when the 5 GHz link fails, and joins other known networks when the router is taken elsewhere. The WAN port is not used.

```
            Internet
               │
   ISP modem / mesh   192.168.1.1/24, WPA2 only, no IPv6 prefix delegation
               │  wifi 5 GHz, HE80
 ┌─────────────┼──────────────────────────────────────────────────┐
 │ X5000R      ▼                                                  │
 │   radio1 STA 5 GHz (phy1-sta0)  ─┐  travelmate keeps one up,  │
 │   radio0 STA 2.4 GHz (phy0-sta0) ─┘  5 GHz preferred          │
 │                            wwan: DHCP 192.168.1.x              │
 │                            wwan6: IPv6 for the router only     │
 │   zone wan: NAT, input REJECT                                  │
 │   hardware flow offload, irqbalance                            │
 │   zone lan: br-lan 192.168.2.1/24 (lan1-lan4)                  │
 │     DHCPv4 .100-.249; no IPv6 on the LAN                       │
 │     DNS: dnsmasq :53 → nextdns :5342 → NextDNS over DoH        │
 └─────────────┬──────────────────────────────────────────────────┘
               │ cable
           LAN clients
```

## Settings

`router.sh` holds every change from the stock 25.12.6 config.

| Config | Setting | Reason |
|---|---|---|
| `network` | `lan` `192.168.2.1/24` | The modem's network is `192.168.1.0/24`. A LAN in the same subnet sent the router's own traffic for `192.168.1.1` out of `br-lan`, so it could not reach the modem. |
| `network` | `wwan` (DHCP), `wwan6` (DHCPv6 on `@wwan`) | Uplink over the wifi client. |
| `wireless` | `radio1` 5 GHz `HE80`, channel `auto`, `wwan` in `sta` mode, `psk2` | 5 GHz HE80 gives a link of 680-860 Mbit/s at -49 to -58 dBm. As a client the radio follows the AP's channel. There is no BSSID pin, so on reconnect the router picks the strongest mesh node. |
| `wireless` | `radio0` 2.4 GHz on, `wwan2g` in `sta` mode to the same SSID, `disabled 1` | Fallback uplink. travelmate enables it only while the 5 GHz one is down. |
| `wireless` | `country VN` on both radios | Legal channels and transmit power. |
| `wireless` | `default_radio0`, `default_radio1` deleted | Stock config ships open APs named `OpenWrt`. |
| `firewall` | `wwan`, `wwan6` in zone `wan`; `flow_offloading`, `flow_offloading_hw` | NAT to the uplink. MT7621's PPE forwards offloaded flows without the CPU. |
| `dhcp` | `lan`: `ra`, `dhcpv6`, `ndp` disabled | See [IPv6](#ipv6). |
| `system` | hostname `X5000R`, zone `Asia/Ho_Chi_Minh` | |
| `attendedsysupgrade` | `client.login_check_for_upgrades 1` | LuCI's Status → Overview checks downloads.openwrt.org for a newer release. It only reports one; upgrade with LuCI's Attended Sysupgrade or `owut`, which build an image that keeps the added packages and the config. |
| `nextdns` | `setup_router 1`, profile from `.env` | dnsmasq forwards to nextdns on `127.0.0.1:5342`, which uses DoH. `setup_router` also adds DHCP option 6 and the file `/tmp/dnsmasq.cfg*.d/nextdns.conf`. |
| `irqbalance` | `enabled 1` | Spreads interrupts over MT7621's four threads. |
| `travelmate` | `trm_iface wwan`, `trm_revradio 1`, `trm_proactive 1`, `trm_maxretry 0`; uplinks `home_5g`, `home_2g` | See [travelmate](#travelmate). |
| `/etc/dropbear/authorized_keys` | keys from `AUTHORIZED_KEYS` | Root password and SSH password login stay at the defaults. Set the password by hand. |

Packages added to the stock image: `nextdns`, `luci-app-nextdns`, `irqbalance`, `luci-app-travelmate` (pulls in `travelmate` and `curl`).

## travelmate

travelmate keeps exactly one station section on `wwan` up. It walks the radios in config order and, within a radio, the `wifi-iface` sections in config order, and it only uses a station that has a matching `uplink` section (device, SSID, optional BSSID) in `/etc/config/travelmate`. It writes `disabled` on the station sections itself, so do not set that by hand.

- `trm_revradio 1`: on the X5000R `radio0` is 2.4 GHz, so the default order would prefer 2.4 GHz.
- `trm_proactive 1`: switches back to a higher-priority uplink once it is reachable. Without it the router stays on the fallback.
- `trm_maxretry 0`: never disable an uplink. With the default `3`, a failed uplink is set to `enabled 0`; the per-uplink `revive` option did not re-enable it in testing (no revive counter was written), and since both home uplinks go to the same modem, a modem outage could leave the router with every uplink disabled.
- `trm_netcheck 0` (default): losing the internet behind a working wifi link does not count as a failure. `travelmate status` may show `net nok` for a minute after a switch, until the next check.

Tested on 2026-12-13 by pinning the 5 GHz section to a BSSID that does not exist: the router moved to 2.4 GHz after 83 s, and moved back to 5 GHz 97 s after the pin was removed, with no restart.

### Travel uplinks

`import-uplinks.sh` adds every network the workstation (NetworkManager, `connection.timestamp > 0`) or an attached Android phone (adb, `hasEverConnected: true`) has joined before, as `trm_uplinkN` station sections after the home ones. An SSID that names its band goes on that radio, others on both. Android does not give out saved passwords without root, so a phone-only network with a password is skipped and listed. Open networks are added; travelmate's captive portal check (`trm_captive 1`) keeps such an uplink up while the portal waits for a login.

## IPv6

The modem gives no prefix to the router: DHCPv6 asks for `auto`, `/56`, `/60` and `/64` all returned none. odhcpd relay mode (RA, DHCPv6 and NDP relay between `wwan6` and `lan`) gave LAN clients an address and a default route, but traffic did not pass. Half-working IPv6 makes clients wait for a timeout before they fall back to IPv4, so the LAN gets IPv4 only. The router keeps IPv6 on `wwan6`.

A test client that is also joined to the modem's wifi breaks the relay on its own: the client answers neighbour solicitation for its LAN address on its wifi interface, and odhcpd learns that address on the `wwan6` side.

## Flash

The router can be flashed over SSH with no physical access. A flash that loses power midway needs the U-Boot recovery, which is physical.

1. Find the sysupgrade image `openwrt-<version>-ramips-mt7621-totolink_x5000r-squashfs-sysupgrade.bin` in `https://downloads.openwrt.org/releases/<version>/targets/ramips/mt7621/profiles.json`, and check its `sha256`.
2. Copy it to `/tmp/firmware.bin` and run `sysupgrade -T /tmp/firmware.bin` to check it.
3. On the wired machine, stop the default route through the router, because the router has no internet until `setup.sh base` runs:
   `nmcli connection modify "Wired connection 1" ipv4.never-default yes ipv6.never-default yes`
4. `sysupgrade -n /tmp/firmware.bin` (`-n` wipes the config). It takes about two minutes. The router comes back at `192.168.1.1` with no root password.

The 25.12 image carries `compat_version 1.1`. A device on `1.0` refuses it unless the config is wiped (`-n`) and the upgrade is forced. The device was already on `1.1` when 25.12.6 went on, so a plain `-n` was enough.

The LuCI web login cannot run a shell or `sysupgrade`: rpcd's ACL refuses `file exec` for `/bin/sh` and `/sbin/sysupgrade`, and `rpc-sys upgrade_start`. It can write `/etc/dropbear/authorized_keys`, so add a key that way and use SSH.

## Install

On a machine wired to a LAN port:

```bash
cp openwrt/.env.example openwrt/.env      # fill in WIFI_SSID, WIFI_PSK, NEXTDNS_PROFILE
bash openwrt/setup.sh base                # root@192.168.1.1: keys, config, network restart
# the LAN moves to 192.168.2.0/24; renew DHCP on the wired interface, for example:
nmcli device disconnect enp0s31f6 && nmcli device connect enp0s31f6
bash openwrt/setup.sh packages            # root@192.168.2.1: apk, nextdns, irqbalance, travelmate
ssh root@192.168.2.1 passwd               # set the root password
bash openwrt/import-uplinks.sh            # optional: travel uplinks from NetworkManager and the phone
nmcli connection modify "Wired connection 1" ipv4.never-default no ipv6.never-default no
```

The modem is also `192.168.1.1`. A machine joined to both reaches the fresh router at `192.168.1.1` only when the route for `192.168.1.0/24` on the wired interface has the lower metric (`ip route get 192.168.1.1`).

`setup.sh` pipes `router.sh` into `ssh root@... sh -s`, with the secrets from `.env` prepended as shell variables. The `base` phase leaves the config unchanged when it runs on a router already set up this way.

## Checks

```bash
ssh root@192.168.2.1 '
  iwinfo phy1-sta0 info | grep -E "ESSID|Signal|Bit Rate"
  ifstatus wwan | jsonfilter -e "@.up" -e "@[\"ipv4-address\"][0].address"
  nft list flowtables | grep flags              # flags offload
  pgrep -l nextdns irqbalance
  /etc/init.d/travelmate status | grep -E "status|station_id"   # connected, radio1/<home SSID>
  logread -e trm-                               # uplink switches
'
curl -s https://test.nextdns.io   # from a LAN client: "status": "ok", "protocol": "DOH"
```

## History

On 2026-12-13 the router ran 24.10.2 with the LAN on `192.168.1.2/24`, the same subnet as the wifi uplink, and a `gateway 192.168.1.1` on `lan`. The router could not ping the modem. It was flashed clean to 25.12.6 over SSH and set up as above. Measured through it from a wired client: 309 Mbit/s up, against 294 Mbit/s for the same client on the modem's wifi directly; download tests were limited by the remote server. 30 pings from the router to the modem lost none, average 2 ms.

Later that day travelmate was added, with the 2.4 GHz fallback and 20 travel uplinks imported from the workstation and the phone.

The 24.10.2 config also carried a WireGuard tunnel with bird for dn42 and an SQM queue on the wifi uplink. They were not set up again. A backup tarball of that config is kept outside this repo, because it holds the wifi key and the WireGuard private key.
