#!/bin/bash
# Проверка после doall.sh: у каждого включённого протокола есть интерфейс, маршрут и NAT для выхода AntiZapret
# (Proton/WARP), прямого выхода (include-direct-hosts) и полного VPN, правила не задвоены.
# Ничего не меняет и службы не трогает. Код 1, если есть замечания. Журнал: /var/log/antizapret-check.log
export LC_ALL=C
cd /root/antizapret || exit 1
# shellcheck disable=SC1091
source setup
LOG=/var/log/antizapret-check.log
N=0 BAD=0
say() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }
check() { # описание, команда...
	local what="$1"; shift
	N=$((N + 1))
	"$@" || { BAD=$((BAD + 1)); say "ВНИМАНИЕ: $what"; }
}

[[ "$ALTERNATIVE_CLIENT_IP" == 'y' ]] && IP="${CLIENT_IP:-172}" || IP=10
EXT="${DEFAULT_INTERFACE:-$(ip route get 1.2.3.4 2>/dev/null | grep -oP 'dev \K\S+')}"
OUT="${ANTIZAPRET_OUT_INTERFACE:-$EXT}" FULL="${VPN_OUT_INTERFACE:-$EXT}" MARK=''
[[ "$ANTIZAPRET_WARP" == [2-4] ]] && OUT=warp-antizapret
[[ "$ANTIZAPRET_WARP" == [34] ]] && MARK='mark 0x2'
[[ "$VPN_WARP" == '2' ]] && FULL=warp-vpn
NAT="$(iptables -w -t nat -S 2>/dev/null)"
DIRECT=''
[[ "$OUT" == warp-* && -s result/include-direct-hosts.txt ]] && DIRECT=y

link() { ip link show "$1" &>/dev/null; }
route() { # интерфейс клиента, адрес клиента, ожидаемый выход, метка
	# shellcheck disable=SC2086
	[[ "$(ip route get 1.1.1.1 from "$2" iif "$1" $4 2>/dev/null | grep -oP 'dev \K\S+' | head -1)" == "$3" ]]
}
nat() { # подсеть, выход, метка (пусто - правило без метки)
	local r
	# без WARP у обоих VPN общее правило на $IP.28.0.0/15
	r="$(grep -F -e "-s $1 " -e "-s $IP.28.0.0/15 " <<< "$NAT" | grep -F -- "-o $2 " | grep -E 'MASQUERADE|SNAT')"
	[[ -n "$r" ]] || return 1
	if [[ -n "$3" ]]; then grep -qE -- "--mark $3(/| )" <<< "$r" || grep -qv -- '--mark' <<< "$r"; else grep -qv -- '--mark' <<< "$r"; fi
}
nodup() { [[ -z "$(iptables -w -t "$1" -S "$2" 2>/dev/null | sort | uniq -d)" ]]; }

# служба:интерфейс:адрес клиента:подсеть NAT
for p in \
	"wg-quick@antizapret:antizapret:$IP.29.8.200:$IP.29.0.0/16" \
	"amneziawg@antizapret2:antizapret2:$IP.29.9.200:$IP.29.0.0/16" \
	"openvpn-server@antizapret-udp:antizapret-udp:$IP.29.0.200:$IP.29.0.0/16" \
	"openvpn-server@antizapret-tcp:antizapret-tcp:$IP.29.4.200:$IP.29.0.0/16" \
	"awg3@awg1:awg1:10.9.0.200:10.9.0.0/24"; do
	IFS=: read -r unit dev src net <<< "$p"
	systemctl is-enabled --quiet "$unit" 2>/dev/null || continue
	check "$dev: нет интерфейса" link "$dev"
	link "$dev" || continue
	check "$dev: AntiZapret выходит не через $OUT" route "$dev" "$src" "$OUT" "$MARK"
	check "$dev: нет NAT $net на $OUT" nat "$net" "$OUT" ''
	if [[ -n "$DIRECT" ]]; then
		check "$dev: прямой выход идёт не через $EXT" route "$dev" "$src" "$EXT" 'mark 0x1f41'
		check "$dev: нет NAT прямого выхода $net на $EXT" nat "$net" "$EXT" 0x1f41
	fi
done
check "полный VPN: нет NAT $IP.28.0.0/16 на $FULL" nat "$IP.28.0.0/16" "$FULL" ''
systemctl is-enabled --quiet awg3@awg1 2>/dev/null && check "полный VPN AWG3: нет NAT 10.9.1.0/24 на $FULL" nat 10.9.1.0/24 "$FULL" ''
for c in 'filter INPUT' 'filter FORWARD' 'nat PREROUTING' 'nat POSTROUTING'; do
	check "задвоены правила $c" nodup "${c% *}" "${c#* }"
done

if (( BAD )); then say "ИТОГ: замечаний $BAD из $N проверок"; else say "ИТОГ: OK, $N проверок"; fi
[[ "$(wc -l < "$LOG")" -gt 1000 ]] && { tail -n 500 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"; }
exit $(( BAD > 0 ))
