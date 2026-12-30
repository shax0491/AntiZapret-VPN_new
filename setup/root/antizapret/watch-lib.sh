#!/bin/bash
# Общее для relay-watch.sh, node-watch.sh и proton-watch.sh: антидребезг и отправка событий.
# Событие - строка JSON в $AZ_EVENTS: её забирает агент панели AdminPanelAZ и шлёт в Telegram своим ботом
# (получатели, переключатели и пороги - в настройках панели, пороги приходят файлом /etc/az-watch-panel.conf).
# Панели нет - событие уходит текстом на REKEY_URL из /etc/proton-pick.conf или /etc/az-watch.conf, если он задан.
# Проверка логики без сети: watch-lib.sh selftest
export LC_ALL=C.UTF-8
umask 077
AZ_EVENTS=${AZ_EVENTS:-/var/lib/az-alerts/events.jsonl} PANEL_CONF=/etc/az-watch-panel.conf

alert() { # уровень (crit, warn, ok), вид (relay, disk, cert, service, tunnel), что, значение
	local what=${3//[\"\\]/} value=${4//[\"\\]/} id
	id=$(date +%s%N)
	printf '{"id":%s,"t":%s,"kind":"%s","level":"%s","what":"%s","value":"%s"}\n' "$id" "${id:0:10}" "$2" "$1" "$what" "$value" >> "$AZ_EVENTS" || return 1
	(( $(wc -l < "$AZ_EVENTS") > 500 )) && tail -n 200 "$AZ_EVENTS" > "$AZ_EVENTS.tmp" && mv "$AZ_EVENTS.tmp" "$AZ_EVENTS"
	[[ -f "$PANEL_CONF" || -z "$REKEY_URL" || -z "$REKEY_TOKEN" ]] && return 0
	curl -sf -m 10 -o /dev/null -X POST -H "X-Rekey-Token: $REKEY_TOKEN" -H 'Content-Type: application/json' -d "{\"alert\":\"$what: $value\"}" "$REKEY_URL"
}
# Тревога после NEED плохих замеров подряд, повтор не чаще REPEAT секунд, восстановление после 2 хороших
step() { # имя, 1 - плохо / 0 - хорошо, вид, что, значение при тревоге, значение в норме; LEVEL - уровень тревоги
	local bad=0 good=0 last=0 open=0 now=${NOW:-$(date +%s)}
	[[ -f "$ST/$1" ]] && read -r bad good last open < "$ST/$1"
	if (( $2 )); then
		bad=$((bad + 1)) good=0
		# время пишем только после доставки, иначе недошедшая тревога молчала бы весь срок повтора
		(( bad >= ${NEED:-2} && now - last >= ${REPEAT:-3600} )) && alert "${LEVEL:-crit}" "$3" "$4" "$5" && last=$now open=1
	else
		good=$((good + 1)) bad=0
		(( open && good >= 2 )) && alert ok "$3" "$4" "$6" && open=0
	fi
	echo "$bad $good $last $open" > "$ST/$1"
}
load_alert_conf() {
	# shellcheck disable=SC1091
	[[ -f /etc/proton-pick.conf ]] && source /etc/proton-pick.conf
	# shellcheck disable=SC1091
	[[ -f /etc/az-watch.conf ]] && source /etc/az-watch.conf
	# shellcheck disable=SC1090
	[[ -f "$PANEL_CONF" ]] && source "$PANEL_CONF"
	mkdir -p "${AZ_EVENTS%/*}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" && "$1" == selftest ]]; then
	ST=$(mktemp -d) OUT=''; trap 'rm -rf "$ST"' EXIT
	AZ_EVENTS=$ST/events PANEL_CONF=$ST/panel; touch "$PANEL_CONF"
	alert crit relay 'реле "x"' '34% (порог 20%)'
	python3 -c 'import json,sys; e=json.loads(open(sys.argv[1]).read()); assert e["what"]=="реле x" and e["id"]//10**9==e["t"], e' "$AZ_EVENTS" || exit 1
	alert() { [[ -z "$FAIL" ]] && OUT+="$NOW:$1 "; }
	t=0; for b in 0 1 0 1 1 1 0 0 1 1; do t=$((t + 300)); NOW=$((10000 + t)) step x $b relay x bad good; done # одиночный сбой, тревога, норма, повторный сбой в тот же час
	NOW=16000 step x 1 relay x bad good; NOW=20000 FAIL=1 step x 1 relay x bad good; NOW=20300 step x 1 relay x bad good          # час прошёл; не доставлено; повтор
	[[ "$OUT" == '11500:crit 12400:ok 16000:crit 20300:crit ' ]] && echo 'selftest OK' || { echo "selftest FAIL: $OUT"; exit 1; }
fi
