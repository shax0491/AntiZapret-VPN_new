#!/usr/bin/env bash
# az-direct-ips.sh: адреса наших узлов и RU-реле клиенты AZ достигают напрямую (uplink), а не через Proton/WARP.
# Зачем: из Proton/WARP-выхода TCP до RU-реле не проходит (SYN не доходит), MTProxy за реле у клиента AZ «висит»,
# а kill-switch (AZ_EGRESS_GUARD) не даёт выйти иначе. Свои адреса скрывать от своих же узлов незачем.
# Список: /etc/az-guard.direct (по одному IPv4 в строке, # комментарии). Идемпотентно; зовётся из az-egress-guard-apply.sh.
DIR="$(dirname "$(readlink -f "$0")")"
. "$DIR/az-common.sh"
APPLY=1
load_conf
LIST=/etc/az-guard.direct
ipt_first(){ local t=$1 c=$2; shift 2   # RETURN/MASQUERADE обязан стоять ВЫШЕ MARK/DROP => -I 1, а не -A
  iptables -w -t "$t" -C "$c" "$@" 2>/dev/null || iptables -w -t "$t" -I "$c" 1 "$@"; }
# Метка 0x1f41 ставится nft-хуком up.sh на IPv4 доменов из config/include-direct-hosts.txt (выход с нативного IP узла).
# kill-switch такой трафик пропускает; маршрут - правило fwmark 0x1f41 -> main (приоритет 800)
ipt_first filter "$CHAIN" -m mark --mark 0x1f41 -j RETURN
ip -4 rule add fwmark 0x1f41 lookup main priority 800 2>/dev/null || true
[ -r "$LIST" ] || exit 0
for a in $(grep -v '^[[:space:]]*#' "$LIST" | tr -d '\r'); do
  [[ "$a" =~ ^[0-9.]+$ ]] || continue
  case " ${INGRESS_IPS:-} " in *" $a "*) continue;; esac
  ipt_first mangle "$MCHAIN" -d "$a" -j RETURN
  ipt_first mangle "$MCHAIN" -d "$a" -j MARK --set-xmark 0x1f41/0xffffffff   # встаёт ВЫШЕ RETURN: метка «напрямую» -> таблица main
  ipt_first filter "$CHAIN" -d "$a" -j RETURN
  for L in $LAYERS; do
    IFS=':' read -r _n _i v4s _v6 <<<"$L"
    for s in ${v4s//,/ }; do [ -n "$s" ] && ipt_first nat "$NCHAIN" -s "$s" -d "$a" -j MASQUERADE; done
  done
done
ip -4 rule add fwmark 0x1f41 lookup main priority 800 2>/dev/null || true   # метка 0x1f41 -> main (uplink), раньше fwmark 0x1f40 -> Proton
echo "az-direct-ips: ok"
