#!/bin/bash
# Собирает warp.rpz под текущий режим ANTIZAPRET_WARP из готовых result/*.
# В режиме 3 через WARP идут все домены антизапрета (вся proxy.rpz) плюс список WARP,
# в остальных режимах - только список WARP. Вызывается из parse.sh и up.sh: смена режима
# в setup применяется перезапуском, без полного doall.sh.
set -e
export LC_ALL=C
shopt -s nullglob

cd /root/antizapret
source setup

[[ -f result/include-warp-hosts.txt && -f result/exclude-warp-hosts.txt ]] || exit 0

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT

if [[ "$ANTIZAPRET_WARP" == '3' ]]; then
	[[ -f result/proxy.rpz ]] || exit 0
	cp result/proxy.rpz "$tmp"
else
	echo -e '$TTL 10800\n@ SOA . . (1 1 1 1 10800)' > "$tmp"
fi
sed 's/^\.$//; s/.*/*.& CNAME ./' result/include-warp-hosts.txt >> "$tmp"
# Исключённый домен, который есть в списке WARP, просто убираем из warp.rpz: дальше его ловит proxy.rpz и он остаётся
# в AntiZapret (rpz-passthru увёл бы его мимо AntiZapret). passthru нужен только остальным, например поддоменам под "*."
sed 's/.*/*.& CNAME ./' result/exclude-warp-hosts.txt | { grep -F -x -f - "$tmp" || true; } | sed 's/^\*\.//; s/ CNAME \.$//' > "$tmp.both"
if [[ -s "$tmp.both" ]]; then
	sed 's/$/ CNAME ./; p; s/^/*./' "$tmp.both" > "$tmp.x"
	grep -v -F -x -f "$tmp.x" "$tmp" > "$tmp.f" || true
	mv -f "$tmp.f" "$tmp"
	rm -f "$tmp.x"
fi
{ grep -v -F -x -f "$tmp.both" result/exclude-warp-hosts.txt || true; } | sed 's/^\.$//; s/.*/*.& CNAME rpz-passthru./' >> "$tmp"
rm -f "$tmp.both"
# домены из include-direct-hosts идут с нативного IP узла: убираем их из warp.rpz (в режиме 3 туда копируется вся proxy.rpz).
# rpz-passthru здесь нельзя: kresd применяет warp.rpz первым, PASS обошёл бы и proxy.rpz (домен ушёл бы мимо AntiZapret)
if [[ -s result/include-direct-hosts.txt ]]; then
	sed 's/$/ CNAME ./; p; s/^/*./' result/include-direct-hosts.txt > "$tmp.direct"
	grep -v -F -x -f "$tmp.direct" "$tmp" > "$tmp.f" || true
	mv -f "$tmp.f" "$tmp"
	rm -f "$tmp.direct"
fi
sed 's/\r//g; /^;/d; /^$/d' config/*warp-rpz.txt >> "$tmp"
# прежняя kresd.conf не применяет строку *.домен к самому домену (см. parse.sh)
grep -qs '^local function rpz(' /etc/knot-resolver/kresd.conf || sed -i '/^\*\.[^ ]/{p; s/^\*\.//}' "$tmp"
cp "$tmp" result/warp.rpz
chmod 644 result/warp.rpz

if diff -q result/warp.rpz /etc/knot-resolver/warp.rpz &>/dev/null; then
	exit 0
fi

touch /etc/knot-resolver/warp.rpz
changed="$(diff /etc/knot-resolver/warp.rpz result/warp.rpz | grep -E '^[<>]' | sed -E 's/^[<>] //; s/^\*\.//; s/[[:space:]]+CNAME.*//' | grep -vE '^\$TTL|^@|^;' | sort -u)" || true
cp -f result/warp.rpz /etc/knot-resolver/warp.rpz.tmp
mv -f /etc/knot-resolver/warp.rpz.tmp /etc/knot-resolver/warp.rpz
echo "warp.rpz updated for ANTIZAPRET_WARP=$ANTIZAPRET_WARP ($(wc -l < result/warp.rpz) lines)"

# Закэшированные ответы помнят прежний маршрут: без очистки смена доходит до клиентов
# только по истечении TTL. Мало доменов - чистим точечно, смена режима 3 - весь кэш.
sock=/run/knot-resolver/control/1
[[ -S "$sock" && -n "$changed" ]] || exit 0
sleep 5
if (( $(wc -l <<< "$changed") > 2000 )); then
	echo 'cache.clear()' | socat - "$sock" &>/dev/null || true
else
	while read -r name; do
		if [[ -n "$name" ]]; then
			echo "cache.clear('$name', true)" | socat - "$sock" &>/dev/null || true
		fi
	done <<< "$changed"
fi
exit 0
