#!/bin/sh
# M2/M3 headless integration: netplay console (jzintv --fujinet against the
# live fujinet-pc BOIP) + relay server + scripted ghost opponent.
# The ghost JOINs the console, so no controller input is needed.
set -e
BUILD=build
JZINTV="${JZINTV:-$HOME/Workspace/jzintv-20200712-src/bin/jzintv}"
FN_BOIP="${FN_BOIP:-localhost:9995}"

python3 server/intv_relay_server.py --port 9101 > "$BUILD/m2_server.log" 2>&1 &
SRV=$!
sleep 0.5
python3 tools/ghost_peer.py --port 9101 --want-ticks 300 \
    > "$BUILD/m2_ghost.log" 2>&1 &
GHOST=$!
trap 'kill $SRV 2>/dev/null; kill $GHOST 2>/dev/null' EXIT

SCR="$BUILD/m2.scr"
{
    printf 'b 14D5\nr 10000000\ng 7 14D7\nn 14D5\n'    # skip title wait
    printf 'r 60000000\n'                               # ~65s of session+play
    printf 'm 8000 20\nm 8050 30\nq\n'                  # state + session cells
} > "$SCR"

SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy \
    timeout 100 "$JZINTV" -d --script="$SCR" --fujinet="$FN_BOIP" \
    -e rom/exec.bin -g rom/grom.bin "$BUILD/autorace_net.bin" \
    > "$BUILD/m2_run.out" 2>&1 || true

wait $GHOST && GRC=0 || GRC=$?
echo "--- ghost:"; cat "$BUILD/m2_ghost.log"
echo "--- server tail:"; tail -6 "$BUILD/m2_server.log"
echo "--- console cells (8060=role 8061=d 8062=active 8063=dropped; 8008/9=tick):"
grep -E '^80[0-7][0-9A-F]:' "$BUILD/m2_run.out" | head -8
exit $GRC
