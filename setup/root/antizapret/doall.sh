#!/bin/bash
set -e

SECONDS=0

[[ -d /etc/openvpn/server/logs ]] && find /etc/openvpn/server/logs -type f -size +100M -exec truncate -s 0 {} +
cd /root/antizapret
SUM1="$(sha256sum update.sh)"
cat update.sh | bash -s "$@"
SUM2="$(sha256sum update.sh)"
if [[ "$SUM1" != "$SUM2" ]]; then
	echo 'Restarting update.sh'
	cat update.sh | bash -s "$@"
fi
./parse.sh "$@"
[[ -x cdn-pin.sh ]] && { ./cdn-pin.sh || true; }
# Таймер подбора Proton нужен только при наличии туннеля warp-*, иначе выключаем
if [[ -f proton-pick.py ]] && compgen -G '/etc/wireguard/warp-*.conf' >/dev/null; then
	python3 proton-pick.py --install >/dev/null || true
	# Сторож с сообщениями в Telegram - только если задан управляющий сервер
	if grep -q '^REKEY_URL=.' /etc/proton-pick.conf 2>/dev/null; then systemctl enable --now proton-watch.timer &>/dev/null || true; fi
else
	systemctl disable --now proton-pick.timer proton-watch.timer &>/dev/null || true
fi
# Сторожа: диск, сертификаты, kresd (node-watch) и потери через реле (relay-watch, если есть /etc/relay-watch.conf)
if grep -qs '^REKEY_URL=.' /etc/proton-pick.conf /etc/az-watch.conf; then
	systemctl enable --now node-watch.timer &>/dev/null || true
	[[ -f /etc/relay-watch.conf ]] && { systemctl enable --now relay-watch.timer &>/dev/null || true; }
fi
./custom-doall.sh "$@" || true
# Проверка NAT и маршрутов: только предупреждения, обновление не прерывает
[[ -x az-check.sh ]] && { ./az-check.sh || true; }

echo "Execution time: $SECONDS seconds"
exit 0