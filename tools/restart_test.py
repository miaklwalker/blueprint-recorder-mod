"""Queue survives a closed game, and a continued run keeps its clientRunId and seq.

Needs the mock on --mock (default 8799). Run from the repo root:
    python tools/restart_test.py

1. Mock goes offline (503), a short run is played: events wait in the queue.
2. The run is saved through balatrobot, then the game is killed (no clean exit).
3. Mock comes back, the game is started again: the queue must flush.
4. The saved run is loaded and the shop rerolled: the reroll must arrive under the
   same clientRunId with the next seq.
"""

import argparse
import json
import os
import subprocess
import sys
import time
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
QUEUE = os.path.join(os.environ["APPDATA"], "Balatro", "BlueprintRecorder", "queue.json")


def post(url, body=None):
    req = urllib.request.Request(url, data=json.dumps(body or {}).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=120) as r:
        return json.loads(r.read() or b"{}")


def rpc(method, params=None):
    d = post("http://127.0.0.1:12346", {"jsonrpc": "2.0", "method": method, "params": params or {}, "id": 1})
    if "error" in d:
        raise RuntimeError(d["error"])
    return d["result"]


def events(path):
    out = []
    if os.path.exists(path):
        for line in open(path, encoding="utf-8"):
            if line.strip():
                out.append(json.loads(line))
    return out


def restart():
    subprocess.run(["sh", os.path.join(ROOT, "tools", "restart_game.sh")], check=True)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--mock", type=int, default=8799)
    p.add_argument("--events", default=os.path.join(ROOT, "tools", "out", "events.jsonl"))
    a = p.parse_args()
    mock = "http://127.0.0.1:%d" % a.mock
    results = []

    def check(cond, what):
        results.append((cond, what))
        print(("PASS " if cond else "FAIL ") + what)

    restart()
    post(mock + "/mock/offline")
    before = len(events(a.events))
    subprocess.run([sys.executable, os.path.join(ROOT, "tools", "drive_run.py"), "--stop-after", "1", "--no-lose",
                    "--log", os.path.join(ROOT, "tools", "out", "restart_actions.json")], check=True, cwd=ROOT,
                   stdout=subprocess.DEVNULL)
    time.sleep(4)
    queued = json.load(open(QUEUE))["queue"]
    run_id = queued[0]["run"] if queued else None
    check(len(queued) > 0 and queued[0]["ev"]["type"] == "run_start", "events wait on disk while offline (%d queued)" % len(queued))
    check(len(events(a.events)) == before, "nothing reached the server while it was offline")
    save = os.path.join(ROOT, "tools", "out", "restart_save.jkr").replace("\\", "/")
    rpc("save", {"path": save})
    time.sleep(1)
    subprocess.run(["taskkill", "/IM", "Balatro.exe", "/F"], stdout=subprocess.DEVNULL)
    time.sleep(2)
    post(mock + "/mock/online")
    restart()
    time.sleep(8)
    got = [d["event"] for d in events(a.events) if d["clientRunId"] == run_id]
    check(len(got) == len(queued) and [e["seq"] for e in got] == list(range(1, len(queued) + 1)),
          "after restart the queue flushed: %d of %d events, seq 1..%d" % (len(got), len(queued), len(queued)))
    rpc("load", {"path": save})
    time.sleep(3)
    rpc("reroll")
    time.sleep(4)
    got = [d["event"] for d in events(a.events) if d["clientRunId"] == run_id]
    last = got[-1] if got else {}
    check(last.get("type") == "reroll" and last.get("seq") == len(queued) + 1,
          "the continued run kept its clientRunId and seq (reroll at seq %s)" % last.get("seq"))
    q = json.load(open(QUEUE))["queue"]
    check(len(q) == 0, "queue empty at the end")
    failed = [w for c, w in results if not c]
    print("Restart test: %d passed, %d failed" % (len(results) - len(failed), len(failed)))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
