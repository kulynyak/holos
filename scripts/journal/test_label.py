#!/usr/bin/env python3
"""Сервер розмітки віддає журнал лише сторінці з 127.0.0.1, а не чужому сайту.

    python3 scripts/journal/test_label.py
"""
import http.client
import json
import sys
import tempfile
import threading
import unittest
from http.server import ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import label  # noqa: E402

ENTRY = "2026-12-05_10-00-00-000"


class LabelServerTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        directory = Path(self.temp.name)
        (directory / "journal.jsonl").write_text(json.dumps({"id": ENTRY, "recognized": "таємний текст"}) + "\n")
        (directory / "audio").mkdir()
        (directory / "audio" / (ENTRY + ".wav")).write_bytes(b"RIFF")
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), label.handler(label.Store(directory)))
        self.port = self.server.server_address[1]
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.temp.cleanup()

    def request(self, method, path, host=None, headers=None, body=None):
        connection = http.client.HTTPConnection("127.0.0.1", self.port)
        connection.putrequest(method, path, skip_host=True)
        connection.putheader("Host", host or "127.0.0.1:%d" % self.port)
        for name, value in (headers or {}).items():
            connection.putheader(name, value)
        data = body.encode() if body else b""
        connection.putheader("Content-Length", str(len(data)))
        connection.endheaders(data)
        response = connection.getresponse()
        response.read()
        connection.close()
        return response.status

    def save(self, **headers):
        body = json.dumps({"id": ENTRY, "text": "текст", "status": "ok"})
        return self.request("POST", "/api/save", headers=headers, body=body)

    def test_own_page_reads_journal(self):
        self.assertEqual(self.request("GET", "/api/entries"), 200)
        self.assertEqual(self.request("GET", "/api/entries", host="localhost:%d" % self.port), 200)
        self.assertEqual(self.request("GET", "/audio/%s.wav" % ENTRY), 200)

    def test_foreign_host_is_refused(self):
        # DNS rebinding: чужий домен указує на 127.0.0.1, браузер шле його в Host
        for path in ("/", "/api/entries", "/audio/%s.wav" % ENTRY):
            self.assertEqual(self.request("GET", path, host="evil.example:%d" % self.port), 403, path)
        self.assertEqual(self.request("GET", "/api/entries", host="127.0.0.1:1"), 403)

    def test_own_page_saves(self):
        self.assertEqual(self.save(**{"Content-Type": "application/json"}), 200)
        self.assertEqual(self.save(**{"Content-Type": "application/json",
                                      "Origin": "http://127.0.0.1:%d" % self.port}), 200)

    def test_cross_site_save_is_refused(self):
        # Форма чужого сайту: text/plain не потребує дозволу CORS, тож браузер надішле її без питань
        self.assertEqual(self.save(**{"Content-Type": "text/plain"}), 403)
        self.assertEqual(self.save(**{"Content-Type": "application/json", "Origin": "http://evil.example"}), 403)


if __name__ == "__main__":
    unittest.main()
