#!/bin/sh
# Closes Balatro if running, then starts it again via launch_game.sh and waits for balatrobot.
cd "$(dirname "$0")/.."
taskkill //IM Balatro.exe //F >/dev/null 2>&1
sleep 2
./tools/launch_game.sh > tools/out/game.log 2>&1 &
for i in $(seq 1 60); do
  if curl -s -m 2 -X POST 127.0.0.1:12346 -d '{"jsonrpc":"2.0","method":"health","params":{},"id":1}' | grep -q ok; then echo "game up"; exit 0; fi
  sleep 1
done
echo "game did not start"; exit 1
