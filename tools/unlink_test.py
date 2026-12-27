"""On a 401 the mod forgets its key, stops sending and shows Not linked.

Needs the game running (linked, pointed at the mock) and the mock on --mock.
    python tools/unlink_test.py
Leaves the mod unlinked; restart the game (tools/restart_game.sh) to link it again
with BPR_LINK_CODE.
"""

import argparse
import json
import os
import re
import sys
import time
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CONFIG = os.path.join(os.environ["APPDATA"], "Balatro", "config", "BlueprintRecorder.jkr")
LOGDIR = os.path.join(os.environ["APPDATA"], "Balatro", "Mods", "lovely", "log")


def post(url, body=None):
    req = urllib.request.Request(url, data=json.dumps(body or {}).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.loads(r.read() or b"{}")


def get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def rpc(method, params=None):
    d = post("http://127.0.0.1:12346", {"jsonrpc": "2.0", "method": method, "params": params or {}, "id": 1})
    if "error" in d:
        raise RuntimeError(d["error"])
    return d["result"]


def key_saved():
    text = open(CONFIG, encoding="utf-8").read()
    m = re.search(r'\["?key"?\]\s*=\s*"([^"]*)"|key\s*=\s*"([^"]*)"', text)
    return bool(m and (m.group(1) or m.group(2)))


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--mock", type=int, default=8799)
    a = p.parse_args()
    mock = "http://127.0.0.1:%d" % a.mock
    results = []

    def check(cond, what):
        results.append((cond, what))
        print(("PASS " if cond else "FAIL ") + what)

    check(key_saved(), "linked at the start (a key is saved in the mod config)")
    rpc("menu")
    rpc("start", {"deck": "RED", "stake": "WHITE", "seed": "ECEM83FA"})
    time.sleep(3)
    post(mock + "/mock/unlink")
    rpc("select")
    time.sleep(5)
    requests_after = get(mock + "/mock/state")["api_requests"]
    check(not key_saved(), "the key is gone from the mod config after the 401")
    logs = sorted(os.listdir(LOGDIR))
    text = open(os.path.join(LOGDIR, logs[-1]), encoding="utf-8", errors="replace").read()
    check("BlueprintRecorder :: not linked" in text, "the mod logged 'not linked'")
    check("bpr_" not in text, "the key never appears in the log")
    rpc("discard", {"cards": [0]})
    time.sleep(5)
    check(get(mock + "/mock/state")["api_requests"] == requests_after, "no more requests after unlinking")
    shot = os.path.join(ROOT, "tools", "out", "unlinked.png").replace("\\", "/")
    try:
        rpc("screenshot", {"path": shot})
        print("screenshot: " + shot)
    except Exception as e:  # noqa: BLE001
        print("no screenshot: %s" % e)
    post(mock + "/mock/relink")
    failed = [w for c, w in results if not c]
    print("Unlink test: %d passed, %d failed" % (len(results) - len(failed), len(failed)))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
