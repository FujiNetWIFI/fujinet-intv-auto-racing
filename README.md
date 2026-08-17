# Auto Racing — FujiNet netplay

Two-player networked Mattel Auto Racing (1979) for the Intellivision, built
on the netplay engine from the Baseball port
(`~/Workspace/intv-baseball-experiment`).  Both consoles run the whole
original cart, lightly patched, in delay-based lockstep: one input byte per
player per sim tick through a TCP relay reached over FujiNet `N:TCP://`,
with CRC desync detection every 64 ticks and host state-push recovery.

Read `PORTING.md` for the engine model and the porting procedure this repo
followed; `spikes/NOTES.md` for everything Auto-Racing-specific (recon,
the dispatch-only input model, the VBLANK display dance, the phase machine,
and the bugs found on the way).

## What is different from Baseball

- **Input is dispatch-only.** The game never polls the decoded cells; all
  input enters through the `$035D` handler dispatch.  The virtual-dispatch
  engine (`src/vdispatch.asm`) is therefore shared by the local spikes and
  the lockstep engine, and the lag/det/replay spikes virtualize the
  dispatch instead of delaying a polled shadow.
- **Two game timer entries.** The 20 Hz tick runs every pass; the 1.33 Hz
  race clock is virtualized as `SLOW_CNT` (sim state, freezes in stalls,
  carried in the CRC and the resync image tail).
- **The track scrolls** via a VBLANK ISR state machine the game runs off
  the ISR vector.  The scroll registers are live sim-backed state: the
  display reassert never touches them, and terminal screens wait out the
  dance tail (`DANCE_SETTLE`) and park the mainline for good.
- **No ball-dead.**  The resync push gates on the phase cell `$015D`
  (bit 0 set = menus / crash / race-screen hold), capped at ~2 s.

## Build / test

Toolchain: `as1600`, `dis1600`, `bin2rom`, jzIntv (`~/Workspace/
jzintv-20200712-src`), fujinet-pc-rs232 dist for the emulated bridge.

    make verify-org     # dump must reassemble byte-identical to the cart
    make hook           # patched build + verify-patch (14 declared words)
    make run-virt       # virtualized dispatch, zero delay: must feel stock
    make run-lag        # 1 s input delay: interception proof
    make det            # determinism: scripted race, stall-injected run B
    make echo-test      # FujiNet transport spike (needs fujinet-pc)
    make rig            # two headless consoles, auto-matched, CRCs compared
    make m4             # desync fault injected, detected, repaired
    make peerleft       # opponent walks out (LEAVE_MODE=clean|timeout)
    make lobby          # matchmaking UI walked from the debugger

Server: `python3 server/intv_relay_server.py --port 9101`
(game-agnostic relay + matchmaking; `--game-name`/`--server-name` feed the
FujiNet Lobby registration; Baseball keeps 9100 on a shared host).

Hardware images (PiRTO II):

    make rom      SRV_HOST=fujinet.online   # build/autorace_net.rom
    make rom-hud  SRV_HOST=fujinet.online   # bring-up image with the HUD row

## Status (2026-08-16)

All emulated gates pass: byte-identical rebuild, 14/14 patch verification,
stock-feel hook, virt==hook bit-identical through the menus, 1 s lag proof,
determinism with stall injection over scripted racing, 100/100 echo rounds,
full rig (2,700+ ticks, 40 CRC pairs verified, DIAG zero), desync recovery
(fault injected and repaired at a quiescent phase), and both peer-left
branches with the terminal screen legible.

Not yet done: real-hardware validation on two PiRTO IIs (HUD `L/S/T/R`
reading + delay tuning), and one residual known leak — a race-phase
transition can consume real-frame sound-engine state, so under network
jitter a start/crash/finish transition occasionally desyncs once and costs
a sub-second resync freeze.  `spikes/NOTES.md` has the full analysis and
the fix candidate (wrap the game's X_SFX_OK-gated sound calls).

## FujiNet Lobby registration

Production runs register this server as a room on the FujiNet Lobby
(https://lobby.fujinet.online) so it shows up in the Intellivision Lobby
client (`/view?platform=intv`):

    server/run_production.sh        # relay on :9101, --lobby-enabled

Room name = game name ("Auto Racing"), appkey 11, client ROM
`TNFS://apps.irata.online/Intellivision/Games/Auto_Racing.rom` (upload the
built .rom there when releasing).  The publisher re-POSTs every 5 minutes
(the Lobby drops entries by stale lastping) and POSTs status "offline" on
shutdown.  Local rigs never register: `--lobby-enabled` is opt-in and the
rig targets force 127.0.0.1.  Contract test: `python3 tools/test_lobby_pub.py`.
