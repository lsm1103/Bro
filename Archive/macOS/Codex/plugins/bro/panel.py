"""宿主未展示页面入口时使用的本地分栏。一次链接只绑定一个视图和当前协作。"""
import json
import secrets
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

GUARD = threading.Lock()
PAGES = {}


class Access:
    def __init__(self, view, header, read, html, expires):
        self.view, self.read, self.html = view, read, html
        self.header, self.expires = header, expires
        self.active = True

    def live(self):
        return self.active and time.monotonic() < self.expires


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def setup(self):
        super().setup()
        self.connection.settimeout(4)

    def finish_response(self, code, content=b"", mime="text/plain; charset=utf-8"):
        self.send_response(code)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(content)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")
        self.send_header("Permissions-Policy", "camera=(), microphone=(), geolocation=()")
        self.send_header("Content-Security-Policy", "default-src 'none'; script-src 'unsafe-inline'; "
                         "style-src 'unsafe-inline'; img-src data:; connect-src 'self'; "
                         "base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
        self.end_headers()
        self.wfile.write(content)

    def ready(self):
        return (self.headers.get("Host") == self.server.authority and
                self.server.page.live() and self.client_address[0] == "127.0.0.1")

    def do_GET(self):
        if self.path != "/" or not self.ready():
            return self.finish_response(404)
        # 初始页面只含组件代码，禁止直接在界面源码或请求地址中放入工作数据。
        return self.finish_response(200, self.server.page.html, "text/html; charset=utf-8")

    def do_POST(self):
        page = self.server.page
        if (not self.ready() or self.headers.get("Origin") != "http://" + self.server.authority
                or not secrets.compare_digest(self.headers.get("Authorization", "").encode(), page.header)
                or self.headers.get("Content-Type") != "application/json"
                or self.path not in ("/view", "/open")):
            return self.finish_response(403)
        try:
            n = int(self.headers.get("Content-Length", ""))
            if not 0 < n <= 96:
                return self.finish_response(400)
            args = json.loads(self.rfile.read(n))
            if type(args) is not dict:
                return self.finish_response(400)
            target = None
            if self.path == "/open":
                target = args.get("page")
                allowed = ["chat"] if page.view != "workspace" else ["agents","team","projects","knowledge","grants","audit"]
                if target not in allowed:
                    return self.finish_response(403)
            data = page.read(target)
        except (ValueError, TypeError, OSError):
            return self.finish_response(400)
        return self.finish_response(200, json.dumps(data, ensure_ascii=False).encode(), "application/json; charset=utf-8")


class LocalPanel(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = False

    def handle_error(self, request, client_address):
        # 不记录访问地址或任何请求内容。
        pass


def serve(view, html, read, seconds=2700):
    with GUARD:
        if len(PAGES) >= 8:
            oldest = min(PAGES, key=lambda k: PAGES[k].expires)
            PAGES.pop(oldest).active = False
        token = secrets.token_urlsafe(32)
        page = Access(view, ("Bearer " + token).encode(), read, html.encode(), time.monotonic()+seconds)
        http = LocalPanel(("127.0.0.1", 0), Handler)
        http.timeout = 1
        http.page = page
        http.authority = "127.0.0.1:" + str(http.server_port)
        PAGES[http.server_port] = page

    def run():
        try:
            while page.live():
                http.handle_request()
        finally:
            http.server_close()
            with GUARD:
                PAGES.pop(http.server_port, None)
    threading.Thread(target=run, daemon=True, name="bro-panel").start()
    return "http://" + http.authority + "/#" + token
