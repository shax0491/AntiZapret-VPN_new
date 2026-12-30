#!/bin/bash
# Потери на пути через реле: временный клиент AWG3 в отдельном netns подключается к awg1 этого узла через реле
# и пингует узел внутри туннеля. Обычный ping не годится: ICMP снаружи режет SCAN_PROTECTION, чистый WG через ru3 режут по пути.
# Настройки: /etc/relay-watch.conf (RELAYS="имя:адрес:порт ..."), вне каталога antizapret, поэтому переживают setup.sh --update.
cd /root/antizapret || exit 1
# shellcheck source=watch-lib.sh
source ./watch-lib.sh
CONF=${CONF:-/etc/relay-watch.conf} ST=${ST:-/var/lib/relay-watch} LOG=${LOG:-/var/log/relay-watch.log}
LOSS_MAX=20 NS=relaywatch IF=rwatch0 CIP=10.9.0.250 GW=10.9.0.1

# shellcheck disable=SC1090
source "$CONF" || exit 1
[[ -n "$RELAYS" ]] || { echo "нет RELAYS в $CONF"; exit 1; }
load_alert_conf
exec 9> /run/relay-watch.lock; flock -n 9 || exit 0
# узел перезапускается: это не потери на реле
systemctl is-active --quiet antizapret awg3@awg1 || { echo 'antizapret или awg1 не активен, пропуск'; exit 0; }
PROFILE=$(ls /root/antizapret/client/amneziawg3/antizapret/*.conf 2>/dev/null | head -1)
[[ -n "$PROFILE" ]] || { echo 'нет профиля AWG3'; exit 1; }
awg show awg1 allowed-ips | grep -qF "$CIP/32" && { echo "$CIP занят"; exit 1; }
mkdir -p "$ST"; T=$(mktemp -d /dev/shm/rw.XXXXXX); PUB=''
fin() { ip netns del $NS 2>/dev/null; ip link del $IF 2>/dev/null; [[ -n "$PUB" ]] && awg set awg1 peer "$PUB" remove; rm -rf "$T"; }
trap fin EXIT; trap 'exit 1' TERM INT
ip netns del $NS 2>/dev/null
ip netns add $NS || exit 1
awg genkey > "$T/k"; PUB=$(awg pubkey < "$T/k")
RC=0
for r in $RELAYS; do
	IFS=: read -r name host port <<< "$r"
	# новый peer на каждый замер: иначе узел помнил бы путь через прошлое реле
	awg set awg1 peer "$PUB" remove; awg set awg1 peer "$PUB" allowed-ips $CIP/32
	grep -vE '^(Address|MTU|DNS|PresharedKey|PrivateKey|Endpoint|AllowedIPs|#)' "$PROFILE" | tr -d '\r' |
		awk -v k="$(cat "$T/k")" -v e="$host:$port" '{print} /^\[Interface\]/{print "PrivateKey = "k} /^\[Peer\]/{print "Endpoint = "e"\nAllowedIPs = 0.0.0.0/0"}' > "$T/c"
	if ip link add $IF type amneziawg && awg setconf $IF "$T/c" && ip link set $IF netns $NS &&
		ip -n $NS addr add $CIP/32 dev $IF && ip -n $NS link set $IF mtu 1280 up && ip -n $NS route add default dev $IF; then
		for _ in 1 2 3; do ip netns exec $NS ping -q -c 1 -W 3 $GW > /dev/null && break; done # рукопожатие
		loss=$(ip netns exec $NS ping -q -c 50 -i 0.2 -W 2 $GW | grep -oP '[0-9]+(?=(\.[0-9]+)?% packet loss)')
		echo "$(date '+%F %T') $name потери=${loss:-100}%" | tee -a "$LOG"
		loss=${loss:-100}
		step "$name" $((loss >= LOSS_MAX)) relay "реле $name, канал AWG3" "потери $loss% (порог $LOSS_MAX%)" "потери $loss% (порог $LOSS_MAX%)"
	else
		echo "$name: не удалось поднять проверочный туннель"; RC=1
	fi
	ip -n $NS link del $IF 2>/dev/null; ip link del $IF 2>/dev/null
done
(( $(wc -l < "$LOG") > 6000 )) && tail -n 4000 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
exit $RC
