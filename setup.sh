#!/bin/bash
#
# Скрипт для установки на своём сервере AntiZapret VPN + полный VPN
#
# https://github.com/shax0491/AntiZapret-VPN_new
#
export LC_ALL=C

if [[ "$EUID" -ne 0 ]]; then
	echo 'Error: You need to run this as root!'
	exit 3
fi

if pidof apt apt-get dpkg unattended-upgrades &>/dev/null; then
	echo 'Error: apt/dpkg is busy (system update is running)! Wait until it finishes and run this script again'
	exit 2
fi

# Обновления ждут перезагрузки либо установлено ядро новее запущенного: модули AmneziaWG и OpenVPN DCO собрались бы
# не под то ядро. Здесь ещё ничего не изменено, поэтому после перезагрузки достаточно повторить ту же команду.
# При --update не спрашиваем: он сам ставит новое ядро без перезагрузки
if [[ "$1" != '--update' && "$AZ_UPDATE" != 'y' ]]; then
	NEWEST_KERNEL="$(ls /boot/vmlinuz-* 2>/dev/null | sed 's|.*/vmlinuz-||' | sort -V | tail -n 1)"
	REBOOT_REASON=
	[[ -f /var/run/reboot-required ]] && REBOOT_REASON+='\n    - installed updates require a reboot (/var/run/reboot-required)'
	[[ -n "$NEWEST_KERNEL" && "$NEWEST_KERNEL" != "$(uname -r)" ]] && REBOOT_REASON+="\n    - kernel $NEWEST_KERNEL is installed, but $(uname -r) is running"
	if [[ -n "$REBOOT_REASON" ]]; then
		echo -e "\e[1;33mWarning! Reboot this server before installation:\e[0m$REBOOT_REASON"
		echo 'Otherwise AmneziaWG and OpenVPN DCO kernel modules may be built for the wrong kernel'
		echo 'Nothing has been changed yet: after the reboot just run the same command again'
		if [[ "$1" == '--auto' || "$AZ_AUTO" == 'y' ]]; then
			[[ -f /var/run/reboot-required ]] && REBOOT_CHOICE="${REBOOT_CHOICE:-3}" || REBOOT_CHOICE="${REBOOT_CHOICE:-2}"
		fi
		[[ -z "$REBOOT_CHOICE" ]] && echo '    1) Reboot now, recommended by default
    2) Continue without reboot (e.g. the provider boots its own kernel)
    3) Exit'
		until [[ "$REBOOT_CHOICE" =~ ^[1-3]$ ]]; do
			read -rp 'Your choice [1-3]: ' -e -i 1 REBOOT_CHOICE
		done
		case "$REBOOT_CHOICE" in
			1) reboot; exit 2 ;;
			3) exit 2 ;;
		esac
	fi
fi

systemctl stop apt-daily.timer 2>/dev/null
systemctl stop apt-daily-upgrade.timer 2>/dev/null
systemctl stop apt-daily 2>/dev/null
systemctl stop apt-daily-upgrade 2>/dev/null
systemctl stop unattended-upgrades 2>/dev/null

cd /root

# Обновление без вопросов: setup.sh --update (или AZ_UPDATE=y). Ответы берутся из уже
# установленного /root/antizapret/setup - все циклы "until [[ $ПЕРЕМЕННАЯ =~ ... ]]; do read"
# ниже видят заполненную переменную и не спрашивают. Ключи Proton/Cloudflare, доменные имена,
# MTU и параметры обфускации AmneziaWG 2 сохраняются, перезагрузки в конце нет.
[[ "$1" == '--update' ]] && AZ_UPDATE=y
# Установка без единого вопроса: setup.sh --auto (или AZ_AUTO=y). Ответы по умолчанию те же, что
# предлагают вопросы; WARP/Proton выключены (не нужны ключи и регистрация). Любой ответ можно задать
# переменной окружения заранее, например: AZ_AUTO=y OPENVPN_HOST=vpn.example.com ANTIZAPRET_WARP=2 ./setup.sh
# AZ_NO_REBOOT=y - не перезагружаться в конце (ядро с модулем AmneziaWG вступит в силу после ручной перезагрузки)
[[ "$1" == '--auto' ]] && AZ_AUTO=y
AZ_DEFAULTS=(OPENVPN_UDP_ENABLE=y OPENVPN_TCP_ENABLE=n WIREGUARD_ENABLE=y AWG2_MASQUERADE=2
	OPENVPN_PATCH=2 OPENVPN_DCO=y ANTIZAPRET_WARP=2 VPN_WARP=1 DNS_WARP=1 WARP_MTU=1280 WARP_PROTECTION=y
	ANTIZAPRET_DNS=1 VPN_DNS=1 ANTIZAPRET_ADBLOCK=y VPN_ADBLOCK=n ALTERNATIVE_CLIENT_IP=n
	ALTERNATIVE_FAKE_IP=y OPENVPN_BACKUP_UDP=y OPENVPN_BACKUP_TCP=n WIREGUARD_BACKUP=y
	OPENVPN_DUPLICATE=y OPENVPN_LOG=n SSH_PROTECTION=y ATTACK_PROTECTION=y SCAN_PROTECTION=y
	FLOOD_PROTECTION=y TORRENT_GUARD=y RESTRICT_FORWARD=y CLIENT_ISOLATION=y ROUTE_ALL=n CLOUDFLARE_INCLUDE=y
	TELEGRAM_INCLUDE=y WHATSAPP_INCLUDE=y FASTLY_INCLUDE=y RECONNECT_WARP=n AZ_DUALSTACK=n AZ_EGRESS_GUARD=n AZ_REVERSE_TUNNEL=n
	IPV6_PROFILE_OPENVPN=dual IPV6_PROFILE_WG=dual IPV6_PROFILE_AWG2=dual IPV6_PROFILE_AWG3=dual
	WARP_PROVIDER_CHOICE=1 REMOVE_PACKAGES=n CLEAN_LOGS=n)
if [[ "$AZ_AUTO" == 'y' && "$AZ_UPDATE" != 'y' ]]; then
	ANTIZAPRET_WARP="${ANTIZAPRET_WARP:-1}"
	VPN_WARP="${VPN_WARP:-1}"
	for AZ_DEFAULT in "${AZ_DEFAULTS[@]}"; do
		AZ_DEFAULT_NAME="${AZ_DEFAULT%%=*}"
		[[ -z "${!AZ_DEFAULT_NAME}" ]] && printf -v "$AZ_DEFAULT_NAME" '%s' "${AZ_DEFAULT#*=}"
	done
	echo 'Auto mode: no questions, default answers (WARP off unless ANTIZAPRET_WARP/VPN_WARP are set)'
fi
if [[ "$AZ_UPDATE" == 'y' ]]; then
	if [[ ! -f /root/antizapret/setup ]]; then
		echo 'Error: --update needs an existing installation (/root/antizapret/setup not found)!'
		exit 11
	fi
	source /root/antizapret/setup
	# Адреса узлов с двумя IP (в т.ч. заданные руками, например gre-схема) переживают обновление
	DEFAULT_IP_SET="$DEFAULT_IP"; ANTIZAPRET_OUT_IP_SET="$ANTIZAPRET_OUT_IP"; VPN_OUT_IP_SET="$VPN_OUT_IP"
	AZ_UPDATE_MTU="$MTU"
	[[ "$WARP_PROVIDER" == 'cloudflare' ]] && WARP_PROVIDER_CHOICE=2 || WARP_PROVIDER_CHOICE=1
	# Параметры, которых не было в setup на момент установки (их добавили в форк позже), получают
	# то же значение по умолчанию, что предлагает вопрос ниже: отвечать при --update некому,
	# и цикл "until ... read" без ввода крутился бы вечно
	for AZ_DEFAULT in "${AZ_DEFAULTS[@]}"; do
		AZ_DEFAULT_NAME="${AZ_DEFAULT%%=*}"
		if [[ -z "${!AZ_DEFAULT_NAME}" ]]; then
			printf -v "$AZ_DEFAULT_NAME" '%s' "${AZ_DEFAULT#*=}"
			echo "Update mode: $AZ_DEFAULT_NAME is not in setup, using default ${AZ_DEFAULT#*=}"
		fi
	done
	echo 'Update mode: reusing answers from /root/antizapret/setup'
fi

if [[ "$(systemd-detect-virt)" == 'openvz' || "$(systemd-detect-virt)" == 'lxc' ]]; then
	echo 'Error: OpenVZ and LXC are not supported!'
	exit 4
fi

# /etc/os-release есть всегда, а lsb_release на минимальных образах Debian не установлен
OS="$(. /etc/os-release; echo "$ID")"
VERSION="$(. /etc/os-release; echo "${VERSION_ID%%.*}")"
CODENAME="$(. /etc/os-release; echo "$VERSION_CODENAME")"
ARCH="$(dpkg --print-architecture)"

if [[ "$OS" == 'debian' ]]; then
	if (( VERSION < 13 )); then
		echo "Error: Debian $VERSION is not supported! Minimal supported version is 13"
		exit 5
	fi
elif [[ "$OS" == 'ubuntu' ]]; then
	if (( VERSION < 24 )); then
		echo "Error: Ubuntu $VERSION is not supported! Minimal supported version is 24"
		exit 6
	fi
else
	echo "Error: Your Linux distribution ($OS) is not supported!"
	exit 7
fi

# Загрузка с повторами: кратковременный сбой сети не должен ронять установку
fetch() {
	curl -fsSL --connect-timeout 15 --max-time 300 --retry 3 --retry-delay 3 --retry-all-errors "$@"
}
git_clone() {
	local i
	for i in 1 2 3; do
		rm -rf "${!#}"
		git clone "$@" && return 0
		echo "git clone failed (attempt $i of 3)"
		sleep 3
	done
	return 1
}

echo 'Checking packages, please wait...'
# Изменённые конфиги пакетов оставляем как есть без вопроса: на образах HostVDS cloud-init
# (cloud.cfg) спрашивал Y/I/N/O/D/Z, apt-get upgrade падал, а службы к тому времени уже остановлены
echo 'Dpkg::Options { "--force-confdef"; "--force-confold"; };
Acquire::Retries "3";' > /etc/apt/apt.conf.d/99antizapret-confold
DEBIAN_FRONTEND=noninteractive dpkg --force-confdef --force-confold --configure -a >/dev/null
DEBIAN_FRONTEND=noninteractive apt-get install -f -y >/dev/null
apt-get clean >/dev/null
apt-get autoremove --purge -y >/dev/null

if [[ $(df --output=avail / | tail -n 1) -lt $((2 * 1024 * 1024)) ]]; then
	echo 'Error: Low disk space! You need 2GB of free space!'
	exit 8
fi

DEFAULT_INTERFACE="$(ip route get 1.2.3.4 2>/dev/null | grep -oP 'dev \K\S+')"
if [[ -z "$DEFAULT_INTERFACE" ]]; then
	echo 'Default network interface not found!'
	exit 9
fi

DEFAULT_IP="$(ip route get 1.2.3.4 2>/dev/null | grep -oP 'src \K\S+')"
if [[ -z "$DEFAULT_IP" ]]; then
	echo 'Default IPv4 address not found!'
	exit 10
fi

echo
echo -e '\e[1;32mInstalling AntiZapret VPN + full VPN...\e[0m'
echo 'OpenVPN + WireGuard + AmneziaWG'
echo 'More details: https://github.com/shax0491/AntiZapret-VPN_new'
echo

MTU=$(< /sys/class/net/$DEFAULT_INTERFACE/mtu)
if (( MTU < 1500 )); then
	echo "Warning! Low MTU on $DEFAULT_INTERFACE: $MTU"
fi

# Бинарный поиск максимального размера IP-пакета к 1.1.1.1 без фрагментации (ping -M do,
# DF-бит). Не полагаемся на ядерный PMTU discovery через ICMP "Fragmentation needed" -
# эти ICMP часто режутся провайдерами/ТСПУ по пути, из-за чего PMTUD "чернеет" (blackhole):
# тяжёлые пакеты просто молча теряются вместо приходящей фрагментации, и сайты подвисают.
detect_optimal_mtu() {
	local iface_mtu="$1" target='1.1.1.1'
	local lo=576 hi="$iface_mtu" mid best=576

	if ! ping -c 1 -W 2 "$target" &>/dev/null; then
		echo "$iface_mtu"
		return 1
	fi

	while (( lo <= hi )); do
		mid=$(( (lo + hi) / 2 ))
		if ping -c 1 -W 1 -M do -s $((mid - 28)) "$target" &>/dev/null; then
			best=$mid
			lo=$((mid + 1))
		else
			hi=$((mid - 1))
		fi
	done
	echo "$best"
}

echo 'Detecting optimal MTU (ping -M do probing to 1.1.1.1)...'
DETECTED_PMTU="$(detect_optimal_mtu "$MTU")"
VPN_MTU=$((DETECTED_PMTU - 80))
(( VPN_MTU < 576 )) && VPN_MTU=576
echo "Detected path MTU to 1.1.1.1: $DETECTED_PMTU, using MTU=$VPN_MTU for tunnels (minus ~80 bytes tunnel overhead)"
echo "Change MTU in OpenVPN and WireGuard configs from 1420 to $VPN_MTU on this server after installation if needed"
echo
# При обновлении MTU не пересчитываем: его могли подобрать руками, а замер выше зависит от момента
if [[ "$AZ_UPDATE" == 'y' && "$AZ_UPDATE_MTU" =~ ^[0-9]+$ ]]; then
	VPN_MTU=$AZ_UPDATE_MTU
	echo "Update mode: keeping MTU=$VPN_MTU from /root/antizapret/setup"
fi

until [[ "$OPENVPN_UDP_ENABLE" =~ (y|n) ]]; do
	read -rp 'Enable OpenVPN UDP? [y/n]: ' -e -i y OPENVPN_UDP_ENABLE
done
echo
until [[ "$OPENVPN_TCP_ENABLE" =~ (y|n) ]]; do
	read -rp 'Enable OpenVPN TCP? [y/n]: ' -e -i n OPENVPN_TCP_ENABLE
done
echo
until [[ "$WIREGUARD_ENABLE" =~ (y|n) ]]; do
	read -rp 'Enable WireGuard/AmneziaWG? [y/n]: ' -e -i y WIREGUARD_ENABLE
done
echo
echo 'Choose AmneziaWG 2 first-packet masquerade type (helps bypass DPI):'
echo '    1) TLS ClientHello - legacy, TLS-over-UDP, often filtered by DPI'
echo '    2) QUIC Initial    - mimics QUIC/HTTP3 (recommended)'
echo '    3) SIP INVITE      - mimics a VoIP call'
until [[ "$AWG2_MASQUERADE" =~ ^[1-3]$ ]]; do
	read -rp 'Masquerade type [1-3]: ' -e -i 2 AWG2_MASQUERADE
done
echo
echo 'Choose anti-censorship patch for OpenVPN (UDP only):'
echo '    1) None        - Do not install anti-censorship patch, or remove if already installed'
echo '    2) Random      - Recommended by default, randomly selects Strong or Error-Free'
echo '    3) Strong      - Better protocol masking'
echo '    4) Error-Free  - Use if Strong patch causes connection error, recommended for routers (Keenetic/MikroTik/OpenWrt)'
until [[ "$OPENVPN_PATCH" =~ ^[1-4]$ ]]; do
	read -rp 'Version choice [1-4]: ' -e -i 2 OPENVPN_PATCH
done
echo
echo 'OpenVPN DCO lowers CPU load, boosts data speeds, and only supports AES-128-GCM, AES-256-GCM and CHACHA20-POLY1305 encryption'
until [[ "$OPENVPN_DCO" =~ (y|n) ]]; do
	read -rp 'Turn on OpenVPN DCO? [y/n]: ' -e -i y OPENVPN_DCO
done
echo
if [[ -z "$ANTIZAPRET_WARP" && -z "$VPN_WARP" ]]; then
	echo 'Choose how client traffic leaves this server:'
	echo '    1) Server IP        - No extra tunnel, nothing else to enter, recommended by default'
	echo '    2) Cloudflare WARP  - Free, the key is issued automatically and installation goes on'
	echo '    3) Proton VPN       - You paste WireGuard config from your Proton account'
	until [[ "$EXIT_CHOICE" =~ ^[1-3]$ ]]; do
		read -rp 'Exit choice [1-3]: ' -e -i 1 EXIT_CHOICE
	done
	case "$EXIT_CHOICE" in
		1) ANTIZAPRET_WARP=1; VPN_WARP=1 ;;
		2) WARP_PROVIDER_CHOICE=2 ;;
		3) WARP_PROVIDER_CHOICE=1 ;;
	esac
	echo
fi
if [[ -z "$ANTIZAPRET_WARP" ]]; then
echo -e 'Choose what \e[1;32mAntiZapret VPN\e[0m (antizapret-*) sends through WARP/Proton:'
echo '    1) None    - Do not use'
echo '    2) All     - Route all traffic (domains and IPs)'
echo '    3) Domain  - Route AntiZapret domains and config/include-warp-hosts.txt, excluding config/exclude-warp-hosts.txt'
echo '    4) Custom  - Route domains only from config/include-warp-hosts.txt, excluding config/exclude-warp-hosts.txt'
until [[ "$ANTIZAPRET_WARP" =~ ^[1-4]$ ]]; do
	read -rp 'Your choice [1-4]: ' -e -i 2 ANTIZAPRET_WARP
done
echo
fi
if [[ -z "$VPN_WARP" ]]; then
echo -e 'Choose what \e[1;32mfull VPN\e[0m (vpn-*) sends through WARP/Proton:'
echo '    1) None  - Do not use (recommended: native exit and native IPv6; Proton tunnels are limited per account)'
echo '    2) All   - Route all traffic (domains and IPs)'
until [[ "$VPN_WARP" =~ ^[1-2]$ ]]; do
	read -rp 'Your choice [1-2]: ' -e -i 1 VPN_WARP
done
echo
fi

# Провайдер не нужен, если WARP не используется ни для AntiZapret, ни для
# полного VPN - раньше этот вопрос задавался ДО вышестоящих двух и его
# невозможно было пропустить даже выбрав "None" для обоих scope ниже.
if [[ "$ANTIZAPRET_WARP" != '1' || "$VPN_WARP" != '1' ]]; then
	# Уже выбран выше; вопрос остаётся, если охват задан переменными окружения без провайдера
	[[ -z "$WARP_PROVIDER_CHOICE" ]] && echo 'Choose tunnel provider: 1) Proton VPN (paste your WireGuard config)  2) Cloudflare WARP (key is issued automatically)'
	until [[ "$WARP_PROVIDER_CHOICE" =~ ^[1-2]$ ]]; do
		read -rp 'Provider choice [1-2]: ' -e -i 1 WARP_PROVIDER_CHOICE
	done
	[[ "$WARP_PROVIDER_CHOICE" == '1' ]] && WARP_PROVIDER=proton || WARP_PROVIDER=cloudflare
	echo

	# Тот же ping -M do probing, что и для основного тоннеля выше
	# (DETECTED_PMTU), минус обычный WG-оверхед (60 байт, не 80 - у WARP нет
	# AmneziaWG-обфускации). 1280 - это безопасный минимум для WARP (почти
	# никогда реально не нужен ниже), верхний предел - 1324.
	WARP_MTU_DETECTED=$((DETECTED_PMTU - 60))
	(( WARP_MTU_DETECTED > 1324 )) && WARP_MTU_DETECTED=1324
	(( WARP_MTU_DETECTED < 576 )) && WARP_MTU_DETECTED=576
	echo "Detected MTU=$WARP_MTU_DETECTED for the WARP tunnel itself (capped at 1324)"
	until [[ "$WARP_MTU" =~ ^[0-9]+$ ]] && (( WARP_MTU >= 576 && WARP_MTU <= 1324 )); do
		read -rp 'WARP tunnel MTU [576-1324]: ' -e -i "$WARP_MTU_DETECTED" WARP_MTU
	done
	echo
	echo -e 'Warning! WARP protection blocks \e[1;32mAntiZapret VPN\e[0m and \e[1;32mfull VPN\e[0m traffic if WARP failed to connect!'
	until [[ "$WARP_PROTECTION" =~ (y|n) ]]; do
		read -rp 'Enable WARP protection? [y/n]: ' -e -i y WARP_PROTECTION
	done
	echo
else
	WARP_PROVIDER=proton
	WARP_MTU=1280
	WARP_PROTECTION=n
fi

# --- Proton VPN: получение и разбор WireGuard-конфигов взамен авторегистрации WARP ---
# Запрашивается сразу после выбора провайдера и охвата WARP (ANTIZAPRET_WARP/VPN_WARP),
# а не в конце установки, чтобы пользователь не искал глазами этот шаг среди других вопросов.
# При обновлении (--update) ключи уже прочитаны из setup - не обнуляем их.
if [[ "$AZ_UPDATE" != 'y' ]]; then
	PROTON_ANTIZAPRET_PRIVATE_KEY=
	PROTON_ANTIZAPRET_PUBLIC_KEY=
	PROTON_ANTIZAPRET_ADDRESS=
	PROTON_ANTIZAPRET_ENDPOINT_HOST=
	PROTON_ANTIZAPRET_ENDPOINT_PORT=
	PROTON_VPN_PRIVATE_KEY=
	PROTON_VPN_PUBLIC_KEY=
	PROTON_VPN_ADDRESS=
	PROTON_VPN_ENDPOINT_HOST=
	PROTON_VPN_ENDPOINT_PORT=
fi

parse_proton_wg_conf() {
	# $1 = сырой текст wg-конфига, $2 = префикс переменных (PROTON_ANTIZAPRET / PROTON_VPN)
	local raw="$1" prefix="$2"
	local pk pub addr ep host port

	pk="$(grep -m1 -iE '^[[:space:]]*PrivateKey[[:space:]]*=' <<<"$raw" | cut -d '=' -f2- | tr -d '[:space:]')"
	pub="$(grep -m1 -iE '^[[:space:]]*PublicKey[[:space:]]*=' <<<"$raw" | cut -d '=' -f2- | tr -d '[:space:]')"
	addr="$(grep -m1 -iE '^[[:space:]]*Address[[:space:]]*=' <<<"$raw" | cut -d '=' -f2- | tr -d '[:space:]' | cut -d ',' -f1 | cut -d '/' -f1)"
	ep="$(grep -m1 -iE '^[[:space:]]*Endpoint[[:space:]]*=' <<<"$raw" | cut -d '=' -f2- | tr -d '[:space:]')"
	host="${ep%%:*}"
	port="${ep##*:}"

	if [[ -z "$pk" || -z "$pub" || -z "$ep" || -z "$addr" ]] || ! [[ "$port" =~ ^[0-9]+$ ]] || (( port < 1 || port > 65535 )); then
		echo 'Invalid WireGuard config pasted! Expected PrivateKey/PublicKey/Endpoint/Address fields.'
		return 1
	fi

	printf -v "${prefix}_PRIVATE_KEY" '%s' "$pk"
	printf -v "${prefix}_PUBLIC_KEY" '%s' "$pub"
	printf -v "${prefix}_ADDRESS" '%s' "$addr"
	printf -v "${prefix}_ENDPOINT_HOST" '%s' "$host"
	printf -v "${prefix}_ENDPOINT_PORT" '%s' "$port"
	return 0
}

# Читаем до реального EOF (Ctrl+D), а не до пустой строки - однозначный сигнал.
# Пустая строка ломалась: настоящий WireGuard-конфиг ВСЕГДА содержит пустую
# строку между [Interface] и [Peer] - при стопе на первой пустой строке секция
# [Peer] (PublicKey/Endpoint) отрезалась и никогда не читалась, конфиг всегда
# признавался неполным. Ctrl+D эту проблему не имеет - конфиг читается целиком.
#
# Строго из /dev/tty, а не из fd0: setup.sh обычно запускают как
# `curl ... | bash` - fd0 там уже занят самим телом скрипта, `cat` без
# редиректа сожрал бы остаток setup.sh как "конфиг" вместо настоящего Ctrl+D
# с клавиатуры (тот же принцип, что и в check_server.sh).
read_proton_config() {
	cat < /dev/tty
}

# $1 = префикс переменных, $2 = для какого VPN. Код 1 - конфиг не вставлен (пустой ввод), идём дальше без Proton
ask_proton_config() {
	local prefix="$1" label="$2" raw
	while true; do
		echo "Paste Proton WireGuard config for $label, then press Ctrl+D:"
		raw="$(read_proton_config)"
		if [[ -z "${raw//[[:space:]]/}" ]]; then
			echo "No config, $label will use the server IP"
			echo
			return 1
		fi
		if parse_proton_wg_conf "$raw" "$prefix"; then
			[[ "$prefix" != 'PROTON_VPN' || "$PROTON_VPN_PRIVATE_KEY" != "$PROTON_ANTIZAPRET_PRIVATE_KEY" ]] && break
			echo 'This key is already used for AntiZapret VPN, Proton allows one connection per key: paste a DIFFERENT config'
		fi
	done
	echo "Proton config for $label accepted"
	echo
}

# При обновлении конфиг Proton спрашиваем только для того охвата, где ключа ещё нет
if [[ "$WARP_PROVIDER" == 'proton' ]] && ! [[ "$AZ_UPDATE" == 'y' && ( "$ANTIZAPRET_WARP" == '1' || -n "$PROTON_ANTIZAPRET_PRIVATE_KEY" ) && ( "$VPN_WARP" == '1' || -n "$PROTON_VPN_PRIVATE_KEY" ) ]]; then
	echo 'Where to get the config: account.protonvpn.com -> Downloads -> WireGuard configuration'
	echo '(platform: Router or GNU/Linux). Paste the whole file, press Enter and then Ctrl+D.'
	echo 'No config at hand? Press Ctrl+D on an empty line: installation goes on without Proton,'
	echo 'you can add the keys later (see README)'
	echo

	if [[ "$ANTIZAPRET_WARP" != '1' && "$VPN_WARP" != '1' ]]; then
		echo 'Warning! AntiZapret VPN and full VPN egress will run as two simultaneous WireGuard'
		echo 'tunnels to Proton. You must paste two DIFFERENT WireGuard configs (from two different'
		echo 'Proton devices/keys) below - reusing the same key for both breaks the connection,'
		echo 'as Proton allows only one active session per key and the tunnels will keep dropping'
		echo 'each other.'
		echo
	fi

	if [[ "$ANTIZAPRET_WARP" != '1' && -z "$PROTON_ANTIZAPRET_PRIVATE_KEY" ]]; then
		ask_proton_config PROTON_ANTIZAPRET 'AntiZapret VPN' || ANTIZAPRET_WARP=1
	fi

	if [[ "$VPN_WARP" != '1' && -z "$PROTON_VPN_PRIVATE_KEY" ]]; then
		ask_proton_config PROTON_VPN 'full VPN' || VPN_WARP=1
	fi
	[[ "$ANTIZAPRET_WARP" == '1' && "$VPN_WARP" == '1' ]] && WARP_PROTECTION=n
fi

echo -e 'Choose DNS resolvers for \e[1;32mAntiZapret VPN\e[0m (antizapret-*):'
echo '    1) MSK-IX+NSDI      - DNS resolvers optimized for users located in Russia, recommended by default'
echo '       +BI.ZONE+TransTeleCom'
echo '       +Cloudflare+Quad9'
echo '       +ControlD+UltraDNS'
echo '    2) Cloudflare+Quad9  - Use if default choice fails to resolve domains'
echo '       +ControlD+UltraDNS'
echo '    3) Yandex *         - Use if previous choice fails to resolve domains'
echo '    4) Google *         - Use if previous choice fails to resolve domains'
echo '    5) AdGuard *        - Use for blocking ads, trackers, malware and phishing websites'
echo '    6) Comss **         - More details: https://comss.ru/page.php?id=7315'
echo '    7) GeoHide **       - More details: https://geohide.ru'
echo '  * - DNS resolvers support EDNS Client Subnet'
echo ' ** - Enable additional proxying and hide this server IP on some internet resources'
echo '      Use only if this server is geolocated in Russia or problems accessing some internet resources'
# XBox убран из меню (апстрим: на него наехал РКН, ИИ больше не проксирует). 8 принимается как
# старый номер GeoHide из прежних установок: kresd.conf трактует и 7, и 8 как GeoHide
until [[ "$ANTIZAPRET_DNS" =~ ^[1-8]$ ]]; do
	read -rp 'DNS choice [1-7]: ' -e -i 1 ANTIZAPRET_DNS
done
echo
echo -e 'Choose DNS resolvers for \e[1;32mfull VPN\e[0m (vpn-*):'
echo '    1) Self-hosted  - Use previous choice for AntiZapret VPN, recommended by default'
echo '    2) Cloudflare   - Use if default choice fails to resolve domains'
echo '    3) Quad9        - Use if previous choice fails to resolve domains'
echo '    4) Yandex *     - Use if previous choice fails to resolve domains'
echo '    5) Google *     - Use if previous choice fails to resolve domains'
echo '    6) AdGuard *    - Use for blocking ads, trackers, malware and phishing websites'
echo '    7) Comss **     - More details: https://comss.ru/disqus/page.php?id=7315'
echo '    8) GeoHide **   - More details: https://geohide.ru'
echo
echo '  * - DNS resolvers support EDNS Client Subnet'
echo ' ** - Enable additional proxying and hide this server IP on some internet resources'
echo '      Use only if this server is geolocated in Russia or problems accessing some internet resources'
# 9 - старый номер GeoHide (до удаления XBox), принимается для совместимости
until [[ "$VPN_DNS" =~ ^[1-9]$ ]]; do
	read -rp 'DNS choice [1-8]: ' -e -i 1 VPN_DNS
done
echo
echo -e 'Choose Cloudflare WARP for \e[1;32mDNS\e[0m outbound queries:'
echo '    1) None  - Do not use'
echo '    2) All   - Route all DNS outbound queries'
echo '               Use if selected DNS resolvers are blocked or unreachable from this server'
until [[ "$DNS_WARP" =~ ^[1-2]$ ]]; do
	read -rp 'WARP choice [1-2]: ' -e -i 1 DNS_WARP
done
echo
until [[ "$ANTIZAPRET_ADBLOCK" =~ (y|n) ]]; do
	read -rp $'Enable blocking ads, trackers, malware and phishing websites in \001\e[1;32m\002AntiZapret VPN\001\e[0m\002 (antizapret-*) based on AdGuard and OISD rules? [y/n]: ' -e -i y ANTIZAPRET_ADBLOCK
done
echo
until [[ "$VPN_ADBLOCK" =~ (y|n) ]]; do
	read -rp $'Enable blocking ads, trackers, malware and phishing websites in \001\e[1;32m\002full VPN\001\e[0m\002 (vpn-*) based on AdGuard and OISD rules? [y/n]: ' -e -i n VPN_ADBLOCK
done
echo
echo 'Default CLIENT IP address range:     10.28.0.0/15'
echo 'Alternative CLIENT IP address range: 172.28.0.0/15'
until [[ "$ALTERNATIVE_CLIENT_IP" =~ (y|n) ]]; do
	read -rp 'Use alternative CLIENT IP address range? [y/n]: ' -e -i n ALTERNATIVE_CLIENT_IP
done
echo
[[ "$ALTERNATIVE_CLIENT_IP" == 'y' ]] && IP=172 || IP=10
echo "Default FAKE IP address range:     $IP.30.0.0/15"
echo 'Alternative FAKE IP address range: 198.18.0.0/15'
until [[ "$ALTERNATIVE_FAKE_IP" =~ (y|n) ]]; do
	read -rp 'Use alternative range of FAKE IP addresses? [y/n]: ' -e -i y ALTERNATIVE_FAKE_IP
done
echo
until [[ "$OPENVPN_BACKUP_UDP" =~ (y|n) ]]; do
	read -rp 'Use UDP ports 80, 443, 504, 508 as backup for OpenVPN connections? [y/n]: ' -e -i y OPENVPN_BACKUP_UDP
done
echo
until [[ "$OPENVPN_BACKUP_TCP" =~ (y|n) ]]; do
	read -rp 'Use TCP ports 80, 443, 504, 508 as backup for OpenVPN connections? [y/n]: ' -e -i n OPENVPN_BACKUP_TCP
done
echo
until [[ "$WIREGUARD_BACKUP" =~ (y|n) ]]; do
	read -rp 'Use UDP ports 540, 580 as backup for WireGuard/AmneziaWG connections? [y/n]: ' -e -i y WIREGUARD_BACKUP
done
echo
until [[ "$OPENVPN_DUPLICATE" =~ (y|n) ]]; do
	read -rp 'Allow multiple clients connecting to OpenVPN using same profile file (*.ovpn)? [y/n]: ' -e -i y OPENVPN_DUPLICATE
done
echo
until [[ "$OPENVPN_LOG" =~ (y|n) ]]; do
	read -rp 'Enable detailed logs and status in OpenVPN? [y/n]: ' -e -i n OPENVPN_LOG
done
echo
echo 'Warning! SSH protection may block your IP after 5 logins/minute!'
until [[ "$SSH_PROTECTION" =~ (y|n) ]]; do
	read -rp 'Enable SSH brute-force protection (replaces fail2ban and sshguard)? [y/n]: ' -e -i y SSH_PROTECTION
done
echo
echo 'Warning! Attack protection may block VPN or third-party applications!'
until [[ "$ATTACK_PROTECTION" =~ (y|n) ]]; do
	read -rp 'Enable network attack protection? [y/n]: ' -e -i y ATTACK_PROTECTION
done
echo
echo 'Warning! Scan protection blocks ping and closed-port replies!'
until [[ "$SCAN_PROTECTION" =~ (y|n) ]]; do
	read -rp 'Enable network scan protection? [y/n]: ' -e -i y SCAN_PROTECTION
done
echo
echo 'Warning! Flood protection limits new connections and DNS queries per VPN client!'
until [[ "$FLOOD_PROTECTION" =~ (y|n) ]]; do
	read -rp 'Enable VPN client flood protection? [y/n]: ' -e -i y FLOOD_PROTECTION
done
echo
echo 'Warning! Torrent guard blocks VPN traffic for 1 minute on torrent detection!'
until [[ "$TORRENT_GUARD" =~ (y|n) ]]; do
	read -rp $'Enable torrent guard for \001\e[1;32m\002full VPN\001\e[0m\002? [y/n]: ' -e -i y TORRENT_GUARD
done
echo
until [[ "$RESTRICT_FORWARD" =~ (y|n) ]]; do
	read -rp $'Restrict forwarding in \001\e[1;32m\002AntiZapret VPN\001\e[0m\002 to IPs from config/forward-ips.txt and result/route-ips.txt? [y/n]: ' -e -i y RESTRICT_FORWARD
done
echo
until [[ "$CLIENT_ISOLATION" =~ (y|n) ]]; do
	read -rp $'Enable \001\e[1;32m\002all VPN\001\e[0m\002 client and server isolation? [y/n]: ' -e -i y CLIENT_ISOLATION
done
echo
# Dual-Stack / Egress-Guard / Reverse-Tunnel (az-guard/) - наши доработки: по умолчанию ВЫКЛЮЧЕНЫ и не спрашиваются.
# Включаются позже из панели (AntiZapret -> «Дополнительные возможности») или командой az-guard-install.sh (см. README).
# Задать при установке: AZ_DUALSTACK=y AZ_EGRESS_GUARD=y AZ_REVERSE_TUNNEL=y ./setup.sh; спросить, как раньше: AZ_ASK_EXTRAS=y ./setup.sh
# При --update уже сохранённые ответы остаются как есть.
if [[ "$AZ_ASK_EXTRAS" != 'y' ]]; then
	AZ_DUALSTACK="${AZ_DUALSTACK:-n}"; AZ_EGRESS_GUARD="${AZ_EGRESS_GUARD:-n}"; AZ_REVERSE_TUNNEL="${AZ_REVERSE_TUNNEL:-n}"
	for v in IPV6_PROFILE_OPENVPN IPV6_PROFILE_WG IPV6_PROFILE_AWG2 IPV6_PROFILE_AWG3; do
		[[ "${!v}" =~ ^(ipv4|dual)$ ]] || printf -v "$v" dual
	done
else
	echo 'Info: IPv6 Dual-Stack needs working NATIVE IPv6 on this server (checked during install; without it stays off)'
fi
until [[ "$AZ_DUALSTACK" =~ (y|n) ]]; do
	read -rp 'Enable IPv6 Dual-Stack (IPv6 routes, ip -6 rules, ip6tables for all VPN layers)? [y/n]: ' -e -i n AZ_DUALSTACK
done
echo
# IPv6 для новых клиентов по протоколам: dual - клиент получает IPv4 и IPv6, ipv4 - только IPv4.
# OpenVPN получает адрес сервера автоматически (server-ipv6), WireGuard/AmneziaWG - адрес в конфиге клиента.
# Отдельным клиентам профиль можно менять в config/ipv6-profile.txt или в панели
if [[ "$AZ_DUALSTACK" == 'y' ]]; then
	for v in 'IPV6_PROFILE_OPENVPN:OpenVPN' 'IPV6_PROFILE_WG:WireGuard/AmneziaWG 1.5' 'IPV6_PROFILE_AWG2:AmneziaWG 2.0' 'IPV6_PROFILE_AWG3:AmneziaWG 3.0'; do
		name="${v%%:*}"
		until [[ "${!name}" =~ ^(ipv4|dual)$ ]]; do
			read -rp "IPv6 for new ${v#*:} clients: dual (IPv4 + IPv6) or ipv4 (IPv4 only)? [dual/ipv4]: " -e -i dual "$name"
		done
	done
	echo
fi
# Egress-Guard имеет смысл только если трафик слоёв уходит в Proton/WARP (охват WARP выбран выше)
if [[ "$ANTIZAPRET_WARP" != '1' || "$VPN_WARP" != '1' ]]; then
	echo 'Info: Egress-Guard blocks traffic leaking past the Proton/WARP exit tunnel; rules are applied with a 300 s auto-rollback'
	until [[ "$AZ_EGRESS_GUARD" =~ (y|n) ]]; do
		read -rp 'Enable Egress-Guard (leak protection + exit auto-failover)? [y/n]: ' -e -i n AZ_EGRESS_GUARD
	done
	echo
else
	AZ_EGRESS_GUARD=n
fi
until [[ "$AZ_REVERSE_TUNNEL" =~ (y|n) ]]; do
	read -rp 'Prepare Reverse-Tunnel template (the tunnel itself is created later from AdminPanel)? [y/n]: ' -e -i n AZ_REVERSE_TUNNEL
done
echo
# При обновлении доменные имена берём из setup как есть (пустое значение - тоже ответ)
if [[ "$AZ_UPDATE" != 'y' && "$AZ_AUTO" != 'y' ]]; then
	while read -rp 'Enter valid domain name for this OpenVPN server or press Enter to skip: ' -e OPENVPN_HOST
	do
		[[ -z "$OPENVPN_HOST" ]] && break
		[[ -n $(getent ahostsv4 "$OPENVPN_HOST") ]] && break
	done
	echo
	while read -rp 'Enter valid domain name for this WireGuard/AmneziaWG server or press Enter to skip: ' -e WIREGUARD_HOST
	do
		[[ -z "$WIREGUARD_HOST" ]] && break
		[[ -n $(getent ahostsv4 "$WIREGUARD_HOST") ]] && break
	done
	echo
fi
until [[ "$ROUTE_ALL" =~ (y|n) ]]; do
	read -rp $'Route all domains via \001\e[1;32m\002AntiZapret VPN\001\e[0m\002, excluding Russian domains and config/exclude-hosts.txt? [y/n]: ' -e -i n ROUTE_ALL
done
echo
until [[ "$CLOUDFLARE_INCLUDE" =~ (y|n) ]]; do
	read -rp $'Include Cloudflare IPs in \001\e[1;32m\002AntiZapret VPN\001\e[0m\002? [y/n]: ' -e -i y CLOUDFLARE_INCLUDE
done
echo
until [[ "$TELEGRAM_INCLUDE" =~ (y|n) ]]; do
	read -rp $'Include Telegram IPs in \001\e[1;32m\002AntiZapret VPN\001\e[0m\002? [y/n]: ' -e -i y TELEGRAM_INCLUDE
done
echo
until [[ "$WHATSAPP_INCLUDE" =~ (y|n) ]]; do
	read -rp $'Include WhatsApp IPs in \001\e[1;32m\002AntiZapret VPN\001\e[0m\002? [y/n]: ' -e -i y WHATSAPP_INCLUDE
done
echo
until [[ "$FASTLY_INCLUDE" =~ (y|n) ]]; do
	read -rp $'Include Fastly IPs in \001\e[1;32m\002AntiZapret VPN\001\e[0m\002? [y/n]: ' -e -i y FASTLY_INCLUDE
done
echo

# Узлы с двумя и более IP: входной (клиентские конфиги), выходные для AntiZapret и полного VPN.
# Пусто = автоопределение. При обновлении/--auto не спрашиваем: значения берутся из окружения или setup.
if [[ "$AZ_UPDATE" != 'y' && "$AZ_AUTO" != 'y' ]]; then
	for v in 'DEFAULT_IP_SET:default input/output IP' 'ANTIZAPRET_OUT_IP_SET:AntiZapret VPN out IP' 'VPN_OUT_IP_SET:full VPN out IP'; do
		name="${v%%:*}"
		while read -rp "Enter ${v#*:} or press Enter to auto-detect: " -e "$name"; do
			[[ -z "${!name}" || -n $(getent ahostsv4 "${!name}") ]] && break
		done
		echo
	done
fi
echo 'Packages usually not needed on a VPN server (snapd, rsyslog, apparmor, fwupd, udisks2, cups, bluez, ...)'
echo 'use memory, but other software on this server may need them. Choose "n" if you are not sure'
until [[ "$REMOVE_PACKAGES" =~ ^(y|n)$ ]]; do
	read -rp 'Remove these packages? [y/n]: ' -e -i n REMOVE_PACKAGES
done
echo
until [[ "$CLEAN_LOGS" =~ ^(y|n)$ ]]; do
	read -rp 'Delete old system logs (journal and /var/log) to free disk space? [y/n]: ' -e -i n CLEAN_LOGS
done
echo
echo 'Installation, please wait...'

if [[ "$CLEAN_LOGS" == 'y' ]]; then
	journalctl --vacuum-size=1B -q
	find /var/log -name "*.gz" -delete
	find /var/log -name "*.1" -delete
	find /var/log -type f -exec truncate -s 0 {} +
fi

# На первой установке (и на переустановке до появления AmneziaWG 2) часть этих юнитов
# ещё не существует - systemctl тогда пишет красным "Unit file ... does not exist" в stderr,
# хотя это не ошибка, а норма. 2>/dev/null || true гасит это сообщение и не даёт коду
# возврата что-либо сломать (script в этом месте ещё выполняется без set -e).
systemctl disable --now kresd@1 2>/dev/null || true
systemctl disable --now kresd@2 2>/dev/null || true
systemctl disable --now kresd@3 2>/dev/null || true
systemctl disable --now antizapret 2>/dev/null || true
systemctl disable --now antizapret-update.timer 2>/dev/null || true
systemctl disable --now antizapret-update 2>/dev/null || true
systemctl disable --now openvpn-server@antizapret-udp 2>/dev/null || true
systemctl disable --now openvpn-server@vpn-udp 2>/dev/null || true
systemctl disable --now openvpn-server@antizapret-tcp 2>/dev/null || true
systemctl disable --now openvpn-server@vpn-tcp 2>/dev/null || true
systemctl disable --now wg-quick@antizapret 2>/dev/null || true
systemctl disable --now wg-quick@vpn 2>/dev/null || true
systemctl disable --now amneziawg@antizapret2 2>/dev/null || true
systemctl disable --now amneziawg@vpn2 2>/dev/null || true
# warpscout мониторит только Cloudflare WARP - если сервер раньше ставился с
# WARP_PROVIDER=cloudflare, а теперь переустанавливается на Proton (или наоборот
# отключает WARP), таймер без этой строки остаётся висеть включённым от старого
# запуска, хотя ниже он либо не переустанавливается заново, либо получает новый
# аккаунт - актуальное состояние решает блок с WARP_PROVIDER ниже, а не история.
systemctl disable --now warpscout-refresh.timer 2>/dev/null || true

# Мешают работе: ufw и firewalld ставят свои правила поверх правил AntiZapret, openvpn-dco-dkms - старый модуль DCO
for AZ_PKG in ufw firewalld openvpn-dco-dkms; do
	dpkg -s "$AZ_PKG" &>/dev/null && apt-get purge -y "$AZ_PKG"
done

if [[ "$REMOVE_PACKAGES" == 'y' ]]; then
	for AZ_PKG in \
		apparmor apport modemmanager snapd upower multipath-tools rsyslog udisks2 tuned sysstat acpid fwupd \
		watchdog pcscd packagekit thermald open-iscsi ubuntu-drivers-common avahi-daemon accountsservice \
		bolt plymouth popularity-contest whoopsie landscape-common canonical-livepatch ppp speech-dispatcher \
		brltty bluez bluetooth wpasupplicant cups cups-browsed cups-client cups-daemon cups-common \
		nfs-common rpcbind cifs-utils ntfs-3g os-prober laptop-detect powermgmt-base xdg-user-dirs \
		update-notifier-common at spice-vdagent libnss-mdns byobu ubuntu-advantage-tools ubuntu-pro-client \
		pollinate secureboot-db telnet inetutils-telnet ftp tnftp lxd-installer lxd-agent-loader; do
		dpkg -s "$AZ_PKG" &>/dev/null && apt-get purge -y "$AZ_PKG"
	done
elif [[ -d /etc/apparmor.d ]]; then
	# AppArmor остаётся, выключаются только его профили openvpn и wg (есть в Ubuntu новее 24.04):
	# они не дают службам запускать up.sh и читать наши каталоги
	mkdir -p /etc/apparmor.d/disable
	for AZ_PROFILE in openvpn wg wg-quick; do
		[[ -f "/etc/apparmor.d/$AZ_PROFILE" ]] && apparmor_parser -R "/etc/apparmor.d/$AZ_PROFILE" 2>/dev/null
		ln -sf "/etc/apparmor.d/$AZ_PROFILE" "/etc/apparmor.d/disable/$AZ_PROFILE"
	done
fi

# Отключим ненужные службы
systemctl disable --now ifupdown-wait-online 2>/dev/null || true
systemctl disable --now setvtrgb 2>/dev/null || true
systemctl disable --now e2scrub_reap 2>/dev/null || true
systemctl disable --now systemd-pstore 2>/dev/null || true
#systemctl disable --now networkd-dispatcher
#systemctl disable --now secureboot-db

if [[ "$SSH_PROTECTION" == 'y' ]]; then
	apt-get purge -y fail2ban || true
	apt-get purge -y sshguard || true
fi

rm -rf /var/cache/knot-resolver/*
rm -rf /var/cache/knot-resolver2/*
rm -rf /var/cache/knot-resolver3/*

rm -rf /etc/openvpn/server/*
rm -rf /etc/openvpn/client/*
rm -rf /etc/wireguard/templates/*

make -C /usr/local/src/openvpn uninstall
rm -rf /usr/local/src/openvpn

sysctl -w net.ipv6.conf.all.disable_ipv6=0
sysctl -w net.ipv6.conf.default.disable_ipv6=0
sysctl -w net.ipv6.conf.lo.disable_ipv6=0
sysctl -w net.ipv6.conf.all.forwarding=1
sysctl -w net.ipv6.conf.all.proxy_ndp=1

[[ -f /etc/sysctl.conf ]] && sed -i '/^$/!{/^#/!d}' /etc/sysctl.conf

echo 'nf_conntrack' > /etc/modules-load.d/nf_conntrack.conf

set -e

handle_error() {
	echo "$OS $VERSION $(uname -r) $(date --iso-8601=seconds)"
	echo -e "\e[1;31mError at line $2: $3 (exit code $1)\e[0m"
	exit 1
}
trap 'handle_error $? $LINENO "$BASH_COMMAND"' ERR

rm -rf /etc/apt/sources.list.d/cznic-labs-knot-resolver.list
rm -rf /etc/apt/sources.list.d/openvpn-aptrepo.list
rm -rf /etc/apt/sources.list.d/backports.list
export DEBIAN_FRONTEND=noninteractive
# Пакет amneziawg-dkms из PPA Amnezia (ставился вручную) собирается под каждое новое ядро и роняет
# dpkg, если сборка не удалась (так было с 7.0.0-38). Модуль ставит awg-kmod.sh ниже, пакет не нужен
if dpkg -s amneziawg-dkms &>/dev/null; then
	apt-get purge -y amneziawg-dkms || dpkg --purge --force-all amneziawg-dkms
fi
apt-get update
if [[ "$AZ_UPDATE" == 'y' ]]; then
	# apt-get upgrade обновляет установленное, но новых пакетов не ставит; новое ядро ставится ниже
	# через метапакет ядра и остаётся, только если под него собрался модуль AmneziaWG (awg-kmod.sh)
	apt-get upgrade -y --fix-missing
else
	apt-get dist-upgrade -y --fix-missing
fi
apt-get install -y curl gpg

mkdir -p /etc/apt/keyrings

fetch https://pkg.labs.nic.cz/gpg -o /etc/apt/keyrings/cznic-labs-pkg.gpg
echo "deb [signed-by=/etc/apt/keyrings/cznic-labs-pkg.gpg] https://pkg.labs.nic.cz/knot-resolver $CODENAME main" > /etc/apt/sources.list.d/cznic-labs-knot-resolver.list

fetch https://swupdate.openvpn.net/repos/repo-public.gpg | gpg --yes --dearmor -o /etc/apt/keyrings/openvpn-repo-public.gpg
echo "deb [signed-by=/etc/apt/keyrings/openvpn-repo-public.gpg] https://build.openvpn.net/debian/openvpn/release/2.7 $CODENAME main" > /etc/apt/sources.list.d/openvpn-aptrepo.list

if [[ "$OS" == 'debian' ]]; then
	echo "deb http://deb.debian.org/debian $CODENAME-backports main" > /etc/apt/sources.list.d/backports.list
fi

apt-get update
INSTALL=
# Метапакеты ядра закреплены (apt-mark hold, см. awg-kmod.sh ниже): ядро меняет только этот скрипт.
# Новейшее ядро ставится и при установке, и при --update, а awg-kmod.sh prune удаляет его, если
# под него не собрался модуль AmneziaWG - тогда сервер остаётся на текущем ядре с модулем
if [[ "$OS" == 'ubuntu' ]] && (( VERSION < 26 )); then
	KERNEL_META="linux-generic-hwe-${VERSION}.04 linux-image-generic-hwe-${VERSION}.04 linux-headers-generic-hwe-${VERSION}.04"
	INSTALL="linux-generic-hwe-${VERSION}.04"
elif [[ "$OS" == 'ubuntu' ]]; then
	KERNEL_META="linux-generic linux-image-generic linux-headers-generic"
	INSTALL="linux-generic"
elif (( VERSION < 14 )); then
	KERNEL_META="linux-image-$ARCH linux-headers-$ARCH"
	INSTALL="-t $CODENAME-backports linux-image-$ARCH linux-headers-$ARCH"
else
	KERNEL_META="linux-image-$ARCH linux-headers-$ARCH"
	INSTALL="linux-image-$ARCH linux-headers-$ARCH"
fi
apt-mark unhold $KERNEL_META &>/dev/null || true
apt-get install -y $INSTALL build-essential git make openvpn iptables nftables easy-rsa gawk knot-resolver idn sipcalc python3-pip wireguard diffutils socat lua-cqueues ipset irqbalance unattended-upgrades jq iproute2 dkms conntrack
# Общая служба openvpn не нужна: серверы запускаются через openvpn-server@
systemctl disable --now openvpn 2>/dev/null || true
# Заголовки текущего ядра для сборки модуля AmneziaWG; старого ядра в репозитории может уже не быть
apt-get install -y "linux-headers-$(uname -r)" || true
apt-get autoremove --purge -y
apt-get clean

dpkg-reconfigure -f noninteractive unattended-upgrades
git config --global http.version HTTP/1.1

# AmneziaWG 2 (amneziawg-go, userspace) - собирается нативно вместе с основным VPN
NEED_GO=y
if command -v go &>/dev/null; then
	GOMINOR="$(go version | grep -oP 'go1\.\K[0-9]+')"
	[[ "$GOMINOR" -ge 24 ]] && NEED_GO=n
fi
if [[ "$NEED_GO" == 'y' ]]; then
	GO_VER="$(fetch 'https://go.dev/dl/?mode=json' | grep -oP '"version":\s*"\Kgo[0-9.]+' | head -1)" || true
	GO_VER="${GO_VER:-go1.24.4}"
	[[ "$ARCH" == 'arm64' ]] && GOARCH='arm64' || GOARCH='amd64'
	fetch "https://dl.google.com/go/${GO_VER}.linux-${GOARCH}.tar.gz" -o /tmp/go.tar.gz
	rm -rf /usr/local/go
	tar -C /usr/local -xzf /tmp/go.tar.gz
	rm -f /tmp/go.tar.gz
	ln -sf /usr/local/go/bin/go /usr/local/bin/go
fi

systemctl disable --now amneziawg@antizapret2 2>/dev/null || true
systemctl disable --now amneziawg@vpn2 2>/dev/null || true

rm -rf /tmp/amneziawg-go
git_clone --depth=1 https://github.com/amnezia-vpn/amneziawg-go.git /tmp/amneziawg-go
make -C /tmp/amneziawg-go
install -m 755 /tmp/amneziawg-go/amneziawg-go /usr/local/bin/amneziawg-go

rm -rf /tmp/amneziawg-tools
git_clone --depth=1 https://github.com/amnezia-vpn/amneziawg-tools.git /tmp/amneziawg-tools
make -C /tmp/amneziawg-tools/src
make -C /tmp/amneziawg-tools/src install PREFIX=/usr/local

rm -rf /tmp/amneziawg-go /tmp/amneziawg-tools

rm -rf /tmp/dnslib
git_clone --depth 1 https://github.com/paulc/dnslib.git /tmp/dnslib
PIP_BREAK_SYSTEM_PACKAGES=1 python3 -m pip install --force-reinstall --user /tmp/dnslib

rm -rf /tmp/antizapret
# AZ_BRANCH - ветка форка для проверки изменений до слияния в main
git_clone -b "${AZ_BRANCH:-main}" https://github.com/shax0491/AntiZapret-VPN_new.git /tmp/antizapret

cp /root/antizapret/config/*.txt /tmp/antizapret/setup/root/antizapret/config/ 2>/dev/null || true
cp /root/antizapret/custom*.sh /tmp/antizapret/setup/root/antizapret/ 2>/dev/null || true
# 4pda-native.sh вызывается из custom-up.sh/custom-down.sh, banned_clients - заблокированные клиенты OpenVPN (без .txt)
cp /root/antizapret/4pda-native.sh /tmp/antizapret/setup/root/antizapret/ 2>/dev/null || true
cp /root/antizapret/config/banned_clients /tmp/antizapret/setup/root/antizapret/config/ 2>/dev/null || true
cp /etc/knot-resolver/*.lua /tmp/antizapret/setup/etc/knot-resolver/ 2>/dev/null || true

shopt -s nullglob
BACKUP_FILES=(/root/backup*.tar.gz)
shopt -u nullglob
if (( ${#BACKUP_FILES[@]} > 0 )); then
	rm -rf /root/easyrsa3
	rm -rf /root/wireguard
	rm -rf /root/amneziawg
	rm -rf /root/amneziawg3
	rm -rf /root/config
	rm -rf /root/knot-resolver
	rm -rf /root/custom
fi

(( ${#BACKUP_FILES[@]} > 0 )) && tar -xzf /root/backup*.tar.gz || true
rm -f /root/backup*.tar.gz || true

mkdir -p /tmp/antizapret/setup/etc/openvpn/easyrsa3
cp -r /root/easyrsa3/* /tmp/antizapret/setup/etc/openvpn/easyrsa3/ 2>/dev/null || true
cp /root/wireguard/* /tmp/antizapret/setup/etc/wireguard/ 2>/dev/null || true
# AWG 2.0 и 3.1: ключи сервера и клиенты. Ниже они создаются заново, только если этих файлов ещё нет
if (( ${#BACKUP_FILES[@]} > 0 )); then
	[[ -d /root/amneziawg ]] && install -d -m 700 /etc/amneziawg && cp -p /root/amneziawg/* /etc/amneziawg/ 2>/dev/null
	[[ -d /root/amneziawg3 ]] && install -d -m 700 /etc/amnezia/amneziawg3 && cp -p /root/amneziawg3/* /etc/amnezia/amneziawg3/ 2>/dev/null
	rm -rf /root/amneziawg /root/amneziawg3
fi
cp /root/config/* /tmp/antizapret/setup/root/antizapret/config/ 2>/dev/null || true
cp /root/knot-resolver/* /tmp/antizapret/setup/etc/knot-resolver/ 2>/dev/null || true
cp /root/custom/* /tmp/antizapret/setup/root/antizapret/ 2>/dev/null || true

rm -rf /root/easyrsa3
rm -rf /root/wireguard
rm -rf /root/config
rm -rf /root/knot-resolver
rm -rf /root/custom

echo "SETUP_DATE=$(date --iso-8601=seconds)
OPENVPN_UDP_ENABLE=$OPENVPN_UDP_ENABLE
OPENVPN_TCP_ENABLE=$OPENVPN_TCP_ENABLE
WIREGUARD_ENABLE=$WIREGUARD_ENABLE
OPENVPN_PATCH=$OPENVPN_PATCH
OPENVPN_DCO=$OPENVPN_DCO
AWG2_MASQUERADE=$AWG2_MASQUERADE
WARP_PROVIDER=$WARP_PROVIDER
WARP_MTU=$WARP_MTU
WARP_PROTECTION=$WARP_PROTECTION
ANTIZAPRET_WARP_DNS=${ANTIZAPRET_WARP_DNS:-n}
ANTIZAPRET_WARP=$ANTIZAPRET_WARP
ANTIZAPRET_WARP_PRIVATE_KEY=$ANTIZAPRET_WARP_PRIVATE_KEY
ANTIZAPRET_WARP_PUBLIC_KEY=$ANTIZAPRET_WARP_PUBLIC_KEY
ANTIZAPRET_WARP_ENDPOINT=$ANTIZAPRET_WARP_ENDPOINT
ANTIZAPRET_WARP_ADDRESS=$ANTIZAPRET_WARP_ADDRESS
VPN_WARP=$VPN_WARP
VPN_WARP_PRIVATE_KEY=$VPN_WARP_PRIVATE_KEY
VPN_WARP_PUBLIC_KEY=$VPN_WARP_PUBLIC_KEY
VPN_WARP_ENDPOINT=$VPN_WARP_ENDPOINT
VPN_WARP_ADDRESS=$VPN_WARP_ADDRESS
PROTON_ANTIZAPRET_PRIVATE_KEY=$PROTON_ANTIZAPRET_PRIVATE_KEY
PROTON_ANTIZAPRET_PUBLIC_KEY=$PROTON_ANTIZAPRET_PUBLIC_KEY
PROTON_ANTIZAPRET_ADDRESS=$PROTON_ANTIZAPRET_ADDRESS
PROTON_ANTIZAPRET_ENDPOINT_HOST=$PROTON_ANTIZAPRET_ENDPOINT_HOST
PROTON_ANTIZAPRET_ENDPOINT_PORT=$PROTON_ANTIZAPRET_ENDPOINT_PORT
PROTON_VPN_PRIVATE_KEY=$PROTON_VPN_PRIVATE_KEY
PROTON_VPN_PUBLIC_KEY=$PROTON_VPN_PUBLIC_KEY
PROTON_VPN_ADDRESS=$PROTON_VPN_ADDRESS
PROTON_VPN_ENDPOINT_HOST=$PROTON_VPN_ENDPOINT_HOST
PROTON_VPN_ENDPOINT_PORT=$PROTON_VPN_ENDPOINT_PORT
DNS_WARP=$DNS_WARP
DNS_WARP_PRIVATE_KEY=$DNS_WARP_PRIVATE_KEY
DNS_WARP_PUBLIC_KEY=$DNS_WARP_PUBLIC_KEY
DNS_WARP_ENDPOINT=$DNS_WARP_ENDPOINT
DNS_WARP_ADDRESS=$DNS_WARP_ADDRESS
ANTIZAPRET_DNS=$ANTIZAPRET_DNS
VPN_DNS=$VPN_DNS
ANTIZAPRET_ADBLOCK=$ANTIZAPRET_ADBLOCK
VPN_ADBLOCK=$VPN_ADBLOCK
ALTERNATIVE_CLIENT_IP=$ALTERNATIVE_CLIENT_IP
ALTERNATIVE_FAKE_IP=$ALTERNATIVE_FAKE_IP
OPENVPN_BACKUP_UDP=$OPENVPN_BACKUP_UDP
OPENVPN_BACKUP_TCP=$OPENVPN_BACKUP_TCP
WIREGUARD_BACKUP=$WIREGUARD_BACKUP
OPENVPN_DUPLICATE=$OPENVPN_DUPLICATE
OPENVPN_LOG=$OPENVPN_LOG
SSH_PROTECTION=$SSH_PROTECTION
ATTACK_PROTECTION=$ATTACK_PROTECTION
SCAN_PROTECTION=$SCAN_PROTECTION
FLOOD_PROTECTION=$FLOOD_PROTECTION
TORRENT_GUARD=$TORRENT_GUARD
RESTRICT_FORWARD=$RESTRICT_FORWARD
CLIENT_ISOLATION=$CLIENT_ISOLATION
AZ_DUALSTACK=$AZ_DUALSTACK
IPV6_PROFILE_DEFAULT=${IPV6_PROFILE_DEFAULT:-dual}
IPV6_PROFILE_OPENVPN=${IPV6_PROFILE_OPENVPN:-dual}
IPV6_PROFILE_WG=${IPV6_PROFILE_WG:-dual}
IPV6_PROFILE_AWG2=${IPV6_PROFILE_AWG2:-dual}
IPV6_PROFILE_AWG3=${IPV6_PROFILE_AWG3:-dual}
AZ_EGRESS_GUARD=$AZ_EGRESS_GUARD
AZ_REVERSE_TUNNEL=$AZ_REVERSE_TUNNEL
OPENVPN_HOST=$OPENVPN_HOST
WIREGUARD_HOST=$WIREGUARD_HOST
ROUTE_ALL=$ROUTE_ALL
DISCORD_INCLUDE=$DISCORD_INCLUDE
CLOUDFLARE_INCLUDE=$CLOUDFLARE_INCLUDE
TELEGRAM_INCLUDE=$TELEGRAM_INCLUDE
WHATSAPP_INCLUDE=$WHATSAPP_INCLUDE
FASTLY_INCLUDE=$FASTLY_INCLUDE
ROBLOX_INCLUDE=$ROBLOX_INCLUDE
AMAZON_INCLUDE=$AMAZON_INCLUDE
HETZNER_INCLUDE=$HETZNER_INCLUDE
DIGITALOCEAN_INCLUDE=$DIGITALOCEAN_INCLUDE
OVH_INCLUDE=$OVH_INCLUDE
GOOGLE_INCLUDE=$GOOGLE_INCLUDE
AKAMAI_INCLUDE=$AKAMAI_INCLUDE
RECONNECT_WARP=${RECONNECT_WARP:-n}
CLEAR_HOSTS=y
TXQUEUELEN=10000
MTU=$VPN_MTU
DEFAULT_INTERFACE=
DEFAULT_IP=$DEFAULT_IP_SET
ANTIZAPRET_OUT_INTERFACE=
ANTIZAPRET_OUT_IP=$ANTIZAPRET_OUT_IP_SET
VPN_OUT_INTERFACE=
VPN_OUT_IP=$VPN_OUT_IP_SET
CLIENT_IP=
FAKE_IP=" > /tmp/antizapret/setup/root/antizapret/setup

# Ключи IPv6, которых нет в шаблоне (режим IPv6, выход через Proton/relay): при --update setup пишется заново, без этого они терялись
if [[ "$AZ_UPDATE" == 'y' && -f /root/antizapret/setup ]]; then
	grep -E '^(IPV6_MODE|IPV6_EGRESS|IPV6_PROTON_INTERFACE|IPV6_RELAY_INTERFACE|ENABLE_IPV6|OPENVPN_IPV6|PROTON_ANTIZAPRET_ADDRESS_IPV6|PROTON_VPN_ADDRESS_IPV6)=' /root/antizapret/setup >> /tmp/antizapret/setup/root/antizapret/setup || true
fi

mkdir -p /var/cache/knot-resolver
mkdir -p /var/cache/knot-resolver2
mkdir -p /var/cache/knot-resolver3

find /tmp/antizapret -type f -exec chmod 644 {} +
find /tmp/antizapret -type d -exec chmod 755 {} +
find /tmp/antizapret/setup/root/antizapret -type f -exec chmod +x {} +
find /tmp/antizapret/setup/etc/openvpn/server/scripts -type f -exec chmod +x {} +
chown -R knot-resolver:knot-resolver /var/cache/knot-resolver
chown -R knot-resolver:knot-resolver /var/cache/knot-resolver2
chown -R knot-resolver:knot-resolver /var/cache/knot-resolver3

rm -rf /root/antizapret
cp -r /tmp/antizapret/setup/* /
rm -rf /tmp/dnslib
# az-guard и mihomo лежат в корне репо (не в setup/): сохраняем до удаления клона, установщик вызывается ниже
rm -rf /root/antizapret/az-guard-src /root/antizapret/mihomo
cp -r /tmp/antizapret/az-guard /root/antizapret/az-guard-src 2>/dev/null || true
cp -r /tmp/antizapret/mihomo /root/antizapret/mihomo 2>/dev/null || true
rm -rf /tmp/antizapret

# Модуль ядра AmneziaWG для AmneziaWG 2 и 3: шифрование в ядре быстрее amneziawg-go (на 1-2 vCPU
# скорость VPN упирается в процессор). Без модуля всё работает через amneziawg-go, только медленнее.
# Ядра новее текущего, под которые модуль не собрался, удаляются (иначе после перезагрузки сервер
# остался бы без модуля), метапакеты ядра закрепляются: автообновления ядро не трогают
/root/antizapret/awg-kmod/awg-kmod.sh install || true
/root/antizapret/awg-kmod/awg-kmod.sh prune || true
# Ядро, с которым сервер загрузится (новейшее установленное)
AWG_BOOT_KERNEL="$(ls /boot | sed -n 's/^vmlinuz-//p' | sort -V | tail -1)"
/root/antizapret/awg-kmod/awg-kmod.sh has && AWG_KMOD=y || AWG_KMOD=n
apt-mark hold $KERNEL_META &>/dev/null || true
cat > /etc/apt/apt.conf.d/51az-kernel-hold <<'EOF'
// AntiZapret: ядро обновляет только setup.sh --update - он проверяет, что под новое ядро собирается модуль AmneziaWG
Unattended-Upgrade::Package-Blacklist { "linux-"; };
EOF
if [[ "$AWG_KMOD" == 'y' ]]; then
	# Загруженный модуль (старый или из PPA) меняем на новый: интерфейсы AmneziaWG 2 уже остановлены
	# выше (disable --now), AmneziaWG 3 перезапускается ниже
	systemctl stop awg3@awg1 2>/dev/null || true
	modprobe -r amneziawg 2>/dev/null || true
fi
if ! /root/antizapret/awg-kmod/awg-kmod.sh has "$AWG_BOOT_KERNEL"; then
	AWG_KMOD_WARNING="\n\e[1;33mAmneziaWG kernel module is not built for kernel $AWG_BOOT_KERNEL, AmneziaWG uses amneziawg-go (slower). See /var/log/awg-kmod.log\e[0m\n"
fi

# Обфускация AmneziaWG 2: в шаблонах Jc/Jmin/Jmax/S1-S4/H1-H4 - одни и те же
# магические числа на КАЖДОЙ установке AntiZapret (и одинаковые сразу у обоих
# интерфейсов antizapret2/vpn2 на одном сервере) - тривиальный DPI-отпечаток
# "это AntiZapret", а не случайная обфускация. Генерируем свой случайный набор
# на каждый интерфейс отдельно (порт по мотивам пресета "medium" из
# Kirito0098/az-awg2: H1-H4 - 4 непересекающихся диапазона >= 5, S1+56 != S2
# иначе init/response совпадут по размеру, Jc/Jmin/Jmax - "мусорный поезд"
# перед хендшейком). S1-S4/H1-H4 обязаны совпадать между сервером и клиентом -
# поэтому пишем один и тот же набор в оба файла (server + client) одного
# интерфейса.
awg2_rnd() {
	local min=$1 max=$2 r
	r=$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')
	echo $(( min + r % (max - min + 1) ))
}

awg2_gen_h_ranges() {
	local cap=2147483647 spread=500000
	local attempt start end prev_end ok width
	local -a starts
	for attempt in $(seq 1 40); do
		starts=()
		for _ in 1 2 3 4; do
			starts+=("$(awg2_rnd 5 $((cap - spread)))")
		done
		IFS=$'\n' starts=($(sort -n <<<"${starts[*]}")); unset IFS
		ok=1
		prev_end=0
		AWG2_H_RANGES=()
		for start in "${starts[@]}"; do
			if (( start <= prev_end )); then ok=0; break; fi
			width=$(awg2_rnd 1000 50000)
			end=$(( start + width ))
			(( end > cap )) && end=$cap
			if (( end <= start || start <= prev_end )); then ok=0; break; fi
			AWG2_H_RANGES+=("$start-$end")
			prev_end=$end
		done
		if (( ok == 1 )) && (( ${#AWG2_H_RANGES[@]} == 4 )); then
			return 0
		fi
	done
	AWG2_H_RANGES=('10-20000' '40000-60000' '80000-100000' '120000-140000')
}

# Заполняет AWG2_JC/JMIN/JMAX/S1-S4/H1-H4 свежим случайным набором (пресет
# "medium"). Вызывается отдельно на каждый интерфейс.
awg2_gen_obfuscation_set() {
	AWG2_JC=$(awg2_rnd 3 6)
	AWG2_JMIN=8
	AWG2_JMAX=80
	AWG2_S1=$(awg2_rnd 30 120)
	AWG2_S2=$(awg2_rnd 30 120)
	while (( AWG2_S1 + 56 == AWG2_S2 )); do
		AWG2_S2=$((AWG2_S2 + 1))
	done
	AWG2_S3=$(awg2_rnd 20 80)
	AWG2_S4=$(awg2_rnd 4 16)
	awg2_gen_h_ranges
	AWG2_H1=${AWG2_H_RANGES[0]}
	AWG2_H2=${AWG2_H_RANGES[1]}
	AWG2_H3=${AWG2_H_RANGES[2]}
	AWG2_H4=${AWG2_H_RANGES[3]}
}

awg2_apply_obfuscation() {
	sed -i \
		-e "s/^Jc = .*/Jc = $AWG2_JC/" \
		-e "s/^Jmin = .*/Jmin = $AWG2_JMIN/" \
		-e "s/^Jmax = .*/Jmax = $AWG2_JMAX/" \
		-e "s/^S1 = .*/S1 = $AWG2_S1/" \
		-e "s/^S2 = .*/S2 = $AWG2_S2/" \
		-e "s/^S3 = .*/S3 = $AWG2_S3/" \
		-e "s/^S4 = .*/S4 = $AWG2_S4/" \
		-e "s/^H1 = .*/H1 = $AWG2_H1/" \
		-e "s/^H2 = .*/H2 = $AWG2_H2/" \
		-e "s/^H3 = .*/H3 = $AWG2_H3/" \
		-e "s/^H4 = .*/H4 = $AWG2_H4/" \
		"$@"
}

# Берёт Jc/Jmin/Jmax/S1-S4/H1-H4 из уже работающего конфига сервера. Нужно при обновлении:
# ключи и пиры сервера setup.sh не трогает, а клиентские профили client.sh 4 пересобирает из
# шаблонов - новый случайный набор в шаблонах разошёлся бы с сервером, и все клиенты
# AmneziaWG 2 перестали бы подключаться.
awg2_load_obfuscation_set() {
	local conf="$1" k v
	[[ -f "$conf" ]] || return 1
	for k in Jc Jmin Jmax S1 S2 S3 S4 H1 H2 H3 H4; do
		v="$(awk -F' = ' -v k="$k" '$1 == k {print $2; exit}' "$conf")"
		[[ -n "$v" ]] || return 1
		printf -v "AWG2_${k^^}" '%s' "$v"
	done
}

for AWG2_IF in antizapret2 vpn2; do
	if [[ "$AZ_UPDATE" == 'y' ]] && awg2_load_obfuscation_set "/etc/amneziawg/$AWG2_IF.conf"; then
		echo "Update mode: keeping AmneziaWG 2 obfuscation of $AWG2_IF"
	else
		awg2_gen_obfuscation_set
	fi
	awg2_apply_obfuscation "/etc/amneziawg/templates/$AWG2_IF.conf" "/etc/amneziawg/templates/$AWG2_IF-client.conf"
done

# Файл setup содержит приватные ключи (WireGuard/AmneziaWG/Proton) в открытом виде -
# после chmod 644 {} + выше он мирового чтения, закрываем доступ только для root.
chmod 600 /root/antizapret/setup

if [[ "$ANTIZAPRET_DNS" != '1' ]]; then
	sed -i "s/local dns1 = 1/local dns1 = $ANTIZAPRET_DNS/" /etc/knot-resolver/kresd.conf
fi

# Настраиваем DNS в full VPN
# Баг апстрима: при VPN_DNS=1 (self-hosted, дефолт) выбор ANTIZAPRET_DNS не применялся к
# full VPN, даже если он был изменён с дефолтного - см. upstream commit ab9ae671 ("dns").
if [[ "$VPN_DNS" == '1' && "$ANTIZAPRET_DNS" != '1' ]]; then
	sed -i "s/local dns2 = 2/local dns2 = $ANTIZAPRET_DNS/" /etc/knot-resolver/kresd.conf
elif [[ "$VPN_DNS" == '3' ]]; then
	sed -i '/push "dhcp-option DNS 1\.1\.1\.1"/,+1c push "dhcp-option DNS 9.9.9.10"\npush "dhcp-option DNS 149.112.112.10"' /etc/openvpn/server/vpn*.conf
	sed -i 's/1\.1\.1\.1, 1\.0\.0\.1/9.9.9.10, 149.112.112.10/' /etc/wireguard/templates/vpn-client*.conf /etc/amneziawg/templates/vpn2-client.conf
elif [[ "$VPN_DNS" == '4' ]]; then
	sed -i '/push "dhcp-option DNS 1\.1\.1\.1"/,+1c push "dhcp-option DNS 77.88.8.8"\npush "dhcp-option DNS 77.88.8.1"' /etc/openvpn/server/vpn*.conf
	sed -i 's/1\.1\.1\.1, 1\.0\.0\.1/77.88.8.8, 77.88.8.1/' /etc/wireguard/templates/vpn-client*.conf /etc/amneziawg/templates/vpn2-client.conf
elif [[ "$VPN_DNS" == '5' ]]; then
	sed -i '/push "dhcp-option DNS 1\.1\.1\.1"/,+1c push "dhcp-option DNS 8.8.8.8"\npush "dhcp-option DNS 8.8.4.4"' /etc/openvpn/server/vpn*.conf
	sed -i 's/1\.1\.1\.1, 1\.0\.0\.1/8.8.8.8, 8.8.4.4/' /etc/wireguard/templates/vpn-client*.conf /etc/amneziawg/templates/vpn2-client.conf
elif [[ "$VPN_DNS" == '6' ]]; then
	sed -i '/push "dhcp-option DNS 1\.1\.1\.1"/,+1c push "dhcp-option DNS 94.140.14.14"\npush "dhcp-option DNS 94.140.15.15"' /etc/openvpn/server/vpn*.conf
	sed -i 's/1\.1\.1\.1, 1\.0\.0\.1/94.140.14.14, 94.140.15.15/' /etc/wireguard/templates/vpn-client*.conf /etc/amneziawg/templates/vpn2-client.conf
elif [[ "$VPN_DNS" == '7' ]]; then
	sed -i '/push "dhcp-option DNS 1\.1\.1\.1"/,+1c push "dhcp-option DNS 212.109.221.20"\npush "dhcp-option DNS 212.109.195.93"' /etc/openvpn/server/vpn*.conf
	sed -i 's/1\.1\.1\.1, 1\.0\.0\.1/212.109.221.20, 212.109.195.93/' /etc/wireguard/templates/vpn-client*.conf /etc/amneziawg/templates/vpn2-client.conf
elif [[ "$VPN_DNS" == '8' || "$VPN_DNS" == '9' ]]; then
	sed -i '/push "dhcp-option DNS 1\.1\.1\.1"/,+1c push "dhcp-option DNS 37.221.93.128"\npush "dhcp-option DNS 143.20.64.192"\npush "dhcp-option DNS 45.131.64.204"\npush "dhcp-option DNS 5.83.158.212"' /etc/openvpn/server/vpn*.conf
	sed -i 's/1\.1\.1\.1, 1\.0\.0\.1/37.221.93.128, 143.20.64.192, 45.131.64.204, 5.83.158.212/' /etc/wireguard/templates/vpn-client*.conf /etc/amneziawg/templates/vpn2-client.conf
fi

if [[ "$ALTERNATIVE_FAKE_IP" == 'n' ]]; then
	sed -i "s/198\.18\./${IP}\.30\./g" /root/antizapret/proxy.py
fi

if [[ "$ALTERNATIVE_CLIENT_IP" == 'y' ]]; then
	sed -i 's/10\./172\./g' /etc/knot-resolver/kresd.conf
	sed -i 's/10\./172\./g' /etc/openvpn/server/*.conf
	sed -i 's/10\./172\./g' /etc/wireguard/templates/*.conf
	sed -i 's/10\./172\./g' /etc/amneziawg/templates/*.conf
	find /etc/wireguard -name '*.conf' -exec sed -i 's/s = 10\./s = 172\./g' {} +
	find /etc/amneziawg -maxdepth 1 -name '*.conf' -exec sed -i 's/s = 10\./s = 172\./g' {} +
else
	find /etc/wireguard -name '*.conf' -exec sed -i 's/s = 172\./s = 10\./g' {} +
	find /etc/amneziawg -maxdepth 1 -name '*.conf' -exec sed -i 's/s = 172\./s = 10\./g' {} +
fi

# Запрещаем несколько одновременных подключений к OpenVPN для одного клиента
if [[ "$OPENVPN_DUPLICATE" == 'n' ]]; then
	sed -i '/duplicate-cn/s/^/#/' /etc/openvpn/server/*.conf
fi

if [[ "$OPENVPN_LOG" == 'y' ]]; then
	sed -i '/^#\(verb\|log\|status\)/s/^#//' /etc/openvpn/server/*.conf
fi

sed -i '/function policy\.PASS(state, _)/,/^end$/s/return state/return nil/' /usr/lib/knot-resolver/kres_modules/policy.lua
sed -i -z -E 's/policy\.DENY_MSG\([^)]*kres\.extended_error\.NOTSUP[^)]*\)/policy.DENY/g' /usr/lib/knot-resolver/kres_modules/policy.lua

/root/antizapret/doall.sh noclear

/root/antizapret/client.sh 4

systemctl enable kresd@1
systemctl enable kresd@2
systemctl enable kresd@3
systemctl enable antizapret
systemctl enable antizapret-update.timer
systemctl enable antizapret-update
if [[ "$WARP_PROVIDER" == 'cloudflare' && ( "$ANTIZAPRET_WARP" != '1' || "$VPN_WARP" != '1' ) ]]; then
	echo 'Installing warpscout (periodic WARP endpoint health check)...'
	fetch https://raw.githubusercontent.com/vernette/warpscout/master/install.sh | sh || true
	command -v warpscout &>/dev/null && warpscout register &>/dev/null || true
	systemctl enable warpscout-refresh.timer
	systemctl start warpscout-refresh.timer
fi
if [[ "$OPENVPN_UDP_ENABLE" == 'y' ]]; then
	systemctl enable openvpn-server@antizapret-udp
	systemctl enable openvpn-server@vpn-udp
fi
if [[ "$OPENVPN_TCP_ENABLE" == 'y' ]]; then
	systemctl enable openvpn-server@antizapret-tcp
	systemctl enable openvpn-server@vpn-tcp
fi
if [[ "$WIREGUARD_ENABLE" == 'y' ]]; then
	systemctl enable wg-quick@antizapret
	systemctl enable wg-quick@vpn
	systemctl enable amneziawg@antizapret2
	systemctl enable amneziawg@vpn2
	systemctl restart amneziawg@antizapret2
	systemctl restart amneziawg@vpn2

# AmneziaWG 3 (awg1, userspace amneziawg-go): антизапрет 10.9.0.0/24 и полный VPN 10.9.1.0/24 на одном интерфейсе.
# Не трогает AmneziaWG 2 (antizapret2/vpn2). Панель управляет через агент ноды (см. README, раздел AmneziaWG 3).
install -d -m 700 /etc/amnezia/amneziawg3
# MTU AmneziaWG 3 по умолчанию 1280: пакеты растут из-за паддинга транспорта, при большем MTU соединение фрагментируется и рвётся.
AWG3_S4=12
AWG3_MTU=1280
if [[ ! -s /etc/amnezia/amneziawg3/mtu ]]; then
	echo "$AWG3_MTU" > /etc/amnezia/amneziawg3/mtu
	chmod 644 /etc/amnezia/amneziawg3/mtu
fi
if [[ ! -f /etc/amnezia/amneziawg3/awg1.conf ]]; then
	awg genkey > /etc/amnezia/amneziawg3/server.key
	awg pubkey < /etc/amnezia/amneziawg3/server.key > /etc/amnezia/amneziawg3/server.pub
	AWG3_HPK="$(head -c 32 /dev/urandom | base64)"
	AWG3_S1=$((20 + RANDOM % 40)); AWG3_S2=$((20 + RANDOM % 40))
	AWG3_H_BASE=$((RANDOM * 10 + 1000))
	cat > /etc/amnezia/amneziawg3/awg1.conf <<EOF3
[Interface]
PrivateKey = $(cat /etc/amnezia/amneziawg3/server.key)
Address = 10.9.0.1/24
ListenPort = 51821
MTU = ${AWG3_MTU}
Jc = 4
Jmin = 8
Jmax = 80
S1 = ${AWG3_S1}
S2 = ${AWG3_S2}
S3 = 12
S4 = ${AWG3_S4}
H1 = ${AWG3_H_BASE}-$((AWG3_H_BASE + 1000))
H2 = $((AWG3_H_BASE + 2000))-$((AWG3_H_BASE + 3000))
H3 = $((AWG3_H_BASE + 4000))-$((AWG3_H_BASE + 5000))
H4 = $((AWG3_H_BASE + 6000))-$((AWG3_H_BASE + 7000))
HeaderProtectionKey = ${AWG3_HPK}
ContentPaddingAddition = 2
RandomTrailers = on
DisableCookies = on
EOF3
	chmod 600 /etc/amnezia/amneziawg3/awg1.conf /etc/amnezia/amneziawg3/server.key
fi
# Адрес для клиентов AWG 3 - тот же, что в конфигах AWG 2: WIREGUARD_HOST, иначе публичный IP.
# Список маршрутов агент берёт из /etc/wireguard/ips (тот же файл, что у AWG 2), копию не создаём.
AWG3_HOST="${WIREGUARD_HOST:-$(ip route get 1.2.3.4 2>/dev/null | grep -oP 'src \K\S+')}"
if [[ -n "$AWG3_HOST" ]]; then
	printf '%s\n' "$AWG3_HOST" > /etc/amnezia/amneziawg3/server_host
	chmod 644 /etc/amnezia/amneziawg3/server_host
fi
install -m 755 /root/antizapret/awg3/awg3-rules.sh /usr/local/sbin/awg3-rules.sh
install -m 755 /root/antizapret/awg3/awg3-up.sh /usr/local/sbin/awg3-up.sh
install -m 644 /root/antizapret/awg3/awg3@.service /etc/systemd/system/awg3@.service
systemctl daemon-reload
systemctl enable awg3@awg1
# awg3-rules.sh берёт цепочки iptables, которые создаёт antizapret.service; при чистой установке он стартует только после перезагрузки
if systemctl is-active --quiet antizapret; then
	systemctl restart awg3@awg1
fi
fi

ERRORS="$AWG_KMOD_WARNING"

if [[ "$OPENVPN_PATCH" != '1' ]]; then
	if ! /root/antizapret/patch-openvpn.sh "$OPENVPN_PATCH"; then
		ERRORS+="\n\e[1;31mAnti-censorship patch for OpenVPN has not installed!\e[0m Please run '/root/antizapret/patch-openvpn.sh' after rebooting\n"
	fi
fi

if [[ "$OPENVPN_DCO" == 'y' ]]; then
	if ! /root/antizapret/openvpn-dco.sh y; then
		ERRORS+="\n\e[1;31mOpenVPN DCO has not turn on!\e[0m Please run '/root/antizapret/openvpn-dco.sh y' after rebooting\n"
	fi
fi

if [[ -n "$ERRORS" ]]; then
	echo -e "$ERRORS"
fi

if [[ -z "$(swapon --show)" ]]; then
	set +e
	SWAPFILE=/swapfile
	SWAPSIZE=1024
	dd if=/dev/zero of=$SWAPFILE bs=1M count=$SWAPSIZE
	chmod 600 $SWAPFILE
	mkswap $SWAPFILE
	swapon $SWAPFILE
	echo $SWAPFILE none swap sw 0 0 >> /etc/fstab
fi

echo
if [[ "$AZ_UPDATE" != 'y' ]]; then
	if [[ "$AZ_DUALSTACK" == 'y' || "$AZ_EGRESS_GUARD" == 'y' || "$AZ_REVERSE_TUNNEL" == 'y' ]]; then
		echo 'Configuring Dual-Stack / Egress-Guard / Reverse-Tunnel...'
		if [[ -x /root/antizapret/az-guard-src/az-guard-install.sh ]]; then
			/root/antizapret/az-guard-src/az-guard-install.sh --dualstack "$AZ_DUALSTACK" --guard "$AZ_EGRESS_GUARD" --reverse "$AZ_REVERSE_TUNNEL" --yes \
				|| echo -e '\e[1;33mWarning! az-guard-install.sh finished with errors, see /var/log/az-guard-install.log\e[0m'
		else
			echo -e '\e[1;33mWarning! az-guard installer not found, skipping\e[0m'
		fi
	fi
fi
if [[ "$AZ_UPDATE" == 'y' ]]; then
	# Обновление без перезагрузки: службы, остановленные в начале (systemctl disable --now),
	# запускаем заново, клиенты переподключатся сами. Новое ядро (если поставилось и под него собрался
	# модуль AmneziaWG) включится при следующей перезагрузке.
	# Новые sysctl из 99-antizapret.conf: без перезагрузки они сами не применятся
	sysctl --system >/dev/null 2>&1 || true
	systemctl daemon-reload
	systemctl restart kresd@1 kresd@2 kresd@3
	systemctl restart antizapret
	systemctl start antizapret-update.timer
	for AZ_UNIT in openvpn-server@antizapret-udp openvpn-server@vpn-udp openvpn-server@antizapret-tcp openvpn-server@vpn-tcp wg-quick@antizapret wg-quick@vpn amneziawg@antizapret2 amneziawg@vpn2 awg3@awg1 warpscout-refresh.timer; do
		systemctl is-enabled --quiet "$AZ_UNIT" 2>/dev/null && systemctl restart "$AZ_UNIT"
	done
	if [[ "$AZ_DUALSTACK" == 'y' || "$AZ_EGRESS_GUARD" == 'y' || "$AZ_REVERSE_TUNNEL" == 'y' ]]; then
		echo 'Configuring Dual-Stack / Egress-Guard / Reverse-Tunnel...'
		if [[ -x /root/antizapret/az-guard-src/az-guard-install.sh ]]; then
			/root/antizapret/az-guard-src/az-guard-install.sh --dualstack "$AZ_DUALSTACK" --guard "$AZ_EGRESS_GUARD" --reverse "$AZ_REVERSE_TUNNEL" --yes \
				|| echo -e '\e[1;33mWarning! az-guard-install.sh finished with errors, see /var/log/az-guard-install.log\e[0m'
		else
			echo -e '\e[1;33mWarning! az-guard installer not found, skipping\e[0m'
		fi
	fi
	echo
	echo -e '\e[1;32mAntiZapret VPN + full VPN updated successfully!\e[0m'
	if [[ -n "$AWG_BOOT_KERNEL" && "$AWG_BOOT_KERNEL" != "$(uname -r)" ]]; then
		echo -e "\e[1;33mNew kernel $AWG_BOOT_KERNEL (with AmneziaWG module) is installed, reboot the server when convenient\e[0m"
	fi
	exit 0
fi
echo -e '\e[1;32mAntiZapret VPN + full VPN installed successfully!\e[0m'
[[ "$AZ_ASK_EXTRAS" == 'y' ]] || echo 'Optional extras (IPv6 Dual-Stack, Egress-Guard, Reverse-Tunnel) are not asked during install (off unless set by AZ_* variables); enable later from the admin panel (AntiZapret -> Additional features) or with az-guard/az-guard-install.sh, see README'
if [[ "$AZ_NO_REBOOT" == 'y' ]]; then
	echo -e '\e[1;33mReboot the server to finish the installation (AZ_NO_REBOOT=y)\e[0m'
	exit 0
fi
reboot
