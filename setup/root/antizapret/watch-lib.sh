#!/bin/bash
# Общее для relay-watch.sh и node-watch.sh: антидребезг и сообщения в Telegram через управляющий сервер
# (REKEY_URL/REKEY_TOKEN из /etc/proton-pick.conf, на узле без Proton - из /etc/az-watch.conf).
# Проверка логики без сети: watch-lib.sh selftest
export LC_ALL=C.UTF-8
umask 077

alert() {
	curl -sf -m 10 -o /dev/null -X POST -H "X-Rekey-Token: $REKEY_TOKEN" -H 'Content-Type: application/json' -d "{\"alert\":\"$1\"}" "$REKEY_URL"
}
# Тревога после NEED плохих замеров подряд, повтор не чаще REPEAT секунд, восстановление после 2 хороших
step() { # имя, 1 - плохо / 0 - хорошо, текст тревоги, текст восстановления
	local bad=0 good=0 last=0 open=0 now=${NOW:-$(date +%s)}
	[[ -f "$ST/$1" ]] && read -r bad good last open < "$ST/$1"
	if (( $2 )); then
		bad=$((bad + 1)) good=0
		# время пишем только после доставки, иначе недошедшая тревога молчала бы весь срок повтора
		(( bad >= ${NEED:-2} && now - last >= ${REPEAT:-3600} )) && alert "$3" && last=$now open=1
	else
		good=$((good + 1)) bad=0
		(( open && good >= 2 )) && alert "$4" && open=0
	fi
	echo "$bad $good $last $open" > "$ST/$1"
}
load_alert_conf() {
	# shellcheck disable=SC1091
	[[ -f /etc/proton-pick.conf ]] && source /etc/proton-pick.conf
	# shellcheck disable=SC1091
	[[ -f /etc/az-watch.conf ]] && source /etc/az-watch.conf
	[[ -n "$REKEY_URL" && -n "$REKEY_TOKEN" ]] || { echo 'нет REKEY_URL/REKEY_TOKEN, сообщать некуда'; exit 1; }
}

if [[ "${BASH_SOURCE[0]}" == "$0" && "$1" == selftest ]]; then
	ST=$(mktemp -d) OUT=''; trap 'rm -rf "$ST"' EXIT
	alert() { [[ -z "$FAIL" ]] && OUT+="$NOW:$1 "; }
	t=0; for b in 0 1 0 1 1 1 0 0 1 1; do t=$((t + 300)); NOW=$((10000 + t)) step x $b bad ok; done # одиночный сбой, тревога, норма, повторный сбой в тот же час
	NOW=16000 step x 1 bad ok; NOW=20000 FAIL=1 step x 1 bad ok; NOW=20300 step x 1 bad ok          # час прошёл; не доставлено; повтор
	[[ "$OUT" == '11500:bad 12400:ok 16000:bad 20300:bad ' ]] && echo 'selftest OK' || { echo "selftest FAIL: $OUT"; exit 1; }
fi
