#!/bin/bash
# Проверка warp-rpz.sh: исключённый домен из списка WARP не должен получать rpz-passthru (иначе уходит мимо AntiZapret)
set -e
d="$(mktemp -d)"; trap 'rm -rf "$d"' EXIT
mkdir -p "$d/result" "$d/config"
printf 'ANTIZAPRET_WARP=4\n' > "$d/setup"
: > "$d/config/warp-rpz.txt"
printf 'claude.ai\ncloudflare.com\n' > "$d/result/include-warp-hosts.txt"
printf 'cloudflare.com\nsub.claude.ai\n' > "$d/result/exclude-warp-hosts.txt"
# берём из скрипта только сборку файла: без записи в /etc/knot-resolver
sed -e "s#cd /root/antizapret#cd '$d'#" -e '/^cp "\$tmp" result\/warp.rpz/q' "$(dirname "$0")/../setup/root/antizapret/warp-rpz.sh" | tr -d '\r' | bash
out="$d/result/warp.rpz"
grep -qxF '*.claude.ai CNAME .' "$out"
if grep -q '^\(\*\.\)\?cloudflare.com ' "$out"; then echo 'FAIL: cloudflare.com остался в warp.rpz'; exit 1; fi
grep -qxF '*.sub.claude.ai CNAME rpz-passthru.' "$out"
echo OK
