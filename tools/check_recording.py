"""Checks a recording against the actions drive_run.py took.

python tools/check_recording.py [--events tools/out/events.jsonl] [--actions tools/out/actions.json]
                                [--seed ECEM83FA] [--run <clientRunId>]

Takes the last run in the JSONL (or --run), checks the seq rules and that every action
appears as the right event with the right fields. Exit code 0 when everything passes.
"""

import argparse
import json
import sys
from collections import Counter, OrderedDict

BLIND = {"SMALL": "smallBlind", "BIG": "bigBlind", "BOSS": "bossBlind"}
CARD_RE = r"^(\?|(10|[2-9JQKA])[SHDC](:(red|blue|gold|purple))?(:(bonus|mult|wild|glass|steel|stone|gold-card|lucky))?(:(foil|holographic|polychrome|negative))?)$"
KINDS = {"joker", "tarot", "planet", "spectral", "voucher", "booster", "playing"}


class Checker:
    def __init__(self):
        self.results = []

    def ok(self, cond, what):
        self.results.append((bool(cond), what))
        return cond

    def failed(self):
        return [w for c, w in self.results if not c]


def load_events(path, run):
    runs = OrderedDict()
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            d = json.loads(line)
            runs.setdefault(d["clientRunId"], []).append(d["event"])
    if not runs:
        sys.exit("no events in " + path)
    rid = run or list(runs)[-1]
    return rid, runs[rid]


def shape_checks(c, events):
    import re
    card_re = re.compile(CARD_RE)

    def cards_ok(lst):
        return isinstance(lst, list) and all(isinstance(x, str) and card_re.match(x) for x in lst)

    def item_ok(it):
        if not isinstance(it, dict) or not isinstance(it.get("name"), str) or it.get("kind") not in KINDS:
            return False
        if it["kind"] == "playing" and not (isinstance(it.get("card"), str) and card_re.match(it["card"])):
            return False
        return True

    bad = []
    for e in events:
        t = e["type"]
        for k in ("cards", "targets"):
            if k in e and not cards_ok(e[k]):
                bad.append((e["seq"], k))
        for k in ("item",):
            if k in e and not item_ok(e[k]):
                bad.append((e["seq"], k))
        for k in ("items", "vouchers", "packs", "contents", "jokers", "consumables"):
            if k in e and not (isinstance(e[k], list) and all(item_ok(i) for i in e[k])):
                bad.append((e["seq"], k))
        if t == "deck_change":
            if e.get("change") not in ("modify", "remove", "add", "copy") or not card_re.match(e.get("card", "")):
                bad.append((e["seq"], "deck_change"))
        if t in ("blind_select", "blind_skip") and e.get("blind") not in BLIND.values():
            bad.append((e["seq"], "blind"))
        for k, v in e.items():
            if isinstance(v, str) and len(v) > 200:
                bad.append((e["seq"], k + " too long"))
            if isinstance(v, list) and len(v) > 60:
                bad.append((e["seq"], k + " too many"))
    c.ok(not bad, "every event matches the spec's shapes" + ("" if not bad else " (bad: %s)" % bad[:8]))


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--events", default="tools/out/events.jsonl")
    p.add_argument("--actions", default="tools/out/actions.json")
    p.add_argument("--seed", default="ECEM83FA")
    p.add_argument("--run")
    a = p.parse_args()

    rid, events = load_events(a.events, a.run)
    actions = json.load(open(a.actions))
    c = Checker()

    # Seq rules.
    seqs = [e["seq"] for e in events]
    c.ok(seqs == list(range(1, len(seqs) + 1)), "seq runs 1..%d with no gaps or repeats" % len(seqs))
    c.ok(all(isinstance(e.get("t"), int) and e["t"] > 1.7e12 for e in events), "every event has a millisecond clock time")
    first = events[0]
    c.ok(first["type"] == "run_start" and first["seq"] == 1, "the first event is run_start at seq 1")
    c.ok(first.get("seed") == a.seed, "run_start carries the seed (%s)" % first.get("seed"))
    c.ok(first.get("deck") == "Red Deck" and first.get("stake") == "White Stake", "run_start deck and stake")
    c.ok(first.get("seeded") is True and str(first.get("gameVersion", "")).startswith("1.0"), "run_start seeded flag and game version")
    shape_checks(c, events)

    # Walk the actions and find each one's event, in order.
    pos = 0
    last_chips = 0

    def find(etype, start):
        for i in range(start, len(events)):
            if events[i]["type"] == etype:
                return i
        return None

    expect = {
        "start": "run_start", "select": "blind_select", "skip": "blind_skip", "discard": "discard",
        "play": "play", "cash_out": "round_end", "reroll": "reroll", "sell": "sell", "use": "use",
        "next_round": "shop_exit", "rearrange": "jokers", "lose": "run_end",
    }
    matched = Counter()
    for n, act in enumerate(actions):
        name, params, info, after = act["action"], act["params"], act["info"], act["after"]
        etype = expect.get(name)
        if name == "buy":
            etype = "pack_open" if "pack" in params else ("voucher" if "voucher" in params else "buy")
        if name == "pack":
            etype = "pack_skip" if params.get("skip") else "pack_pick"
        if name == "set" and "chips" in params:
            last_chips = params["chips"]
        if not etype:
            continue
        i = find(etype, pos)
        label = "action %d %s %s" % (n + 1, name, json.dumps(params))
        if not c.ok(i is not None, label + " -> " + etype):
            continue
        e = events[i]
        pos = i + 1
        matched[etype] += 1
        money = after.get("money")
        if etype == "blind_select":
            c.ok(e.get("blind") == BLIND.get(info.get("blind")), label + ": blind " + str(e.get("blind")))
            c.ok(e.get("money") == money and e.get("ante") == after.get("ante"), label + ": money and ante")
            c.ok(events[i + 1]["type"] in ("hand_dealt", "deck_change"), label + ": followed by hand_dealt")
            last_chips = 0
        elif etype == "blind_skip":
            c.ok(e.get("tag") == info.get("tag") and e.get("blind") == BLIND.get(info.get("blind")), label + ": tag " + str(e.get("tag")))
        elif etype in ("discard", "play"):
            want = info.get("cards") or []
            got = e.get("cards") or []
            c.ok(len(got) == len(want) and all(g in ("?", w) for g, w in zip(got, want)),
                 label + ": cards %s" % got)
            if etype == "play":
                c.ok(isinstance(e.get("hand"), str) and e["hand"] not in ("", "?"), label + ": hand " + str(e.get("hand")))
                c.ok(abs(e.get("total", 0) - e.get("score", 0) - last_chips) < 1e-6, label + ": score adds up to total")
                if after.get("state") == "SELECTING_HAND":
                    c.ok(e.get("total") == after.get("chips"), label + ": total %s matches the game (%s)" % (e.get("total"), after.get("chips")))
                last_chips = e.get("total", 0)
        elif etype == "round_end":
            c.ok(e.get("won") is True and e.get("money") == money, label + ": won, money %s" % e.get("money"))
            c.ok(isinstance(e.get("cashOut"), list) and e["cashOut"] and e["cashOut"][0].get("label") == "Blind", label + ": cash-out lines")
            c.ok(find("shop_enter", pos) is not None, label + ": a shop_enter follows")
        elif etype == "reroll":
            c.ok(e.get("cost") == info.get("cost") and e.get("money") == money and len(e.get("items", [])) > 0,
                 label + ": cost %s, money %s, %d items" % (e.get("cost"), e.get("money"), len(e.get("items", []))))
        elif etype in ("buy", "pack_open", "voucher"):
            c.ok(e.get("item", {}).get("name") == info.get("label") and e.get("money") == money,
                 label + ": %s, money %s" % (e.get("item", {}).get("name"), e.get("money")))
            if etype == "buy":
                c.ok(isinstance(e.get("slot"), int) and e["slot"] >= 1, label + ": slot")
            if etype == "pack_open":
                c.ok(e.get("choices", 0) >= 1 and len(e.get("contents", [])) >= 1, label + ": choices and contents")
        elif etype == "pack_pick":
            key = info.get("key") or ""
            if len(key) == 3 and key[1] == "_":
                rank = "10" if key[2] == "T" else key[2]
                same = e.get("item", {}).get("kind") == "playing" and e["item"].get("card", "").startswith(rank + key[0])
            else:
                same = e.get("item", {}).get("name") == info.get("label")
            c.ok(same and e.get("index") == params.get("card", 0) + 1,
                 label + ": %s at %s" % (e.get("item", {}).get("name"), e.get("index")))
            if info.get("targets"):
                c.ok(e.get("targets") == info["targets"], label + ": targets %s" % e.get("targets"))
        elif etype == "sell":
            c.ok(e.get("item", {}).get("name") == info.get("label") and e.get("money") == money and e.get("amount", 0) > 0,
                 label + ": %s for %s" % (e.get("item", {}).get("name"), e.get("amount")))
        elif etype == "use":
            c.ok(e.get("item", {}).get("name") == info.get("label") and e.get("targets") == info.get("targets"),
                 label + ": %s on %s" % (e.get("item", {}).get("name"), e.get("targets")))
            nxt = events[i + 1] if i + 1 < len(events) else {}
            if info.get("key") == "c_hanged_man":
                c.ok(nxt.get("type") == "destroy" and nxt.get("cards") == info.get("targets") and nxt.get("via") == "The Hanged Man",
                     label + ": followed by destroy %s via %s" % (nxt.get("cards"), nxt.get("via")))
            else:
                c.ok(nxt.get("type") == "deck_change" and nxt.get("card") == info["targets"][0],
                     label + ": followed by deck_change %s -> %s" % (nxt.get("card"), nxt.get("result")))
        elif etype == "shop_exit":
            c.ok(e.get("money") == money and isinstance(e.get("jokers"), list), label + ": money %s, %d jokers" % (e.get("money"), len(e.get("jokers", []))))
        elif etype == "run_end":
            c.ok(e.get("won") is False and e.get("ante") == after.get("ante"), label + ": lost at ante %s" % e.get("ante"))
            prev = events[i - 1]
            c.ok(prev.get("type") == "round_end" and prev.get("won") is False, label + ": after a lost round_end")
        elif etype == "jokers":
            c.ok([j["name"] for j in e.get("jokers", [])] == info.get("labels"), label + ": order %s" % [j["name"] for j in e.get("jokers", [])])

    types = Counter(e["type"] for e in events)
    spec_types = ["run_start", "run_end", "blind_select", "blind_skip", "hand_dealt", "discard", "play", "draw",
                  "destroy", "round_end", "shop_enter", "reroll", "buy", "voucher", "pack_open", "pack_pick",
                  "pack_skip", "sell", "use", "deck_change", "shop_exit", "jokers"]
    c.ok(types["hand_dealt"] == types["blind_select"], "one hand_dealt per blind_select")
    won_rounds = sum(1 for e in events if e["type"] == "round_end" and e.get("won"))
    c.ok(types["shop_enter"] == won_rounds, "one shop_enter per won round_end")

    print("Run %s: %d events" % (rid, len(events)))
    print("Event types: " + ", ".join("%s %d" % (t, types[t]) for t in spec_types if types[t]))
    missing = [t for t in spec_types if not types[t]]
    if missing:
        print("Not in this recording: " + ", ".join(missing))
    passed = sum(1 for ok, _ in c.results if ok)
    print("Checks: %d passed, %d failed" % (passed, len(c.results) - passed))
    for w in c.failed():
        print("  FAIL " + w)
    sys.exit(1 if c.failed() else 0)


if __name__ == "__main__":
    main()
