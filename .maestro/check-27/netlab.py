"""#27・#28 の検収用。端末の通信を1か所に通して、速度を絞り、何がいつ流れたかを残す。

端末は 10.0.2.2（ホストの 127.0.0.1）へ自分の回線で繋ぐ。adb reverse だと回線を通らず、
回線の切り替えも省データも通信量も確かめられないため。

8790: 手元の Worker(127.0.0.1:8787) への中継
8899: 取り込み元のページと動画（Range 対応）
WORK/rate.up・rate.down・rate.src で毎秒のバイト数を変える（0 か無しで無制限）。
WORK/net.log に要求ごとの記録、WORK/counters に本文の累計バイトを書く。
使い方: python3 netlab.py <WORK>
"""

import http.client
import os
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

WORK = os.path.abspath(sys.argv[1])
CHUNK = 16 * 1024
UPSTREAM = ("127.0.0.1", 8787)
TYPES = {".html": "text/html", ".mp4": "video/mp4", ".m3u8": "application/vnd.apple.mpegurl", ".ts": "video/mp2t"}

counters = {"up": 0, "down": 0, "src": 0}
lock = threading.Lock()


def rate(name):
    try:
        with open(os.path.join(WORK, "rate." + name)) as f:
            return int(f.read().strip() or 0)
    except (OSError, ValueError):
        return 0


def count(name, n):
    with lock:
        counters[name] += n
        with open(os.path.join(WORK, "counters.tmp"), "w") as f:
            f.write("".join(f"{k} {v}\n" for k, v in counters.items()))
        os.replace(os.path.join(WORK, "counters.tmp"), os.path.join(WORK, "counters"))
    r = rate(name)
    if r:
        time.sleep(n / r)


def record(server, method, path, status, sent, received, extra, start):
    parts = urlsplit(path)
    # 署名と中身のトークンは残さない。パート番号だけは再開の確かめに要る
    part = parse_qs(parts.query).get("part", [""])[0]
    shown = parts.path + (f"?part={part}" if part else "")
    with lock:
        with open(os.path.join(WORK, "net.log"), "a") as f:
            f.write(
                f"{start:.1f}\t{time.time():.1f}\t{server}\t{method}\t{shown}\t{status}"
                f"\t{sent}\t{received}\t{extra}\n"
            )


class Base(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    # 回線を切られた接続は FIN が届かないので、待ち続けないようにする
    timeout = 120

    def log_message(self, *args):
        pass


class Proxy(Base):
    def relay(self):
        start = time.time()
        length = int(self.headers.get("Content-Length") or 0)
        up = http.client.HTTPConnection(*UPSTREAM, timeout=120)
        sent = received = 0
        status = "-"
        try:
            up.putrequest(self.command, self.path, skip_host=True, skip_accept_encoding=True)
            # Host はそのまま渡す。Worker は署名 URL の接続先をここから作る
            for k, v in self.headers.items():
                if k.lower() not in ("connection", "expect"):
                    up.putheader(k, v)
            up.endheaders()
            while sent < length:
                chunk = self.rfile.read(min(CHUNK, length - sent))
                if not chunk:
                    raise ConnectionError("client closed")
                up.send(chunk)
                sent += len(chunk)
                count("up", len(chunk))
            res = up.getresponse()
            status = res.status
            size = res.getheader("Content-Length")
            body = None if size is not None else res.read()
            self.send_response_only(res.status, res.reason)
            for k, v in res.getheaders():
                if k.lower() not in ("connection", "transfer-encoding", "content-length"):
                    self.send_header(k, v)
            self.send_header("Content-Length", size if body is None else str(len(body)))
            self.send_header("Connection", "close")
            self.end_headers()
            if self.command != "HEAD":
                if body is not None:
                    self.wfile.write(body)
                    received = len(body)
                    count("down", received)
                else:
                    while True:
                        chunk = res.read(CHUNK)
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                        received += len(chunk)
                        count("down", len(chunk))
            record("api", self.command, self.path, status, sent, received, "ok", start)
        except (OSError, http.client.HTTPException) as e:
            record("api", self.command, self.path, status, sent, received, "cut:" + type(e).__name__, start)
        finally:
            up.close()
            self.close_connection = True

    do_GET = do_PUT = do_POST = do_DELETE = do_PATCH = do_HEAD = do_OPTIONS = relay


class Source(Base):
    def serve(self):
        start = time.time()
        name = os.path.normpath(urlsplit(self.path).path).lstrip("/")
        path = os.path.join(WORK, "pages", name)
        rng = self.headers.get("Range", "")
        if not os.path.isfile(path):
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.send_header("Connection", "close")
            self.end_headers()
            self.close_connection = True
            record("src", self.command, self.path, 404, 0, 0, "ok", start)
            return
        size = os.path.getsize(path)
        first, last = 0, size - 1
        status = 200
        if rng.startswith("bytes="):
            a, _, b = rng[6:].partition("-")
            if a:
                first = int(a)
                last = min(int(b), size - 1) if b else size - 1
                status = 206
        if first > last:
            status, first, last = 416, 0, -1
        total = last - first + 1
        received = 0
        note = f"range={rng}" if rng else "ok"
        try:
            self.send_response(status)
            self.send_header("Content-Type", TYPES.get(os.path.splitext(path)[1], "application/octet-stream"))
            self.send_header("Accept-Ranges", "bytes")
            if status == 206:
                self.send_header("Content-Range", f"bytes {first}-{last}/{size}")
            if status == 416:
                self.send_header("Content-Range", f"bytes */{size}")
            self.send_header("Content-Length", str(total))
            self.send_header("Connection", "close")
            self.end_headers()
            if self.command != "HEAD":
                with open(path, "rb") as f:
                    f.seek(first)
                    while received < total:
                        chunk = f.read(min(CHUNK, total - received))
                        self.wfile.write(chunk)
                        received += len(chunk)
                        count("src", len(chunk))
            record("src", self.command, self.path, status, 0, received, note, start)
        except OSError as e:
            record("src", self.command, self.path, status, 0, received, note + " cut:" + type(e).__name__, start)
        finally:
            self.close_connection = True

    do_GET = do_HEAD = serve


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def server_bind(self):
        # 受け側の溜めを小さくして、絞った速度が端末の送る速さに効くようにする
        self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 128 * 1024)
        super().server_bind()


servers = [Server(("127.0.0.1", 8790), Proxy), Server(("127.0.0.1", 8899), Source)]
for s in servers[1:]:
    threading.Thread(target=s.serve_forever, daemon=True).start()
servers[0].serve_forever()
