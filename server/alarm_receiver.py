"""Receive authenticated VIGI alarm reports; archive JPEGs for validation."""
import os
import hmac
import json
import uuid
from datetime import datetime
from email import policy
from email.parser import BytesParser
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

ROOT = Path("/srv/cctv/bengkalis/incoming/alarm")
MAX_BODY = 8 * 1024 * 1024

def parse_report(content_type, body):
    if content_type.startswith("application/json"):
        return json.loads(body), []
    if not content_type.startswith("multipart/form-data"):
        raise ValueError("Unsupported content type")
    msg = BytesParser(policy=policy.default).parsebytes(
        b"Content-Type: " + content_type.encode("ascii") + b"\r\nMIME-Version: 1.0\r\n\r\n" + body
    )
    if not msg.is_multipart():
        raise ValueError("Malformed multipart report")
    metadata, images = {}, []
    for part in msg.iter_parts():
        data = part.get_payload(decode=True) or b""
        if part.get_content_type() == "image/jpeg":
            if data.startswith(b"\xff\xd8") and data.endswith(b"\xff\xd9"):
                images.append(data)
        elif part.get_content_type() == "application/json":
            metadata = json.loads(data)
    return metadata, images

class Handler(BaseHTTPRequestHandler):
    def setup(self):
        super().setup()
        self.connection.settimeout(15)

    def log_message(self, *_):
        pass

    def reply(self, code, value):
        print(f"HTTP {code}; method={self.command}; type={self.headers.get('Content-Type', '').split(';')[0]}; bytes={self.headers.get('Content-Length', '0')}", flush=True)
        data = json.dumps(value).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        return self.reply(405, {"ok": False})

    def do_POST(self):
        if not hmac.compare_digest(self.path, "/api/cctv/events/bengkalis/" + os.environ["CCTV_ALARM_TOKEN"]):
            return self.reply(404, {"ok": False})
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= MAX_BODY:
                return self.reply(413, {"ok": False})
            body = self.rfile.read(size)
            if len(body) != size:
                raise ValueError("Incomplete body")
            metadata, images = parse_report(self.headers.get("Content-Type", ""), body)
        except (ValueError, OSError) as exc:
            print(f"Report parsing failed: {type(exc).__name__}", flush=True)
            return self.reply(400, {"ok": False})
        try:
            day = datetime.now().astimezone().strftime("%Y%m%d")
            target = ROOT / day
            target.mkdir(parents=True, exist_ok=True)
            event = datetime.now().astimezone().strftime("%Y%m%d_%H%M%S") + "_" + uuid.uuid4().hex
            for i, image in enumerate(images):
                path = target / f"{event}_{i}.jpeg"
                tmp = path.with_suffix(".tmp")
                tmp.write_bytes(image)
                tmp.replace(path)
            (target / f"{event}.json").write_text(json.dumps(metadata), encoding="utf-8")
            print(f"Alarm received: {event}, images={len(images)}", flush=True)
        except OSError:
            return self.reply(500, {"ok": False})
        return self.reply(200, {"ok": True, "images": len(images)})

if __name__ == "__main__":
    HTTPServer(("127.0.0.1", 8090), Handler).serve_forever()
