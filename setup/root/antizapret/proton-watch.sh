#!/bin/bash
# Сторож Proton/WARP-туннелей узла: раз в минуту рукопожатие и реальный выход через каждый интерфейс.
# Сбой подтверждается повторной проверкой через 15 с и уходит сообщением в Telegram через управляющий сервер
# (REKEY_URL/REKEY_TOKEN из /etc/proton-pick.conf), потом сообщение о восстановлении. Журнал: /var/log/proton-watch.log
. /etc/proton-pick.conf
[ -n "$REKEY_URL" ] && [ -n "$REKEY_TOKEN" ] || exit 0
LOG=/var/log/proton-watch.log; ST=/var/lib/proton-watch; HOST=$(hostname)
mkdir -p $ST
alert() { curl -s -m 10 -X POST -H "X-Rekey-Token: $REKEY_TOKEN" -H 'Content-Type: application/json' \
  -d "{\"alert\":\"$1\"}" "$REKEY_URL" >/dev/null || true; }
want() { # туннели, которые обязаны быть по setup: пропавший интерфейс - тоже сбой (пока antizapret запущен)
  systemctl is-active --quiet antizapret || return 0
  . /root/antizapret/setup
  [[ "$ANTIZAPRET_WARP" == [2-4] ]] && echo warp-antizapret
  [[ "$VPN_WARP" == 2 ]] && echo warp-vpn
}
for i in $( { ip -br link | awk '$1 ~ /^(warp-|proton)/{print $1}'; (want); } | sort -u); do
  check() {
    hs=$(wg show "$i" latest-handshakes 2>/dev/null | awk '{print ($2>0)?systime()-$2:99999}')
    hs=${hs:-99999}
    code=$(curl -s -m 8 -o /dev/null -w '%{http_code}' --interface "$i" https://www.gstatic.com/generate_204)
    ok=1; { [ "$hs" -gt 240 ] || [ "$code" != 204 ]; } && ok=0
  }
  check; [ $ok = 0 ] && { sleep 15; check; }   # одиночный сбой не считаем
  read -r rx tx < <(wg show "$i" transfer 2>/dev/null | awk '{print $2, $3}')
  echo "$(date '+%F %T') $HOST $i hs=${hs}s http=$code rx=$rx tx=$tx ok=$ok" >> $LOG
  f=$ST/$i.fail; n=$(cat $f 2>/dev/null || echo 0)
  if [ $ok = 0 ]; then n=$((n+1)); echo $n > $f
    [ $n = 1 ] && alert "туннель $i не работает (handshake ${hs}s, http $code) - ведётся наблюдение proton-watch"
  else
    [ "$n" -ge 1 ] && alert "туннель $i снова работает"
    echo 0 > $f
  fi
done
[ "$(cat $LOG 2>/dev/null | wc -l)" -gt 6000 ] && tail -n 4000 $LOG > $LOG.tmp && mv $LOG.tmp $LOG
exit 0
