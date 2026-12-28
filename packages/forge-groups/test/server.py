# Stand-in for the model and Ollama servers, for test/assistant.sh only.
# Files come from ROOT; CTL holds switches: drop (cut the next file halfway),
# slow (trickle), pull-error (Ollama's pull fails). Requests are logged.
import http.server, os, sys, time

ROOT, CTL = sys.argv[1], sys.argv[2]


def switch(name):
    return os.path.exists(os.path.join(CTL, name))


class Server(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def note(self, text):
        with open(os.path.join(CTL, "requests"), "a") as f:
            f.write(text + "\n")

    def reply(self, body):
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.note(f"GET {self.path} {self.headers.get('Range', '')}")
        if self.path == "/api/version":
            return self.reply(b'{"version":"test"}')
        if self.path == "/api/tags":
            have = switch("pulled")
            return self.reply(b'{"models":[{"name":"qwen3:4b"}]}' if have else b'{"models":[]}')
        path = os.path.join(ROOT, self.path.lstrip("/"))
        if not os.path.isfile(path):
            return self.send_error(404)
        data = open(path, "rb").read()
        start = 0
        rng = self.headers.get("Range")
        if rng:
            start = int(rng.split("=")[1].split("-")[0])
            if start >= len(data):
                return self.send_error(416)
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{len(data) - 1}/{len(data)}")
        else:
            self.send_response(200)
        self.send_header("Content-Length", str(len(data) - start))
        self.end_headers()
        data = data[start:]
        if switch("drop"):
            os.remove(os.path.join(CTL, "drop"))
            data = data[: len(data) // 2]
        try:
            for i in range(0, len(data), 8192):
                self.wfile.write(data[i:i + 8192])
                self.wfile.flush()
                if switch("slow"):
                    time.sleep(0.1)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        self.note(f"POST {self.path}")
        self.send_response(200)
        self.end_headers()
        lines = ['{"status":"pulling manifest"}', '{"status":"pulling a","digest":"a","total":100,"completed":50}']
        if switch("pull-error"):
            lines.append('{"error":"write /x: no space left on device"}')
        else:
            lines += ['{"status":"pulling a","digest":"a","total":100,"completed":100}', '{"status":"success"}']
            open(os.path.join(CTL, "pulled"), "w").close()
        for line in lines:
            self.wfile.write((line + "\n").encode())
            self.wfile.flush()
            time.sleep(0.3)

    def do_DELETE(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        self.note(f"DELETE {self.path}")
        if switch("pulled"):
            os.remove(os.path.join(CTL, "pulled"))
        self.reply(b"{}")


httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Server)
with open(os.path.join(CTL, "port"), "w") as f:
    f.write(str(httpd.server_address[1]))
httpd.serve_forever()
