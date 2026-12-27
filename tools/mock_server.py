"""A stand-in for blueprint-server's recorder endpoints (docs: recorder-api.md).

Stdlib only. Run:  python tools/mock_server.py --port 8787 --out tools/out/events.jsonl

- POST /api/recorder/redeem accepts the code BP-TEST-CODE (case, spaces and dashes
  ignored) and returns a fake key.
- GET  /api/recorder/me answers for that key.
- POST /api/recorder/events checks the seq rules and appends every stored event to
  the JSONL file, one {"clientRunId", "event"} object per line.

Test switches (POST, no body):
- /mock/unlink   every later keyed request gets 401 unlinked
- /mock/relink   undo /mock/unlink
- /mock/offline  every later events request gets 503 (connection trouble)
- /mock/online   undo /mock/offline
GET /mock/state shows counters.
"""

import argparse
import json
import re
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TEST_CODE = "BPTESTCODE"
KEY = "bpr_mocktestkey0000000000000000"
KEY_ID = "k_mock1"
USER = {"name": "tester"}

lock = threading.RLock()  # err() takes it again inside events()
state = {
    "runs": {},  # clientRunId -> {"seq": n, "runId": str}
    "unlinked": False,
    "offline": False,
    "requests": 0,
    "api_requests": 0,
    "events_stored": 0,
    "batches": 0,
    "errors": {},
}
OUT = None


def normalize(code):
    c = re.sub(r"[\s-]", "", str(code or "")).upper()
    if not c.startswith("BP"):
        c = "BP" + c
    return c


class Handler(BaseHTTPRequestHandler):
    server_version = "mock-blueprint/1"

    def log_message(self, fmt, *args):
        sys.stderr.write("%s %s\n" % (self.command, fmt % args))

    def reply(self, status, body=None, headers=None):
        data = b"" if body is None else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def err(self, status, code, msg, **extra):
        with lock:
            state["errors"][code] = state["errors"].get(code, 0) + 1
        body = {"error": msg, "code": code}
        body.update(extra)
        self.reply(status, body)

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        return raw

    def keyed(self):
        auth = self.headers.get("Authorization", "")
        if state["unlinked"] or auth != "Bearer " + KEY:
            self.err(401, "unlinked", "This game is not linked.")
            return False
        return True

    def do_GET(self):
        with lock:
            state["requests"] += 1
            if self.path.startswith("/api/"):
                state["api_requests"] += 1
        if self.path == "/api/recorder/me":
            if self.keyed():
                self.reply(200, {"keyId": KEY_ID, "user": USER})
        elif self.path == "/mock/state":
            with lock:
                self.reply(200, state)
        else:
            self.err(404, "not_found", "No such endpoint.")

    def do_POST(self):
        with lock:
            state["requests"] += 1
            if self.path.startswith("/api/"):
                state["api_requests"] += 1
        raw = self.body()
        if self.path.startswith("/mock/"):
            flag = self.path[len("/mock/"):]
            with lock:
                if flag == "unlink":
                    state["unlinked"] = True
                elif flag == "relink":
                    state["unlinked"] = False
                elif flag == "offline":
                    state["offline"] = True
                elif flag == "online":
                    state["offline"] = False
            self.reply(200, {"ok": True})
            return
        try:
            data = json.loads(raw or b"{}")
        except ValueError:
            self.err(400, "bad_json", "Body is not JSON.")
            return
        if self.path == "/api/recorder/redeem":
            if normalize(data.get("code")) != TEST_CODE:
                self.err(400, "invalid_code", "That code is unknown, used or expired.")
                return
            name = data.get("name")
            if name is not None and (not isinstance(name, str) or len(name) > 60):
                self.err(400, "bad_request", "name too long")
                return
            with lock:
                state["unlinked"] = False
                state["linked_name"] = name
                state["mod_version"] = data.get("modVersion")
            self.reply(200, {"key": KEY, "keyId": KEY_ID, "user": USER})
        elif self.path == "/api/recorder/events":
            if not self.keyed():
                return
            if state["offline"]:
                self.err(503, "unavailable", "Mock is offline.")
                return
            self.events(data, len(raw))
        else:
            self.err(404, "not_found", "No such endpoint.")

    def events(self, data, size):
        if size > 256 * 1024:
            self.err(413, "too_large", "Batch too large.")
            return
        run_id = data.get("clientRunId")
        events = data.get("events")
        if not isinstance(run_id, str) or not re.fullmatch(
            r"[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}", run_id
        ):
            self.err(400, "bad_request", "clientRunId must be a UUID v4.")
            return
        if not isinstance(events, list) or not 1 <= len(events) <= 100:
            self.err(400, "bad_request", "1 to 100 events.")
            return
        for ev in events:
            if not isinstance(ev, dict) or not isinstance(ev.get("seq"), int) or not isinstance(ev.get("type"), str) \
                    or not isinstance(ev.get("t"), (int, float)):
                self.err(400, "bad_event", "Event needs seq, t and type.", seq=ev.get("seq") if isinstance(ev, dict) else None)
                return
        seqs = [e["seq"] for e in events]
        if seqs != sorted(seqs):
            self.err(400, "bad_request", "Events out of order.")
            return
        with lock:
            state["batches"] += 1
            run = state["runs"].get(run_id)
            if run is None:
                if events[0]["seq"] != 1 or events[0]["type"] != "run_start":
                    self.err(409, "run_not_started", "The first event must be run_start at seq 1.")
                    return
                run = {"seq": 0, "runId": "mock-" + run_id[:8]}
                state["runs"][run_id] = run
            stored = run["seq"]
            fresh = [e for e in events if e["seq"] > stored]
            if fresh and fresh[0]["seq"] != stored + 1:
                self.err(409, "seq_gap", "Events missing.", expectedSeq=stored + 1)
                return
            for i in range(1, len(fresh)):
                if fresh[i]["seq"] != fresh[i - 1]["seq"] + 1:
                    self.err(409, "seq_gap", "Events missing.", expectedSeq=fresh[i - 1]["seq"] + 1)
                    return
            with open(OUT, "a", encoding="utf-8") as f:
                for e in fresh:
                    f.write(json.dumps({"clientRunId": run_id, "event": e}) + "\n")
            if fresh:
                run["seq"] = fresh[-1]["seq"]
            state["events_stored"] += len(fresh)
            acked = run["seq"]
            run_uuid = run["runId"]
        self.reply(200, {"runId": run_uuid, "url": "http://localhost:3000/runs/" + run_uuid, "ackedSeq": acked})


def main():
    global OUT
    p = argparse.ArgumentParser()
    p.add_argument("--port", type=int, default=8787)
    p.add_argument("--out", default="tools/out/events.jsonl")
    a = p.parse_args()
    OUT = a.out
    import os
    os.makedirs(os.path.dirname(os.path.abspath(OUT)), exist_ok=True)
    srv = ThreadingHTTPServer(("127.0.0.1", a.port), Handler)
    print("mock recorder server on http://127.0.0.1:%d, writing %s" % (a.port, OUT), flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
