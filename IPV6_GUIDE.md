# IPv6 в AntiZapret-VPN

Короткая справка по IPv6: режимы, что делают скрипты, как проверить и откатить. Описание для пользователей — в [README](README.md), раздел «IPv6: режимы A / B / C».

**Главное:** по умолчанию IPv6 выключен (`ENABLE_IPV6=n`, `IPV6_MODE=a`). Клиенты работают только по IPv4, а DNS на любой запрос AAAA сразу отвечает «записи нет».

## Режимы (`/root/antizapret/setup`)

| Переменная | Значения | Смысл |
|---|---|---|
| `ENABLE_IPV6` | `y` / `n` | Если не задана: `y` при `IPV6_MODE` b/c, иначе `n` |
| `IPV6_MODE` | `a` / `b` / `c` | `a` — только IPv4; `b` — полный VPN получает IPv6 (`::/0`), AntiZapret остаётся на IPv4; `c` — то же, что `b` (оставлен для старых установок) |
| `IPV6_EGRESS` | `native` / `proton` / `warp` / `relay` | Выход IPv6 с узла. `proton`, `warp` и `relay` требуют готового интерфейса (`IPV6_PROTON_INTERFACE`, по умолчанию `proton`; `IPV6_WARP_INTERFACE`, по умолчанию `warp-antizapret`, IPv6-адрес берётся из `/etc/wireguard/<iface>.conf`, если его нет на интерфейсе; `IPV6_RELAY_INTERFACE`, по умолчанию `v6up`) |
| `IPV6_PROFILE_DEFAULT` | `dual` / `ipv4` | Профиль клиентов по умолчанию |

Эффективный режим `up.sh` пишет в `/etc/knot-resolver/ipv6-mode`, состояние — в `/run/antizapret-ipv6.state`.
Если выход IPv6 не отвечает (ping с интерфейса выхода до публичных DNS), режим принудительно становится `a`, причина — в `reason=`.

## Режим `a`: чистый IPv4

1. `kresd@1` (AntiZapret) и `kresd@2` (полный VPN) отвечают на AAAA первым же правилом: `NOERROR`, пустой ответ с SOA, 0–2 мс. Запрос не уходит ни к внешним DNS, ни в `proxy.py`. Правило действует на все зоны, включая `.ru`/`.su`/`.рф`.
2. Сами резолверы не ходят наружу по IPv6 (`net.ipv6 = false`).
3. `up.sh` убирает хвосты Dual-Stack: адреса `fd28:*`/`fd29:*` из конфигов и с интерфейсов `antizapret`, `vpn`, `antizapret2`, `vpn2`; `server-ipv6` и `push "route-ipv6 …"` из OpenVPN; правила `ip -6 rule` с таблицами 13337–13339; таблицу `nft ip6 antizapret`.
4. `down.sh` снимает правила `iptables`/`ip6tables`/`nft` и опускает туннели WARP/Proton. Он вызывается в начале `up.sh` и после остановки службы `antizapret`.

Почему `NOERROR`, а не отказ: на `REFUSED` или молчание клиент ждёт и переспрашивает, а пустой `NOERROR` сразу говорит «IPv6-адреса нет, иди по IPv4».

## Почему нет Fake-IPv6

Раньше в режиме `c` заблокированные домены получали подменные адреса `fd00:30::/64` от `proxy6.py`. Chromium-браузеры считают такие адреса локальной сетью и из-за проверки Local Network Access не загружали с них картинки и скрипты. `proxy6.py` удалён, `proxy.py` на AAAA отвечает пусто. Раздельное туннелирование работает только по IPv4.

От старой схемы в режиме `c` ещё создаются маршрут `fd00:30::/64`, таблица `nft ip6 antizapret` и строки в файлах маршрутов для роутеров. Адреса из этой сети никому не выдаются, вреда от остатков нет. В режиме `a` их убирает `up.sh`.

## Режимы `b` и `c`

* Полный VPN (`fd28:*`) получает настоящие AAAA и маршрут `::/0`; выход — `MASQUERADE` через интерфейс выхода, для `proton`/`relay` — отдельная таблица маршрутов 13337.
* Для `.ru`/`.su`/`.рф` и доменов, которые плохо открываются по IPv6 через Proton (Meta, Netflix, Anthropic), полный VPN AAAA не отдаёт: они работают по IPv4.
* AntiZapret (`fd29:*`) получает пустой AAAA, как и в режиме `a`.
* Блок «AAAA NODATA» панели (`custom.lua`/`custom2.lua`) не срабатывает: `kresd.conf` выставляет глобальную `ipv6_dual`.

> Раздача IPv6 устройствам за роутером через туннель не доведена до готовности, рассчитывать на неё не стоит. Туннельный IPv6 на самом устройстве от IPv6 у провайдера не зависит: транспорт туннеля работает по IPv4.

## Подсети слоёв

OpenVPN: antizapret-udp `fd29:10::/64`, -tcp `fd29:11::/64`, vpn-udp `fd28:10::/64`, vpn-tcp `fd28:11::/64`.
WG/AWG 1.5: `fd29:8::/64` / `fd28:8::/64`. AWG 2.0: `fd29:9::/64` / `fd28:9::/64`. AWG 3.0: `fd29:7::/64` (AntiZapret) / `fd28:7::/64` (полный VPN), адреса на `awg1` ставит `awg3-up.sh` только при эффективном режиме b/c.

## Списки

`config/include-ips6.txt` и `config/exclude-ips6.txt` (плюс `download/*ips6.txt`) собираются `ip6list.py` в `result/route-ips6.txt` (агрегация, исключения вычитаются). Маршруты попадают в `result/DEFAULT` (OpenVPN) и `/etc/wireguard/ips6` (AllowedIPs профилей AntiZapret) только в режиме `c`. Применить: `/root/antizapret/doall.sh ip`.

## Профили клиентов

`/root/antizapret/config/ipv6-profile.txt`, строки `имя ipv4|dual`. `ipv4` — профиль без IPv6 (в WG/AWG нет v6-адреса и AllowedIPs, в OpenVPN `push-remove route-ipv6`, на Windows `block-ipv6`). Применяется при `client.sh` (пересоздание профиля) и при подключении OpenVPN.

Конфиги, которые уже стоят на устройствах, сами не меняются. После выключения Dual-Stack они продолжают работать по IPv4.

## Проверка

```bash
cat /etc/knot-resolver/ipv6-mode /run/antizapret-ipv6.state
dig AAAA example.org @127.1.1.1 | grep -E 'status|ANSWER:|time'   # AntiZapret: NOERROR, ANSWER: 0
dig AAAA example.org @127.2.2.2 | grep -E 'status|ANSWER:|time'   # полный VPN: режим a - пусто, b/c - настоящий AAAA
ip -6 addr show dev antizapret                                    # режим a: нет адресов fd29:*
nft list table ip6 antizapret                                     # режим a: No such file or directory
```

## Откат на чистый IPv4

В `setup`: `ENABLE_IPV6=n` и `IPV6_MODE=a`, затем `systemctl restart antizapret`. Остатки уберёт `up.sh`.

## Известные ограничения

* `proton` и `relay` не настраиваются автоматически: нужен интерфейс с IPv6-адресом.
* Имена, у которых есть только AAAA, через AntiZapret VPN не открываются.
