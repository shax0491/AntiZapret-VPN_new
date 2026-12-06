#!/bin/bash
# Домашний/обычный IPv6-ретранслятор для AmneziaWG 3: UDP по IPv4 на этом сервере -> UDP по IPv6 к узлу АнтиЗапрета (порт 51821).
# Нужен, когда IPv4-адрес узла режется, а по IPv6 узел доступен. На этом сервере должен быть рабочий IPv6.
# Если IPv6 нет — используйте proxy.sh (ретранслятор через VPS с IPv4).
#
# Запуск (ничего вводить в команде не надо, скрипт спросит сам):
#   bash <(wget -qO- --no-hsts --inet4-only https://raw.githubusercontent.com/shax0491/AntiZapret-VPN_new/main/home-proxy.sh)
# Без вопросов: bash home-proxy.sh <имя>=<домен-или-IPv6-узла>:<порт-здесь> ...   например  de1=de1.example.com:6106
set -euo pipefail

[[ "$EUID" -eq 0 ]] || { echo 'Error: You need to run this as root!'; exit 3; }
[[ "$(systemd-detect-virt)" == 'openvz' ]] && { echo 'Error: OpenVZ is not supported!'; exit 4; }

for c in python3 ip6tables iptables; do
	command -v "$c" >/dev/null || { apt-get update -qq && apt-get install -y -qq python3 iptables >/dev/null; break; }
done

# Проверка IPv6 на этом сервере
if ! ping -6 -c2 -W3 2606:4700:4700::1111 >/dev/null 2>&1; then
	echo 'На этом сервере нет рабочего IPv6 (ping 2606:4700:4700::1111 не отвечает).'
	echo 'Без IPv6 этот способ не работает — используйте proxy.sh (реле на VPS).'
	exit 10
fi

NODES=()
if [[ $# -gt 0 ]]; then
	NODES=("$@")
else
	echo
	echo -e '\e[1;32mIPv6 relay for AntiZapret AmneziaWG 3\e[0m'
	echo 'Для каждого узла нужны: имя (латиница), домен или IPv6 узла, свободный UDP-порт на этом сервере.'
	echo 'Порт: любой свободный UDP из 51900-51999 (как в proxy.sh) — клиент подключается к нему же; свой порт на каждый узел.'
	while :; do
		read -rp 'Имя узла (пусто = закончить): ' -e NAME
		[[ -z "$NAME" ]] && break
		read -rp "Домен или IPv6 узла $NAME: " -e HOST
		read -rp "UDP-порт на этом сервере для $NAME (51900-51999): " -e -i $((51900 + ${#NODES[@]})) LPORT
		NODES+=("$NAME=$HOST:$LPORT")
	done
fi
[[ ${#NODES[@]} -gt 0 ]] || { echo 'Не указано ни одного узла.'; exit 1; }

until [[ "${SSH_PROTECTION:-}" =~ ^(y|n)$ ]]; do
	[[ $# -gt 0 ]] && { SSH_PROTECTION=n; break; }
	read -rp 'Включить защиту SSH от перебора (5 входов/час с /24)? [y/n]: ' -e -i y SSH_PROTECTION
done

mkdir -p /etc/awg-v6
cat > /usr/local/bin/awg-v6-proxy.py <<'PY'
#!/usr/bin/env python3
"""UDP/IPv4 -> UDP/IPv6 прокси для AWG 3 с самолечением.
Использование: awg-v6-proxy.py <порт> <IPv6-узла> [порт-узла=51821]
На каждый клиентский адрес открывается свой IPv6-сокет. Если ответа нет дольше SILENCE секунд, сокет переоткрывается
с новым исходящим портом (часть потоков на пути провайдер -> хостер попадает в «чёрную дыру»); простаивающие закрываются через IDLE."""
import select, socket, sys, time
REOPENS = 0
SILENCE, IDLE = 2.0, 300.0
port, target = int(sys.argv[1]), sys.argv[2]
dport = int(sys.argv[3]) if len(sys.argv) > 3 else 51821
front = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
front.bind(("0.0.0.0", port))
flows = {}  # клиент -> [сокет, время первого неотвеченного, последняя активность, число неотвеченных, был ли ответ]
def open_v6():
    s = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
    s.bind(("::", 0)); s.connect((target, dport)); return s
while True:
    ready, _, _ = select.select([front] + [f[0] for f in flows.values()], [], [], 1.0)
    now = time.time()
    for s in ready:
        if s is front:
            data, cli = front.recvfrom(65535)
            f = flows.get(cli)
            if f is None:
                f = flows[cli] = [open_v6(), 0.0, now, 0, False]
            f[2] = now
            if not f[1]:
                f[1] = now
            f[3] += 1
            f[0].send(data)
        else:
            cli = next((c for c, f in flows.items() if f[0] is s), None)
            try:
                data = s.recv(65535)
            except OSError:
                continue
            if cli is not None:
                flows[cli][1] = 0.0; flows[cli][3] = 0; flows[cli][4] = True; flows[cli][2] = now
                front.sendto(data, cli)
    for cli, f in list(flows.items()):
        if now - f[2] > IDLE:
            f[0].close(); del flows[cli]
        elif f[1] and now - f[1] > SILENCE and (not f[4] or f[3] >= 4):
            f[0].close(); f[0] = open_v6(); f[1] = now; f[3] = 0; f[4] = False
            REOPENS += 1
            print(f"reopen #{REOPENS} клиент {cli[0]}:{cli[1]} -> порт {f[0].getsockname()[1]}", flush=True)
PY
chmod +x /usr/local/bin/awg-v6-proxy.py

cat > /usr/local/bin/awg-v6-run <<'S'
#!/bin/bash
# awg-v6-run <узел>-<порт>: UDP4:<порт> -> IPv6 узла (TARGET в /etc/awg-v6/<узел>.env)
n=$1; node=${n%-*}; port=${n##*-}
. /etc/awg-v6/$node.env
# узел принимает AWG 3 на любом порту 51900-51999 (и на 51821); клиент подключается к этому же порту, как с proxy.sh
d=51821; [ "$port" -ge 51900 ] && [ "$port" -le 51999 ] && d=$port
exec /usr/bin/python3 /usr/local/bin/awg-v6-proxy.py "$port" "$TARGET" "$d"
S
chmod +x /usr/local/bin/awg-v6-run
cat > /etc/systemd/system/awg-v6@.service <<'U'
[Unit]
Description=AWG3 UDP4:%i -> IPv6 узла (/etc/awg-v6/<узел>.env)
After=network-online.target
[Service]
ExecStart=/usr/local/bin/awg-v6-run %i
Restart=always
RestartSec=2
[Install]
WantedBy=multi-user.target
U

for a in "${NODES[@]}"; do
	node=${a%%=*}; rest=${a#*=}; port=${rest##*:}; host=${rest%:*}
	[[ "$node" =~ ^[a-z0-9]+$ && "$port" =~ ^[0-9]+$ ]] || { echo "Неверный аргумент: $a"; exit 1; }
	# домен -> литеральный IPv6 (резолвер на ВМ иногда не отдаёт AAAA, поэтому в конфиг пишем адрес)
	if [[ "$host" == *:* ]]; then addr=${host//[\[\]]/}; else addr=$(getent ahostsv6 "$host" | awk '/STREAM/ && $1 !~ /^::ffff:/ {print $1; exit}' || true); fi
	[[ "$addr" == *:* ]] || { echo "У $host нет IPv6 (AAAA) — узел недоступен этим способом"; exit 1; }
	echo "TARGET=$addr" > "/etc/awg-v6/$node.env"
	systemctl enable --now "awg-v6@$node-$port" >/dev/null 2>&1
	systemctl restart "awg-v6@$node-$port"
	echo "$node: UDP $port -> [$addr]:$([ "$port" -ge 51900 ] && [ "$port" -le 51999 ] && echo $port || echo 51821) ($(systemctl is-active "awg-v6@$node-$port"))"
done

if [[ "$SSH_PROTECTION" == y ]]; then
	cat > /etc/systemd/system/awg-v6-protect.service <<'U'
[Unit]
Description=Защита SSH от перебора (как в proxy.sh)
After=network-online.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'iptables -w -C INPUT -p tcp --dport ssh -m conntrack --ctstate NEW -m hashlimit --hashlimit-above 5/hour --hashlimit-burst 5 --hashlimit-mode srcip --hashlimit-srcmask 24 --hashlimit-name home-ssh --hashlimit-htable-expire 60000 -j DROP 2>/dev/null || iptables -w -I INPUT 1 -p tcp --dport ssh -m conntrack --ctstate NEW -m hashlimit --hashlimit-above 5/hour --hashlimit-burst 5 --hashlimit-mode srcip --hashlimit-srcmask 24 --hashlimit-name home-ssh --hashlimit-htable-expire 60000 -j DROP; ip6tables -w -C INPUT -p tcp --dport ssh -m conntrack --ctstate NEW -m hashlimit --hashlimit-above 5/hour --hashlimit-burst 5 --hashlimit-mode srcip --hashlimit-srcmask 64 --hashlimit-name home-ssh6 --hashlimit-htable-expire 60000 -j DROP 2>/dev/null || ip6tables -w -I INPUT 1 -p tcp --dport ssh -m conntrack --ctstate NEW -m hashlimit --hashlimit-above 5/hour --hashlimit-burst 5 --hashlimit-mode srcip --hashlimit-srcmask 64 --hashlimit-name home-ssh6 --hashlimit-htable-expire 60000 -j DROP'
[Install]
WantedBy=multi-user.target
U
	systemctl enable --now awg-v6-protect.service >/dev/null 2>&1
	echo 'Защита SSH включена (5 входов в час с одной подсети).'
fi

cat <<'T'

Готово. Дальше (как с proxy.sh):
 1. Если сервер за роутером — пробросьте эти UDP-порты на него (Keenetic: ip static udp <WAN> <порт> <MAC сервера>).
 2. В конфиге клиента AWG 3 замените в Endpoint адрес узла на IPv4 этого сервера и порт на выбранный выше (ключи не меняются).
 Смена адреса узла: echo TARGET=<IPv6> > /etc/awg-v6/<узел>.env; systemctl restart "awg-v6@<узел>-*"
 Журнал смен порта: journalctl -u "awg-v6@*" | grep -c reopen
T
