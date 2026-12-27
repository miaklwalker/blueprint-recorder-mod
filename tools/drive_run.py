"""Plays a scripted run through balatrobot and logs every action it takes.

python tools/drive_run.py [--port 12346] [--seed ECEM83FA] [--log tools/out/actions.json]
                          [--antes 2] [--stop-after N]

The log is a list of {"action", "params", "info", "after"} where "after" is the
game state balatrobot returned (money, state, ante). check_recording.py compares
it with what the recorder sent.
"""

import argparse
import json
import sys
import time
import urllib.request
from collections import Counter

PORT = 12346
LOG = []
RANKS = {"2": 2, "3": 3, "4": 4, "5": 5, "6": 6, "7": 7, "8": 8, "9": 9, "T": 10, "10": 10,
         "J": 11, "Q": 12, "K": 13, "A": 14}
NEEDS_TARGETS = {
    "c_magician": 1, "c_empress": 1, "c_heirophant": 1, "c_lovers": 1, "c_chariot": 1,
    "c_justice": 1, "c_devil": 1, "c_tower": 1, "c_star": 1, "c_moon": 1, "c_sun": 1,
    "c_world": 1, "c_strength": 1, "c_hanged_man": 1, "c_death": 2,
    "c_talisman": 1, "c_deja_vu": 1, "c_trance": 1, "c_medium": 1, "c_cryptid": 1, "c_aura": 1,
}


class RpcError(Exception):
    pass


def rpc(method, params=None):
    body = json.dumps({"jsonrpc": "2.0", "method": method, "params": params or {}, "id": 1}).encode()
    req = urllib.request.Request("http://127.0.0.1:%d" % PORT, data=body,
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=120) as r:
        data = json.loads(r.read())
    if "error" in data:
        raise RpcError("%s: %s" % (method, data["error"].get("message")))
    return data["result"]


def summary(gs):
    return {"state": gs.get("state"), "money": gs.get("money"), "ante": gs.get("ante_num"),
            "round": gs.get("round_num"), "chips": (gs.get("round") or {}).get("chips")}


SEAL = {"RED": "red", "BLUE": "blue", "GOLD": "gold", "PURPLE": "purple"}
ENH = {"BONUS": "bonus", "MULT": "mult", "WILD": "wild", "GLASS": "glass", "STEEL": "steel",
       "STONE": "stone", "GOLD": "gold-card", "LUCKY": "lucky"}
EDI = {"FOIL": "foil", "HOLO": "holographic", "POLYCHROME": "polychrome", "NEGATIVE": "negative"}


def card_str(c):
    """The spec's Card string for a balatrobot card."""
    v = c.get("value") or {}
    rank = v.get("rank")
    rank = "10" if rank in ("T", "10") else rank
    s = "%s%s" % (rank, v.get("suit"))
    m = c.get("modifier") or {}
    if m.get("seal") in SEAL:
        s += ":" + SEAL[m["seal"]]
    if m.get("enhancement") in ENH:
        s += ":" + ENH[m["enhancement"]]
    if m.get("edition") in EDI:
        s += ":" + EDI[m["edition"]]
    return s


def act(action, params=None, info=None):
    gs = rpc(action, params)
    entry = {"action": action, "params": params or {}, "info": info or {}, "after": summary(gs)}
    LOG.append(entry)
    print("%-10s %-40s -> %s $%s" % (action, json.dumps(params or {})[:40], gs.get("state"), gs.get("money")))
    return gs


def wait_state(*states, timeout=60):
    end = time.time() + timeout
    while time.time() < end:
        gs = rpc("gamestate")
        if gs["state"] in states:
            return gs
        time.sleep(0.3)
    raise RuntimeError("timed out waiting for %s" % (states,))


def cards_of(area):
    return (area or {}).get("cards") or []


def best_play(hand):
    """Indices of a decent hand: flush, else the biggest rank groups, up to 5 cards."""
    by_suit = {}
    for i, c in enumerate(hand):
        by_suit.setdefault(c["value"].get("suit"), []).append(i)
    for idx in by_suit.values():
        if len(idx) >= 5:
            return sorted(idx, key=lambda i: -RANKS.get(hand[i]["value"].get("rank"), 0))[:5]
    counts = Counter(c["value"].get("rank") for c in hand)
    order = sorted(range(len(hand)), key=lambda i: (-counts[hand[i]["value"].get("rank")],
                                                    -RANKS.get(hand[i]["value"].get("rank"), 0)))
    picked = [i for i in order if counts[hand[i]["value"].get("rank")] >= 2][:5]
    if not picked:
        picked = order[:1]
    return sorted(picked)


def worst_cards(hand, n=3):
    counts = Counter(c["value"].get("rank") for c in hand)
    singles = [i for i, c in enumerate(hand) if counts[c["value"].get("rank")] == 1]
    singles.sort(key=lambda i: RANKS.get(hand[i]["value"].get("rank"), 0))
    return sorted(singles[:n]) or [0]


def play_round(discard_first=True):
    gs = wait_state("SELECTING_HAND")
    target = None
    for b in gs["blinds"].values():
        if b.get("status") == "CURRENT":
            target = b.get("score")
    if discard_first and gs["round"]["discards_left"] > 0:
        hand = cards_of(gs["hand"])
        idx = worst_cards(hand)
        act("discard", {"cards": idx}, {"cards": [card_str(hand[i]) for i in idx]})
        gs = wait_state("SELECTING_HAND")
    while True:
        hand = cards_of(gs["hand"])
        idx = best_play(hand)
        if gs["round"]["hands_left"] == 1 and target:
            # Make sure the scripted run survives the last hand.
            need = target - gs["round"]["chips"]
            if need > 0:
                act("set", {"chips": max(0, target - 5)}, {"note": "keep the run alive"})
        gs = act("play", {"cards": idx}, {"cards": [card_str(hand[i]) for i in idx]})
        if gs["state"] == "SELECTING_HAND":
            continue
        gs = wait_state("ROUND_EVAL", "GAME_OVER", "SELECTING_HAND")
        if gs["state"] == "SELECTING_HAND":
            continue
        return gs


def pack_choice(gs):
    pack = cards_of(gs.get("pack"))
    if not pack:
        return None
    hand = cards_of(gs.get("hand"))
    for i, c in enumerate(pack):
        key = c.get("key")
        n = NEEDS_TARGETS.get(key)
        if n and len(hand) >= n:
            return {"card": i, "targets": list(range(n))}, c, [card_str(hand[j]) for j in range(n)]
    for i, c in enumerate(pack):
        if c.get("key") not in NEEDS_TARGETS and c.get("key") not in ("c_ankh", "c_wraith", "c_hex"):
            return {"card": i}, c, None
    return None


def shop(n, gs, used_tarot):
    gs = wait_state("SHOP")
    act("set", {"money": 40}, {"note": "pocket money for the script"})
    gs = rpc("gamestate")
    # Reroll once.
    gs = act("reroll", {}, {"cost": gs["round"].get("reroll_cost")})
    # Buy a joker if there is room.
    for i, c in enumerate(cards_of(gs["shop"])):
        if c.get("set") == "JOKER" and gs["jokers"]["count"] < gs["jokers"]["limit"]:
            gs = act("buy", {"card": i}, {"key": c["key"], "label": c.get("label")})
            break
    # Buy a tarot to use on cards later.
    if not used_tarot:
        for i, c in enumerate(cards_of(gs["shop"])):
            if c.get("set") == "TAROT" and NEEDS_TARGETS.get(c.get("key")) and \
                    gs["consumables"]["count"] < gs["consumables"]["limit"]:
                gs = act("buy", {"card": i}, {"key": c["key"], "label": c.get("label")})
                break
    # Open the first pack and pick from it; open the second and skip it.
    packs = cards_of(gs.get("packs"))
    if packs:
        gs = act("buy", {"pack": 0}, {"key": packs[0]["key"], "label": packs[0].get("label")})
        gs = wait_state("SMODS_BOOSTER_OPENED")
        choice = pack_choice(gs)
        if choice:
            params, card, targets = choice
            gs = act("pack", params, {"key": card["key"], "label": card.get("label"), "targets": targets})
        else:
            gs = act("pack", {"skip": True}, {"note": "nothing pickable"})
        gs = wait_state("SHOP", "SMODS_BOOSTER_OPENED")
        while gs["state"] == "SMODS_BOOSTER_OPENED":
            gs = act("pack", {"skip": True})
            gs = wait_state("SHOP", "SMODS_BOOSTER_OPENED")
    packs = cards_of(gs.get("packs"))
    if packs and gs["money"] >= packs[0].get("cost", {}).get("buy", 99):
        gs = act("buy", {"pack": 0}, {"key": packs[0]["key"], "label": packs[0].get("label")})
        gs = wait_state("SMODS_BOOSTER_OPENED")
        gs = act("pack", {"skip": True})
        gs = wait_state("SHOP")
    # Buy the voucher in the first shop.
    if n == 1:
        vs = cards_of(gs.get("vouchers"))
        if vs:
            gs = act("set", {"money": max(gs["money"], vs[0].get("cost", {}).get("buy", 10) + 5)}, {"note": "voucher money"})
            gs = act("buy", {"voucher": 0}, {"key": vs[0]["key"], "label": vs[0].get("label")})
    # Sell a joker in the second shop.
    if n == 2 and gs["jokers"]["count"] > 0:
        j = cards_of(gs["jokers"])[0]
        gs = act("sell", {"joker": 0}, {"key": j["key"], "label": j.get("label")})
    gs = act("next_round", {})
    return gs


def use_tarot(gs):
    """Uses a held tarot on cards in hand. Returns True if one was used."""
    hand = cards_of(gs.get("hand"))
    for i, c in enumerate(cards_of(gs.get("consumables"))):
        n = NEEDS_TARGETS.get(c.get("key"))
        if n and len(hand) >= n:
            targets = list(range(n))
            act("use", {"consumable": i, "cards": targets},
                {"key": c["key"], "label": c.get("label"), "targets": [card_str(hand[j]) for j in targets]})
            return True
    return False


def main():
    global PORT
    p = argparse.ArgumentParser()
    p.add_argument("--port", type=int, default=12346)
    p.add_argument("--seed", default="ECEM83FA")
    p.add_argument("--log", default="tools/out/actions.json")
    p.add_argument("--antes", type=int, default=2)
    p.add_argument("--no-lose", dest="lose", action="store_false", help="leave the run going at the end")
    p.add_argument("--stop-after", type=int, default=0, help="stop after this many blinds (for the restart test)")
    a = p.parse_args()
    PORT = a.port

    rpc("menu")
    wait_state("MENU")
    act("start", {"deck": "RED", "stake": "WHITE", "seed": a.seed})
    used_tarot = False
    done = {}
    shops = 0
    blinds = 0
    plan = {1: ["select", "skip", "select"], 2: ["skip", "select", "select"]}
    for ante in range(1, a.antes + 1):
        for what in plan.get(ante, ["select", "select", "select"]):
            gs = wait_state("BLIND_SELECT")
            if what == "skip":
                sel = next((b for b in gs["blinds"].values() if b.get("status") == "SELECT"), {})
                gs = act("skip", {}, {"tag": sel.get("tag_name"), "blind": sel.get("type")})
                # Some tags open a pack straight away.
                gs = wait_state("BLIND_SELECT", "SMODS_BOOSTER_OPENED")
                while gs["state"] == "SMODS_BOOSTER_OPENED":
                    gs = act("pack", {"skip": True})
                    gs = wait_state("BLIND_SELECT", "SMODS_BOOSTER_OPENED")
                continue
            on_deck = next((b.get("type") for b in gs["blinds"].values() if b.get("status") == "SELECT"), None)
            gs = act("select", {}, {"blind": on_deck})
            blinds += 1
            gs = wait_state("SELECTING_HAND")
            if not used_tarot:
                used_tarot = use_tarot(gs)
                gs = wait_state("SELECTING_HAND")
            if not done.get("rearrange") and gs["jokers"]["count"] >= 2:
                order = list(range(gs["jokers"]["count"]))[::-1]
                before = [j.get("label") for j in cards_of(gs["jokers"])]
                gs = act("rearrange", {"jokers": order}, {"labels": [before[i] for i in order]})
                done["rearrange"] = True
                time.sleep(2)
            if not used_tarot and blinds >= 3:
                # No tarot came up in the shops: add Strength to test use and deck_change.
                act("add", {"key": "c_strength"}, {"note": "test card"})
                gs = wait_state("SELECTING_HAND")
                used_tarot = use_tarot(gs)
                gs = wait_state("SELECTING_HAND")
            if not done.get("destroy") and blinds >= 3:
                # The Hanged Man, added through balatrobot's debug "add", to test destroy.
                act("add", {"key": "c_hanged_man"}, {"note": "test card"})
                gs = wait_state("SELECTING_HAND")
                hand = cards_of(gs["hand"])
                idx = len(cards_of(gs["consumables"])) - 1
                act("use", {"consumable": idx, "cards": [0]},
                    {"key": "c_hanged_man", "label": "The Hanged Man", "targets": [card_str(hand[0])]})
                done["destroy"] = True
                gs = wait_state("SELECTING_HAND")
            gs = play_round(discard_first=True)
            if gs["state"] == "GAME_OVER":
                print("game over")
                break
            act("cash_out", {})
            if a.stop_after and blinds >= a.stop_after:
                break
            shops += 1
            gs = shop(shops, gs, used_tarot)
            used_tarot = used_tarot or any(e["action"] == "use" for e in LOG)
        else:
            continue
        break
    if a.lose and not a.stop_after:
        # End the run: play out the next blind without help, so it is lost.
        gs = wait_state("BLIND_SELECT")
        act("select", {}, {"blind": next((b.get("type") for b in gs["blinds"].values() if b.get("status") == "SELECT"), None)})
        gs = wait_state("SELECTING_HAND")
        while gs["state"] == "SELECTING_HAND":
            hand = cards_of(gs["hand"])
            gs = act("play", {"cards": [0]}, {"cards": [card_str(hand[0])]})
            gs = wait_state("SELECTING_HAND", "GAME_OVER", "ROUND_EVAL")
        LOG.append({"action": "lose", "params": {}, "info": {}, "after": summary(gs)})
        print("run over:", gs["state"])
    with open(a.log, "w") as f:
        json.dump(LOG, f, indent=1)
    print("logged %d actions to %s" % (len(LOG), a.log))


if __name__ == "__main__":
    try:
        main()
    finally:
        if LOG:
            import os
            os.makedirs("tools/out", exist_ok=True)
            with open("tools/out/actions.partial.json", "w") as f:
                json.dump(LOG, f, indent=1)
