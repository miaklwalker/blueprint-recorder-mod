# Blueprint Recorder

A Steamodded mod that records your Balatro run and sends it to
[blueprintseedanalyzer.app](https://blueprintseedanalyzer.app) as you play: the seed,
blinds, every hand, discard and draw, shops, buys, packs, sells, uses and deck changes.
It only watches. It never changes the game or its random numbers.

The API it speaks is `docs/plans/recorder-api.md` in blueprint-rewrite.

## Install

1. Install [Steamodded](https://github.com/Steamodded/smods) (1.0 or later) and lovely.
2. Copy this folder to `%APPDATA%\Balatro\Mods\BlueprintRecorder`.
3. On the website, sign in and open **Link your game** to get a code.
4. In Balatro: **Mods > Blueprint Recorder > Config**, type or paste the code, press **Link**.

The badge in the bottom-left corner shows the status: Not linked, Linked as <name>,
Recording, or Offline, N waiting.

## Play this

On the website, **Play this** on a run, a seed or a leaderboard asks your linked game to
start that seed, deck and stake. The mod checks for one every few seconds; the game shows
it and starts it only if you press **Start**. Starting it leaves the run you're in, which
continues from its last save.

## Game time

Each event carries `rt`: milliseconds the run has been on screen and not paused. It's kept
in the run's save, so a continued run carries on from where it was saved. Leaderboard times
use it.

- It's measured with the high-resolution clock (`love.timer.getTime`), not the frame time
  the game hands to mods, which Balatro smooths and caps at 0.1 s: a hitch, a save or a
  frame rate under 10 would otherwise lose time.
- An event that waits for the game's animations before it's sent (a played hand, the win
  screen) also carries `at`: the game time of the action itself. Win, naneinf and ante
  times use `at`, so a long scoring animation doesn't add to them.

## Settings

- **Link / Unlink**: swaps the code for a recorder key, stored only in
  `%APPDATA%\Balatro\config\BlueprintRecorder.jkr`. Unlink forgets it here; revoke it
  on the website to remove it there too.
- **Record runs**: on or off.
- **Server**: Production (`https://api.blueprintseedanalyzer.app`, the default) or Local
  (`http://127.0.0.1:8787`). A game set to the old Test server moves to Production and
  needs a new link code. `BPR_SERVER` still points one session at any server.

Events wait in `%APPDATA%\Balatro\BlueprintRecorder\queue.json` until the server has
them, so nothing is lost when the game closes or the network drops.

## Layout

- `main.lua`: setup, linking, the update/draw/quit hooks.
- `src/hooks.lua`: wraps the game's actions (select/skip blind, play, discard, buy,
  use, sell, reroll, packs, cash out, shop exit, start run, win).
- `src/recorder.lua`: run lifecycle, ordering of finishers, deck/hand/joker tracking.
- `src/cards.lua`: Card strings and Item objects.
- `src/net.lua`, `src/net_thread.lua`: the send queue and the background HTTP thread.
- `src/store.lua`: queue and per-run counters on disk.
- `src/ui.lua`: settings page and badge.

## Testing

Needs Python 3, balatrobot installed as a mod (JSON-RPC on port 12346).

```sh
python tools/mock_server.py --port 8799 --out tools/out/events.jsonl &   # stand-in server
./tools/restart_game.sh            # starts Balatro pointed at the mock, links with BP-TEST-CODE
python tools/drive_run.py          # scripted run on ECEM83FA, Red Deck, White Stake
python tools/check_recording.py    # compares the recording with what the script did
python tools/restart_test.py       # queue survives a killed game; continued run keeps its id
python tools/unlink_test.py        # a 401 forgets the key and stops sending
```

Environment variables for testing only: `BPR_SERVER` (server for this session),
`BPR_LINK_CODE` (redeem at start-up when not linked), `BPR_DEBUG=1` (log each event),
`BPR_UI_SELFTEST=1` (open the settings page on the main menu), `BPR_PLAY_AUTOANSWER=start|decline` (press that button on a Play this offer).
