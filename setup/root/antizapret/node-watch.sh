#!/bin/bash
# Состояние узла раз в минуту: место на диске, сроки сертификатов, ответы kresd. Сообщения и антидребезг - watch-lib.sh.
# Пороги DISK_MAX и CERT_DAYS - в настройках панели или в /etc/az-watch.conf
cd "$(dirname "$(readlink -f "$0")")" || exit 1
# shellcheck source=watch-lib.sh
source ./watch-lib.sh
ST=${ST:-/var/lib/node-watch}
load_alert_conf
DISK_MAX=${DISK_MAX:-85} CERT_DAYS=${CERT_DAYS:-14}
mkdir -p "$ST"

use=$(df --output=pcent / | tr -dc '0-9')
LEVEL=warn REPEAT=86400 step disk $((use > DISK_MAX)) disk "корневой раздел" "занято $use% (порог $DISK_MAX%)" "занято $use% (порог $DISK_MAX%)"

for c in ${CERTS:-/etc/letsencrypt/live/*/cert.pem}; do
	[[ -f "$c" ]] || continue
	name=$(basename "$(dirname "$c")")
	end=$(openssl x509 -enddate -noout -in "$c" 2>/dev/null | cut -d= -f2)
	days=$(( ($(date -d "${end:-1970-01-01}" +%s) - $(date +%s)) / 86400 ))
	LEVEL=warn REPEAT=86400 step "cert-$name" $((days < CERT_DAYS)) cert "сертификат $name" "осталось $days дн. (порог $CERT_DAYS дн.)" "осталось $days дн."
done

# doall.sh перезапускает kresd, загрузка списков занимает до минуты: тревога только с третьей неудачи подряд
for i in ${KRESD:-1 2 3}; do
	systemctl is-enabled --quiet "kresd@$i" 2>/dev/null || continue
	state=$(systemctl is-active "kresd@$i")
	[[ "$state" == active && -n "$(dig +short +time=3 +tries=2 ya.ru "@127.$i.$i.$i" 2>/dev/null | grep -E '^[0-9]')" ]]
	NEED=3 step "kresd$i" $? service "kresd@$i (DNS)" "не отвечает 3 проверки подряд, служба: $state" "отвечает"
done
exit 0
