#!/usr/bin/env python3
"""Уведомления в Telegram о состоянии выходов (egress) узлов AntiZapret.

Запускается на сервере панели таймером каждые 2 минуты в окружении панели:
  cd /opt/AdminPanelAZ/backend && .venv/bin/python /opt/az-egress-notify/notify.py
У каждого VPN-узла берёт /egress/status (таблица маршрутов az-guard) и кладёт сообщение в очередь
/var/lib/router_watch_q.json, которую отправляет az-flushq (proton-auto/flushq.py) тем же ботом, что и остальные уведомления.
Сообщение уходит, когда набор мёртвых выходов не меняется 2 проверки подряд. Ничего на узлах не меняет.
"""
import json, os, sys, time

sys.path.insert(0, "/opt/AdminPanelAZ/backend")
from app.database import SessionLocal  # noqa: E402
from app.models import Node  # noqa: E402
from app.services.node_manager import get_adapter_for_node  # noqa: E402

STATE = "/var/lib/az-egress-notify.json"
QF = "/var/lib/router_watch_q.json"
CONFIRM = 2


def load(p, default):
    try:
        return json.load(open(p))
    except (OSError, ValueError):
        return default


def main():
    st = load(STATE, {}); msgs = []
    db = SessionLocal()
    try:
        for node in db.query(Node).order_by(Node.id).all():
            try:
                es = get_adapter_for_node(node).egress_status()
            except Exception:
                continue   # недоступность узла ловят другие правила панели
            if not es.get("installed"):
                continue
            routes = es.get("egress_routes") or {}
            cur = sorted(i for i, s in routes.items() if s != "live")
            live = sorted(i for i, s in routes.items() if s == "live")
            rec = st.setdefault(str(node.id), {"dead": [], "pending": [], "n": 0})
            if cur != rec["pending"]:
                rec["pending"], rec["n"] = cur, 1
            else:
                rec["n"] += 1
            if rec["n"] >= CONFIRM and cur != rec["dead"]:
                if not live:
                    msgs.append("🔴 %s: все выходы мертвы (%s), клиенты в blackhole — сайты не открываются" % (node.name, ", ".join(cur) or "—"))
                elif cur:
                    msgs.append("🟠 %s: недоступны выходы %s; работают %s (%d из %d)" % (node.name, ", ".join(cur), ", ".join(live), len(live), len(routes)))
                else:
                    msgs.append("🟢 %s: все выходы снова работают (%s)" % (node.name, ", ".join(live)))
                rec["dead"] = cur
    finally:
        db.close()
    json.dump(st, open(STATE, "w"))
    if msgs:
        q = load(QF, []) + [{"t": time.time(), "text": m} for m in msgs]
        json.dump(q, open(QF + ".tmp", "w")); os.replace(QF + ".tmp", QF)
        for m in msgs:
            print(time.strftime("%F %T"), m)


if __name__ == "__main__":
    main()
