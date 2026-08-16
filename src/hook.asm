; Netcode hook segment.
;
; The cart header's timer-table pointer ($5002) is patched to NEW_TIMER_TBL.
; Entry 0 must stay the EXEC music note timer verbatim: the music system
; re-arms "the first table entry" through the header pointer with per-note
; durations (countdown slot $0125, EXEC-managed real-frame timing) -- it is
; presentation-only and deliberately NOT drawn into sim-tick space.
; Entry 1 is our master dispatcher, every frame; it re-creates the original
; cadence of the game tick (per 2) and the one-shot aux timer ($30) in
; sim-tick space so a future lockstep stall freezes them atomically.

        ORG     $6000

NEW_TIMER_TBL:
        DECLE   X_MUSIC_TICK AND $FF, X_MUSIC_TICK SHR 8
        DECLE   $01, $80                ; interval $8001: stopped, one-shot
        DECLE   MASTER_TICK AND $FF, MASTER_TICK SHR 8
        DECLE   $01, $00                ; every frame, always armed
        DECLE   $00, $00                ; terminator

; ---------------------------------------------------------------------------
; NET_START -- patched start-of-game vector ($5004).  Runs before the EXEC
; main loop starts (the EXEC jumps here with R5 = $108F), so netcode RAM is
; initialized before the first MASTER_TICK.  Falls through to the original
; start routine, preserving R5.
; ---------------------------------------------------------------------------
NET_START:
        PSHR    R5                      ; EXEC main-loop return -- JSRs below
                                        ; clobber R5, and BB_START returns
                                        ; through it into the main loop
        MVII    #NET_RAM, R4
        MVII    #NET_RAM_SIZE, R1
        CLRR    R0
@@zero: MVO@    R0,     R4
        DECR    R1
        BNEQ    @@zero
        MVII    #SPIKE_DELAY, R0        ; input delay depth (spike knob)
        MVO     R0,     DELAY_EN
        ; canonical game RNG seed -- in netplay this comes from START;
        ; fixed for now so identical runs are identical by construction
        MVII    #$34,   R0
        MVO     R0,     RNG_LO
        MVII    #$12,   R0
        MVO     R0,     RNG_HI
        MVII    #$77,   R0              ; scripted-input PRNG seed (spike c)
        MVO     R0,     SLF_LO
        MVII    #$C3,   R0
        MVO     R0,     SLF_HI
        MVII    #$34,   R0              ; prev-RNG breadcrumb baseline
        MVO     R0,     RNGP_LO
        MVII    #$12,   R0
        MVO     R0,     RNGP_HI
    IF SPIKE_ECHO <> 0
        JSR     R5,     ECHO_TEST       ; parks with results; never returns
    ENDI
    IF NET_SESSION <> 0
        JSR     R5,     SES_MAIN        ; login/lobby; arms NET_ACTIVE or not
    ENDI
        PULR    R5
        J       BB_START

; ---------------------------------------------------------------------------
; ARM_AUX_SHIM -- replaces the game's EXEC set-timer call at $509F (which
; hardcoded the original table address $5024).  Arms the virtualized
; one-shot: BB_AUX_TICK fires $30 sim-frames from now, once.
; ---------------------------------------------------------------------------
ARM_AUX_SHIM:
        PSHR    R5
        MVII    #1,     R0
        MVO     R0,     AUX_ARMED
        MVII    #$30,   R0
        MVO     R0,     AUX_CNT
        PULR    R7

; NET_NULL_TBL: handed to the EXEC scan (via $035D) during netplay so its
; event dispatch resolves null pointers and never calls game code from real
; local input.  Zeros on both sides of the base cover negative slot indexes.
NET_NULL_TBL:
        DECLE   0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        DECLE   0, 0, 0, 0, 0, 0, 0, 0, 0, 0

; ---------------------------------------------------------------------------
; MASTER_TICK -- timer entry 1, dispatched by the EXEC every main-loop pass.
; May clobber R0-R3 (the EXEC dispatch preserves R4/R5 and re-reads its walk
; state per entry).  Returns via the R5 the dispatcher handed us.
; ---------------------------------------------------------------------------
MASTER_TICK:
        PSHR    R5
    IF STALL_N <> 0
        ; Stall injector (spike c): every 64th pass, busy-spin ~STALL_N
        ; frames INSIDE the dispatch (mainline).  The ISR keeps firing but
        ; $0102 sits at 0 mid-pass, so it takes its skip path: display and
        ; PLAY_NOTE continue, object motion and the rest of the pass freeze.
        ; This is exactly how a future network-wait stall will behave; a
        ; skip-dispatch stall is WRONG (object motion would run on).
        MVI     FRM_CTR, R0
        INCR    R0
        ANDI    #$3F,   R0
        MVO     R0,     FRM_CTR
        BNEQ    @@no_stall
        ; Freeze the ISR phase counter while spinning: otherwise the pass's
        ; phased work (object motion) runs during the spin and the delayed
        ; game tick reads post-motion state -- an intra-pass ordering leak.
        DIS
        MVI     $102,   R2
        CLRR    R0
        MVO     R0,     $102
        EIS
        MVII    #STALL_N * 3000, R1     ; ~15 cycles/iter, ~1 frame per 1000
@@spin: DECR    R1
        BNEQ    @@spin
        DIS
        MVO     R2,     $102
        EIS
@@no_stall:
    ENDI
    IF NET_SESSION <> 0
        MVI     NET_ACTIVE, R0
        TSTR    R0
        BEQ     @@mt_local
        JSR     R5,     LS_PASS         ; lockstep netplay path
        PULR    R7
@@mt_local:
    ENDI
        ; game tick: every 2nd pass, matching the original table entry
        MVI     TICK_PAR, R0
        XORI    #1,     R0
        MVO     R0,     TICK_PAR
        BNEQ    @@no_game
        JSR     R5,     UPDATE_SHADOW
        JSR     R5,     BB_GAME_TICK
    IF SPIKE_TRACE <> 0
        JSR     R5,     TRACE_TICK
    ELSE
        ; sim tick counter (16-bit across two 8-bit cells)
        MVI     TICK_LO, R0
        INCR    R0
        MVO     R0,     TICK_LO
        CMPI    #$100,  R0
        BNEQ    @@no_game
        MVI     TICK_HI, R0
        INCR    R0
        MVO     R0,     TICK_HI
    ENDI
@@no_game:
        JSR     R5,     AUX_STEP
        PULR    R7

; AUX_STEP -- virtualized one-shot aux timer, armed by ARM_AUX_SHIM.
; Shared by the local path and the lockstep path.
AUX_STEP:
        PSHR    R5
        MVI     AUX_ARMED, R0
        TSTR    R0
        BEQ     @@no_aux
        MVI     AUX_CNT, R0
        DECR    R0
        MVO     R0,     AUX_CNT
        BNEQ    @@no_aux
        MVO     R0,     AUX_ARMED       ; R0 = 0: disarm (one-shot)
        JSR     R5,     BB_AUX_TICK
@@no_aux:
        PULR    R7

; ---------------------------------------------------------------------------
; NET_RAND1 / NET_RAND2 -- canonical-RNG wrappers for the game's own five
; RAND call sites.  The EXEC sound engine advances the shared LFSR at $035E
; from ISR context every frame while noise SFX play, so game logic must not
; read $035E directly: swap the canonical (sim-space) value in, call the
; EXEC routine with interrupts off, swap the advanced value back out.
; Preserves R1/R2 like the underlying EXEC routines; result in R0.
; ---------------------------------------------------------------------------
NET_RAND1:
        PSHR    R5
        DIS
        JSR     R5,     @@swap_in
        JSR     R5,     X_RAND1
        B       @@swap_out

NET_RAND2:
        PSHR    R5
        DIS
        JSR     R5,     @@swap_in
        JSR     R5,     X_RAND2
@@swap_out:
        PSHR    R1
        MVI     EXEC_RNG, R1
        MVO     R1,     RNG_LO
        SWAP    R1,     1
        MVO     R1,     RNG_HI
        PULR    R1
        EIS
        PULR    R7

@@swap_in:
        PSHR    R1
        PSHR    R2
        MVI     RNG_HI, R1
        SWAP    R1,     1
        MVI     RNG_LO, R2
        ADDR    R2,     R1
        MVO     R1,     EXEC_RNG
        PULR    R2
        PULR    R1
        MOVR    R5,     R7

; ---------------------------------------------------------------------------
; UPDATE_SHADOW -- feed the game's virtual controller pair.
; DELAY_EN = 0: straight copy of the EXEC decoded bytes (stock behavior).
; DELAY_EN = d: play back the inputs captured d game-ticks ago through a
; 32-entry ring -- the spike proof of interception and the prototype of the
; lockstep local-input delay queue.
; ---------------------------------------------------------------------------
UPDATE_SHADOW:
        PSHR    R5
    IF SPIKE_SCRIPT <> 0
        ; deterministic fuzz: new pseudo-random input pair every 8th sim
        ; tick, held in between (chaos-monkey, keyed to sim ticks only)
        MVI     TICK_LO, R0
        ANDI    #7,     R0
        BNEQ    @@hold
        MVI     SLF_HI, R1
        SWAP    R1,     1
        MVI     SLF_LO, R0
        ADDR    R1,     R0
        SLLC    R0,     1
        ADCR    R0                      ; 16-bit rotate left
        ADDI    #$6D2B, R0
        MVO     R0,     SLF_LO
        MVO     R0,     SHADOW_CTRL
        SWAP    R0,     1
        MVO     R0,     SLF_HI
        MVO     R0,     SHADOW_CTRL_R
@@hold:
        PULR    R7
    ENDI
        MVI     DELAY_EN, R2
        TSTR    R2
        BEQ     @@pass
        MVI     DELAY_IDX, R1
        INCR    R1
        ANDI    #$1F,   R1
        MVO     R1,     DELAY_IDX
        MOVR    R1,     R3
        ADDI    #DELAY_L, R3
        MVI     EXEC_IN_L, R0
        MVO@    R0,     R3
        ADDI    #DELAY_R-DELAY_L, R3
        MVI     EXEC_IN_R, R0
        MVO@    R0,     R3
        SUBR    R2,     R1              ; read index = write - depth
        ANDI    #$1F,   R1
        MOVR    R1,     R3
        ADDI    #DELAY_L, R3
        MVI@    R3,     R0
        MVO     R0,     SHADOW_CTRL
        ADDI    #DELAY_R-DELAY_L, R3
        MVI@    R3,     R0
        MVO     R0,     SHADOW_CTRL_R
        PULR    R7
@@pass:
    IF SPIKE_REPLAY <> 0
        ; replay: feed inputs from the ROM table captured by a record run
        MVI     TICK_HI, R1
        SWAP    R1,     1
        ADD     TICK_LO, R1
        ANDI    #$3FF,  R1
        SLL     R1,     1
        ADDI    #REPLAY_TBL, R1
        MOVR    R1,     R4
        MVI@    R4,     R0
        MVO     R0,     SHADOW_CTRL
        MVI@    R4,     R0
        MVO     R0,     SHADOW_CTRL_R
        PULR    R7
    ENDI
        MVI     EXEC_IN_L, R0
        MVO     R0,     SHADOW_CTRL
        MVI     EXEC_IN_R, R0
        MVO     R0,     SHADOW_CTRL_R
    IF SPIKE_RECORD <> 0
        ; record: capture the pair per game tick into $9000-$97FF
        MVI     TICK_HI, R1
        SWAP    R1,     1
        ADD     TICK_LO, R1
        ANDI    #$3FF,  R1
        SLL     R1,     1
        ADDI    #$9000, R1
        MOVR    R1,     R4
        MVI     EXEC_IN_L, R0
        MVO@    R0,     R4
        MVI     EXEC_IN_R, R0
        MVO@    R0,     R4
    ENDI
        PULR    R7
