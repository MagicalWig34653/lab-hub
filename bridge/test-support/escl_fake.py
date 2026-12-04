#!/usr/bin/env python3
"""WP-BR2 (AK-BR2-3): kleine eSCL-Attrappe für Tests. Nur Python-Standardbibliothek, nur synthetische Bilder.

sane-airscan spricht sie über einen festen Eintrag in airscan.conf an (`[devices]` `"Name" = http://host:port/eSCL, eSCL`, Suche aus).
Flachbett liefert eine Seite, der Einzug ADF_PAGES Seiten (Standard 3) je Auftrag, danach 404 wie ein leerer Einzug.
GET /_fake/jobs nennt die empfangenen ScanSettings (Quelle, Farbe, Auflösung), damit ein Test die durchgereichten Parameter prüfen kann.
Mit --state-file steht dieselbe Liste zusätzlich in einer Datei (angelegt, sobald der Port offen ist); so brauchen die Swift-Tests
keinen HTTP-Client (URLSession blieb unter Linux im Test hängen).

Aufruf: python3 -I escl_fake.py --port 8090 [--host 0.0.0.0] [--state-file PATH]
"""
import argparse
import json
import os
import re
import struct
import threading
import uuid
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ADF_PAGES = int(os.environ.get("ESCL_FAKE_ADF_PAGES", "3"))
RESOLUTIONS = (75, 150, 300)

_PROFILE = """<scan:SettingProfiles><scan:SettingProfile>
<scan:ColorModes><scan:ColorMode>RGB24</scan:ColorMode><scan:ColorMode>Grayscale8</scan:ColorMode></scan:ColorModes>
<scan:DocumentFormats><pwg:DocumentFormat>image/png</pwg:DocumentFormat><scan:DocumentFormatExt>image/png</scan:DocumentFormatExt></scan:DocumentFormats>
<scan:SupportedResolutions><scan:DiscreteResolutions>{res}</scan:DiscreteResolutions></scan:SupportedResolutions>
</scan:SettingProfile></scan:SettingProfiles>""".format(res="".join(
    f"<scan:DiscreteResolution><scan:XResolution>{r}</scan:XResolution><scan:YResolution>{r}</scan:YResolution></scan:DiscreteResolution>"
    for r in RESOLUTIONS))
_CAPS_INNER = f"""<scan:MinWidth>16</scan:MinWidth><scan:MaxWidth>2550</scan:MaxWidth>
<scan:MinHeight>16</scan:MinHeight><scan:MaxHeight>3508</scan:MaxHeight><scan:MaxScanRegions>1</scan:MaxScanRegions>
{_PROFILE}
<scan:SupportedIntents><scan:Intent>Document</scan:Intent></scan:SupportedIntents>
<scan:MaxOpticalXResolution>300</scan:MaxOpticalXResolution><scan:MaxOpticalYResolution>300</scan:MaxOpticalYResolution>"""
CAPABILITIES = f"""<?xml version="1.0" encoding="UTF-8"?>
<scan:ScannerCapabilities xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm" xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03">
<pwg:Version>2.63</pwg:Version>
<pwg:MakeAndModel>LabHub eSCL-Attrappe</pwg:MakeAndModel>
<pwg:SerialNumber>E2E-0001</pwg:SerialNumber>
<scan:UUID>4509a320-00a0-008f-00b6-002507510eca</scan:UUID>
<scan:Platen><scan:PlatenInputCaps>{_CAPS_INNER}</scan:PlatenInputCaps></scan:Platen>
<scan:Adf><scan:AdfSimplexInputCaps>{_CAPS_INNER}</scan:AdfSimplexInputCaps>
<scan:FeederCapacity>50</scan:FeederCapacity>
<scan:AdfOptions><scan:AdfOption>DetectPaperLoaded</scan:AdfOption></scan:AdfOptions></scan:Adf>
</scan:ScannerCapabilities>
"""
STATUS = """<?xml version="1.0" encoding="UTF-8"?>
<scan:ScannerStatus xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm" xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03">
<pwg:Version>2.63</pwg:Version><pwg:State>Idle</pwg:State><scan:AdfState>ScannerAdfLoaded</scan:AdfState>
</scan:ScannerStatus>
"""

_lock = threading.Lock()
_jobs = {}      # id -> {"settings": {...}, "remaining": n}
_log = []       # empfangene ScanSettings in Reihenfolge
_state_file = None


def _write_state():
    """Liste der Aufträge atomar in die Zustandsdatei schreiben (Aufrufer hält _lock)."""
    if _state_file:
        tmp = _state_file + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(_log, f)
        os.replace(tmp, _state_file)


def png(width, height, gray):
    """Synthetisches PNG (helles Blatt mit dunklem Rand), 8 Bit Grau oder RGB."""
    width, height = max(1, width), max(1, height)
    channels = 1 if gray else 3
    rows = []
    for y in range(height):
        edge = y < 4 or y >= height - 4
        line = bytearray()
        for x in range(width):
            v = 30 if edge or x < 4 or x >= width - 4 else 235
            line += bytes([v] * channels)
        rows.append(b"\x00" + bytes(line))
    raw = zlib.compress(b"".join(rows), 6)

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 0 if gray else 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", raw) + chunk(b"IEND", b"")


def tag(xml, name, default=None):
    m = re.search(r"<(?:\w+:)?" + name + r">([^<]*)</", xml)
    return m.group(1).strip() if m else default


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):  # ruhig; Fehler sieht der Test an den Antworten
        pass

    def send(self, status, body=b"", ctype="text/xml", headers=None):
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/eSCL/ScannerCapabilities":
            return self.send(200, CAPABILITIES.encode())
        if path == "/eSCL/ScannerStatus":
            return self.send(200, STATUS.encode())
        if path == "/_fake/jobs":
            with _lock:
                return self.send(200, json.dumps(_log).encode(), "application/json")
        m = re.fullmatch(r"/eSCL/ScanJobs/([0-9a-f-]+)/NextDocument", path)
        if m:
            with _lock:
                job = _jobs.get(m.group(1))
                if not job or job["remaining"] <= 0:
                    return self.send(404)
                job["remaining"] -= 1
                s = job["settings"]
            res = s["resolution"]
            width = s["width"] * res // 300
            height = s["height"] * res // 300
            return self.send(200, png(width, height, s["color"] != "RGB24"), "image/png")
        return self.send(404)

    def do_POST(self):
        if self.path.split("?")[0] != "/eSCL/ScanJobs":
            return self.send(404)
        body = self.rfile.read(int(self.headers.get("Content-Length", "0"))).decode("utf-8", "replace")
        settings = {
            "source": tag(body, "InputSource", "Platen"),
            "color": tag(body, "ColorMode", "RGB24"),
            "resolution": int(tag(body, "XResolution", "300")),
            "width": int(tag(body, "Width", "2480")),
            "height": int(tag(body, "Height", "3508")),
            "format": tag(body, "DocumentFormatExt") or tag(body, "DocumentFormat", ""),
        }
        job_id = str(uuid.uuid4())
        with _lock:
            _jobs[job_id] = {"settings": settings, "remaining": ADF_PAGES if settings["source"] == "Feeder" else 1}
            _log.append(settings)
            _write_state()
        host = self.headers.get("Host", "localhost")
        return self.send(201, headers={"Location": f"http://{host}/eSCL/ScanJobs/{job_id}"})

    def do_DELETE(self):
        m = re.fullmatch(r"/eSCL/ScanJobs/([0-9a-f-]+)", self.path.split("?")[0])
        if m:
            with _lock:
                _jobs.pop(m.group(1), None)
            return self.send(200)
        return self.send(404)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=8090)
    p.add_argument("--state-file")
    a = p.parse_args()
    global _state_file
    _state_file = a.state_file
    server = ThreadingHTTPServer((a.host, a.port), Handler)
    with _lock:
        _write_state()
    server.serve_forever()


if __name__ == "__main__":
    main()
