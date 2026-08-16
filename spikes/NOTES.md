# Auto Racing netplay — working notes

Port of the FujiNet netplay engine from `~/Workspace/intv-baseball-experiment`
(see `PORTING.md` in this repo, copied from there — it is the procedure this
port follows, gate by gate). EXEC internals — boot, main loop, timer table,
input surfaces, RNG, volatile cells, jzIntv debugger facts — live in the
baseball repo's `spikes/NOTES.md` and are not repeated here. This file holds
only what is Auto-Racing-specific.

Everything below from recon.py (linear scan — candidates, not proof) plus a
first manual decode. Each item gets confirmed against `make dis` output at M2;
confirmed items get marked **[dis]**.

## Recon results (recon.py against rom/autorace.bin, 2026-08-16)

Cart: 4096 words at $5000-$5FFF (8 KB). Netcode segment at $6000 is free,
exactly as in Baseball.

Header:

```
timer table    $5029      start-of-game vector target  $5037
GRAM init      $5645
$500D = $03    border extension (top+left)
$500E = $01    FOREGROUND/BACKGROUND mode  (Baseball was colour stack!)
$500F-$5013    all $00
```

Timer table @ $5029 — three entries, TWO of them game logic:

```
entry 0: $1A71 interval $8001   music, stopped/one-shot  -> keep verbatim as entry 0
entry 1: $511E interval $0001   every pass  = 20 Hz, 50 ms tick
entry 2: $51B7 interval $000F   every 15    = 1.33 Hz, 751 ms  -- ARMED, not one-shot
```

- The pass is 3 frames — **measured** on this cart at M1 (2026-08-16):
  §2.1 recipe, `m 100 8` → `$0102 = 3, $0103 = 3`. 20 passes/second.
- MASTER_TICK must reproduce BOTH entries at their cadences; the /15
  countdown (`SLOW_CNT`) is sim state and must freeze during stalls.
- No calls to $181E/$1831/$1838/$1844 anywhere → no ARM_AUX_SHIM analogue,
  AUX_ARMED/AUX_CNT drop out of the RAM map and resync image tail.

RNG — 4 call sites:

```
$52F8 JSR $167D X_RAND1   patch operand words $52F9/$52FA
$59C8 JSR $167D X_RAND1   patch $59C9/$59CA
$5064 JSR $169E X_RAND2   patch $5065/$5066
$54F6 JSR $169E X_RAND2   patch $54F7/$54F8
```

Input — the game reads the RAW PORTS, not the EXEC-decoded $011F/$0120:

```
$511E:  MVO@ R6,R5          ; PSHR R5      (top of the 20 Hz tick)
$511F:  MVI  $01FE,R0       ; raw RIGHT port   <- operand word $5120
$5121:  COMR R0
$5122:  MVO  R0,$0124       ; EXEC raw-right cell
$5124:  MVI  $01FF,R0       ; raw LEFT port    <- operand word $5125
$5126:  COMR R0
$5127:  MVO  R0,$0123       ; EXEC raw-left cell
```

- Shadow-patch targets: **$5120 → SHADOW_RAW_R, $5125 → SHADOW_RAW_L**
  (right BEFORE left — opposite of Baseball's two $011F sites).
- Shadow cells are PORT-encoded (active-low, idle $FF): the game COMRs
  whatever it reads. The wire carries the $0123 encoding (idle $00).
- The EXEC event-dispatch surface ($035D) still exists: exactly ONE install,
  at $5040 (start-of-game), table ~$506A → handlers $5683 / $5074 / $5103.
  NET_NULL_TBL + LS_VDISPATCH still required. LS_TBL_ADOPT = cheap insurance.
- Slot meanings at $506A need dis1600 confirmation (recon's labels conflict
  with EXEC dispatch semantics).

Display — the game SCROLLS; Baseball's periodic header-reassert must NOT run:

```
$5EE0: MVI $019E,R0 / MVO R0,$0030    ; horizontal scroll delay
$5EE4: MVI $01A1,R0 / MVO R0,$0031    ; vertical scroll delay
$5F1D: MVI $019E,R0 / MVO R0,$0030    ; second site
$5F23: MVI $01A1,R0 / MVO R0,$0031
$5F29: MVO R0,$0020                   ; display enable strobe -- confirm at M2
```

- Backing cells $019E/$01A1 are INSIDE $015D-$01EF → already covered by
  LS_CKSUM and resync image section 1. No image layout change.
- RS_DISPLAY_RESET must lose its $0030/$0031 zeroing.
- Confirm at M2 whether the scroll writes run unconditionally per tick; if
  on-change-only, RS_REBASE must push restored $019E/$01A1 into $0030/$0031.

Quiescent point — none readable off $035D (single static install; a race has
no ball-dead). Candidate: **$015D**, set to $0011 at start-of-game, 13 refs
including the top of the slow tick — looks like the phase/state cell. Chase
its values (crash? pre-start countdown? race over?) in dis1600 at M2/M8.
Fallback: immediate push (RS_PEND_MAX = 1) — accept the jump.

Known recon false positives (checked by hand):

- $5DD5 / $5DE4 "MVO R0,$0000" — data tables, not MOB-register writes.
- $5443 "$01FF read" — actually `ANDI #$01FF,R4`.

## Open risks (owner: the M-gate named)

1. **$520F does `CMPI $035F`** — game code compares against the EXEC sound
   frame counter, a real-frame-timed volatile cell. Baseball never did this.
   If it gates game logic (not just SFX presentation) it is a determinism
   leak. Decode at M2; `make det` at M5 is the catcher.
2. Hidden input reads the linear scan can't see (computed pointers) —
   PORTING.md §3 flags Auto Racing for exactly this. M2 grep of the dis for
   every $01FE/$01FF/$011F/$0120/$0123/$0124 reference; M4 run-lag is the
   empirical proof.
3. 20 Hz doubles the per-second transaction count vs Baseball, and the INPUT
   frame widens to 3 input bytes (raw + dec + kp). Watch HUD `T` at M7/M10.
   Baseball measured ~24% of a 10 Hz budget → ~50% of a 20 Hz one. Should fit.

## Decisions taken at plan time

- Server: `server/intv_relay_server.py` (renamed copy of bbnet_server.py),
  `--game-name`/`--server-name` flags for the Lobby registration, default
  port **9101** (Baseball keeps 9100). DEFAULT_DELAY stays 3 → 150 ms at
  20 Hz, tuned at M10 from HUD `L`.
- INPUT frame: `len=6: type, tick_lo, tick_hi, raw($0123), dec($011F),
  kp($0121)` so LS_VDISPATCH copies verbatim. SES_FLEN INPUT $0505 → $0606.
  Server relays without parsing — no server change.
- Netcode symbols (LS_/RS_/SES_/NET_/FT_/MB_*) keep Baseball's names for
  diffability; game symbols are AR_* (AR_TICK_FAST $511E, AR_TICK_SLOW $51B7,
  AR_START $5037, AR_QUIESCENT tbd).
- Host (role 0) = left controller, as Baseball. Car/colour wording for the
  matched screen derived empirically at M7 (no 1979 manual on disk).
