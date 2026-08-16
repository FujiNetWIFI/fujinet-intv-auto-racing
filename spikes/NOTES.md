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

## M2 findings (dis1600, 2026-08-16) — these REVISE the plan

**1. The input model is dispatch-only.** The game's $511F/$5124 port reads
feed ONLY the EXEC scan's edge-detection cells $0123/$0124 (compare-and-store
at $1536-$1537; the pre-latch forces the scan's "unchanged" path). No cart
code ever READS $0123/$0124, $011F/$0120. Input enters game state exclusively
through the $035D handler dispatch. Consequences:

- **Wire format stays Baseball's 5-byte INPUT frame** (dec $011F + kp $0121).
  No SES_FLEN change, no ghost_peer change, no extra rings. LS_PASS capture
  and LS_VDISPATCH copy verbatim.
- The $5120/$5125 shadow patch is hygiene (no live-port read left in game
  code), not the input path. Shadows are fed pass-through from live ports in
  every mode; the latch cells are volatile, unread, outside the CRC range.
- **The lag/det/replay spikes cannot work through the shadow patch**
  (Baseball's did — its game polled the shadowed cell). They must virtualize
  the dispatch locally: adopt the game's $035D table, null it during the real
  scan, capture live $011F/$0121 per tick, and replay delayed/scripted events
  through the live handlers. The dispatch engine (LS_VDISPATCH machinery)
  therefore moves out of lockstep.asm into a shared `src/vdispatch.asm` used
  by both the local spikes and the netcode.
- run-hook stays truly stock (no nulling, real scan dispatches live).

**2. The game runs a VBLANK display state machine off the ISR vector.**
Every fast tick ends with `JSR $5E83`: integrate scroll velocities
($019C/$019F, set by the tick) into positions, save the current ISR vector
($0100/$0101) into game scratch, install game ISR bodies ($5ED2/$5F06), and
poll the mainline↔ISR mailbox cell **$01AC** until the multi-frame STIC
update (scroll $0030/$0031 from $019E/$01A1, display-enable $0020 handshake
at $5F29) completes; the vector is restored before the tick returns.

- At every tick boundary the ISR vector is the EXEC default and
  $01AC/$019E/$01A1 are quiescent → stalls at tick boundaries are safe,
  those cells stay in the CRC range, and the resync image needs no ISR
  vector entry. RS_REBASE needs no scroll re-push: the next tick's dance
  reasserts $0030/$0031 from restored cells.
- The $5F29 → $0020 write is the display-enable handshake the game ISR must
  do while it has replaced the EXEC ISR. Presentation-only.
- Residual risk: if the dance can ever span a tick boundary, ISR-written
  cells race LS_CKSUM. make det with stall injection (M5) is the catcher.

**3. $520F "CMPI $035F" is benign** — a loop-bound compare of pointer R5
against the constant $035F while walking the object table during race init
($51F2). Not a read of the sound frame counter. Risk closed.

**4. Phase machine ($015D):** $11 = course select, $0D = car select
(transitions by XOR), **0 = racing** (set at $522E when race init completes;
menu phases are odd — bit 0 skips the race clock in the slow tick; bit 7*256
set suppresses input handlers). Crash/finish values: chase at M8 via the
reads at $5391/$53CB/$548E.

**5. Confirmed patch sites** (nothing else touches them): header $5002-$5005;
RNG JSR operand pairs $52F9/A, $59C9/A (X_RAND1), $5065/6, $54F7/8 (X_RAND2)
— note $5064 is in the start-of-game path (random default course; the
wrapper + server seed keep it in sim space); input operands $5120 (right port
$01FE) and $5125 (left port $01FF). Handler table at $506A confirmed:
slot 0 → $5683, slot 2 → $5074, slots 4/6/8 → $5103; single install $503F.

## M3 findings (2026-08-16)

- **Cadence gate passed objectively**: stock vs hooked, fast entry fires every
  pass and slow entry every 15th at identical pass alignment (hooked stops sit
  a constant +14.8k cycles later = NET_START zeroing overhead).  Note the pass
  is 4 real frames during menus, not 3: the game's VBLANK dance replaces the
  EXEC ISR for ~1 frame/tick and $0102 doesn't count those frames.  Wall
  tick rate is therefore phase-dependent; sim semantics (per-pass) unaffected.
- **Event semantics** (from live probing, they differ from Baseball's notes):
  handlers get keypad digits 1-based and the game 0-indexes them (`DECR R0`
  at $5075).  Menu flow: digit = pick, **ENTER ($28 raw) = accept** (event
  $B - 1 = $A is what `CMPI #$A` matches -- NOT the '0' key).  Car select
  needs each pad to pick a different car, then each pad's ENTER clears its
  own phase bit ((ctrl+1)*4 XOR).  Phases observed: $11 course, $0D cars,
  $09/$05 one-confirmed, race init -> 0, then **$03 once the race screen is
  up** (semantics of 3 vs 0 to pin down at M8).
- **LS_VDISPATCH needed one AR extension**: the scan's held path ($15AC)
  fires slot 0 with R0 = -1 once, on the pass after a disc event, and Auto
  Racing's disc handler needs it (negative event = disc released, flag 2 at
  $0177+p*16; without it steering latches).  VD now emits it on a ring
  change to a bit6-set/bit7-clear value.  Action classes ($0121 1-3) re-fire
  R0=0 every pass while held, R0=1 fresh, R0=-1 on release -- VD already
  matched that, verified against the EXEC code.
- **virt == hook, bit for bit**, through the whole menu flow and into the
  race phase (same canonical RNG seed, same tick alignment, only the
  dispatch path differs).  This is the objective form of the "feels stock"
  gate; controller feel still gets a human pass on hardware at M10.
- **Headless input injection recipe** (for test scripts): poking $01FF or
  the shadow cells does not work -- the scan and the game latch must AGREE
  or every pass looks like an edge.  Force all four read sites per pass, in
  stop order: `b 5122` (right latch, `g 0 <val>`), `b 5127` (left latch,
  `g 0`), `b 1532` twice (scan left then right, `g 2`).  Sync to the stop
  cycle first (one unforced round), hold a value 3-4 passes, release 3-4.
  NEVER add extra breakpoints (e.g. on handlers) to an injection run: every
  unexpected stop consumes one scripted `r` and desynchronizes every g-force
  after it.  Keypad raw codes: rows $01/$02/$04/$08 (top->bottom), columns
  $80/$40/$20 (left->right); '1'=$81 '2'=$41 '8'=$44 '0'=$48 Enter=$28.

## M7 finding: the race-restart-after-stall leak (2026-08-16)

The one determinism leak this cart has shown, found when the shared-script
det run started fuzzing keypad events during the race screen:

- Reproducible: run A vs stall-injected run B stayed byte-identical through
  tick 296 -- surviving four injected stalls including one mid-race -- and
  diverged only at the fuzz-triggered RACE RESTART (~tick 297; keypad '1'
  in phase 3 computed-jumps to the re-init at $51F2 via $5111-$511D).
- Before the restart, the ONLY differing cells were CPU-stack dead slots
  ($02F5/$02F6/$02FB/$02FD) and $030D (values 5 vs 1) -- a cell with no
  static references anywhere, i.e. computed access; real-frame-timed,
  stall-shifted.  After the restart, car state ($0172/$0173), scroll
  integration ($019D/$019E/$01A0) and the racing-tick parity ($0192)
  diverge permanently.
- The restart path re-arms the EXEC music system ($1A61, track $A; race
  init also plays track 5), whose state ($0125/$0126 countdown, $0143/$0144
  position -- both visibly shifted by stalls) is real-frame-timed by
  design.  Baseball kept music out of sim space safely because nothing fed
  back; on this cart the restart moment consumes some of that state
  (mechanism not fully pinned -- the $0172 restart-write comes from a
  computed store the static dis does not show).
- Mitigations in place: (a) automated fuzz masks decoded values to $3F
  (disc-space chaos -- steering, settles) so det/rig runs never restart
  mid-fuzz; menu/keypad paths are covered by the deterministic script.
  (b) In real matches a restart-after-stall desync is caught by the CRC
  exchange and repaired by the push, which the RS_PENDING gate (phase
  bit 0 set = quiescent, and the restart IS phase 3) lands exactly at the
  restart moment -- minimal visible jump, pre-race.
- Proper fix to investigate at M8/M10: identify the computed reader of the
  sound/stack-region state on the restart path (watch $030D and the
  restart's writes), then either carry the cell in the image + CRC or
  deterministically reset it at race init.

## M7 rig results (2026-08-16)

- End-to-end pipeline green: client_sim, ghost-peer m2 (300 lockstep ticks
  through fujinet-pc), make lobby (all 12 UI checks incl. handover to the
  stock SELECT COURSE screen), make rig (2,700+ ticks, 40 CRC pairs, DIAG
  zero, no drops).
- **The one real engine bug found: SCR_STEP clobbered R2 inside LS_PASS's
  NET_FUZZ capture, where R2 = T+d (ring slot + the tick the INPUT frame
  carries).**  During the script phase both consoles corrupted rings
  SYMMETRICALLY (identical garbage placement -> CRCs agreed!); when the
  script ended SCR_STEP returned R2=0, every fuzz input went out as
  "tick 0", the peer dropped them as stale, and each console saw only its
  own steering -- caught by the first post-script CRC, reproducibly.
  Lesson (general): a helper that returns through registers must be
  audited against EVERYTHING live in the caller's registers at that point;
  symmetric corruption can sail through CRC gates for hundreds of ticks.
- One residual intermittent: a single self-repaired CRC mismatch at an
  early-fuzz tick appeared in 1 of 3 rig runs (likely the sound-state leak
  above, triggered by a network stall).  The resync repaired it and 2,200+
  ticks then ran verified-clean, which is exactly the safety net's job.

## The residual leak, fully characterized (M7-M9 evidence)

Intermittent single CRC mismatch (2 of ~6 rig runs, always the first CRC
after a race-phase transition), self-repaired by the resync at the
quiescent phase.  Probe evidence (LS_CKSUM-breakpoint dumps on both rig
consoles): byte-identical sim through tick 256, then by tick 320 one
console sits in phase 3 (crash/hold, clock stopped at 17) while the other
is still phase 0 (clock 18) -- a phase transition fired one slow-tick
apart.  With identical state + identical inputs, the transition decision
must read non-sim state; the same signature as the det-mode
restart-after-stall leak ($030D-class real-frame sound/stack cells).
Suspect: the crash/finish paths call EXEC sound entries whose X_SFX_OK
gate ($0149, SFX busy -- real-frame timed) returns via R4 (skip) vs R5
(play); if any game call site placed logic behind that gate, stall-shifted
SFX state changes sim flow.  Follow-up fix: find the game's gated sound
JSRs in the dis, and wrap them (patch map) with a shim that makes the
gate deterministic.  Until then: at most one sub-second resync freeze
around a race start/crash/finish under network jitter -- the safety net's
job, and the m4 gate proves that path end to end.

## Open risks

1. VBLANK-dance/tick-boundary coherence (above, §2) — M5 det + M7 rig catch.
2. LS_VDISPATCH's replication of the scan must reproduce the event flavors
   Auto Racing's handlers rely on (held-disc every pass, keypad edges via
   the $0121 state cell). Divergence is identical on both consoles (sync
   safe) but can affect feel — M3.5 virt gate is the check.
3. 20 Hz doubles the per-second transaction count vs Baseball. Watch HUD `T`
   at M7/M10. Baseball measured ~24% of a 10 Hz budget. Should fit.

## Decisions taken at plan time

- Server: `server/intv_relay_server.py` (renamed copy of bbnet_server.py),
  `--game-name`/`--server-name` flags for the Lobby registration, default
  port **9101** (Baseball keeps 9100). DEFAULT_DELAY stays 3 → 150 ms at
  20 Hz, tuned at M10 from HUD `L`.
- INPUT frame: ~~widened to 3 input bytes~~ **superseded by M2 finding 1**:
  stays Baseball's `len=5: type, tick_lo, tick_hi, dec($011F), kp($0121)`.
- Netcode symbols (LS_/RS_/SES_/NET_/FT_/MB_*) keep Baseball's names for
  diffability; game symbols are AR_* (AR_TICK_FAST $511E, AR_TICK_SLOW $51B7,
  AR_START $5037, AR_QUIESCENT tbd).
- Host (role 0) = left controller, as Baseball. Car/colour wording for the
  matched screen derived empirically at M7 (no 1979 manual on disk).
