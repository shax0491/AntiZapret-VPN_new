#!/bin/bash
set -e
shopt -s nullglob

cd /root/antizapret

./down.sh

source setup

WARP_PROVIDER="${WARP_PROVIDER:-cloudflare}"
IPV6_MODE="${IPV6_MODE:-a}"
printf '%s\n' "$IPV6_MODE" > /etc/knot-resolver/ipv6-mode

# ::/0 в AllowedIPs туннелей warp-antizapret/warp-vpn только когда IPv6 включён: при disable_ipv6=1 (режим a)
# wg-quick падает на "ip -6 route add ::/0" ("IPv6 is disabled on nexthop device") и туннель не поднимается
WARP_ALLOWED_IPS='0.0.0.0/0'
if [[ "${ENABLE_IPV6:-$([[ "$IPV6_MODE" == 'a' ]] && echo n || echo y)}" == 'y' && "$IPV6_MODE" != 'a' ]]; then
	WARP_ALLOWED_IPS='0.0.0.0/0, ::/0'
	sysctl -qw net.ipv6.conf.all.disable_ipv6=0 net.ipv6.conf.default.disable_ipv6=0 2>/dev/null || true
fi

wg_endpoint() {
	local host="$1" port="$2"
	if [[ "$host" == *:* && "$host" != \[* ]]; then
		printf '[%s]:%s' "$host" "$port"
	else
		printf '%s:%s' "$host" "$port"
	fi
}

# Режим 3 и остальные режимы WARP используют разный warp.rpz: пересобираем под текущий
# ANTIZAPRET_WARP, иначе смена режима из панели (только up.sh) не меняет маршрут доменов
./warp-rpz.sh || echo 'warp.rpz rebuild failed'

# Out IP protection
if [[ -n "$ANTIZAPRET_OUT_IP" ]]; then
	iptables -w -I INPUT 1 -d $ANTIZAPRET_OUT_IP -m conntrack --ctstate NEW -j DROP
fi
if [[ -n "$VPN_OUT_IP" && "$VPN_OUT_IP" != "$ANTIZAPRET_OUT_IP" ]]; then
	iptables -w -I INPUT 1 -d $VPN_OUT_IP -m conntrack --ctstate NEW -j DROP
fi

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

# WARP/Proton AntiZapret
ANTIZAPRET_WARP_INTERFACE=warp-antizapret
ANTIZAPRET_WARP_PATH="/etc/wireguard/$ANTIZAPRET_WARP_INTERFACE.conf"

if [[ "$ANTIZAPRET_WARP" == '2' || "$ANTIZAPRET_WARP" == '3' || "$ANTIZAPRET_WARP" == '4' ]]; then
	set +e
	echo "Starting $ANTIZAPRET_WARP_INTERFACE ($WARP_PROVIDER)..."

	if [[ "$WARP_PROVIDER" == 'proton' ]]; then
		if [[ -z "$PROTON_ANTIZAPRET_PRIVATE_KEY" || -z "$PROTON_ANTIZAPRET_PUBLIC_KEY" || -z "$PROTON_ANTIZAPRET_ENDPOINT_HOST" || -z "$PROTON_ANTIZAPRET_ADDRESS" ]]; then
			echo "Proton VPN config for AntiZapret not set! Re-run setup.sh or fill PROTON_ANTIZAPRET_* in /root/antizapret/setup"
		else
			ANTIZAPRET_WARP_ENDPOINT="$(wg_endpoint "$PROTON_ANTIZAPRET_ENDPOINT_HOST" "${PROTON_ANTIZAPRET_ENDPOINT_PORT:-51820}")"
			ANTIZAPRET_WARP_ADDRESS="${PROTON_ANTIZAPRET_ADDRESS}/32"
			ANTIZAPRET_WARP_ADDRESS_V6="${PROTON_ANTIZAPRET_ADDRESS_IPV6:-}"
			ANTIZAPRET_WARP_IP="$PROTON_ANTIZAPRET_ADDRESS"

			[[ "$ANTIZAPRET_WARP" == '3' || "$ANTIZAPRET_WARP" == '4' ]] && ANTIZAPRET_FWMARK="fwmark 0x2 "

			echo "[Interface]
PrivateKey = $PROTON_ANTIZAPRET_PRIVATE_KEY
Address = $ANTIZAPRET_WARP_ADDRESS${ANTIZAPRET_WARP_ADDRESS_V6:+, $ANTIZAPRET_WARP_ADDRESS_V6/128}
MTU = ${WARP_MTU:-1280}
Table = 13335
PostUp = ip rule add from $IP.29.0.0/16 to $IP.29.0.0/16 lookup main priority 5000 || true
PostUp = ip rule add from $IP.29.0.0/16 ${ANTIZAPRET_FWMARK}lookup 13335 priority 10000 || true
PostDown = ip rule del from $IP.29.0.0/16 to $IP.29.0.0/16 priority 5000
PostDown = ip rule del from $IP.29.0.0/16 ${ANTIZAPRET_FWMARK}lookup 13335 priority 10000

[Peer]
PublicKey = $PROTON_ANTIZAPRET_PUBLIC_KEY
AllowedIPs = $WARP_ALLOWED_IPS
PersistentKeepalive = 15
Endpoint = $ANTIZAPRET_WARP_ENDPOINT" > $ANTIZAPRET_WARP_PATH

			wg-quick up $ANTIZAPRET_WARP_INTERFACE 2>/dev/null

			if [[ $? -eq 0 ]]; then
				echo "Started $ANTIZAPRET_WARP_INTERFACE via Proton VPN: $ANTIZAPRET_WARP_ENDPOINT connected"
				if [[ "$ANTIZAPRET_WARP" == '2' ]]; then
					ANTIZAPRET_OUT_INTERFACE=$ANTIZAPRET_WARP_INTERFACE
					ANTIZAPRET_OUT_IP=$ANTIZAPRET_WARP_IP
				fi
			else
				if [[ "$WARP_PROTECTION" == 'y' ]]; then
					echo "Starting $ANTIZAPRET_WARP_INTERFACE (Proton) failed! Blocking traffic"
					iptables -w -t raw -A PREROUTING -s $IP.29.0.0/16 -j DROP
				else
					echo "Starting $ANTIZAPRET_WARP_INTERFACE (Proton) failed! Use $DEFAULT_INTERFACE"
				fi
			fi
		fi
	else
		if [[ -z "$ANTIZAPRET_WARP_PRIVATE_KEY" || -z "$ANTIZAPRET_WARP_PUBLIC_KEY" || -z "$ANTIZAPRET_WARP_ENDPOINT" || -z "$ANTIZAPRET_WARP_ADDRESS" ]]; then
			ANTIZAPRET_WARP_PRIVATE_KEY=$(wg genkey)
			KEY=$(echo "$ANTIZAPRET_WARP_PRIVATE_KEY" | wg pubkey)
			REG=$(curl -sSfL --connect-timeout 10 --max-time 30 --retry 3 --retry-delay 3 -X POST "https://api.cloudflareclient.com/v0a5641/reg" \
				-H 'Content-Type: application/json' \
				-d "{\"key\": \"$KEY\"}")

			ANTIZAPRET_WARP_PUBLIC_KEY=$(echo "$REG" | jq -r '.config.peers[0].public_key')
			ANTIZAPRET_WARP_ENDPOINT="${WARP_ENDPOINT:-$(echo "$REG" | jq -r '.config.peers[0].endpoint.host')}"
			ANTIZAPRET_WARP_ADDRESS="$(echo "$REG" | jq -r '.config.interface.addresses.v4')/32"
			ANTIZAPRET_WARP_ADDRESS_V6="$(echo "$REG" | jq -r '.config.interface.addresses.v6 // empty' | sed 's,/.*,,')"
		fi
		ANTIZAPRET_WARP_IP="${ANTIZAPRET_WARP_ADDRESS%%/*}"

		[[ "$ANTIZAPRET_WARP" == '3' || "$ANTIZAPRET_WARP" == '4' ]] && ANTIZAPRET_FWMARK="fwmark 0x2 "

		echo "[Interface]
PrivateKey = $ANTIZAPRET_WARP_PRIVATE_KEY
Address = $ANTIZAPRET_WARP_ADDRESS${ANTIZAPRET_WARP_ADDRESS_V6:+, $ANTIZAPRET_WARP_ADDRESS_V6/128}
MTU = ${WARP_MTU:-1280}
Table = 13335
PostUp = ip rule add from $IP.29.0.0/16 to $IP.29.0.0/16 lookup main priority 5000 || true
PostUp = ip rule add from $IP.29.0.0/16 ${ANTIZAPRET_FWMARK}lookup 13335 priority 10000 || true
PostDown = ip rule del from $IP.29.0.0/16 to $IP.29.0.0/16 priority 5000
PostDown = ip rule del from $IP.29.0.0/16 ${ANTIZAPRET_FWMARK}lookup 13335 priority 10000

[Peer]
PublicKey = $ANTIZAPRET_WARP_PUBLIC_KEY
AllowedIPs = $WARP_ALLOWED_IPS
PersistentKeepalive = 15
Endpoint = $ANTIZAPRET_WARP_ENDPOINT" > $ANTIZAPRET_WARP_PATH

		wg-quick up $ANTIZAPRET_WARP_INTERFACE 2>/dev/null

		if [[ $? -eq 0 ]]; then
			echo "Started $ANTIZAPRET_WARP_INTERFACE: $ANTIZAPRET_WARP_ENDPOINT connected"
			if [[ "$ANTIZAPRET_WARP" == '2' ]]; then
				ANTIZAPRET_OUT_INTERFACE=$ANTIZAPRET_WARP_INTERFACE
				ANTIZAPRET_OUT_IP=$ANTIZAPRET_WARP_IP
			fi
		else
			if [[ "$WARP_PROTECTION" == 'y' ]]; then
				echo "Starting $ANTIZAPRET_WARP_INTERFACE failed! Blocking traffic"
				iptables -w -t raw -A PREROUTING -s $IP.29.0.0/16 -j DROP
			else
				echo "Starting $ANTIZAPRET_WARP_INTERFACE failed! Use $DEFAULT_INTERFACE"
			fi
		fi
	fi
	set -e
else
	rm -f $ANTIZAPRET_WARP_PATH
fi

# WARP/Proton VPN (full VPN)
VPN_WARP_INTERFACE=warp-vpn
VPN_WARP_PATH="/etc/wireguard/$VPN_WARP_INTERFACE.conf"

if [[ "$VPN_WARP" == '2' || "$VPN_WARP" == '3' || "$VPN_WARP" == '4' ]]; then
	set +e
	echo "Starting $VPN_WARP_INTERFACE ($WARP_PROVIDER)..."

	if [[ "$WARP_PROVIDER" == 'proton' ]]; then
		if [[ -z "$PROTON_VPN_PRIVATE_KEY" || -z "$PROTON_VPN_PUBLIC_KEY" || -z "$PROTON_VPN_ENDPOINT_HOST" || -z "$PROTON_VPN_ADDRESS" ]]; then
			echo "Proton VPN config for full VPN not set! Re-run setup.sh or fill PROTON_VPN_* in /root/antizapret/setup"
		else
			VPN_WARP_ENDPOINT="$(wg_endpoint "$PROTON_VPN_ENDPOINT_HOST" "${PROTON_VPN_ENDPOINT_PORT:-51820}")"
			VPN_WARP_ADDRESS="${PROTON_VPN_ADDRESS}/32"
			VPN_WARP_ADDRESS_V6="${PROTON_VPN_ADDRESS_IPV6:-}"
			VPN_WARP_IP="$PROTON_VPN_ADDRESS"

			[[ "$VPN_WARP" == '3' || "$VPN_WARP" == '4' ]] && VPN_FWMARK="fwmark 0x2 "

			echo "[Interface]
PrivateKey = $PROTON_VPN_PRIVATE_KEY
Address = $VPN_WARP_ADDRESS${VPN_WARP_ADDRESS_V6:+, $VPN_WARP_ADDRESS_V6/128}
MTU = ${WARP_MTU:-1280}
Table = 13336
PostUp = ip rule add from $IP.28.0.0/16 to $IP.28.0.0/16 lookup main priority 5000 || true
PostUp = ip rule add from $IP.28.0.0/16 ${VPN_FWMARK}lookup 13336 priority 10000 || true
PostDown = ip rule del from $IP.28.0.0/16 to $IP.28.0.0/16 priority 5000
PostDown = ip rule del from $IP.28.0.0/16 ${VPN_FWMARK}lookup 13336 priority 10000

[Peer]
PublicKey = $PROTON_VPN_PUBLIC_KEY
AllowedIPs = $WARP_ALLOWED_IPS
PersistentKeepalive = 15
Endpoint = $VPN_WARP_ENDPOINT" > $VPN_WARP_PATH

			wg-quick up $VPN_WARP_INTERFACE 2>/dev/null

			if [[ $? -eq 0 ]]; then
				echo "Started $VPN_WARP_INTERFACE via Proton VPN: $VPN_WARP_ENDPOINT connected"
				if [[ "$VPN_WARP" == '2' ]]; then
					VPN_OUT_INTERFACE=$VPN_WARP_INTERFACE
					VPN_OUT_IP=$VPN_WARP_IP
				fi
			else
				if [[ "$WARP_PROTECTION" == 'y' ]]; then
					echo "Starting $VPN_WARP_INTERFACE (Proton) failed! Blocking traffic"
					iptables -w -t raw -A PREROUTING -s $IP.28.0.0/16 -j DROP
				else
					echo "Starting $VPN_WARP_INTERFACE (Proton) failed! Use $DEFAULT_INTERFACE"
				fi
			fi
		fi
	else
		if [[ -z "$VPN_WARP_PRIVATE_KEY" || -z "$VPN_WARP_PUBLIC_KEY" || -z "$VPN_WARP_ENDPOINT" || -z "$VPN_WARP_ADDRESS" ]]; then
			VPN_WARP_PRIVATE_KEY=$(wg genkey)
			KEY=$(echo "$VPN_WARP_PRIVATE_KEY" | wg pubkey)
			REG=$(curl -sSfL --connect-timeout 10 --max-time 30 --retry 3 --retry-delay 3 -X POST "https://api.cloudflareclient.com/v0a5641/reg" \
				-H 'Content-Type: application/json' \
				-d "{\"key\": \"$KEY\"}")

			VPN_WARP_PUBLIC_KEY=$(echo "$REG" | jq -r '.config.peers[0].public_key')
			VPN_WARP_ENDPOINT="${WARP_ENDPOINT:-$(echo "$REG" | jq -r '.config.peers[0].endpoint.host')}"
			VPN_WARP_ADDRESS="$(echo "$REG" | jq -r '.config.interface.addresses.v4')/32"
			VPN_WARP_ADDRESS_V6="$(echo "$REG" | jq -r '.config.interface.addresses.v6 // empty' | sed 's,/.*,,')"
		fi
		VPN_WARP_IP="${VPN_WARP_ADDRESS%%/*}"

		[[ "$VPN_WARP" == '3' || "$VPN_WARP" == '4' ]] && VPN_FWMARK="fwmark 0x2 "

		echo "[Interface]
PrivateKey = $VPN_WARP_PRIVATE_KEY
Address = $VPN_WARP_ADDRESS${VPN_WARP_ADDRESS_V6:+, $VPN_WARP_ADDRESS_V6/128}
MTU = ${WARP_MTU:-1280}
Table = 13336
PostUp = ip rule add from $IP.28.0.0/16 to $IP.28.0.0/16 lookup main priority 5000 || true
PostUp = ip rule add from $IP.28.0.0/16 ${VPN_FWMARK}lookup 13336 priority 10000 || true
PostDown = ip rule del from $IP.28.0.0/16 to $IP.28.0.0/16 priority 5000
PostDown = ip rule del from $IP.28.0.0/16 ${VPN_FWMARK}lookup 13336 priority 10000

[Peer]
PublicKey = $VPN_WARP_PUBLIC_KEY
AllowedIPs = $WARP_ALLOWED_IPS
PersistentKeepalive = 15
Endpoint = $VPN_WARP_ENDPOINT" > $VPN_WARP_PATH

		wg-quick up $VPN_WARP_INTERFACE 2>/dev/null

		if [[ $? -eq 0 ]]; then
			echo "Started $VPN_WARP_INTERFACE: $VPN_WARP_ENDPOINT connected"
			if [[ "$VPN_WARP" == '2' ]]; then
				VPN_OUT_INTERFACE=$VPN_WARP_INTERFACE
				VPN_OUT_IP=$VPN_WARP_IP
			fi
		else
			if [[ "$WARP_PROTECTION" == 'y' ]]; then
				echo "Starting $VPN_WARP_INTERFACE failed! Blocking traffic"
				iptables -w -t raw -A PREROUTING -s $IP.28.0.0/16 -j DROP
			else
				echo "Starting $VPN_WARP_INTERFACE failed! Use $DEFAULT_INTERFACE"
			fi
		fi
	fi
	set -e
else
	rm -f $VPN_WARP_PATH
fi

# DNS через WARP. Клиентский DNS отвечает локальный kresd, а его запросы к внешним резолверам -
# трафик самого сервера: правила "from $IP.29/$IP.28" и fwmark их не ловят, и они уходили с IP
# сервера. kresd@1 (российские резолверы, ответы для RU-доменов) оставляем на IP сервера, а
# kresd@2 (зарубежные: домены из proxy.rpz/warp.rpz через proxy.py и DNS полного VPN) выводим
# в WARP: адрес источника = адрес WARP-интерфейса, правило "from <адрес>" ведёт в его таблицу.
# Адрес берётся с поднятого интерфейса, поэтому смена провайдера (Proton/Cloudflare), ключей и
# адреса из панели подхватывается тем же up.sh. По умолчанию выключено, как у апстрима (там
# kresd всегда ходит с IP сервера); включить: ANTIZAPRET_WARP_DNS=y в setup или в панели.
KRESD2_OUT_FILE=/etc/knot-resolver/outgoing2.lua
KRESD2_WARP_IP=''
KRESD2_WARP_TABLE=''
# Через WARP пускаем только зарубежные наборы DNS (2 Cloudflare/Quad9/ControlD/UltraDNS, 4 Google,
# 5 AdGuard): российские (1 MSK-IX/НСДИ/ТТК, 3 Яндекс, 6-8 Comss/GeoHide) с зарубежного
# адреса WARP отвечают нестабильно или не отвечают вовсе
case "$(grep -oP '^local dns2 = \K[0-9]+' /etc/knot-resolver/kresd.conf 2>/dev/null)" in
	2|4|5)
		if [[ "$ANTIZAPRET_WARP_DNS" == 'y' ]]; then
			if [[ "$ANTIZAPRET_WARP" =~ ^[234]$ ]] && ip link show dev $ANTIZAPRET_WARP_INTERFACE &>/dev/null; then
				KRESD2_WARP_IP="$(ip -4 -o addr show dev $ANTIZAPRET_WARP_INTERFACE | awk '{sub(/\/.*/, "", $4); print $4; exit}')"
				KRESD2_WARP_TABLE=13335
			elif [[ "$VPN_WARP" =~ ^[234]$ ]] && ip link show dev $VPN_WARP_INTERFACE &>/dev/null; then
				KRESD2_WARP_IP="$(ip -4 -o addr show dev $VPN_WARP_INTERFACE | awk '{sub(/\/.*/, "", $4); print $4; exit}')"
				KRESD2_WARP_TABLE=13336
			fi
		fi
		;;
esac
if [[ -n "$KRESD2_WARP_IP" ]]; then
	ip rule add from $KRESD2_WARP_IP lookup $KRESD2_WARP_TABLE priority 9990
	echo "net.outgoing_v4('$KRESD2_WARP_IP')" > $KRESD2_OUT_FILE.tmp
	chmod 644 $KRESD2_OUT_FILE.tmp
	mv -f $KRESD2_OUT_FILE.tmp $KRESD2_OUT_FILE
	echo "net.outgoing_v4('$KRESD2_WARP_IP')" | socat - /run/knot-resolver/control/2 &>/dev/null || true
	# kresd@3 (Proxy DNS для proxy.py) читает тот же outgoing2.lua
	echo "net.outgoing_v4('$KRESD2_WARP_IP')" | socat - /run/knot-resolver/control/3 &>/dev/null || true
	echo "VPN DNS (kresd@2, kresd@3) via WARP: $KRESD2_WARP_IP, table $KRESD2_WARP_TABLE"
else
	rm -f $KRESD2_OUT_FILE
fi

# WARP DNS
DNS_WARP_INTERFACE=warp-dns
DNS_WARP_PATH="/etc/wireguard/$DNS_WARP_INTERFACE.conf"

if [[ "$DNS_WARP" == '2' ]]; then
	set +e
	echo "Starting $DNS_WARP_INTERFACE..."
	if [[ -z "$DNS_WARP_PRIVATE_KEY" || -z "$DNS_WARP_PUBLIC_KEY" || -z "$DNS_WARP_ENDPOINT" || -z "$DNS_WARP_ADDRESS" ]]; then
		DNS_WARP_PRIVATE_KEY=$(wg genkey)
		KEY=$(echo "$DNS_WARP_PRIVATE_KEY" | wg pubkey)
		REG=$(curl -sSfL --connect-timeout 10 --max-time 30 --retry 3 --retry-delay 3 -X POST "https://api.cloudflareclient.com/v0a5641/reg" \
			-H 'Content-Type: application/json' \
			-d "{\"key\": \"$KEY\"}")

		DNS_WARP_PUBLIC_KEY=$(echo "$REG" | jq -r '.config.peers[0].public_key')
		DNS_WARP_ENDPOINT="${WARP_ENDPOINT:-$(echo "$REG" | jq -r '.config.peers[0].endpoint.host')}"
		DNS_WARP_ADDRESS="$(echo "$REG" | jq -r '.config.interface.addresses.v4')/32"
	fi
	DNS_WARP_IP="${DNS_WARP_ADDRESS%%/*}"
	DNS_WARP_UID="$(id -u knot-resolver)"

	echo "[Interface]
PrivateKey = $DNS_WARP_PRIVATE_KEY
Address = $DNS_WARP_ADDRESS
MTU = $WARP_MTU
Table = 3000
PostUp = ip rule add uidrange $DNS_WARP_UID-$DNS_WARP_UID to $IP.28.0.0/15 lookup main priority 5000 || true
PostUp = ip rule add uidrange $DNS_WARP_UID-$DNS_WARP_UID lookup 3000 priority 10000 || true
PostDown = ip rule del uidrange $DNS_WARP_UID-$DNS_WARP_UID to $IP.28.0.0/15 lookup main priority 5000
PostDown = ip rule del uidrange $DNS_WARP_UID-$DNS_WARP_UID lookup 3000 priority 10000

[Peer]
PublicKey = $DNS_WARP_PUBLIC_KEY
AllowedIPs = $WARP_ALLOWED_IPS
PersistentKeepalive = 15
Endpoint = $DNS_WARP_ENDPOINT" > $DNS_WARP_PATH

	wg-quick up $DNS_WARP_INTERFACE 2>/dev/null

	if [[ $? -eq 0 ]]; then
		echo "Started $DNS_WARP_INTERFACE: $DNS_WARP_ENDPOINT connected"
		if [[ -z "$DNS_WARP_IP" ]]; then
			iptables -w -t nat -A POSTROUTING -o $DNS_WARP_INTERFACE -j MASQUERADE
		else
			iptables -w -t nat -A POSTROUTING -o $DNS_WARP_INTERFACE -j SNAT --to-source $DNS_WARP_IP
		fi
	else
		echo "Starting $DNS_WARP_INTERFACE failed! Use $DEFAULT_INTERFACE"
	fi
	set -e
else
	rm -f $DNS_WARP_PATH
fi

# IPv6 (ENABLE_IPV6=y). Режимы IPV6_MODE: a - клиентам только IPv4 (AAAA пустой);
# b - Full-VPN слои (vpn*, awg1-full) получают IPv6 и ::/0, split-слои без IPv6;
# c - как b, плюс split-слои получают Fake-IPv6 (fd00:30::/64) для заблокированных доменов и IPv6-маршруты из списков.
# Выход IPv6 - IPV6_EGRESS: native (интерфейс сервера), proton (wg-интерфейс IPV6_PROTON_INTERFACE, по умолчанию proton),
# relay (wg-туннель IPV6_RELAY_INTERFACE, по умолчанию v6up, IPv6 через другой узел). Если выход IPv6 не отвечает,
# режим принудительно становится a: иначе клиенты зависали бы на недоступном IPv6. Состояние - /run/antizapret-ipv6.state
ENABLE_IPV6="${ENABLE_IPV6:-$([[ "$IPV6_MODE" == 'a' ]] && echo n || echo y)}"
IPV6_EGRESS="${IPV6_EGRESS:-native}"
IPV6_STATE=/run/antizapret-ipv6.state
IPV6_ROUTE_TABLE=13337
IPV6_OUT_INTERFACE=''
IPV6_WARP_BYLIST=''
IPV6_UNLISTED_IF=''
IPV6_REASON=''
IPV6_REQUESTED_MODE="$IPV6_MODE"

ipv6_egress_clean() {
	while ip -6 rule del priority 10006 2>/dev/null; do :; done
	while ip -6 rule del priority 10007 2>/dev/null; do :; done
	while ip -6 rule del priority 10008 2>/dev/null; do :; done
	while ip -6 rule del priority 10009 2>/dev/null; do :; done
	while ip -6 rule del priority 10010 2>/dev/null; do :; done
	while ip -6 rule del priority 10011 2>/dev/null; do :; done
	ip -6 route flush table 13339 2>/dev/null || true
	ip -6 route flush table 13338 2>/dev/null || true
	ip -6 route flush table $IPV6_ROUTE_TABLE 2>/dev/null || true
}

ipv6_egress_ok() {
	ping -6 -c 2 -W 3 -I "$1" 2606:4700:4700::1111 &>/dev/null || ping -6 -c 2 -W 3 -I "$1" 2001:4860:4860::8888 &>/dev/null
}

# Поднять IPv6-выход через wg-туннель: адрес, ::/0 в peer, маршрут в таблицу, правила, проверка ping6; при неудаче всё откатывается
ipv6_tunnel_up() {
	local ifc="$1" tbl="$2" net="$3" prio="$4" a p
	ip link show "$ifc" &>/dev/null || return 1
	sysctl -qw "net.ipv6.conf.${ifc//./\/}.disable_ipv6=0" 2>/dev/null || true
	if ! ip -6 addr show dev "$ifc" scope global 2>/dev/null | grep -q inet6; then
		for a in $(sed -n 's/^[Aa]ddress *= *//p' "/etc/wireguard/$ifc.conf" 2>/dev/null | tr ',' ' '); do
			[[ "$a" == *:* ]] && ip -6 addr add "$a" dev "$ifc" 2>/dev/null || true
		done
		ip -6 addr show dev "$ifc" scope global 2>/dev/null | grep -q inet6 || ip -6 addr add "${IPV6_PROTON_ADDRESS:-2a07:b944::2:2/128}" dev "$ifc" 2>/dev/null || true
	fi
	for p in $(wg show "$ifc" peers 2>/dev/null); do
		wg set "$ifc" peer "$p" allowed-ips 0.0.0.0/0,::/0 2>/dev/null || true
	done
	ip -6 route replace default dev "$ifc" table "$tbl"
	ip -6 rule add from "$net" lookup "$tbl" priority "$prio"
	ip -6 rule add oif "$ifc" lookup "$tbl" priority $((prio + 1))
	ipv6_egress_ok "$ifc" && return 0
	# Proton выдаёт клиенту IPv6 двух видов: 2a07:b944::2:2 (старые серверы) и fd54:20a4:d33b:b10c:0:2:0:2 (новые); ответ идёт на
	# выданный адрес, на чужой он молча теряется (туннель есть, IPv4 работает, IPv6 нет) - перебираем оба
	for a in 2a07:b944::2:2 fd54:20a4:d33b:b10c:0:2:0:2; do
		ip -6 addr show dev "$ifc" scope global 2>/dev/null | grep -q "${a}/128" && continue
		ip -6 addr flush dev "$ifc" scope global 2>/dev/null || true
		ip -6 addr add "$a/128" dev "$ifc" 2>/dev/null || continue
		ipv6_egress_ok "$ifc" && return 0
	done
	ip -6 rule del from "$net" lookup "$tbl" priority "$prio" 2>/dev/null
	ip -6 rule del oif "$ifc" lookup "$tbl" priority $((prio + 1)) 2>/dev/null
	ip -6 route flush table "$tbl" 2>/dev/null
	return 1
}

ipv6_egress_clean
if [[ "$ENABLE_IPV6" != 'y' || "$IPV6_MODE" == 'a' ]]; then
	IPV6_MODE=a
	[[ "$ENABLE_IPV6" == 'y' ]] || IPV6_REASON='ENABLE_IPV6=n'
else
	IPV6_OUT_INTERFACE_FULL=''
	case "$IPV6_EGRESS" in
		proton|warp)
			# split-слои (fd29::/16) - через warp-antizapret, full-VPN (fd28::/16) - через warp-vpn; у каждого своя таблица
			# (13337 / 13338) и свои ip -6 rule. Нет панельного туннеля или он не пропускает IPv6 - запасной интерфейс proton
			# (только для egress=proton). Адрес Proton (2a07:b944::2:2/128) и ::/0 в peer добавляются при подъёме.
			fallback_if=''
			[[ "$IPV6_EGRESS" == 'proton' ]] && fallback_if="${IPV6_PROTON_INTERFACE:-proton}"
			for c in warp-antizapret $fallback_if; do
				ipv6_tunnel_up "$c" 13337 fd29::/16 10006 && { IPV6_OUT_INTERFACE="$c"; break; }
			done
			# через Proton идёт только полный VPN с VPN_WARP=2 (туннель warp-vpn); без него IPv6 полного VPN - нативно
			if [[ "$VPN_WARP" == '2' ]]; then
				for c in warp-vpn $fallback_if; do
					ipv6_tunnel_up "$c" 13338 fd28::/16 10008 && { IPV6_OUT_INTERFACE_FULL="$c"; break; }
				done
			fi
			# полный VPN без Proton (VPN_WARP!=2): его IPv6 идёт нативно через основной интерфейс, а не отключает v6 целиком
			if [[ -z "$IPV6_OUT_INTERFACE_FULL" && "$VPN_WARP" != '2' ]] && ipv6_egress_ok "$DEFAULT_INTERFACE"; then
				IPV6_OUT_INTERFACE_FULL="$DEFAULT_INTERFACE"
			fi
			# ANTIZAPRET_WARP=3/4: IPv6 по спискам. Домены include-warp (fake-адреса в наборе warp6 помечаются 0x2 в хуке ниже)
			# идут через warp-antizapret, остальной v6 split-слоя - нативно (основная таблица), а если у сервера нет рабочего
			# нативного IPv6 - через запасной туннель $fallback_if (таблица 13339). Нет ни того ни другого - как раньше, весь v6 в warp.
			IPV6_WARP_BYLIST=''; IPV6_UNLISTED_IF=''
			if [[ "$ANTIZAPRET_WARP" == '3' || "$ANTIZAPRET_WARP" == '4' ]] && [[ "$IPV6_OUT_INTERFACE" == 'warp-antizapret' ]]; then
				if ipv6_egress_ok "$DEFAULT_INTERFACE"; then
					IPV6_UNLISTED_IF="$DEFAULT_INTERFACE"
				elif [[ -n "$fallback_if" ]] && ipv6_tunnel_up "$fallback_if" 13339 fd29::/16 10010; then
					IPV6_UNLISTED_IF="$fallback_if"
				fi
				if [[ -n "$IPV6_UNLISTED_IF" ]]; then
					ip -6 rule del from fd29::/16 lookup 13337 priority 10006 2>/dev/null || true
					ip -6 rule add from fd29::/16 fwmark 0x2 lookup 13337 priority 10006
					IPV6_WARP_BYLIST=y
				fi
			fi
			if [[ -z "$IPV6_OUT_INTERFACE" || -z "$IPV6_OUT_INTERFACE_FULL" ]]; then
				IPV6_REASON="выход IPv6 ($IPV6_EGRESS) не отвечает (split: ${IPV6_OUT_INTERFACE:-нет}, full: ${IPV6_OUT_INTERFACE_FULL:-нет})"
				ipv6_egress_clean
				IPV6_OUT_INTERFACE=''; IPV6_OUT_INTERFACE_FULL=''
			else
				sysctl -qw net.ipv6.conf.all.disable_ipv6=0 net.ipv6.conf.default.disable_ipv6=0 net.ipv6.conf.all.forwarding=1 2>/dev/null || true
			fi
			;;
		*)
			if [[ "$IPV6_EGRESS" == 'relay' ]]; then
				IPV6_OUT_INTERFACE="${IPV6_RELAY_INTERFACE:-v6up}"
			else
				IPV6_EGRESS=native; IPV6_OUT_INTERFACE="$DEFAULT_INTERFACE"
			fi
			if ! ip link show "$IPV6_OUT_INTERFACE" &>/dev/null; then
				IPV6_REASON="интерфейс $IPV6_OUT_INTERFACE отсутствует"
			else
				sysctl -qw net.ipv6.conf.all.disable_ipv6=0 net.ipv6.conf.default.disable_ipv6=0 "net.ipv6.conf.${IPV6_OUT_INTERFACE//./\/}.disable_ipv6=0" net.ipv6.conf.all.forwarding=1 2>/dev/null || true
				if [[ "$IPV6_EGRESS" == 'relay' ]]; then
					# relay: ULA-подсети клиентов (fd28::/15) уходят в отдельную таблицу через туннель
					ip -6 route replace default dev "$IPV6_OUT_INTERFACE" table $IPV6_ROUTE_TABLE
					ip -6 rule add from fd28::/15 lookup $IPV6_ROUTE_TABLE priority 10006
					ip -6 rule add oif "$IPV6_OUT_INTERFACE" lookup $IPV6_ROUTE_TABLE priority 10007
				fi
				if ! ipv6_egress_ok "$IPV6_OUT_INTERFACE"; then
					IPV6_REASON="выход IPv6 ($IPV6_EGRESS, $IPV6_OUT_INTERFACE) не отвечает"
					ipv6_egress_clean
				fi
			fi
			IPV6_OUT_INTERFACE_FULL="$IPV6_OUT_INTERFACE"
			;;
	esac
	if [[ -n "$IPV6_REASON" ]]; then
		echo "IPv6 off: $IPV6_REASON. AAAA отключены, клиентам только IPv4"
		IPV6_MODE=a
	fi
fi
printf '%s\n' "$IPV6_MODE" > /etc/knot-resolver/ipv6-mode
printf 'requested=%s\neffective=%s\negress=%s\ninterface=%s\ninterface_full=%s\nreason=%s\nupdated=%s\nbylist=%s\nunlisted=%s\n' "$IPV6_REQUESTED_MODE" "$IPV6_MODE" "$IPV6_EGRESS" "$IPV6_OUT_INTERFACE" "$IPV6_OUT_INTERFACE_FULL" "$IPV6_REASON" "$(date +%s)" "$IPV6_WARP_BYLIST" "$IPV6_UNLISTED_IF" > "$IPV6_STATE"

for name in antizapret-udp antizapret-tcp vpn-udp vpn-tcp; do
	conf="/etc/openvpn/server/$name.conf"
	[[ -f "$conf" ]] || continue
	before="$(cksum < "$conf")"
	sed -i '/^block-ipv6$/d; /^server-ipv6 /d; /^push "route-ipv6 /d' "$conf"
	if [[ "$IPV6_MODE" != 'a' ]]; then
		case "$name" in
			antizapret-udp) subnet='fd29:10::/64' ;;
			antizapret-tcp) subnet='fd29:11::/64' ;;
			vpn-udp) subnet='fd28:10::/64' ;;
			vpn-tcp) subnet='fd28:11::/64' ;;
		esac
		printf 'server-ipv6 %s\n' "$subnet" >> "$conf"
		# split-слои получают IPv6-маршруты из ccd/DEFAULT (parse.sh, режим c), Full-слои - весь IPv6
		[[ "$name" == vpn-* ]] && printf 'push "route-ipv6 ::/0"\n' >> "$conf"
	fi
	[[ "$before" == "$(cksum < "$conf")" ]] || systemctl restart "openvpn-server@$name"
done
systemctl restart kresd@1 kresd@2 kresd@3

# IPv6-адреса серверных интерфейсов WireGuard/AmneziaWG 1.5 и AmneziaWG 2: в установках до 26.11 в conf только IPv4,
# и IPv6-пиры не получали маршрут (шаблоны etc/*/templates уже содержат оба адреса). Дописываем в conf и на живой интерфейс
if [[ "$IPV6_MODE" != 'a' ]]; then
	for spec in 'wireguard|antizapret|fd29:8::1/64' 'wireguard|vpn|fd28:8::1/64' 'amneziawg|antizapret2|fd29:9::1/64' 'amneziawg|vpn2|fd28:9::1/64'; do
		IFS='|' read -r wdir wif waddr6 <<< "$spec"
		wconf="/etc/$wdir/$wif.conf"
		[[ -f "$wconf" ]] || continue
		grep -qF "$waddr6" "$wconf" || sed -i "/^Address = /{s|\$|, $waddr6|;:a;n;ba}" "$wconf"
		ip link show dev "$wif" &>/dev/null && ip -6 addr replace "$waddr6" dev "$wif" || true
	done
	# Шаблоны клиентских профилей: IPv6-адрес клиента, маршрут ::/0 и адрес сервера в скобках для IPv6. Правим на месте, а не
	# заменяем файлы: в шаблонах AmneziaWG 2 лежат параметры обфускации, они должны совпадать с серверным conf. Идемпотентно
	for tpl in /etc/wireguard/templates/*client*.conf /etc/amneziawg/templates/*client*.conf; do
		[[ -f "$tpl" ]] || continue
		sed -i -e 's|^\(Address = \${CLIENT_IP}/32\)[[:space:]]*$|\1${CLIENT_IPV6_ADDR}|' \
			-e 's|\${SERVER_HOST}:|${SERVER_ENDPOINT}:|' \
			-e '/^AllowedIPs = /{/IPV6_ALLOWED_IPS/!s|$|${IPV6_ALLOWED_IPS}|}' "$tpl"
	done
elif [[ "$ENABLE_IPV6" != 'y' ]]; then
	# Dual-Stack выключен: убираем то, что добавила ветка выше (адреса в conf и на живых интерфейсах) и таблицу Fake-IPv6.
	# При включении всё создаётся заново
	for spec in 'wireguard|antizapret|fd29:8::1/64' 'wireguard|vpn|fd28:8::1/64' 'amneziawg|antizapret2|fd29:9::1/64' 'amneziawg|vpn2|fd28:9::1/64'; do
		IFS='|' read -r wdir wif waddr6 <<< "$spec"
		wconf="/etc/$wdir/$wif.conf"
		[[ -f "$wconf" ]] && sed -i "/^Address = /s|, *$waddr6||" "$wconf"
		ip -6 addr del "$waddr6" dev "$wif" 2>/dev/null || true
	done
	nft delete table ip6 antizapret 2>/dev/null || true
fi

# filter
iptables -w -P INPUT ACCEPT
iptables -w -P FORWARD ACCEPT
iptables -w -P OUTPUT ACCEPT
ip6tables -w -P INPUT ACCEPT
ip6tables -w -P FORWARD ACCEPT
ip6tables -w -P OUTPUT ACCEPT
iptables -w -I INPUT 1 -m conntrack --ctstate INVALID -j DROP
ip6tables -w -I INPUT 1 -m conntrack --ctstate INVALID -j DROP
iptables -w -I FORWARD 1 -m conntrack --ctstate INVALID -j DROP
ip6tables -w -I FORWARD 1 -m conntrack --ctstate INVALID -j DROP
iptables -w -I OUTPUT 1 -m conntrack --ctstate INVALID -j DROP
ip6tables -w -I OUTPUT 1 -m conntrack --ctstate INVALID -j DROP
# Kill-switch для WARP: если политика маршрутизации по fwmark не может отдать пакет в
# warp-antizapret/warp-vpn (интерфейс упал, перезапускается или ещё не поднялся), ядро
# проваливает lookup дальше по правилам и молча уходит в основную таблицу маршрутизации -
# трафик со стоящей меткой 0x2 в этом случае маскарадится через ANTIZAPRET_OUT_INTERFACE
# (см. POSTROUTING ниже, ветку с общим MASQUERADE на весь $IP.28.0.0/15 без фильтра по метке,
# когда ANTIZAPRET_OUT_INTERFACE совпадает с VPN_OUT_INTERFACE) и уходит напрямую, светя
# реальным IP. Жёстко режем такие пакеты, а не даём им прорваться в обход WARP.
if [[ "$ANTIZAPRET_WARP" == '3' || "$ANTIZAPRET_WARP" == '4' ]]; then
	iptables -w -I FORWARD 2 -s $IP.29.0.0/16 -m mark --mark 0x2 ! -o $ANTIZAPRET_WARP_INTERFACE -j DROP
fi
if [[ "$VPN_WARP" == '3' ]]; then
	iptables -w -I FORWARD 2 -s $IP.28.0.0/16 -m mark --mark 0x2 ! -o $VPN_WARP_INTERFACE -j DROP
fi
# Telegram: подсеть 91.105.192.0/23 у части провайдеров не отвечает по IPv4. Приложение при
# этом не переключается на другой рабочий IP Telegram, а уходит пробовать IPv6 и виснет
# насмерть до перезапуска. REJECT вместо тихого DROP даёт клиенту мгновенный отказ
# (TCP RST/ICMP unreachable), и он сам переключается на рабочую подсеть без зависания.
iptables -w -I FORWARD 2 -d 91.105.192.0/23 -j REJECT --reject-with icmp-port-unreachable
iptables -w -I FORWARD 2 -d 91.105.192.0/23 -p tcp -j REJECT --reject-with tcp-reset
# Единственный живой адрес Telegram в этой подсети - исключаем его из REJECT выше.
# Вставляется последним (-I FORWARD 2), поэтому в цепочке проверяется раньше обоих
# REJECT-правил и трафик к нему проходит как обычно.
iptables -w -I FORWARD 2 -d 91.105.192.110 -j ACCEPT
if [[ "$TORRENT_GUARD" == 'y' ]]; then
	ipset create antizapret-torrent hash:ip timeout 60 -exist
	# 10.9.1.0/24 - AWG3 «полный VPN»
	for net in 10.9.1.0/24 $IP.28.0.0/16; do
		iptables -w -I FORWARD 2 -s $net -p tcp -m length --length 300: -m string --string 'GET ' --algo kmp --to 100 -m string --string 'info_hash=' --algo bm -m string --string 'peer_id=' --algo bm -m string --string 'port=' --algo bm -j SET --add-set antizapret-torrent src --exist
		iptables -w -I FORWARD 3 -s $net -p udp -m length --length 100: -m string --string 'BitTorrent protocol' --algo kmp --to 100 -j SET --add-set antizapret-torrent src --exist
		iptables -w -I FORWARD 4 -s $net -p udp -m length --length 100: -m string --string 'd1:ad2:id20:' --algo kmp --to 100 -j SET --add-set antizapret-torrent src --exist
		iptables -w -I FORWARD 5 -s $net -m set --match-set antizapret-torrent src -j DROP
	done
fi
{
	echo 'create antizapret-forward hash:net -exist'
	echo 'flush antizapret-forward'
	if [[ -f result/forward-ips.txt ]]; then
		while read -r line; do
			echo "add antizapret-forward $line -exist"
		done < result/forward-ips.txt
	fi
} | ipset restore
if [[ "$RESTRICT_FORWARD" == 'y' ]]; then
	iptables -w -I FORWARD 2 -s $IP.29.0.0/16 -m connmark --mark 0x1 -m set ! --match-set antizapret-forward dst -j DROP
fi
{
	echo 'create antizapret-drop hash:net -exist'
	echo 'flush antizapret-drop'
	if [[ -f result/drop-ips.txt ]]; then
		while read -r cidr; do
			echo "add antizapret-drop $cidr -exist"
		done < result/drop-ips.txt
	fi
} | ipset restore
iptables -w -I FORWARD 2 -s $IP.28.0.0/15 -m set --match-set antizapret-drop dst -j DROP
if [[ "$CLIENT_ISOLATION" == 'y' ]]; then
	iptables -w -I FORWARD 2 -s $IP.28.0.0/15 -d $IP.28.0.0/15 -j DROP
	iptables -w -I INPUT 2 -s $IP.28.0.0/15 -p tcp ! --dport 53 -j DROP
	iptables -w -I INPUT 3 -s $IP.28.0.0/15 -p udp ! --dport 53 -j DROP
fi
# Killswitch VLESS-Proton (xray-az): сокеты с меткой 0x51 не выходят никуда, кроме интерфейса proton
if [[ -d /opt/xray-az ]]; then
	iptables -w -I OUTPUT 1 -m mark --mark 0x51 ! -o proton -j DROP
	ip6tables -w -I OUTPUT 1 -m mark --mark 0x51 ! -o proton -j DROP
fi
if [[ "$SSH_PROTECTION" == 'y' ]]; then
	# порт из настроек sshd: на части узлов это не 22
	for port in $(awk 'tolower($1)=="port" && $2 ~ /^[0-9]+$/ {print $2; f=1} END {if (!f) print 22}' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf | sort -u); do
		iptables -w -I INPUT 2 -p tcp --dport "$port" -m conntrack --ctstate NEW -m hashlimit --hashlimit-above 30/hour --hashlimit-burst 30 --hashlimit-mode srcip --hashlimit-srcmask 24 --hashlimit-name antizapret-ssh --hashlimit-htable-expire 60000 -j DROP
		ip6tables -w -I INPUT 2 -p tcp --dport "$port" -m conntrack --ctstate NEW -m hashlimit --hashlimit-above 30/hour --hashlimit-burst 30 --hashlimit-mode srcip --hashlimit-srcmask 64 --hashlimit-name antizapret-ssh6 --hashlimit-htable-expire 60000 -j DROP
	done
fi
if [[ "$ATTACK_PROTECTION" == 'y' ]]; then
	{
		echo 'create antizapret-allow hash:net -exist'
		echo 'flush antizapret-allow'
		if [[ -f result/allow-ips.txt ]]; then
			while read -r line; do
				echo "add antizapret-allow $line -exist"
			done < result/allow-ips.txt
		fi
	} | ipset restore
	ipset create antizapret-block hash:ip timeout 600 -exist
	ipset create antizapret-watch hash:ip,port timeout 600 -exist
	iptables -w -I INPUT 2 -i $DEFAULT_INTERFACE -m set --match-set antizapret-allow src -j ACCEPT
	iptables -w -I INPUT 3 -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -m set ! --match-set antizapret-watch src,dst -m hashlimit --hashlimit-above 15/minute --hashlimit-burst 300 --hashlimit-mode srcip --hashlimit-srcmask 24 --hashlimit-name antizapret-scan --hashlimit-htable-expire 600000 -j SET --add-set antizapret-block src --exist
	iptables -w -I INPUT 4 -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -m hashlimit --hashlimit-above 100000/hour --hashlimit-burst 100000 --hashlimit-mode srcip --hashlimit-name antizapret-ddos --hashlimit-htable-expire 600000 -j SET --add-set antizapret-block src --exist
	iptables -w -I INPUT 5 -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -m set --match-set antizapret-block src -j DROP
	iptables -w -I INPUT 6 -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -j SET --add-set antizapret-watch src,dst --exist
	ipset create antizapret-allow6 hash:net family inet6 -exist
	{
		echo 'flush antizapret-allow6'
		if [[ -f result/allow-ips6.txt ]]; then
			while read -r line; do
				echo "add antizapret-allow6 $line -exist"
			done < result/allow-ips6.txt
		fi
	} | ipset restore
	ipset create antizapret-block6 hash:ip timeout 600 family inet6 -exist
	ipset create antizapret-watch6 hash:ip,port timeout 600 family inet6 -exist
	ip6tables -w -I INPUT 2 -i $DEFAULT_INTERFACE -m set --match-set antizapret-allow6 src -j ACCEPT
	ip6tables -w -I INPUT 3 -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -m set ! --match-set antizapret-watch6 src,dst -m hashlimit --hashlimit-above 15/minute --hashlimit-burst 300 --hashlimit-mode srcip --hashlimit-srcmask 64 --hashlimit-name antizapret-scan6 --hashlimit-htable-expire 600000 -j SET --add-set antizapret-block6 src --exist
	ip6tables -w -I INPUT 4 -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -m hashlimit --hashlimit-above 100000/hour --hashlimit-burst 100000 --hashlimit-mode srcip --hashlimit-name antizapret-ddos6 --hashlimit-htable-expire 600000 -j SET --add-set antizapret-block6 src --exist
	ip6tables -w -I INPUT 5 -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -m set --match-set antizapret-block6 src -j DROP
	ip6tables -w -I INPUT 6 -i $DEFAULT_INTERFACE -m conntrack --ctstate NEW -j SET --add-set antizapret-watch6 src,dst --exist
fi
# Flood protection (апстрим 20-26.11): лимит новых соединений на самих WARP-интерфейсах, DNS отдельно tcp/udp;
# connlimit 1000 на клиента убран как у апстрима (из-за него зависал WARP)
# Лимит на Proton/WARP действует и там, где FLOOD_PROTECTION в setup нет. Запас 1000, а не 1 как у апстрима:
# с запасом 1 из 50 одновременных соединений отбрасывается 48 (замер 30.12)
if [[ "$FLOOD_PROTECTION" != 'n' ]]; then
	for wif in $DNS_WARP_INTERFACE $ANTIZAPRET_WARP_INTERFACE $VPN_WARP_INTERFACE; do
		iptables -w -I FORWARD 2 -o $wif -m conntrack --ctstate NEW -m hashlimit --hashlimit-name $wif-new --hashlimit-above 1000/sec --hashlimit-burst 1000 --hashlimit-htable-expire 1000 -j DROP
	done
fi
if [[ "$FLOOD_PROTECTION" == 'y' ]]; then
	iptables -w -I FORWARD 2 -s $IP.28.0.0/15 -m conntrack --ctstate NEW -m hashlimit --hashlimit-name antizapret-new --hashlimit-mode srcip --hashlimit-above 100/sec --hashlimit-burst 1000 --hashlimit-htable-expire 10000 -j DROP
	iptables -w -I INPUT 2 -s $IP.28.0.0/15 -p tcp -m tcp --dport 53 --tcp-flags PSH PSH -m hashlimit --hashlimit-name antizapret-dns-tcp --hashlimit-mode srcip --hashlimit-above 100/sec --hashlimit-burst 1000 --hashlimit-htable-expire 10000 -j DROP
	iptables -w -I INPUT 2 -s $IP.28.0.0/15 -p udp -m udp --dport 53 -m hashlimit --hashlimit-name antizapret-dns-udp --hashlimit-mode srcip --hashlimit-above 100/sec --hashlimit-burst 1000 --hashlimit-htable-expire 10000 -j DROP
fi
if [[ "$SCAN_PROTECTION" == 'y' ]]; then
	iptables -w -I INPUT 2 -i $DEFAULT_INTERFACE -p icmp --icmp-type echo-request -j DROP
	iptables -w -I OUTPUT 2 -o $DEFAULT_INTERFACE -p tcp --tcp-flags RST RST -j DROP
	iptables -w -I OUTPUT 3 -o $DEFAULT_INTERFACE -p icmp --icmp-type port-unreachable -j DROP
	ip6tables -w -I INPUT 2 -i $DEFAULT_INTERFACE -p icmpv6 --icmpv6-type echo-request -j DROP
	ip6tables -w -I OUTPUT 2 -o $DEFAULT_INTERFACE -p tcp --tcp-flags RST RST -j DROP
	ip6tables -w -I OUTPUT 3 -o $DEFAULT_INTERFACE -p icmpv6 --icmpv6-type port-unreachable -j DROP
fi
{
	echo 'create antizapret-deny hash:net -exist'
	echo 'flush antizapret-deny'
	if [[ -f result/deny-ips.txt ]]; then
		while read -r cidr; do
			echo "add antizapret-deny $cidr -exist"
		done < result/deny-ips.txt
	fi
} | ipset restore
iptables -w -I INPUT 2 -i $DEFAULT_INTERFACE -m set --match-set antizapret-deny src -j DROP

# mangle
# MSS = меньшее из двух (TCPMSS только уменьшает):
# - потолок MTU-40, где MTU измерен в setup.sh пробингом пути (ping -M do к 1.1.1.1), - на случай
#   узкого пути между клиентом и сервером, о котором ядро не знает;
# - --clamp-mss-to-pmtu, как у апстрима: MTU интерфейса, куда реально уходит пакет. Это WARP/Proton
#   (1280-1324), AWG 2/3 с MTU 1280 и т.п. Без него сегменты под 1420 не лезли в эти туннели и
#   держались на ICMP "Fragmentation needed", которые через WARP теряются - скорость падала до килобит.
VPN_MSS=$(( ${MTU:-1420} - 40 ))
# правило добавляется только если его ещё нет: раньше каждый запуск дописывал копию без проверки
iptables -w -t mangle -C FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss "$VPN_MSS" 2>/dev/null || iptables -w -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss "$VPN_MSS"
iptables -w -t mangle -C OUTPUT ! -o lo -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss "$VPN_MSS" 2>/dev/null || iptables -w -t mangle -A OUTPUT ! -o lo -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss "$VPN_MSS"
iptables -w -t mangle -C FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || iptables -w -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
iptables -w -t mangle -C OUTPUT ! -o lo -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || iptables -w -t mangle -A OUTPUT ! -o lo -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
# Обратное направление через WARP: SYN-ACK от сайта приходит из warp-* и уходит клиенту в туннель
# 1420, clamp-mss-to-pmtu урезает его только до 1380, и клиент шлёт в WARP (1280-1324) слишком
# большие сегменты. Если ICMP "Fragmentation needed" до клиента не доходит, отправка с устройства
# падает до килобит. Урезаем MSS ответов из WARP под его MTU.
WARP_MSS=$(( ${WARP_MTU:-1280} - 40 ))
iptables -w -t mangle -C FORWARD -i warp+ -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss "$WARP_MSS" 2>/dev/null || iptables -w -t mangle -A FORWARD -i warp+ -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss "$WARP_MSS"

# Ротация apt/unattended-upgrade перезапускает systemd-networkd, он стирает «чужие» ip rule (oif proton lookup 51820 из PostUp wg-quick и др.) -
# выход через Proton по IPv6 пропадает до перезапуска туннеля . Не даём networkd трогать чужие правила и маршруты.
if [[ ! -f /etc/systemd/networkd.conf.d/10-foreign-rules.conf ]]; then
	mkdir -p /etc/systemd/networkd.conf.d
	printf '[Network]
ManageForeignRoutingPolicyRules=no
ManageForeignRoutes=no
' > /etc/systemd/networkd.conf.d/10-foreign-rules.conf
fi
# QUIC_REJECT_14_11: IPv4-клиенты туннелей (AWG 3.0 10.9.0.0/24, split 10.29.0.0/16): UDP 443 (QUIC) проксировать нечем, а тихий DROP
# заставляет браузер и Gemini ждать тайм-аут QUIC. REJECT icmp-port-unreachable - мгновенный возврат на TCP.
for src in 10.9.0.0/24 $IP.29.0.0/16; do
	iptables -w -C FORWARD -s $src -p udp --dport 443 -j REJECT --reject-with icmp-port-unreachable 2>/dev/null || iptables -w -I FORWARD 2 -s $src -p udp --dport 443 -j REJECT --reject-with icmp-port-unreachable
done
# MSS 1240 для IPv4-клиентов туннелей (AWG с MTU 1280, Proton/WARP 1280): SYN клиента (-s) и SYN-ACK к клиенту (-d), в том числе
# для TCP, терминируемого локально (xray-az: OUTPUT), который в FORWARD не попадает
for net in 10.9.0.0/16 $IP.28.0.0/15 $IP.29.0.0/16; do
	iptables -w -t mangle -C FORWARD -s $net -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240 2>/dev/null || iptables -w -t mangle -A FORWARD -s $net -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240
	iptables -w -t mangle -C FORWARD -d $net -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240 2>/dev/null || iptables -w -t mangle -A FORWARD -d $net -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240
	iptables -w -t mangle -C OUTPUT -d $net -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240 2>/dev/null || iptables -w -t mangle -A OUTPUT -d $net -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240
done

# Очередь fq (net.core.default_qdisc=fq) пропускает не больше flow_limit=100 пакетов на поток.
# Туннель WireGuard/AmneziaWG на модуле ядра - один поток UDP на клиента без притормаживания
# сокетом, как у amneziawg-go: пачка больше 100 пакетов обрезается (FQ_FLOW_LIMIT), скорость
# скачет и падает. Поднимаем лимит на внешних интерфейсах (на mq - в каждой очереди).
raise_fq_flow_limit() {
	local dev="$1" parent
	[[ -n "$dev" ]] && ip link show dev "$dev" &>/dev/null || return 0
	if tc qdisc show dev "$dev" | grep -q '^qdisc mq '; then
		for parent in $(tc qdisc show dev "$dev" | grep '^qdisc fq ' | grep -oP 'parent \K\S+'); do
			tc qdisc replace dev "$dev" parent "$parent" fq flow_limit 10000 limit 20000 2>/dev/null || true
		done
	elif tc qdisc show dev "$dev" | grep -q '^qdisc fq .* root '; then
		tc qdisc replace dev "$dev" root fq flow_limit 10000 limit 20000 2>/dev/null || true
	fi
}
for dev in $(printf '%s\n' "$DEFAULT_INTERFACE" "$ANTIZAPRET_OUT_INTERFACE" "$VPN_OUT_INTERFACE" | sort -u); do
	raise_fq_flow_limit "$dev"
done
ip6tables -w -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
ip6tables -w -t mangle -A OUTPUT ! -o lo -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
# MSS 1220 для IPv6-клиентов туннелей (MTU 1280 минус 40 байт IPv6 и 20 TCP): 1240 тут уже превышает MTU. SYN клиента (-s), SYN-ACK к клиенту (-d), локальный TCP (xray-az, OUTPUT)
for net6 in fd28::/15 fd29::/16; do
	ip6tables -w -t mangle -C FORWARD -s $net6 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1220 2>/dev/null || ip6tables -w -t mangle -A FORWARD -s $net6 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1220
	ip6tables -w -t mangle -C FORWARD -d $net6 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1220 2>/dev/null || ip6tables -w -t mangle -A FORWARD -d $net6 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1220
	ip6tables -w -t mangle -C OUTPUT -d $net6 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1220 2>/dev/null || ip6tables -w -t mangle -A OUTPUT -d $net6 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1220
done

# Disable TCP Timestamps (как у апстрима с 26.10: виновник зависаний соединений через WARP)
iptables -w -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPOPTSTRIP --strip-options timestamp
ip6tables -w -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPOPTSTRIP --strip-options timestamp

# raw
iptables -w -t raw -A PREROUTING -i lo -j NOTRACK
iptables -w -t raw -A OUTPUT -o lo -j NOTRACK
ip6tables -w -t raw -A PREROUTING -i lo -j NOTRACK
ip6tables -w -t raw -A OUTPUT -o lo -j NOTRACK

# nat
if [[ "$OPENVPN_BACKUP_TCP" == 'y' ]]; then
	iptables -w -t nat -A PREROUTING -i $DEFAULT_INTERFACE -p tcp --dport 80 -j REDIRECT --to-ports 50080
	iptables -w -t nat -A PREROUTING -i $DEFAULT_INTERFACE -p tcp --dport 443 -j REDIRECT --to-ports 50443
	iptables -w -t nat -A PREROUTING -i $DEFAULT_INTERFACE -p tcp --dport 504 -j REDIRECT --to-ports 50443
	iptables -w -t nat -A PREROUTING -i $DEFAULT_INTERFACE -p tcp --dport 508 -j REDIRECT --to-ports 50080
fi
if [[ "$OPENVPN_BACKUP_UDP" == 'y' ]]; then
	iptables -w -t nat -A PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 80 -j REDIRECT --to-ports 50080
	iptables -w -t nat -A PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 443 -j REDIRECT --to-ports 50443
	iptables -w -t nat -A PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 504 -j REDIRECT --to-ports 50443
	iptables -w -t nat -A PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 508 -j REDIRECT --to-ports 50080
fi
if [[ "$WIREGUARD_BACKUP" == 'y' ]]; then
	iptables -w -t nat -A PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 540 -j REDIRECT --to-ports 51443
	iptables -w -t nat -A PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 580 -j REDIRECT --to-ports 51080
	iptables -w -t nat -A PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 544 -j REDIRECT --to-ports 53443
	iptables -w -t nat -A PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 584 -j REDIRECT --to-ports 53080
fi
iptables -w -t nat -A PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 52080 -j REDIRECT --to-ports 51080
iptables -w -t nat -A PREROUTING -i $DEFAULT_INTERFACE -p udp --dport 52443 -j REDIRECT --to-ports 51443
iptables -w -t nat -A PREROUTING -s $IP.29.0.0/16 -p udp --dport 53 -j DNAT --to-destination 127.1.1.1
iptables -w -t nat -A PREROUTING -s $IP.29.0.0/16 -p tcp --dport 53 -j DNAT --to-destination 127.1.1.1
if [[ "$VPN_DNS" == '1' ]]; then
	iptables -w -t nat -A PREROUTING -s $IP.28.0.0/16 -p udp --dport 53 -j DNAT --to-destination 127.2.2.2
	iptables -w -t nat -A PREROUTING -s $IP.28.0.0/16 -p tcp --dport 53 -j DNAT --to-destination 127.2.2.2
fi
# Block DoT/DoQ (порт 853, как у апстрима с 26.10): клиент не уходит от DNS туннеля в зашифрованный чужой DNS
if [[ "$VPN_DNS" == '1' ]]; then
	iptables -w -t raw -A PREROUTING -s $IP.28.0.0/15 -p tcp --dport 853 -j DROP
	iptables -w -t raw -A PREROUTING -s $IP.28.0.0/15 -p udp --dport 853 -j DROP
else
	iptables -w -t raw -A PREROUTING -s $IP.29.0.0/16 -p tcp --dport 853 -j DROP
	iptables -w -t raw -A PREROUTING -s $IP.29.0.0/16 -p udp --dport 853 -j DROP
fi
# Учёт DNS-запросов клиентов к чужим DNS (1.1.1.1, 8.8.8.8 и т.п.), а не к DNS туннеля: правила без
# цели, только счётчики для панели (Warp Geo -> DNS). mangle идёт раньше DNAT выше, поэтому видит
# исходный адрес назначения. Так видны устройства и роутеры, которые резолвят не через DNS туннеля
for DNS_PROTO in udp tcp; do
	iptables -w -t mangle -A PREROUTING -s $IP.29.0.0/16 ! -d $IP.28.0.0/15 -p $DNS_PROTO --dport 53 -m comment --comment az-dns-foreign
	iptables -w -t mangle -A PREROUTING -s $IP.28.0.0/16 ! -d $IP.28.0.0/15 -p $DNS_PROTO --dport 53 -m comment --comment az-dns-foreign
done
if [[ "$RESTRICT_FORWARD" == 'y' ]]; then
	iptables -w -t nat -A PREROUTING -s $IP.29.0.0/16 ! -d $FAKE_IP.0.0/15 -j CONNMARK --set-mark 0x1
fi
# Подмена фиктивных адресов на настоящие и метка WARP (апстрим 02.11, nft): карта mapping и набор warp
# наполняет proxy.py; они переживают перезапуск antizapret, хуки пересоздаются в up.sh/down.sh
# остатки прежних iptables-цепочек (до перехода на nft): сначала снимаем старые переходы, иначе цепочка со старыми адресами продолжала бы подменять
while iptables -w -t nat -D PREROUTING -s $IP.28.0.0/15 -d $FAKE_IP.0.0/15 -j ANTIZAPRET-MAPPING 2>/dev/null; do :; done
while iptables -w -t mangle -D PREROUTING -s $IP.28.0.0/15 -d $FAKE_IP.0.0/15 -j ANTIZAPRET-WARP 2>/dev/null; do :; done
iptables -w -t nat -F ANTIZAPRET-MAPPING 2>/dev/null && iptables -w -t nat -X ANTIZAPRET-MAPPING 2>/dev/null
iptables -w -t mangle -F ANTIZAPRET-WARP 2>/dev/null && iptables -w -t mangle -X ANTIZAPRET-WARP 2>/dev/null
nft add table ip antizapret
nft list map ip antizapret mapping &>/dev/null || nft add map ip antizapret mapping '{ type ipv4_addr : ipv4_addr ; size 131072 ; }'
nft list set ip antizapret warp &>/dev/null || nft add set ip antizapret warp '{ type ipv4_addr ; size 131072 ; }'
nft add chain ip antizapret mapping_hook '{ type nat hook prerouting priority -50 ; policy accept ; }'
nft add rule ip antizapret mapping_hook ip saddr $IP.28.0.0/15 ip daddr $FAKE_IP.0.0/15 dnat to ip daddr map @mapping
nft add chain ip antizapret warp_hook '{ type filter hook prerouting priority -150 ; policy accept ; }'
nft add rule ip antizapret warp_hook ip saddr $IP.28.0.0/15 ip daddr $FAKE_IP.0.0/15 ip daddr @warp meta mark set 0x2
# config/include-direct-hosts.txt: реальные IPv4 этих доменов (их кладёт proxy.py) выходят с нативного IP узла, мимо Proton/WARP.
# Метка 0x1f41 ставится ПОСЛЕ DNAT (priority 10) и перекрывает метку egress-guard 0x1f40; правило 800 отправляет её в main
nft list set ip antizapret direct &>/dev/null || nft add set ip antizapret direct '{ type ipv4_addr ; flags timeout ; size 65536 ; }'
nft add chain ip antizapret direct_hook '{ type filter hook prerouting priority 10 ; policy accept ; }'
nft add rule ip antizapret direct_hook ip daddr @direct meta mark set 0x1f41
ip rule add fwmark 0x1f41 lookup main priority 800 2>/dev/null || true
# При ANTIZAPRET_WARP=1/2 NAT ниже ставится только на туннель, без этого правила прямой выход уходил с адресом клиента
iptables -w -t nat -A POSTROUTING -s $IP.29.0.0/16 -m mark --mark 0x1f41 -o $DEFAULT_INTERFACE -j MASQUERADE
# Fake-IPv6 (IPV6_MODE=c, только split-слои): карта mapping6 и DNAT fake->real, как mapping_hook у IPv4
if [[ "$ENABLE_IPV6" == 'y' && "$IPV6_MODE" == 'c' ]]; then
	nft add table ip6 antizapret
	nft list map ip6 antizapret mapping6 &>/dev/null || nft add map ip6 antizapret mapping6 '{ type ipv6_addr : ipv6_addr ; size 131072 ; }'
	nft flush chain ip6 antizapret mapping_hook 2>/dev/null || true
	nft delete chain ip6 antizapret mapping_hook 2>/dev/null || true
	nft add chain ip6 antizapret mapping_hook '{ type nat hook prerouting priority -50 ; policy accept ; }'
	nft add rule ip6 antizapret mapping_hook ip6 saddr { fd29:7::/32, fd29:8::/64, fd29:9::/64, fd29:10::/64, fd29:11::/64 } ip6 daddr fd00:30::/64 dnat to ip6 daddr map @mapping6
	nft list set ip6 antizapret warp6 &>/dev/null || nft add set ip6 antizapret warp6 '{ type ipv6_addr ; size 131072 ; }'
	nft flush chain ip6 antizapret warp6_hook 2>/dev/null || true
	nft delete chain ip6 antizapret warp6_hook 2>/dev/null || true
	if [[ "$IPV6_WARP_BYLIST" == 'y' ]]; then
		nft add chain ip6 antizapret warp6_hook '{ type filter hook prerouting priority -150 ; policy accept ; }'
		nft add rule ip6 antizapret warp6_hook ip6 saddr fd29::/16 ip6 daddr @warp6 meta mark set 0x2
		ip6tables -w -I FORWARD 2 -s fd29::/16 -m mark --mark 0x2 ! -o warp-antizapret -j DROP
	fi
fi

# IPv6: NAT66 клиентских ULA-подсетей, изоляция и ограничения по образцу IPv4 (fd28::/16 - Full-слои, fd29::/16 - split)
if [[ "$IPV6_MODE" != 'a' ]]; then
	if [[ "$IPV6_OUT_INTERFACE_FULL" == "$IPV6_OUT_INTERFACE" ]]; then
		ip6tables -w -t nat -A POSTROUTING -s fd28::/15 -o $IPV6_OUT_INTERFACE -j MASQUERADE
	else
		ip6tables -w -t nat -A POSTROUTING -s fd29::/16 -o $IPV6_OUT_INTERFACE -j MASQUERADE
		[[ -n "$IPV6_UNLISTED_IF" && "$IPV6_UNLISTED_IF" != "$IPV6_OUT_INTERFACE" ]] && ip6tables -w -t nat -A POSTROUTING -s fd29::/16 -o $IPV6_UNLISTED_IF -j MASQUERADE
		ip6tables -w -t nat -A POSTROUTING -s fd28::/16 -o $IPV6_OUT_INTERFACE_FULL -j MASQUERADE
	fi
	# DNS split-клиентов - только IPv4-адрес сервера внутри туннеля; DNS/DoT по IPv6 мимо туннеля отклоняем,
	# клиент мгновенно возвращается на IPv4-DNS
	for dport in 53 853; do
		ip6tables -w -I FORWARD 2 -s fd29::/16 -p udp --dport $dport -j REJECT --reject-with icmp6-port-unreachable
		ip6tables -w -I FORWARD 2 -s fd29::/16 -p tcp --dport $dport -j REJECT --reject-with tcp-reset
	done
	{
		echo 'create antizapret-forward6 hash:net family inet6 -exist'
		echo 'flush antizapret-forward6'
		if [[ -f result/route-ips6.txt ]]; then
			while read -r cidr6; do
				echo "add antizapret-forward6 $cidr6 -exist"
			done < result/route-ips6.txt
		fi
	} | ipset restore
	if [[ "$RESTRICT_FORWARD" == 'y' ]]; then
		ip6tables -w -t mangle -A PREROUTING -s fd29::/16 ! -d fd00:30::/64 -j CONNMARK --set-mark 0x1
		ip6tables -w -I FORWARD 2 -s fd29::/16 -m connmark --mark 0x1 -m set ! --match-set antizapret-forward6 dst -j DROP
	fi
	if [[ "$CLIENT_ISOLATION" == 'y' ]]; then
		ip6tables -w -I FORWARD 2 -s fd28::/15 -d fd28::/15 -j DROP
		ip6tables -w -I INPUT 2 -s fd28::/15 -p tcp ! --dport 53 -j DROP
		ip6tables -w -I INPUT 3 -s fd28::/15 -p udp ! --dport 53 -j DROP
	fi
fi
if [[ "$ANTIZAPRET_WARP" == '3' || "$ANTIZAPRET_WARP" == '4' ]]; then
	if [[ -z "$ANTIZAPRET_WARP_IP" ]]; then
		iptables -w -t nat -A POSTROUTING -s $IP.29.0.0/16 -m mark --mark 0x2 -o $ANTIZAPRET_WARP_INTERFACE -j MASQUERADE
	else
		iptables -w -t nat -A POSTROUTING -s $IP.29.0.0/16 -m mark --mark 0x2 -o $ANTIZAPRET_WARP_INTERFACE -j SNAT --to-source $ANTIZAPRET_WARP_IP
	fi
fi
if [[ "$VPN_WARP" == '3' ]]; then
	if [[ -z "$VPN_WARP_IP" ]]; then
		iptables -w -t nat -A POSTROUTING -s $IP.28.0.0/16 -m mark --mark 0x2 -o $VPN_WARP_INTERFACE -j MASQUERADE
	else
		iptables -w -t nat -A POSTROUTING -s $IP.28.0.0/16 -m mark --mark 0x2 -o $VPN_WARP_INTERFACE -j SNAT --to-source $VPN_WARP_IP
	fi
fi
if [[ "$ANTIZAPRET_OUT_INTERFACE" == "$VPN_OUT_INTERFACE" && "$ANTIZAPRET_OUT_IP" == "$VPN_OUT_IP" ]]; then
	if [[ -z "$ANTIZAPRET_OUT_IP" ]]; then
		iptables -w -t nat -A POSTROUTING -s $IP.28.0.0/15 -o $ANTIZAPRET_OUT_INTERFACE -j MASQUERADE
	else
		iptables -w -t nat -A POSTROUTING -s $IP.28.0.0/15 -o $ANTIZAPRET_OUT_INTERFACE -j SNAT --to-source $ANTIZAPRET_OUT_IP
	fi
elif [[ "$ANTIZAPRET_WARP" == '3' || "$ANTIZAPRET_WARP" == '4' ]]; then
	if [[ -z "$ANTIZAPRET_OUT_IP" ]]; then
		iptables -w -t nat -A POSTROUTING -s $IP.29.0.0/16 -m mark ! --mark 0x2 -o $ANTIZAPRET_OUT_INTERFACE -j MASQUERADE
	else
		iptables -w -t nat -A POSTROUTING -s $IP.29.0.0/16 -m mark ! --mark 0x2 -o $ANTIZAPRET_OUT_INTERFACE -j SNAT --to-source $ANTIZAPRET_OUT_IP
	fi
	if [[ -z "$VPN_OUT_IP" ]]; then
		iptables -w -t nat -A POSTROUTING -s $IP.28.0.0/16 -o $VPN_OUT_INTERFACE -j MASQUERADE
	else
		iptables -w -t nat -A POSTROUTING -s $IP.28.0.0/16 -o $VPN_OUT_INTERFACE -j SNAT --to-source $VPN_OUT_IP
	fi
else
	if [[ -z "$ANTIZAPRET_OUT_IP" ]]; then
		iptables -w -t nat -A POSTROUTING -s $IP.29.0.0/16 -o $ANTIZAPRET_OUT_INTERFACE -j MASQUERADE
	else
		iptables -w -t nat -A POSTROUTING -s $IP.29.0.0/16 -o $ANTIZAPRET_OUT_INTERFACE -j SNAT --to-source $ANTIZAPRET_OUT_IP
	fi
	if [[ -z "$VPN_OUT_IP" ]]; then
		iptables -w -t nat -A POSTROUTING -s $IP.28.0.0/16 -o $VPN_OUT_INTERFACE -j MASQUERADE
	else
		iptables -w -t nat -A POSTROUTING -s $IP.28.0.0/16 -o $VPN_OUT_INTERFACE -j SNAT --to-source $VPN_OUT_IP
	fi
fi

# Network tuning
TXQUEUELEN="${TXQUEUELEN:-10000}"
CPU_MASK=$(printf '%x' $(( (1 << $(nproc)) - 1 )))
MTU="${MTU:-1420}"
for dev_path in /sys/class/net/*; do
	dev="${dev_path##*/}"
	[[ "$dev" == "lo" || "$dev" == *docker* ]] && continue
	if [[ -e "/sys/class/net/$dev/device" ]]; then
		ip link set "$dev" txqueuelen "$TXQUEUELEN"
		echo "$CPU_MASK" | tee /sys/class/net/$dev/queues/rx-*/rps_cpus >/dev/null
	else
		if [[ $(cat /sys/class/net/$dev/mtu) -gt $MTU ]]; then
			ip link set "$dev" mtu "$MTU"
		fi
	fi
done

count="$(echo 'cache.clear()' | socat - /run/knot-resolver/control/1 | grep -oE '[0-9]+' || echo 0)"
echo "AntiZapret DNS cache cleared: $count entries"
count="$(echo 'cache.clear()' | socat - /run/knot-resolver/control/2 | grep -oE '[0-9]+' || echo 0)"
echo "VPN DNS cache cleared: $count entries"
count="$(echo 'cache.clear()' | socat - /run/knot-resolver/control/3 | grep -oE '[0-9]+' || echo 0)"
echo "Proxy DNS cache cleared: $count entries"

# AWG 3.1: правила 10.9.x пересобираются после каждого запуска антизапрета, если интерфейс awg1 поднят
# (адрес и режим WARP берутся из setup, который только что прочитан)
# setup.sh кладёт awg3-скрипты в /usr/local/sbin только при установке; при обновлении файлов в
# /root/antizapret/awg3 копия в sbin оставалась старой и без nft-правил awg3-split/awg3-full (11.11)
for _awg3_script in awg3-rules.sh awg3-up.sh; do
	if [[ -f /root/antizapret/awg3/$_awg3_script ]] && ! cmp -s /root/antizapret/awg3/$_awg3_script /usr/local/sbin/$_awg3_script; then
		install -m 755 /root/antizapret/awg3/$_awg3_script /usr/local/sbin/$_awg3_script || true
	fi
done
if [[ -x /usr/local/sbin/awg3-rules.sh ]] && systemctl is-active --quiet awg3@awg1; then
	/usr/local/sbin/awg3-rules.sh up || true
fi

./custom-up.sh "$@" || true

exit 0
