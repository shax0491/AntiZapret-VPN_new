#!/usr/bin/env bash
# sync_full_vpn: при VPN_WARP=1 полный VPN пропускается до MARK/DROP, при 2 - снова под guard. Одноразовый netns, нужен root.
DIR="$(dirname "$(readlink -f "$0")")"
[ "${AZ_FULL_INNER:-}" = 1 ] || exec unshare -n env AZ_FULL_INNER=1 bash "$0" "$@"
# shellcheck source=az-common.sh
. "$DIR/az-common.sh"; APPLY=1; AZ_SETUP="$(mktemp)"; trap 'rm -f "$AZ_SETUP"' EXIT
iptables -w -t mangle -N "$MCHAIN"; iptables -w -t mangle -A "$MCHAIN" -i vpn -j MARK --set-mark 0x1f40
iptables -w -N "$CHAIN"; iptables -w -A "$CHAIN" -i vpn -j DROP
n(){ { iptables -w -t mangle -S "$MCHAIN"; iptables -w -S "$CHAIN"; } | grep -c -- '-s 10.*RETURN'; }
die(){ echo "[FAIL] $*"; exit 1; }
echo VPN_WARP=1 > "$AZ_SETUP"; sync_full_vpn; sync_full_vpn; [ "$(n)" = 4 ] || die "VPN_WARP=1: правил $(n), ждали 4"
iptables -w -S "$CHAIN" | sed -n '$p' | grep -q DROP || die "DROP не последний"
: > "$AZ_SETUP"; sync_full_vpn; [ "$(n)" = 4 ] || die "пустой setup изменил правила"
echo VPN_WARP=2 > "$AZ_SETUP"; sync_full_vpn; [ "$(n)" = 0 ] || die "VPN_WARP=2: правила остались"
echo "[PASS] полный VPN следует за VPN_WARP"
