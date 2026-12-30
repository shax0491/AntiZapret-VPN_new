#!/bin/bash
set -e
export LC_ALL=C
umask 022 # списки читает kresd (пользователь knot-resolver): при umask 077 он не запустится
shopt -s nullglob

###
sed -i '/sndbuf\|rcvbuf/d' /etc/openvpn/server/*.conf
###

# Обработка ошибок
handle_error() {
	echo "$(lsb_release -ds) $(uname -r) $(date --iso-8601=seconds)"
	echo -e "\e[1;31mError at line $2: $3 (exit code $1)\e[0m"
	exit 1
}
trap 'handle_error $? $LINENO "$BASH_COMMAND"' ERR

if [[ -n "$1" && "$1" != 'ip' && "$1" != 'ips' && "$1" != 'host' && "$1" != 'hosts' && "$1" != 'noclear' && "$1" != 'noclean' ]]; then
	echo "Ignored invalid parameter: $1"
	set --
fi

echo 'Parse AntiZapret VPN files:'

cd /root/antizapret
rm -rf temp
mkdir -p temp result
source setup
[[ -r /etc/knot-resolver/ipv6-mode ]] && IPV6_MODE="$(cat /etc/knot-resolver/ipv6-mode)" # эффективный режим (при сбое выхода up.sh ставит a)

# --- Точечная очистка кэша по изменившимся доменам ---
# Работает ВСЕГДА, включая noclear/noclean (ночной автозапуск), в отличие
# от полного cache.clear(), который под noclear/noclean намеренно пропускается.
# ВАЖНО: на первой установке control-сокет kresd ещё не существует (служба
# запускается позже), поэтому функция сразу выходит - чистить ещё нечего.
# Также есть лимит max_purge: если изменилось слишком много доменов разом
# (например при первом включении adblock), точечная чистка пропускается -
# в этом случае проще положиться на естественное истечение TTL/полный clear.
purge_changed_names() {
	local old="$1" new="$2" sock="$3" label="$4"
	local max_purge=2000
	local n

	[[ -S "$sock" ]] || return 0
	[[ -f "$old" ]] || touch "$old"
	[[ -f "$new" ]] || return 0

	local changed count=0
	changed="$(diff "$old" "$new" 2>/dev/null | grep -E '^[<>]' | sed -E 's/^[<>] //; s/^\*\.//; s/[[:space:]]+CNAME.*//' | grep -vE '^\$TTL|^@|^;' | sort -u)" || true

	if [[ -z "$changed" ]]; then
		return 0
	fi

	n="$(wc -l <<< "$changed")"
	if (( n > max_purge )); then
		echo "$label: too many changed domains ($n), skipping targeted purge"
		return 0
	fi

	while read -r name; do
		[[ -z "$name" ]] && continue
		echo "cache.clear('$name', true)" | socat - "$sock" &>/dev/null || true
		count=$((count + 1))
	done <<< "$changed"
	echo "$label: targeted cache purge for $count changed domain(s)"
	return 0
}

###
mv -f config/rpz.txt config/deny.txt 2>/dev/null || true
mv -f config/rpz2.txt config/deny2.txt 2>/dev/null || true
mv -f config/deny.txt config/deny-rpz.txt 2>/dev/null || true
mv -f config/deny2.txt config/deny2-rpz.txt 2>/dev/null || true
mv -f config/warp.txt config/warp-rpz.txt 2>/dev/null || true
mv -f config/proxy.txt config/proxy-rpz.txt 2>/dev/null || true

if [[ -f "config/include-hosts.txt" ]] && ! grep -qF 'добавление всех доменов' config/include-hosts.txt; then
	sed -i '/^#   xn--80aswg\.xn--p1ai/a\#   .                      - добавление всех доменов (исключения задаются в config/exclude-hosts.txt)' config/include-hosts.txt
fi

if [[ -f "config/include-warp-hosts.txt" ]] && ! grep -qF 'добавление всех доменов' config/include-warp-hosts.txt; then
	sed -i '/^#   xn--80aswg\.xn--p1ai/a\#   .                      - добавление всех доменов (исключения задаются в config/exclude-warp-hosts.txt)' config/include-warp-hosts.txt
fi

if [[ ! -f "config/include-warp-hosts.txt" ]]; then
	echo '# Добавление доменов для маршрутизации исходящего трафика через WARP
#
# Формат записи: example.com
#
# Строки начинающиеся с # это комментарии и они не обрабатываются
#' > config/include-warp-hosts.txt
fi

if [[ ! -f "config/exclude-warp-hosts.txt" ]]; then
	echo '# Исключение доменов из маршрутизации исходящего трафика через WARP
#
# Формат записи: example.com
#
# Строки начинающиеся с # это комментарии и они не обрабатываются
#' > config/exclude-warp-hosts.txt
fi

if [[ ! -f "config/include-direct-hosts.txt" ]]; then
	echo '# Добавление доменов, которые должны выходить в интернет с нативного IP узла (мимо Proton и WARP)
# Нужно сервисам, которые блокируют выходные адреса Proton/WARP (например, часть сайтов за Cloudflare)
# Домены из этого списка автоматически маршрутизируются через AntiZapret VPN, отдельно добавлять в include-hosts.txt не нужно
# Работает только для IPv4: AAAA-записи этих доменов клиентам не отдаются
#
# Формат записи: example.com
# Где:
#   example.com - доменное имя в кодировке ASCII или Punycode
#
# Примеры записи:
#   subdomain.example.com  - добавление домена третьего уровня subdomain.example.com и всех его поддоменов
#   example.com            - добавление домена второго уровня example.com и всех его поддоменов
#   com                    - добавление домена верхнего уровня com и всех его поддоменов
#   xn--80aswg.xn--p1ai    - добавление домена второго уровня сайт.рф и всех его поддоменов (кодировка Punycode)
#
# Строки начинающиеся с # это комментарии и они не обрабатываются
#' > config/include-direct-hosts.txt
fi

if [[ ! -f "config/warp-rpz.txt" ]]; then
	echo '; Настройка RPZ для маршрутизации через WARP
;' > config/warp-rpz.txt
fi

if [[ ! -f "config/proxy-rpz.txt" ]]; then
	echo '; Настройка RPZ для маршрутизации через AntiZapret VPN
;' > config/proxy-rpz.txt
fi
###

for file in config/*.txt; do
	sed -i -e '$a\' "$file"
done

if [[ -z "$1" || "$1" == 'ip' || "$1" == 'ips' || "$1" == 'noclear' || "$1" == 'noclean' ]]; then
	echo 'IPs...'

	sed -E 's/[\r[:space:]]+//g; /^[[:punct:]]/d; /^$/d' config/*exclude-ips.txt | sort -u > temp/exclude-ips.txt
	sed -E 's/[\r[:space:]]+//g; /^[[:punct:]]/d; /^$/d' download/*ips.txt config/*include-ips.txt | sort -u > temp/include-ips.txt

	comm -13 temp/exclude-ips.txt temp/include-ips.txt > temp/route-ips.txt

	awk -F'[/.]' 'NF==5 && $1>=0 && $1<=255 && $2>=0 && $2<=255 && $3>=0 && $3<=255 && $4>=0 && $4<=255 && $5>=1 && $5<=32 {print}' temp/route-ips.txt > result/route-ips.txt

	echo "$(wc -l < result/route-ips.txt) - route-ips.txt"

	# IPv6: include-ips6 минус exclude-ips6 (агрегация, проверка формата); в маршруты и AllowedIPs
	# попадает только при ENABLE_IPV6=y и IPV6_MODE=c
	python3 ip6list.py result/route-ips6.txt --include download/*ips6.txt config/*include-ips6.txt --exclude config/*exclude-ips6.txt

	sed -E 's/[\r[:space:]]+//g; /^[[:punct:]]/d; /^$/d' config/*drop-ips.txt | sort -u \
	| awk -F'[/.]' 'NF==5 && $1>=0 && $1<=255 && $2>=0 && $2<=255 && $3>=0 && $3<=255 && $4>=0 && $4<=255 && $5>=1 && $5<=32 {print}' > result/drop-ips.txt

	echo "$(wc -l < result/drop-ips.txt) - drop-ips.txt"

	{
		echo 'create antizapret-drop hash:net -exist'
		echo 'flush antizapret-drop'
		while read -r cidr; do
			echo "add antizapret-drop $cidr -exist"
		done < result/drop-ips.txt
	} | ipset restore

	sed -E 's/[\r[:space:]]+//g; /^[[:punct:]]/d; /^$/d' config/*deny-ips.txt | sort -u \
	| awk -F'[/.]' 'NF==5 && $1>=0 && $1<=255 && $2>=0 && $2<=255 && $3>=0 && $3<=255 && $4>=0 && $4<=255 && $5>=1 && $5<=32 {print}' > result/deny-ips.txt

	echo "$(wc -l < result/deny-ips.txt) - deny-ips.txt"

	{
		echo 'create antizapret-deny hash:net -exist'
		echo 'flush antizapret-deny'
		while read -r cidr; do
			echo "add antizapret-deny $cidr -exist"
		done < result/deny-ips.txt
	} | ipset restore

	[[ "$ALTERNATIVE_CLIENT_IP" == 'y' ]] && IP="${CLIENT_IP:-172}" || IP=10
	[[ "$ALTERNATIVE_FAKE_IP" == 'y' ]] && FAKE_IP="${FAKE_IP:-198.18}" || FAKE_IP="$IP.30"

	echo "push \"route $FAKE_IP.0.0 255.254.0.0\"" > result/DEFAULT
	echo -e "route 0.0.0.0 128.0.0.0 net_gateway\nroute 128.0.0.0 128.0.0.0 net_gateway\nroute $IP.29.0.1 255.255.255.255\nroute $IP.29.16.1 255.255.255.255\nroute $FAKE_IP.0.0 255.254.0.0" > result/tp-link-openvpn-routes.txt
	echo -e "route ADD DNS_IP_1 MASK 255.255.255.255 $IP.29.8.1\nroute ADD DNS_IP_2 MASK 255.255.255.255 $IP.29.8.1\nroute ADD $FAKE_IP.0.0 MASK 255.254.0.0 $IP.29.8.1" > result/keenetic-wireguard-routes.txt
	echo "/ip route add dst-address=$FAKE_IP.0.0/15 gateway=$IP.29.8.1 distance=1 comment=\"antizapret-wireguard\"" > result/mikrotik-wireguard-routes.txt
	# AmneziaWG 2.0 - отдельный шлюз (antizapret2, .9.1), т.к. WireGuard/AmneziaWG 1.5 (antizapret, .8.1)
	# и AmneziaWG 2.0 (antizapret2, .9.1) - разные интерфейсы с разными адресами на сервере, роутер
	# должен слать эти маршруты именно на шлюз своего протокола, иначе они уйдут не в тот туннель
	echo -e "route ADD DNS_IP_1 MASK 255.255.255.255 $IP.29.9.1\nroute ADD DNS_IP_2 MASK 255.255.255.255 $IP.29.9.1\nroute ADD $FAKE_IP.0.0 MASK 255.254.0.0 $IP.29.9.1" > result/keenetic-amneziawg2-routes.txt
	echo "/ip route add dst-address=$FAKE_IP.0.0/15 gateway=$IP.29.9.1 distance=1 comment=\"antizapret-amneziawg2\"" > result/mikrotik-amneziawg2-routes.txt
	# AmneziaWG 3.0 - интерфейс awg1, антизапрет-подсеть 10.9.0.0/24, шлюз сервера 10.9.0.1
	echo -e "route ADD DNS_IP_1 MASK 255.255.255.255 10.9.0.1
route ADD DNS_IP_2 MASK 255.255.255.255 10.9.0.1
route ADD $FAKE_IP.0.0 MASK 255.254.0.0 10.9.0.1" > result/keenetic-amneziawg3-routes.txt
	echo "/ip route add dst-address=$FAKE_IP.0.0/15 gateway=10.9.0.1 distance=1 comment=\"antizapret-amneziawg3\"" > result/mikrotik-amneziawg3-routes.txt
	while read -r cidr; do
		NET="$(echo "$cidr" | awk -F '/' '{print $1}')"
		MASK="$(sipcalc -- "$cidr" | awk '/Network mask/ {print $4; exit;}')"
		echo "push \"route $NET $MASK\"" >> result/DEFAULT
		echo "route $NET $MASK" >> result/tp-link-openvpn-routes.txt
		echo "route ADD $NET MASK $MASK $IP.29.8.1" >> result/keenetic-wireguard-routes.txt
		echo "/ip route add dst-address=$cidr gateway=$IP.29.8.1 distance=1 comment=\"antizapret-wireguard\"" >> result/mikrotik-wireguard-routes.txt
		echo "route ADD $NET MASK $MASK $IP.29.9.1" >> result/keenetic-amneziawg2-routes.txt
		echo "/ip route add dst-address=$cidr gateway=$IP.29.9.1 distance=1 comment=\"antizapret-amneziawg2\"" >> result/mikrotik-amneziawg2-routes.txt
		echo "route ADD $NET MASK $MASK 10.9.0.1" >> result/keenetic-amneziawg3-routes.txt
		echo "/ip route add dst-address=$cidr gateway=10.9.0.1 distance=1 comment=\"antizapret-amneziawg3\"" >> result/mikrotik-amneziawg3-routes.txt
	done < result/route-ips.txt

	# Split-слои в режиме c: IPv6-подсети из списков.
	# Клиентам без IPv6 в профиле (ipv4) эти маршруты не выдаются: client.sh подставляет их только в dual-профили
	IPS6=''
	if [[ "$ENABLE_IPV6" == 'y' && "$IPV6_MODE" == 'c' ]]; then
		# OPENVPN_IPV6=n в setup: OpenVPN-клиентам IPv6-маршруты не выдаются (клиент OpenVPN на Keenetic их не использует), AWG/WireGuard не затронуты
		while read -r cidr6; do
			[[ "${OPENVPN_IPV6:-y}" != 'n' ]] && echo "push \"route-ipv6 $cidr6\"" >> result/DEFAULT
			IPS6+=", $cidr6"
		done < result/route-ips6.txt
	fi
	echo -n "$IPS6" > result/ips6

	# Готовые IPv6-маршруты для роутеров (Keenetic CLI / MikroTik): подсети из include-ips6 минус exclude-ips6,
	# шлюз слоя: WireGuard/AmneziaWG 1.5 - fd29:8::1, AmneziaWG 2 - fd29:9::1, AmneziaWG 3 - fd29:7::1 (работают при IPV6_MODE=c и профиле dual)
	for layer in 'wireguard fd29:8::1' 'amneziawg2 fd29:9::1' 'amneziawg3 fd29:7::1'; do
		read -r lname lgw <<< "$layer"
		# CLI Keenetic (веб-консоль http://192.168.1.1/a): флаг auto + сохранение конфигурации в конце
		{ sed "s|.*|ipv6 route & $lgw auto|" result/route-ips6.txt; echo "system configuration save"; } > "result/keenetic-$lname-routes6.txt"
	done
	sed 's|.*|/ipv6 route add dst-address=& gateway=fd29:8::1 distance=1 comment="antizapret-wireguard-ipv6"|' result/route-ips6.txt > result/mikrotik-wireguard-routes6.txt

	mkdir -p /etc/openvpn/server/ccd
	if [[ -f result/DEFAULT ]] && ! diff -q result/DEFAULT /etc/openvpn/server/ccd/DEFAULT; then
		cp -f result/DEFAULT /etc/openvpn/server/ccd/DEFAULT
	fi
	# dual-клиенты OpenVPN: ccd-dual/<CN> = строка ifconfig-push (10.29.3.x, kresd отдаёт им AAAA); ccd/<CN> = DEFAULT + эта строка
	for f in /etc/openvpn/server/ccd-dual/*; do
		[[ -f "$f" ]] && cat /etc/openvpn/server/ccd/DEFAULT "$f" > "/etc/openvpn/server/ccd/${f##*/}"
	done

	echo -n ", $FAKE_IP.0.0/15" > result/ips
	awk '{printf ", %s", $0}' result/route-ips.txt >> result/ips
	# TP-Link (штатный WireGuard-клиент): та же строка AllowedIPs, что в клиентских конфигах WireGuard
	echo "AllowedIPs = $IP.29.8.0/24$(cat result/ips)" > result/tp-link-wireguard-allowedips.txt

	if [[ -f result/ips ]] && ! diff -q result/ips /etc/wireguard/ips; then
		cp -f result/ips /etc/wireguard/ips
	fi

	if [[ -f result/ips6 ]] && ! diff -q result/ips6 /etc/wireguard/ips6 2>/dev/null; then
		cp -f result/ips6 /etc/wireguard/ips6
	fi

	# Обрабатываем конфигурационные файлы
	sed -E 's/[\r[:space:]]+//g; /^[[:punct:]]/d; /^$/d' config/*forward-ips.txt temp/route-ips.txt | sort -u \
	| awk -F'[/.]' 'NF==5 && $1>=0 && $1<=255 && $2>=0 && $2<=255 && $3>=0 && $3<=255 && $4>=0 && $4<=255 && $5>=1 && $5<=32 {print}' > result/forward-ips.txt

	# Выводим результат
	echo "$(wc -l < result/forward-ips.txt) - forward-ips.txt"

	# Обновляем ipset antizapret-forward
	{
		echo 'create antizapret-forward hash:net -exist'
		echo 'flush antizapret-forward'
		while read -r cidr; do
			echo "add antizapret-forward $cidr -exist"
		done < result/forward-ips.txt
	} | ipset restore

	if [[ "$ATTACK_PROTECTION" == 'y' ]]; then
		sed -E 's/[\r[:space:]]+//g; /^[[:punct:]]/d; /^$/d' config/*allow-ips.txt | sort -u \
		| awk -F'[/.]' 'NF==5 && $1>=0 && $1<=255 && $2>=0 && $2<=255 && $3>=0 && $3<=255 && $4>=0 && $4<=255 && $5>=1 && $5<=32 {print}' > result/allow-ips.txt

		echo "$(wc -l < result/allow-ips.txt) - allow-ips.txt"

		{
			echo 'create antizapret-allow hash:net -exist'
			echo 'flush antizapret-allow'
			while read -r cidr; do
				echo "add antizapret-allow $cidr -exist"
			done < result/allow-ips.txt
		} | ipset restore

		sed -E 's/[\r[:space:]]+//g; /^[[:punct:]]/d; /^$/d' config/allow-ips6.txt 2>/dev/null | sort -u \
		| awk -F/ 'NF==2 && $1 ~ /:/ && $2>=1 && $2<=128 {print}' > result/allow-ips6.txt
		echo "$(wc -l < result/allow-ips6.txt) - allow-ips6.txt"
		{
			echo 'create antizapret-allow6 hash:net family inet6 -exist'
			echo 'flush antizapret-allow6'
			while read -r cidr; do
				echo "add antizapret-allow6 $cidr -exist"
			done < result/allow-ips6.txt
		} | ipset restore
	fi
fi

if [[ -z "$1" || "$1" == 'host' || "$1" == 'hosts' || "$1" == 'noclear' || "$1" == 'noclean' ]]; then
	echo 'Hosts...'

	sed -E 's/[\r[:space:]]+//g; /^[[:punct:]]/d; /^$/d; s/[]_~:/?#\[@!$&'\''()*+,;=].*//; s/.*/\L&/' download/*include-adblock-hosts.txt config/*include-adblock-hosts.txt > temp/include-adblock-hosts.txt
	sed -E 's/[\r[:space:]]+//g; /^[[:punct:]]/d; /^$/d; s/[]_~:/?#\[@!$&'\''()*+,;=].*//; s/.*/\L&/' download/*exclude-adblock-hosts.txt config/*exclude-adblock-hosts.txt > temp/exclude-adblock-hosts.txt

	[[ -n "$(compgen -G 'download/*adguard.txt')" ]] && \
	sed -n '/\*/!s/^||\([^ ]*\)\^.*$/\1/p' download/*adguard.txt | sed -E 's/.*/\L&/; /^[0-9.]+$/d' >> temp/include-adblock-hosts.txt

	[[ -n "$(compgen -G 'download/*adguard.txt')" ]] && \
	sed -n '/\*/!s/^@@||\([^ ]*\)\^.*$/\1/p' download/*adguard.txt | sed -E 's/.*/\L&/; /^[0-9.]+$/d' >> temp/exclude-adblock-hosts.txt

	sort -u temp/include-adblock-hosts.txt > result/include-adblock-hosts.txt
	sort -u temp/exclude-adblock-hosts.txt > result/exclude-adblock-hosts.txt

	echo "$(wc -l < result/include-adblock-hosts.txt) - include-adblock-hosts.txt"
	echo "$(wc -l < result/exclude-adblock-hosts.txt) - exclude-adblock-hosts.txt"

	# В .rpz домен записан одной строкой *.домен: kresd.conf (функция rpz) применяет её и к самому домену
	# Прежняя kresd.conf (doall.sh её не обновляет) так не умеет: для неё возвращаем вторую строку, без маски
	pairs_for_old_kresd() {
		grep -qs '^local function rpz(' /etc/knot-resolver/kresd.conf || sed -i '/^\*\.[^ ]/{p; s/^\*\.//}' "$1"
	}
	echo -e '$TTL 10800\n@ SOA . . (1 1 1 1 10800)' > temp/deny.rpz
	echo -e '$TTL 10800\n@ SOA . . (1 1 1 1 10800)' > temp/deny2.rpz

	if [[ "$ANTIZAPRET_ADBLOCK" == 'y' ]]; then
		sed 's/.*/*.& CNAME ./' result/include-adblock-hosts.txt >> temp/deny.rpz
		sed 's/.*/*.& CNAME rpz-passthru./' result/exclude-adblock-hosts.txt >> temp/deny.rpz
	fi
	sed 's/\r//g; /^;/d; /^$/d' download/*deny-rpz.txt config/*deny-rpz.txt >> temp/deny.rpz
	# upstream deny-rpz зануляет cloudflare.com и www.cloudflare.com: сайт и API Cloudflare недоступны клиентам
	sed -i '/^cloudflare\.com CNAME \.$/d; /^www\.cloudflare\.com CNAME \.$/d' temp/deny.rpz
	pairs_for_old_kresd temp/deny.rpz
	cp temp/deny.rpz result/deny.rpz

	if [[ "$VPN_ADBLOCK" == 'y' ]]; then
		sed 's/.*/*.& CNAME ./' result/include-adblock-hosts.txt >> temp/deny2.rpz
		sed 's/.*/*.& CNAME rpz-passthru./' result/exclude-adblock-hosts.txt >> temp/deny2.rpz
	fi
	sed 's/\r//g; /^;/d; /^$/d' download/*deny2-rpz.txt config/*deny2-rpz.txt >> temp/deny2.rpz
	pairs_for_old_kresd temp/deny2.rpz
	cp temp/deny2.rpz result/deny2.rpz

	if [[ -f result/deny.rpz ]] && ! diff -q result/deny.rpz /etc/knot-resolver/deny.rpz; then
		purge_changed_names /etc/knot-resolver/deny.rpz result/deny.rpz /run/knot-resolver/control/1 'deny.rpz'
		cp -f result/deny.rpz /etc/knot-resolver/deny.rpz.tmp
		mv -f /etc/knot-resolver/deny.rpz.tmp /etc/knot-resolver/deny.rpz
		sleep 5
	fi

	if [[ -f result/deny2.rpz ]] && ! diff -q result/deny2.rpz /etc/knot-resolver/deny2.rpz; then
		purge_changed_names /etc/knot-resolver/deny2.rpz result/deny2.rpz /run/knot-resolver/control/2 'deny2.rpz'
		cp -f result/deny2.rpz /etc/knot-resolver/deny2.rpz.tmp
		mv -f /etc/knot-resolver/deny2.rpz.tmp /etc/knot-resolver/deny2.rpz
		sleep 5
	fi

	# deny3.rpz для kresd@3 (Proxy DNS)
	echo -e '$TTL 86400\n@ SOA . . (1 1 1 1 86400)' > temp/deny3.rpz
	sed 's/\r//g; /^;/d; /^$/d' download/*deny3-rpz.txt config/*deny3-rpz.txt >> temp/deny3.rpz
	cp temp/deny3.rpz result/deny3.rpz
	if [[ -f result/deny3.rpz ]] && ! diff -q result/deny3.rpz /etc/knot-resolver/deny3.rpz; then
		cp -f result/deny3.rpz /etc/knot-resolver/deny3.rpz.tmp
		mv -f /etc/knot-resolver/deny3.rpz.tmp /etc/knot-resolver/deny3.rpz
		sleep 5
	fi

	sed -E 's/[\r[:space:]]+//g; /^\.$/!{/^[[:punct:]]/d;}; /^$/d; s/[]_~:/?#\[@!$&'\''()*+,;=].*//; s/.*/\L&/' download/*include-hosts.txt config/*include-hosts.txt config/include-direct-hosts.txt > temp/include-hosts.txt
	sed -E 's/[\r[:space:]]+//g; /^[[:punct:]]/d; /^$/d; s/[]_~:/?#\[@!$&'\''()*+,;=].*//; s/.*/\L&/' download/*exclude-hosts.txt config/*exclude-hosts.txt | sort -u > temp/exclude-hosts.txt
	# Добавляем доменные имена сервера в исключения
	[[ -n "$OPENVPN_HOST" ]] && echo "${OPENVPN_HOST,,}" >> temp/exclude-hosts.txt
	[[ -n "$WIREGUARD_HOST" ]] && echo "${WIREGUARD_HOST,,}" >> temp/exclude-hosts.txt
	sort -u temp/exclude-hosts.txt -o temp/exclude-hosts.txt
	sed -E 's/[\r[:space:]]+//g; /^[[:punct:]]/d; /^$/d; s/[]_~:/?#\[@!$&'\''()*+,;=].*//; s/.*/\L&/' download/*remove-hosts.txt config/*remove-hosts.txt | sort -u > temp/remove-hosts.txt
	sed -E 's/[\r[:space:]]+//g; /^\.$/!{/^[[:punct:]]/d;}; /^$/d; s/[]_~:/?#\[@!$&'\''()*+,;=].*//; s/.*/\L&/' download/*include-warp-hosts.txt config/*include-warp-hosts.txt | sort -u > result/include-warp-hosts.txt
	sed -E 's/[\r[:space:]]+//g; /^[[:punct:]]/d; /^$/d; s/[]_~:/?#\[@!$&'\''()*+,;=].*//; s/.*/\L&/' config/*exclude-warp-hosts.txt | sort -u > result/exclude-warp-hosts.txt
	sed -E 's/[\r[:space:]]+//g; /^[[:punct:]]/d; /^$/d; s/[]_~:/?#\[@!$&'\''()*+,;=].*//; s/.*/\L&/' config/include-direct-hosts.txt | sort -u > result/include-direct-hosts.txt
	chmod 644 result/include-direct-hosts.txt

	# ~3.3М строк из download/*domain.txt. Через idn идут только строки не из ASCII (кириллица): прогон всех строк
	# занимал на слабом узле две минуты. nice/ionice - чтобы не мешать остальной системе в момент старта antizapret.service
	hosts_filter() {
		nice -n 19 ionice -c3 sed -n 's/^[[:punct:]]\+//; s/[[:punct:]]\+$//; /\./{s/.*/\L&/; /^[а-яa-z0-9.-]\+$/p}' \
		| awk -F. '{for (i = 1; i <= NF; i++) if (length($i) > 63) next; print}'
	}
	if [[ -n "$(compgen -G 'download/*domain.txt')" ]]; then
		{ grep -hv '[^ -~]' download/*domain.txt || true; } | nice -n 19 ionice -c3 sort -u | hosts_filter >> temp/include-hosts.txt
		{ grep -h '[^ -~]' download/*domain.txt || true; } | hosts_filter | CHARSET=UTF-8 idn --no-tld >> temp/include-hosts.txt
	fi

	if [[ "$CLEAR_HOSTS" == 'y' ]]; then
		grep -Evi '[ck]a+[szc3]+[iley1]+n+[0-9o]|[vw][uy]+[l1]+[kc]a+n|[vw]a+[vw]+a+d+a|x-*bet|most-*bet|leon-*bet|rio-*bet|mel-*bet|ramen-*bet|marathon-*bet|max-*bet|bet-*win|gg-*bet|spin-*bet|banzai-*bet|1iks-*bet|x-*slot|sloto-*zal|max-*slot|bk-*leon|gold-*fishka|play-*fortuna|dragon-*money|poker-*dom|1-*win|crypto-*bos|free-*spin|fair-*spin|no-*deposit|igrovye|avtomaty|bookmaker|slottica|sykaaa|admiral-*x|x-*admiral|pin-*up|pari-*match|betting|partypoker|jackpot|bonus|azino[0-9-]|888-*starz|zooma[0-9-]|zenit-*bet|eldorado|slots|vodka[0-9-]|new-?retro|platinum|igrat|flagman|arkada|diplom|attestat|kupit|pra[vw]a|svidetelstv[ao]|armada|spra[vw]k[ai]|black-*sprut|zooma|^1[^0-9]{5}\.' temp/include-hosts.txt | sort -u > temp/include-hosts2.txt
	else
		sort -u temp/include-hosts.txt > temp/include-hosts2.txt
	fi

	comm -13 temp/remove-hosts.txt temp/include-hosts2.txt > temp/include-hosts3.txt
	comm -13 temp/remove-hosts.txt temp/exclude-hosts.txt > result/exclude-hosts.txt
	# Проверка связи Android идёт внутри туннеля: реальный IP вне AllowedIPs даёт плашку
	# «Без доступа к интернету». Домен под google.com/gstatic.com получает фейк-IP из 198.18/15.
	sed -i '/^connectivitycheck\.gstatic\.com$/d' result/exclude-hosts.txt

	if [[ "$ROUTE_ALL" == 'y' ]]; then
		sed -E '/\..*\./ s/^([0-9]*www[0-9]*|hd[0-9]*|[0-9]+)\.//' temp/include-hosts3.txt > temp/include-hosts4.txt
	else
		sed -E '/\..*\./ s/^([0-9]*www[0-9]*|hd[0-9]*|[0-9]+)\.//' temp/include-hosts3.txt result/exclude-hosts.txt > temp/include-hosts4.txt
	fi

	# --- Схлопывание избыточных поддоменов ---
	rev temp/include-hosts4.txt | LC_ALL=C sort | awk '
	BEGIN { last = "" }
	{
		if (last != "" && (index($0, last ".") == 1 || $0 == last)) {
			next
		}
		last = $0
		print $0
	}' | rev | LC_ALL=C sort -u > temp/include-hosts5.txt

	if [[ "$ROUTE_ALL" == 'y' ]]; then
		sed '1i.' temp/include-hosts5.txt > result/include-hosts.txt
	else
		comm -23 temp/include-hosts5.txt result/exclude-hosts.txt > result/include-hosts.txt
	fi

	echo "$(wc -l < result/include-hosts.txt) - include-hosts.txt"
	echo "$(wc -l < result/exclude-hosts.txt) - exclude-hosts.txt"
	echo "$(wc -l < result/include-warp-hosts.txt) - include-warp-hosts.txt"
	echo "$(wc -l < result/exclude-warp-hosts.txt) - exclude-warp-hosts.txt"

	echo -e '$TTL 10800\n@ SOA . . (1 1 1 1 10800)' > temp/proxy.rpz
	sed 's/^\.$//; s/.*/*.& CNAME ./' result/include-hosts.txt >> temp/proxy.rpz
	sed 's/^\.$//; s/.*/*.& CNAME rpz-passthru./' result/exclude-hosts.txt >> temp/proxy.rpz
	sed 's/\r//g; /^;/d; /^$/d' config/*proxy-rpz.txt >> temp/proxy.rpz
	pairs_for_old_kresd temp/proxy.rpz
	cp temp/proxy.rpz result/proxy.rpz
	# noaaaa.rpz: те же исключения, что passthru в proxy.rpz - kresd@1 по ним в режимах b/c отдаёт пустой AAAA
	printf '%s\n' '$TTL 10800' '@ SOA . . (1 1 1 1 10800)' > result/noaaaa.rpz
	sed 's/^\.$//; s/.*/*.& CNAME ./' result/exclude-hosts.txt >> result/noaaaa.rpz
	pairs_for_old_kresd result/noaaaa.rpz
	cp -f result/noaaaa.rpz /etc/knot-resolver/noaaaa.rpz.tmp && mv -f /etc/knot-resolver/noaaaa.rpz.tmp /etc/knot-resolver/noaaaa.rpz

	if [[ -f result/proxy.rpz ]] && ! diff -q result/proxy.rpz /etc/knot-resolver/proxy.rpz; then
		purge_changed_names /etc/knot-resolver/proxy.rpz result/proxy.rpz /run/knot-resolver/control/1 'proxy.rpz'
		cp -f result/proxy.rpz /etc/knot-resolver/proxy.rpz.tmp
		mv -f /etc/knot-resolver/proxy.rpz.tmp /etc/knot-resolver/proxy.rpz
		sleep 5
	fi

	if [[ -f warp-rpz.sh ]]; then
		bash warp-rpz.sh
	else
		echo 'warp-rpz.sh not found, warp.rpz not rebuilt (run setup.sh --update)'
	fi

	if [[ "$1" != 'noclear' && "$1" != 'noclean' ]]; then
		count="$(echo 'cache.clear()' | socat - /run/knot-resolver/control/1 | grep -oE '[0-9]+' || echo 0)"
		echo "AntiZapret DNS cache cleared: $count entries"
		count="$(echo 'cache.clear()' | socat - /run/knot-resolver/control/2 | grep -oE '[0-9]+' || echo 0)"
		echo "VPN DNS cache cleared: $count entries"
		count="$(echo 'cache.clear()' | socat - /run/knot-resolver/control/3 | grep -oE '[0-9]+' || echo 0)"
		echo "Proxy DNS cache cleared: $count entries"
	fi
fi

# WARP со временем начинает тупить, переподключение лечит (апстрим 34ee7cf0); конфиги не меняются.
# Правило kresd@2 -> таблица WARP (up.sh) от интерфейса не зависит и переживает переподключение
# Апстрим 02.11: переподключение только при RECONNECT_WARP=y (по умолчанию n): у Proton-ключей каждый перезапуск туннеля - новое подключение к лимиту аккаунта
if [[ "$RECONNECT_WARP" == 'y' && $(cut -d. -f1 /proc/uptime) -gt 60 ]]; then
for iface in warp-antizapret warp-vpn; do
	if [[ -f "/etc/wireguard/$iface.conf" ]] && ip link show dev $iface &>/dev/null; then
		wg-quick down $iface 2>/dev/null && wg-quick up $iface 2>/dev/null
		echo "Reconnect $iface"
	fi
done
fi

# WARP DNS
DNS_WARP_INTERFACE=warp-dns
DNS_WARP_PATH="/etc/wireguard/$DNS_WARP_INTERFACE.conf"
if [[ -f $DNS_WARP_PATH ]]; then
	wg-quick down $DNS_WARP_INTERFACE 2>/dev/null && wg-quick up $DNS_WARP_INTERFACE 2>/dev/null
	echo "Reconnect $DNS_WARP_INTERFACE"
fi

./custom-parse.sh "$@" || true

exit 0
