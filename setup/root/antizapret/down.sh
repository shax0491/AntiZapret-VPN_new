#!/bin/bash
exec 2>/dev/null

cd /root/antizapret

source setup

# AWG 3.1: правила подсетей 10.9.x снимаются вместе с антизапретом и ставятся заново в up.sh
# (адрес Proton и режим WARP могли измениться; без этого SNAT 3.1 остаётся со старым адресом)
[[ -x /usr/local/sbin/awg3-rules.sh ]] && /usr/local/sbin/awg3-rules.sh down || true

# Out IP protection
iptables -w -D INPUT -d $ANTIZAPRET_OUT_IP -m conntrack --ctstate NEW -j DROP
iptables -w -D INPUT -d $VPN_OUT_IP -m conntrack --ctstate NEW -j DROP

if [[ -z "$DEFAULT_INTERFACE" ]]; then
	DEFAULT_INTERFACE="$(ip route get 1.2.3.4 2>/dev/null | grep -oP 'dev \K\S+')"
	if [[ -z "$DEFAULT_INTERFACE" ]]; then
		echo 'Default network interface not found!'
		exit 1
	fi
	DEFAULT_IP="$(ip route get 1.2.3.4 2>/dev/null | grep -oP 'src \K\S+')"
	if [[ -z "$DEFAULT_IP" ]]; then
		echo 'Default IPv4 address not found!'
		exit 2
	fi
fi

if [[ -z "$ANTIZAPRET_OUT_INTERFACE" ]]; then
	ANTIZAPRET_OUT_INTERFACE=$DEFAULT_INTERFACE
	if [[ -z "$ANTIZAPRET_OUT_IP" ]]; then
		ANTIZAPRET_OUT_IP=$DEFAULT_IP
	fi
fi

if [[ -z "$VPN_OUT_INTERFACE" ]]; then
	VPN_OUT_INTERFACE=$DEFAULT_INTERFACE
	if [[ -z "$VPN_OUT_IP" ]]; then
		VPN_OUT_IP=$DEFAULT_IP
	fi
fi

[[ "$ALTERNATIVE_CLIENT_IP" == 'y' ]] && IP="${CLIENT_IP:-172}" || IP=10
[[ "$ALTERNATIVE_FAKE_IP" == 'y' ]] && FAKE_IP="${FAKE_IP:-198.18}" || FAKE_IP="$IP.30"

# WARP AntiZapret
ANTIZAPRET_WARP_INTERFACE=warp-antizapret
ANTIZAPRET_WARP_PATH="/etc/wireguard/$ANTIZAPRET_WARP_INTERFACE.conf"
[[ -z "$ANTIZAPRET_WARP_ADDRESS" ]] && ANTIZAPRET_WARP_ADDRESS=$(awk -F'= ' '/^Address/{print $2; exit}' "$ANTIZAPRET_WARP_PATH")
ANTIZAPRET_WARP_IP="${ANTIZAPRET_WARP_ADDRESS%%/*}"
if [[ "$ANTIZAPRET_WARP" == '2' ]] && ip link show dev $ANTIZAPRET_WARP_INTERFACE &>/dev/null; then
	ANTIZAPRET_OUT_INTERFACE=$ANTIZAPRET_WARP_INTERFACE
	ANTIZAPRET_OUT_IP=$ANTIZAPRET_WARP_IP
fi

# WARP VPN
VPN_WARP_INTERFACE=warp-vpn
VPN_WARP_PATH="/etc/wireguard/$VPN_WARP_INTERFACE.conf"
[[ -z "$VPN_WARP_ADDRESS" ]] && VPN_WARP_ADDRESS=$(awk -F'= ' '/^Address/{print $2; exit}' "$VPN_WARP_PATH")
VPN_WARP_IP="${VPN_WARP_ADDRESS%%/*}"
if [[ "$VPN_WARP" == '2' ]] && ip link show dev $VPN_WARP_INTERFACE &>/dev/null; then
	VPN_OUT_INTERFACE=$VPN_WARP_INTERFACE
	VPN_OUT_IP=$VPN_WARP_IP
fi

# DNS через WARP (см. up.sh): kresd@2 возвращаем на адрес сервера, пока туннели снимаются -
# иначе он продолжал бы привязываться к адресу WARP, которого скоро не будет на интерфейсе
while ip rule del priority 9990 2>/dev/null; do :; done
rm -f /etc/knot-resolver/outgoing2.lua
echo "net.outgoing_v4(nil)" | socat - /run/knot-resolver/control/2 &>/dev/null || true
echo "net.outgoing_v4(nil)" | socat - /run/knot-resolver/control/3 &>/dev/null || true

# WARP DNS
DNS_WARP_INTERFACE=warp-dns
DNS_WARP_PATH="/etc/wireguard/$DNS_WARP_INTERFACE.conf"
[[ -z "$DNS_WARP_ADDRESS" ]] && DNS_WARP_ADDRESS=$(awk -F'= ' '/^Address/{print $2; exit}' "$DNS_WARP_PATH")
DNS_WARP_IP="${DNS_WARP_ADDRESS%%/*}"

# filter
# INPUT connection tracking
iptables -w -D INPUT -m conntrack --ctstate INVALID -j DROP
ip6tables -w -D INPUT -m conntrack --ctstate INVALID -j DROP
# FORWARD connection tracking
iptables -w -D FORWARD -m conntrack --ctstate INVALID -j DROP
ip6tables -w -D FORWARD -m conntrack --ctstate INVALID -j DROP
# OUTPUT connection tracking
iptables -w -D OUTPUT -m conntrack --ctstate INVALID -j DROP
ip6tables -w -D OUTPUT -m conntrack --ctstate INVALID -j DROP
# WARP kill-switch
iptables -w -D FORWARD -s $IP.29.0.0/16 -m mark --mark 0x2 ! -o $ANTIZAPRET_WARP_INTERFACE -j DROP
iptables -w -D FORWARD -s $IP.28.0.0/16 -m mark --mark 0x2 ! -o $VPN_WARP_INTERFACE -j DROP
# WARP protection (blanket DROP inserted by up.sh only if the WARP tunnel failed to start)
iptables -w -D FORWARD -s $IP.29.0.0/16 -j DROP
iptables -w -D FORWARD -s $IP.28.0.0/16 -j DROP
iptables -w -t raw -D PREROUTING -s $IP.29.0.0/16 -j DROP
iptables -w -t raw -D PREROUTING -s $IP.28.0.0/16 -j DROP
# QUIC_REJECT_14_11
for src in 10.9.0.0/24 $IP.29.0.0/16; do
	while iptables -w -D FORWARD -s $src -p udp --dport 443 -j REJECT --reject-with icmp-port-unreachable 2>/dev/null; do :; done
done
for net in 10.9.0.0/16 $IP.28.0.0/15 $IP.29.0.0/16; do
	while iptables -w -t mangle -D FORWARD -s $net -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240 2>/dev/null; do :; done
	while iptables -w -t mangle -D FORWARD -d $net -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240 2>/dev/null; do :; done
	while iptables -w -t mangle -D OUTPUT -d $net -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240 2>/dev/null; do :; done
done
# Telegram dead subnet workaround
iptables -w -D FORWARD -d 91.105.192.0/23 -j REJECT --reject-with icmp-port-unreachable
iptables -w -D FORWARD -d 91.105.192.0/23 -p tcp -j REJECT --reject-with tcp-reset
# Torrent guard
for net in 10.9.1.0/24 $IP.28.0.0/16; do
	iptables -w -D FORWARD -s $net -p tcp -m string --string 'GET ' --algo kmp --to 100 -m string --string 'info_hash=' --algo bm -m string --string 'peer_id=' --algo bm -m string --string 'port=' --algo bm -j SET --add-set antizapret-torrent src --exist
	iptables -w -D FORWARD -s $net -p tcp -m length --length 300: -m string --string 'GET ' --algo kmp --to 100 -m string --string 'info_hash=' --algo bm -m string --string 'peer_id=' --algo bm -m string --string 'port=' --algo bm -j SET --add-set antizapret-torrent src --exist
	iptables -w -D FORWARD -s $net -p udp -m string --string 'BitTorrent protocol' --algo kmp --to 100 -j SET --add-set antizapret-torrent src --exist
	iptables -w -D FORWARD -s $net -p udp -m length --length 100: -m string --string 'BitTorrent protocol' --algo kmp --to 100 -j SET --add-set antizapret-torrent src --exist
	iptables -w -D FORWARD -s $net -p udp -m string --string 'd1:ad2:id20:' --algo kmp --to 100 -j SET --add-set antizapret-torrent src --exist
	iptables -w -D FORWARD -s $net -p udp -m length --length 100: -m string --string 'd1:ad2:id20:' --algo kmp --to 100 -j SET --add-set antizapret-torrent src --exist
	iptables -w -D FORWARD -s $net -m set --match-set antizapret-torrent src -j DROP
done
# Restrict forwarding
iptables -w -D FORWARD -s $IP.29.0.0/16 -m connmark --mark 0x1 -m set ! --match-set antizapret-forward dst -j DROP
# Drop forwarding
iptables -w -D FORWARD -s $IP.28.0.0/15 -m set --match-set antizapret-drop dst -j DROP
# Client and server isolation
iptables -w -D FORWARD -s $IP.28.0.0/15 -d $IP.28.0.0/15 -j DROP
iptables -w -D INPUT -s $IP.28.0.0/15 -p tcp ! --dport 53 -j DROP
iptables -w -D INPUT -s $IP.28.0.0/15 -p udp ! --dport 53 -j DROP
# Killswitch VLESS-Proton
while iptables -w -D OUTPUT -m mark --mark 0x51 ! -o proton -j DROP 2>/dev/null; do :; done
while ip6tables -w -D OUTPUT -m mark --mark 0x51 ! -o proton -j DROP 2>/dev/null; do :; done
# SSH protection
iptables -w -D INPUT -p tcp --dport ssh -m conntrack --ctstate NEW -m hashlimit --hashlimit-above 30/hour --hashlimit-burst 30 --hashlimit-mode srcip --hashlimit-srcmask 24 --hashlimit-name antizapret-ssh --hashlimit-htable-expire 60000 -j DROP
ip6tables -w -D INPUT -p tcp --dport ssh -m conntrack --ctstate NEW -m hashlimit --hashlimit-above 30/hour --hashlimit-burst 30 --hashlimit-mode srcip --hashlimit-srcmask 64 --hashlimit-name antizapret-ssh6 --hashlimit-htable-expire 60000 -j DROP
ip6tables -w -D INPUT -p tcp --dport ssh -m conntrack --ctstate NEW -m hashlimit --hashlimit-above 5/hour --hashlimit-burst 5 --hashlimit-mode srcip --hashlimit-srcmask 64 --hashlimit-name antizapret-ssh6 --hashlimit-htable-expire 60000 -j DROP 2>/dev/null
iptables -w -D INPUT -p tcp --dport ssh -m conntrack --ctstate NEW -m hashlimit --hashlimit-above 5/hour --hashlimit-burst 5 --hashlimit-mode srcip --hashlimit-srcmask 24 --hashlimit-name antizapret-ssh --hashlimit-htable-expire 60000 -j DROP 2>/dev/null
# Attack protection
iptables -w -D INPUT -i $DEFAULT_INTERFACE -m set --match-set antizapret-allow src -j ACCEPT
iptables -w -D INPUT -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -m set ! --match-set antizapret-watch src,dst -m hashlimit --hashlimit-above 15/minute --hashlimit-burst 300 --hashlimit-mode srcip --hashlimit-srcmask 24 --hashlimit-name antizapret-scan --hashlimit-htable-expire 600000 -j SET --add-set antizapret-block src --exist
iptables -w -D INPUT -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -m hashlimit --hashlimit-above 100000/hour --hashlimit-burst 100000 --hashlimit-mode srcip --hashlimit-name antizapret-ddos --hashlimit-htable-expire 600000 -j SET --add-set antizapret-block src --exist
iptables -w -D INPUT -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -m set --match-set antizapret-block src -j DROP
iptables -w -D INPUT -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -j SET --add-set antizapret-watch src,dst --exist
ip6tables -w -D INPUT -i $DEFAULT_INTERFACE -m set --match-set antizapret-allow6 src -j ACCEPT
ip6tables -w -D INPUT -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -m set ! --match-set antizapret-watch6 src,dst -m hashlimit --hashlimit-above 15/minute --hashlimit-burst 300 --hashlimit-mode srcip --hashlimit-srcmask 64 --hashlimit-name antizapret-scan6 --hashlimit-htable-expire 600000 -j SET --add-set antizapret-block6 src --exist
ip6tables -w -D INPUT -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -m hashlimit --hashlimit-above 100000/hour --hashlimit-burst 100000 --hashlimit-mode srcip --hashlimit-name antizapret-ddos6 --hashlimit-htable-expire 600000 -j SET --add-set antizapret-block6 src --exist
ip6tables -w -D INPUT -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -m set --match-set antizapret-block6 src -j DROP
ip6tables -w -D INPUT -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -j SET --add-set antizapret-watch6 src,dst --exist
# Flood protection
iptables -w -D FORWARD -s $IP.28.0.0/15 -m conntrack --ctstate NEW -m hashlimit --hashlimit-name antizapret-new --hashlimit-mode srcip --hashlimit-above 100/sec --hashlimit-burst 1000 --hashlimit-htable-expire 10000 -j DROP
iptables -w -D INPUT -s $IP.28.0.0/15 -d 127.0.0.0/8 -m hashlimit --hashlimit-name antizapret-dns --hashlimit-mode srcip --hashlimit-above 100/sec --hashlimit-burst 1000 --hashlimit-htable-expire 10000 -j DROP
iptables -w -D FORWARD -s $IP.28.0.0/15 -m conntrack --ctstate NEW -m connlimit --connlimit-above 1000 --connlimit-mask 32 -j DROP
# правила flood protection текущей версии up.sh (старые строки выше убирают остатки предыдущей)
for wif in $DNS_WARP_INTERFACE $ANTIZAPRET_WARP_INTERFACE $VPN_WARP_INTERFACE; do
	iptables -w -D FORWARD -o $wif -m conntrack --ctstate NEW -m hashlimit --hashlimit-name $wif-new --hashlimit-above 1000/sec --hashlimit-burst 1 --hashlimit-htable-expire 1000 -j DROP 2>/dev/null || true
done
iptables -w -D INPUT -s $IP.28.0.0/15 -p tcp -m tcp --dport 53 --tcp-flags PSH PSH -m hashlimit --hashlimit-name antizapret-dns-tcp --hashlimit-mode srcip --hashlimit-above 100/sec --hashlimit-burst 1000 --hashlimit-htable-expire 10000 -j DROP 2>/dev/null || true
iptables -w -D INPUT -s $IP.28.0.0/15 -p udp -m udp --dport 53 -m hashlimit --hashlimit-name antizapret-dns-udp --hashlimit-mode srcip --hashlimit-above 100/sec --hashlimit-burst 1000 --hashlimit-htable-expire 10000 -j DROP 2>/dev/null || true

# Scan protection
iptables -w -D INPUT -i $DEFAULT_INTERFACE -p icmp --icmp-type echo-request -j DROP
iptables -w -D OUTPUT -o $DEFAULT_INTERFACE -p tcp --tcp-flags RST RST -j DROP
iptables -w -D OUTPUT -o $DEFAULT_INTERFACE -p icmp --icmp-type port-unreachable -j DROP
ip6tables -w -D INPUT -i $DEFAULT_INTERFACE -p icmpv6 --icmpv6-type echo-request -j DROP
ip6tables -w -D OUTPUT -o $DEFAULT_INTERFACE -p tcp --tcp-flags RST RST -j DROP
ip6tables -w -D OUTPUT -o $DEFAULT_INTERFACE -p icmpv6 --icmpv6-type port-unreachable -j DROP
# Deny input
iptables -w -D INPUT -i $DEFAULT_INTERFACE -m set --match-set antizapret-deny src -j DROP

# mangle
# Clamp TCP MSS
for v in 1240 1380; do
	while iptables -w -t mangle -D FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss $v 2>/dev/null; do :; done
	while iptables -w -t mangle -D OUTPUT ! -o lo -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss $v 2>/dev/null; do :; done
done
while iptables -w -t mangle -D FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null; do :; done
while iptables -w -t mangle -D OUTPUT ! -o lo -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null; do :; done
for v in $(iptables -w -t mangle -S FORWARD | grep -oP '^-A FORWARD -i warp\+ .*--set-mss \K[0-9]+'); do
	iptables -w -t mangle -D FORWARD -i warp+ -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss $v
done
ip6tables -w -t mangle -D FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
ip6tables -w -t mangle -D OUTPUT ! -o lo -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
for net6 in fd28::/15 fd29::/16; do
	while ip6tables -w -t mangle -D FORWARD -s $net6 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1220 2>/dev/null; do :; done
	while ip6tables -w -t mangle -D FORWARD -d $net6 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1220 2>/dev/null; do :; done
	while ip6tables -w -t mangle -D OUTPUT -d $net6 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1220 2>/dev/null; do :; done
done

# Disable TCP Timestamps
iptables -w -t mangle -D FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPOPTSTRIP --strip-options timestamp
ip6tables -w -t mangle -D FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPOPTSTRIP --strip-options timestamp

# raw
# NOTRACK loopback
iptables -w -t raw -D PREROUTING -i lo -j NOTRACK
iptables -w -t raw -D OUTPUT -o lo -j NOTRACK
ip6tables -w -t raw -D PREROUTING -i lo -j NOTRACK
ip6tables -w -t raw -D OUTPUT -o lo -j NOTRACK

# nat
# OpenVPN TCP port redirection for backup connections
iptables -w -t nat -D PREROUTING -i $DEFAULT_INTERFACE -p tcp --dport 80 -j REDIRECT --to-ports 50080
iptables -w -t nat -D PREROUTING -i $DEFAULT_INTERFACE -p tcp --dport 443 -j REDIRECT --to-ports 50443
iptables -w -t nat -D PREROUTING -i $DEFAULT_INTERFACE -p tcp --dport 504 -j REDIRECT --to-ports 50443
iptables -w -t nat -D PREROUTING -i $DEFAULT_INTERFACE -p tcp --dport 508 -j REDIRECT --to-ports 50080
# OpenVPN UDP port redirection for backup connections
iptables -w -t nat -D PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 80 -j REDIRECT --to-ports 50080
iptables -w -t nat -D PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 443 -j REDIRECT --to-ports 50443
iptables -w -t nat -D PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 504 -j REDIRECT --to-ports 50443
iptables -w -t nat -D PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 508 -j REDIRECT --to-ports 50080
# WireGuard/AmneziaWG port redirection for backup connections
iptables -w -t nat -D PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 540 -j REDIRECT --to-ports 51443
iptables -w -t nat -D PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 580 -j REDIRECT --to-ports 51080
iptables -w -t nat -D PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 544 -j REDIRECT --to-ports 53443
iptables -w -t nat -D PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 584 -j REDIRECT --to-ports 53080
# AmneziaWG redirection ports to WireGuard
iptables -w -t nat -D PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 52080 -j REDIRECT --to-ports 51080
iptables -w -t nat -D PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 52443 -j REDIRECT --to-ports 51443
# AntiZapret DNS redirection to Knot Resolver
iptables -w -t nat -D PREROUTING -s $IP.29.0.0/16 -p udp --dport 53 -j DNAT --to-destination 127.1.1.1
iptables -w -t nat -D PREROUTING -s $IP.29.0.0/16 -p tcp --dport 53 -j DNAT --to-destination 127.1.1.1
# VPN DNS redirection to Knot Resolver
iptables -w -t nat -D PREROUTING -s $IP.28.0.0/16 -p udp --dport 53 -j DNAT --to-destination 127.2.2.2
iptables -w -t nat -D PREROUTING -s $IP.28.0.0/16 -p tcp --dport 53 -j DNAT --to-destination 127.2.2.2
# Block DoT/DoQ (см. up.sh)
for net in $IP.28.0.0/15 $IP.29.0.0/16; do
	for proto in tcp udp; do
		iptables -w -t raw -D PREROUTING -s $net -p $proto --dport 853 -j DROP 2>/dev/null || true
	done
done
# Учёт DNS-запросов клиентов к чужим DNS (см. up.sh)
for DNS_PROTO in udp tcp; do
	for DNS_SRC in $IP.29.0.0/16 $IP.28.0.0/16; do
		while iptables -w -t mangle -D PREROUTING -s $DNS_SRC ! -d $IP.28.0.0/15 -p $DNS_PROTO --dport 53 -m comment --comment az-dns-foreign; do :; done
	done
done
# Restrict forwarding
iptables -w -t nat -D PREROUTING -s $IP.29.0.0/16 ! -d $FAKE_IP.0.0/15 -j CONNMARK --set-mark 0x1
# Mapping fake IP to real IP / WARP (nft, апстрим 02.11): снимаем хуки, карта и набор остаются
nft flush chain ip antizapret mapping_hook 2>/dev/null
nft delete chain ip antizapret mapping_hook 2>/dev/null
nft flush chain ip antizapret direct_hook 2>/dev/null
nft delete chain ip antizapret direct_hook 2>/dev/null
nft flush chain ip antizapret warp_hook 2>/dev/null
nft delete chain ip antizapret warp_hook 2>/dev/null
# карта mapping6 переживает перезапуск, удаляется только хук (как у IPv4)
nft flush chain ip6 antizapret mapping_hook 2>/dev/null
nft delete chain ip6 antizapret mapping_hook 2>/dev/null
nft flush chain ip6 antizapret warp6_hook 2>/dev/null
nft delete chain ip6 antizapret warp6_hook 2>/dev/null
# IPv6: правила из up.sh (режимы b/c) и маршрутизация выхода
if [[ -f /run/antizapret-ipv6.state ]]; then
	IPV6_OUT_INTERFACE="$(sed -n 's/^interface=//p' /run/antizapret-ipv6.state)"
	if [[ -n "$IPV6_OUT_INTERFACE" ]]; then
		ip6tables -w -t nat -D POSTROUTING -s fd28::/15 -o $IPV6_OUT_INTERFACE -j MASQUERADE 2>/dev/null
		ip6tables -w -t nat -D POSTROUTING -s fd29::/16 -o $IPV6_OUT_INTERFACE -j MASQUERADE 2>/dev/null
		IPV6_OUT_INTERFACE_FULL="$(sed -n "s/^interface_full=//p" /run/antizapret-ipv6.state)"
		[[ -n "$IPV6_OUT_INTERFACE_FULL" ]] && ip6tables -w -t nat -D POSTROUTING -s fd28::/16 -o $IPV6_OUT_INTERFACE_FULL -j MASQUERADE 2>/dev/null
	fi
fi
for dport in 53 853; do
	ip6tables -w -D FORWARD -s fd29::/16 -p udp --dport $dport -j REJECT --reject-with icmp6-port-unreachable 2>/dev/null
	ip6tables -w -D FORWARD -s fd29::/16 -p tcp --dport $dport -j REJECT --reject-with tcp-reset 2>/dev/null
done
ip6tables -w -t mangle -D PREROUTING -s fd29::/16 ! -d fd00:30::/64 -j CONNMARK --set-mark 0x1 2>/dev/null
ip6tables -w -D FORWARD -s fd29::/16 -m connmark --mark 0x1 -m set ! --match-set antizapret-forward6 dst -j DROP 2>/dev/null
ip6tables -w -D FORWARD -s fd28::/15 -d fd28::/15 -j DROP 2>/dev/null
ip6tables -w -D INPUT -s fd28::/15 -p tcp ! --dport 53 -j DROP 2>/dev/null
ip6tables -w -D INPUT -s fd28::/15 -p udp ! --dport 53 -j DROP 2>/dev/null
while ip -6 rule del priority 10006 2>/dev/null; do :; done
while ip -6 rule del priority 10007 2>/dev/null; do :; done
while ip -6 rule del priority 10008 2>/dev/null; do :; done
while ip -6 rule del priority 10009 2>/dev/null; do :; done
ip -6 route flush table 13337 2>/dev/null
ip -6 route flush table 13338 2>/dev/null
# WARP
iptables -w -t nat -D POSTROUTING -s $IP.29.0.0/16 -m mark --mark 0x1f41 -o $DEFAULT_INTERFACE -j MASQUERADE
iptables -w -t nat -D POSTROUTING -s $IP.29.0.0/16 -m mark --mark 0x2 -o $ANTIZAPRET_WARP_INTERFACE -j MASQUERADE
iptables -w -t nat -D POSTROUTING -s $IP.29.0.0/16 -m mark --mark 0x2 -o $ANTIZAPRET_WARP_INTERFACE -j SNAT --to-source $ANTIZAPRET_WARP_IP
iptables -w -t nat -D POSTROUTING -s $IP.28.0.0/16 -m mark --mark 0x2 -o $VPN_WARP_INTERFACE -j MASQUERADE
iptables -w -t nat -D POSTROUTING -s $IP.28.0.0/16 -m mark --mark 0x2 -o $VPN_WARP_INTERFACE -j SNAT --to-source $VPN_WARP_IP
iptables -w -t nat -D POSTROUTING -o $DNS_WARP_INTERFACE -j MASQUERADE
iptables -w -t nat -D POSTROUTING -o $DNS_WARP_INTERFACE -j SNAT --to-source $DNS_WARP_IP
# SNAT/MASQUERADE VPN
iptables -w -t nat -D POSTROUTING -s $IP.28.0.0/15 -o $ANTIZAPRET_OUT_INTERFACE -j MASQUERADE
iptables -w -t nat -D POSTROUTING -s $IP.28.0.0/15 -o $ANTIZAPRET_OUT_INTERFACE -j SNAT --to-source $ANTIZAPRET_OUT_IP
iptables -w -t nat -D POSTROUTING -s $IP.29.0.0/16 -m mark ! --mark 0x2 -o $ANTIZAPRET_OUT_INTERFACE -j MASQUERADE
iptables -w -t nat -D POSTROUTING -s $IP.29.0.0/16 -m mark ! --mark 0x2 -o $ANTIZAPRET_OUT_INTERFACE -j SNAT --to-source $ANTIZAPRET_OUT_IP
iptables -w -t nat -D POSTROUTING -s $IP.28.0.0/16 -o $VPN_OUT_INTERFACE -j MASQUERADE
iptables -w -t nat -D POSTROUTING -s $IP.28.0.0/16 -o $VPN_OUT_INTERFACE -j SNAT --to-source $VPN_OUT_IP
iptables -w -t nat -D POSTROUTING -s $IP.29.0.0/16 -o $ANTIZAPRET_OUT_INTERFACE -j MASQUERADE
iptables -w -t nat -D POSTROUTING -s $IP.29.0.0/16 -o $ANTIZAPRET_OUT_INTERFACE -j SNAT --to-source $ANTIZAPRET_OUT_IP
iptables -w -t nat -D POSTROUTING -s $IP.29.0.0/16 -o $ANTIZAPRET_WARP_INTERFACE -j MASQUERADE
iptables -w -t nat -D POSTROUTING -s $IP.29.0.0/16 -o $ANTIZAPRET_WARP_INTERFACE -j SNAT --to-source $ANTIZAPRET_WARP_IP
iptables -w -t nat -D POSTROUTING -s $IP.28.0.0/16 -o $VPN_WARP_INTERFACE -j MASQUERADE
iptables -w -t nat -D POSTROUTING -s $IP.28.0.0/16 -o $VPN_WARP_INTERFACE -j SNAT --to-source $VPN_WARP_IP

# WARP AntiZapret
if [[ -f $ANTIZAPRET_WARP_PATH ]]; then
	wg-quick down $ANTIZAPRET_WARP_INTERFACE
fi
if ip link show dev $ANTIZAPRET_WARP_INTERFACE &>/dev/null; then
	ip link delete dev $ANTIZAPRET_WARP_INTERFACE
fi

# WARP VPN
if [[ -f $VPN_WARP_PATH ]]; then
	wg-quick down $VPN_WARP_INTERFACE
fi
if ip link show dev $VPN_WARP_INTERFACE &>/dev/null; then
	ip link delete dev $VPN_WARP_INTERFACE
fi

# WARP DNS
if [[ -f $DNS_WARP_PATH ]]; then
	wg-quick down $DNS_WARP_INTERFACE
fi
if ip link show dev $DNS_WARP_INTERFACE &>/dev/null; then
	ip link delete dev $DNS_WARP_INTERFACE
fi

./custom-down.sh "$@" || true

exit 0