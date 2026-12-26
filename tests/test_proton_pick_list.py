"""proton-pick: список серверов качается один раз, дальше 304 и локальная копия. Запуск: python3 tests/test_proton_pick_list.py (Linux)."""
import http.server
import importlib.util
import json
import os
import sys
import tempfile
import threading

path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "../setup/root/antizapret/proton-pick.py")
spec = importlib.util.spec_from_file_location("pp", path)
pp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pp)

body, tag, codes = json.dumps([{"n": i} for i in range(200)]).encode(), 'W/"a"', []


class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        code = 304 if self.headers.get("If-None-Match") == tag else 200
        codes.append(code)
        self.send_response(code)
        self.send_header("ETag", tag)
        self.send_header("Content-Length", str(len(body) if code == 200 else 0))
        self.end_headers()
        if code == 200:
            self.wfile.write(body)

    def log_message(self, *a):
        pass


srv = http.server.HTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
with tempfile.TemporaryDirectory() as d:
    pp.STATE_DIR = d
    get = lambda: len(pp.server_list({"LIST_URL": f"http://127.0.0.1:{srv.server_port}/"}, {}))
    assert (get(), get()) == (200, 200) and codes == [200, 304]
    good, body, tag = body, b'[{"n":', 'W/"b"'             # битый ответ: остаёмся на копии, ETag не запоминаем
    assert get() == 200 and get() == 200 and codes[2:] == [200, 200]
    body = good
    assert get() == 200 and get() == 200 and codes[4:] == [200, 304]
    open(d + "/servers.json", "w").write("{")               # испорченная копия не должна закрепиться
    assert get() == 0 and get() == 200 and codes[6:] == [304, 200]
    srv.shutdown()
    srv.server_close()
    assert get() == 200                                     # сервер недоступен
    assert sorted(os.listdir(d)) == ["servers.json", "servers.json.etag"]
print("OK")
