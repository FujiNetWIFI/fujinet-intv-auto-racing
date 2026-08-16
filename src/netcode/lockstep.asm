; Lockstep netplay engine.  LS_PASS replaces MASTER_TICK's local body when
; NET_ACTIVE: one transport pump per pass, delay-based input exchange at
; game-tick cadence, sim gate on the remote input watermark, spin-stall with
; the ISR phase counter frozen (see spikes/NOTES.md for why).

LS_TIMEOUT      EQU     900             ; gate pump rounds before giving up

LS_PASS:
        PSHR    R5
        ; peer gone: terminal screen, sim stopped for good
        MVI     PEER_SCR, R0
        TSTR    R0
        BNEQ    @@ls_frz
        MVI     NET_DROPPED, R0
        TSTR    R0
        BNEQ    @@ls_gone
        ; resync hold: sim frozen, keep pumping (STATE frames arrive here)
        MVI     RESYNC_HOLD, R0
        TSTR    R0
        BEQ     @@ls_go0
        MVI     LS_FROZE, R0
        TSTR    R0
        BNEQ    @@ls_hf
        MVII    #1,     R0
        MVO     R0,     LS_FROZE
        DIS
        MVI     $102,   R0
        MVO     R0,     LS_SAVE102
        CLRR    R0
        MVO     R0,     $102
        EIS
@@ls_hf:
    IF NET_HUD <> 0
        MVI     HUD_HLD, R0
        CMPI    #$FF,   R0
        BEQ     @@ls_hh
        INCR    R0
        MVO     R0,     HUD_HLD
@@ls_hh:
    ENDI
        JSR     R5,     SES_PUMP
        MVI     RS_TO_LO, R0
        INCR    R0
        MVO     R0,     RS_TO_LO
        CMPI    #$100,  R0
        BNEQ    @@ls_hd
        MVI     RS_TO_HI, R0
        INCR    R0
        MVO     R0,     RS_TO_HI
        CMPI    #RS_HOLD_TMO SHR 8, R0
        BLT     @@ls_hd
        ; peer vanished mid-resync: give up (LS_PASS paints the screen)
        CLRR    R0
        MVO     R0,     PEER_WHY        ; we timed out, no clean goodbye
        MVII    #1,     R0
        MVO     R0,     NET_DROPPED
        CLRR    R0
        MVO     R0,     RESYNC_HOLD
        JSR     R5,     LS_IDLE_RMT
@@ls_hd:
        PULR    R7
@@ls_go0:
        ; game tick due? (every 2nd pass, as stock)
        MVI     TICK_PAR, R0
        XORI    #1,     R0
        MVO     R0,     TICK_PAR
        BNEQ    @@ls_aux
        ; Transport pump, once per game tick rather than once per pass.
        ; Every pump is a mailbox STATUS (plus a READ when bytes are waiting),
        ; and each transaction is a bus round trip the console spins through --
        ; the dominant cost in the pass.  The pump on the odd pass only ever
        ; mattered when the console had slack in hand, and slack is exactly
        ; when nothing is waiting on the read: the moment the sim actually
        ; needs a frame it enters the gate below, which pumps every round.
        JSR     R5,     SES_PUMP
        ; ---- game tick T is due ------------------------------------------
        ; capture local input (left controller) for tick T+d, send it
        MVI     TICK_HI, R1
        SWAP    R1,     1
        ADD     TICK_LO, R1             ; R1 = T
        MVI     NET_DELAY, R2
        ADDR    R1,     R2              ; R2 = T+d
    IF NET_FUZZ <> 0
        ; rig builds: pseudo-random local input, new value every 8th tick,
        ; seeded per console from boot entropy at START (see session.asm)
        MVI     TICK_LO, R0
        ANDI    #7,     R0
        BNEQ    @@lf_hold
        MVI     SLF_HI, R0
        SWAP    R0,     1
        ADD     SLF_LO, R0
        SLLC    R0,     1
        ADCR    R0
        ADDI    #$6D2B, R0
        MVO     R0,     SLF_LO
        SWAP    R0,     1
        MVO     R0,     SLF_HI
@@lf_hold:
        MVI     SLF_LO, R0
        MVO     R0,     LS_TMPB
        CLRR    R0
        MVO     R0,     LS_TMPB2        ; fuzz has no keypad stream
    ELSE
        MVI     EXEC_IN_L, R0
        MVO     R0,     LS_TMPB
        MVI     EXEC_KP_L, R0           ; decoded keypad cell ($0121)
        MVO     R0,     LS_TMPB2
    ENDI
        MOVR    R2,     R3
        ANDI    #$FF,   R3
        ADDI    #LOC_RING, R3
        MVI     LS_TMPB, R0
        MVO@    R0,     R3
        ADDI    #LOC_KP-LOC_RING, R3
        MVI     LS_TMPB2, R0
        MVO@    R0,     R3
        ; INPUT frame: len=5, type, tick_lo, tick_hi, in11F, inKP
        MVII    #FN_TX, R5
        MVII    #5,     R0
        MVO@    R0,     R5
        MVII    #FT_INPUT, R0
        MVO@    R0,     R5
        MVO@    R2,     R5              ; lo (8-bit cell truncates)
        SWAP    R2,     1
        MVO@    R2,     R5              ; hi
        MVI     LS_TMPB, R0
        MVO@    R0,     R5
        MVI     LS_TMPB2, R0
        MVO@    R0,     R5
        MVII    #6,     R0
        MVO     R0,     NREQ_LO
        CLRR    R0
        MVO     R0,     NREQ_HI
        JSR     R5,     NET_WRITE
        ; ---- gate: wait until remote watermark reaches T ------------------
@@ls_gate:
        MVI     NET_DROPPED, R0
        TSTR    R0
        BNEQ    @@ls_run                ; peer gone: play on vs idle inputs
        MVI     TICK_HI, R1
        SWAP    R1,     1
        ADD     TICK_LO, R1
        MVI     RMT_WM_HI, R0
        SWAP    R0,     1
        ADD     RMT_WM_LO, R0
        SUBR    R1,     R0              ; WM - T, wrap-safe small delta
        BMI     @@ls_stall
    IF NET_HUD <> 0
        ; slack: how many ticks of remote input we had in hand.  0 means the
        ; frame we needed had only just landed (or we spun for it) -- the sim
        ; is running at the network's pace, not the console's.
        CMPI    #16,    R0
        BLT     @@ls_lc
        MVII    #15,    R0
@@ls_lc:
        CMP     HUD_LEAD, R0
        BGE     @@ls_ld
        MVO     R0,     HUD_LEAD
@@ls_ld:
    ENDI
        B       @@ls_run
@@ls_stall:
    IF NET_HUD <> 0
        CLRR    R0
        MVO     R0,     HUD_LEAD        ; starving
        MVI     HUD_STL, R0
        CMPI    #$FF,   R0
        BEQ     @@ls_sh
        INCR    R0
        MVO     R0,     HUD_STL
@@ls_sh:
    ENDI
        ; stall: freeze ISR phases once, pump, bounded retry
        MVI     LS_FROZE, R0
        TSTR    R0
        BNEQ    @@ls_wf
        MVII    #1,     R0
        MVO     R0,     LS_FROZE
        DIS
        MVI     $102,   R0
        MVO     R0,     LS_SAVE102
        CLRR    R0
        MVO     R0,     $102
        EIS
@@ls_wf:
        JSR     R5,     SES_PUMP
        MVI     LS_WAITC_LO, R0
        INCR    R0
        MVO     R0,     LS_WAITC_LO
        CMPI    #$100,  R0
        BNEQ    @@ls_gate
        MVI     LS_WAITC_HI, R0
        INCR    R0
        MVO     R0,     LS_WAITC_HI
        CMPI    #LS_TIMEOUT SHR 8, R0
        BLT     @@ls_gate
        ; timed out: mark dropped, idle-fill the remote ring
        CLRR    R0
        MVO     R0,     PEER_WHY        ; we timed out, no clean goodbye
        MVII    #1,     R0
        MVO     R0,     NET_DROPPED
        JSR     R5,     LS_IDLE_RMT
        B       @@ls_gate
@@ls_run:
        ; unfreeze phases if we stalled
        MVI     LS_FROZE, R0
        TSTR    R0
        BEQ     @@ls_nf
        CLRR    R0
        MVO     R0,     LS_FROZE
        MVO     R0,     LS_WAITC_LO
        MVO     R0,     LS_WAITC_HI
        DIS
        MVI     LS_SAVE102, R0
        MVO     R0,     $102
        EIS
@@ls_nf:
        ; ---- feed the shadow pair by role --------------------------------
        MVI     TICK_LO, R3
        MOVR    R3,     R2
        ADDI    #LOC_RING, R2
        MVI@    R2,     R1              ; local delayed input
        ADDI    #RMT_RING-LOC_RING, R2
        MVI@    R2,     R2              ; remote input
        MVI     NET_ROLE, R0
        TSTR    R0
        BNEQ    @@ls_guest
        MVO     R1,     SHADOW_CTRL     ; host: local=left, remote=right
        MVO     R2,     SHADOW_CTRL_R
        B       @@ls_tick
@@ls_guest:
        MVO     R2,     SHADOW_CTRL     ; guest: remote=left, local=right
        MVO     R1,     SHADOW_CTRL_R
@@ls_tick:
        ; Handler-table swap, non-destructive: the game (and EXEC) install
        ; new tables from tick code AND from dispatched handlers, so adopt
        ; whatever is live before overwriting, run the tick + virtual
        ; dispatch with the REAL table installed (handlers may re-install
        ; mid-dispatch, stock-style), adopt again, then null it out so the
        ; real scan's dispatch stays inert until the next tick.
        JSR     R5,     LS_TBL_ADOPT
        MVI     GAME_TBL_HI, R1
        SWAP    R1,     1
        ADD     GAME_TBL_LO, R1
        BEQ     @@ls_no_tbl
        MVO     R1,     $35D
@@ls_no_tbl:
        JSR     R5,     BB_GAME_TICK
        ; virtual dispatch: replay both sides' input events for this tick,
        ; host side first, through the game's real handlers (live $035D)
        CLRR    R0
        MVO     R0,     VD_SIDE
        JSR     R5,     LS_VDISPATCH
        MVII    #1,     R0
        MVO     R0,     VD_SIDE
        JSR     R5,     LS_VDISPATCH
        JSR     R5,     LS_TBL_ADOPT
        MVII    #NET_NULL_TBL+4, R0
        MVO     R0,     $35D
        ; CRC report every 64 ticks
        MVI     TICK_LO, R0
        ANDI    #$3F,   R0
        BNEQ    @@ls_nocrc
        ; The static display state (colour stack, border, delays) is written
        ; once at start-of-game and never refreshed, so anything that scribbles
        ; on it stays on screen forever.  Reassert it here -- a no-op when
        ; healthy -- to bound that to ~2 seconds.
        JSR     R5,     RS_DISPLAY_RESET
        JSR     R5,     LS_CKSUM        ; R0 = checksum
        MVO     R0,     LS_TMPB
        SWAP    R0,     1
        MVO     R0,     LS_TMPB2
        JSR     R5,     RS_RECORD_CRC   ; keep for peer comparison
        MVII    #FN_TX, R5
        MVII    #5,     R0
        MVO@    R0,     R5
        MVII    #FT_CRC, R0
        MVO@    R0,     R5
        MVI     TICK_LO, R0
        MVO@    R0,     R5
        MVI     TICK_HI, R0
        MVO@    R0,     R5
        MVI     LS_TMPB, R0
        MVO@    R0,     R5
        MVI     LS_TMPB2, R0
        MVO@    R0,     R5
        MVII    #6,     R0
        MVO     R0,     NREQ_LO
        CLRR    R0
        MVO     R0,     NREQ_HI
        JSR     R5,     NET_WRITE
@@ls_nocrc:
        ; tick++
        MVI     TICK_LO, R0
        INCR    R0
        MVO     R0,     TICK_LO
        CMPI    #$100,  R0
        BNEQ    @@ls_pend
        MVI     TICK_HI, R0
        INCR    R0
        MVO     R0,     TICK_HI
@@ls_pend:
    IF NET_HUD <> 0
        MVI     TICK_LO, R0
        ANDI    #$0F,   R0
        BNEQ    @@ls_nohud
        JSR     R5,     HUD_DRAW        ; ~2 refreshes/second at full speed
@@ls_nohud:
    ENDI
        JSR     R5,     RS_PENDING      ; deferred resync fires at ball-dead
@@ls_aux:
        JSR     R5,     AUX_STEP
        PULR    R7

@@ls_frz:
        PULR    R7                      ; screen already up: do nothing, ever
@@ls_gone:
        ; Freeze the ISR phase counter for good.  $0102 = 0 is the ISR's skip
        ; path -- video enable and sound keep running, so the screen we are
        ; about to paint stays lit, but object motion and the rest of the pass
        ; never resume.  If a stall or a resync hold already froze it, leave
        ; the saved value alone.
        MVI     LS_FROZE, R0
        TSTR    R0
        BNEQ    @@pl_fz
        MVII    #1,     R0
        MVO     R0,     LS_FROZE
        DIS
        MVI     $102,   R0
        MVO     R0,     LS_SAVE102
        CLRR    R0
        MVO     R0,     $102
        EIS
@@pl_fz:
        JSR     R5,     LS_PEER_LEFT
        MVII    #1,     R0
        MVO     R0,     PEER_SCR
        PULR    R7

; ---------------------------------------------------------------------------
; LS_PEER_LEFT -- paint the terminal peer-left screen.
;
; With no opponent the sim cannot advance (every tick needs the remote input
; for that tick), so there is nothing to return to: LS_PASS bails out early
; from here on and the console sits on this screen until reset.
;
; The four diagnostic counters go on screen too.  This is the one moment a
; player on real hardware can read them without a debugger attached, and a
; drop is exactly when their values matter.
; ---------------------------------------------------------------------------
LS_PEER_LEFT:
        PSHR    R5
        JSR     R5,     RS_DISPLAY_RESET ; legible even if the STIC was clobbered
        JSR     R5,     UI_CLS
        MVI     PEER_WHY, R0
        TSTR    R0
        BEQ     @@pl_lost
        MVII    #20*4+3, R0
        MVII    #STR_GONE, R1
        JSR     R5,     UI_PRINT
        B       @@pl_nm
@@pl_lost:
        MVII    #20*4+2, R0
        MVII    #STR_LOST, R1
        JSR     R5,     UI_PRINT
@@pl_nm:
        MVII    #20*6+6, R0
        MVII    #OPP_NAME, R1
        JSR     R5,     UI_PRINT
        MVII    #20*9+4, R0
        MVII    #STR_RESET, R1
        JSR     R5,     UI_PRINT
        MVII    #20*10+2, R0
        MVII    #STR_DIAG, R1
        JSR     R5,     UI_PRINT
        MVI     DIAG_SLIP, R0
        MVII    #20*11+2, R1
        JSR     R5,     UI_HEX2
        MVI     DIAG_REJ, R0
        MVII    #20*11+7, R1
        JSR     R5,     UI_HEX2
        MVI     DIAG_TMO, R0
        MVII    #20*11+11, R1
        JSR     R5,     UI_HEX2
        MVI     DIAG_ERR, R0
        MVII    #20*11+15, R1
        JSR     R5,     UI_HEX2
        PULR    R7

; ---------------------------------------------------------------------------
; LS_VDISPATCH -- virtual input-event dispatch for one side (VD_SIDE: 0 =
; host, 1 = guest) at the current tick, replicating the EXEC scan's
; dispatch semantics ($15AC-$15DC) over the exchanged cell streams:
;   keypad cell k != 0 (values 1-3): call handler[k*2+2] with R0 = 1 on a
;     change, else 0 (the EXEC re-fires held keypad every scan)
;   $011F-cell fresh event (changed, bit 6 clear): value < $10 -> disc
;     handler [2], else action handler [0]; R0 = value
; Handlers are entered like the EXEC does it: R1 = controller index (0 =
; left/host, 1 = right/guest), R0 = event value, return via R5.
; Fidelity note: an imperfect replication differs IDENTICALLY on both
; consoles (same input streams), so it can affect feel but never sync.
; ---------------------------------------------------------------------------
LS_VDISPATCH:
        PSHR    R5
        ; ring base: this side's stream lives in LOC_* if VD_SIDE == our
        ; role, else in RMT_*
        MVI     VD_SIDE, R0
        CMP     NET_ROLE, R0
        BNEQ    @@vd_rmt
        MVII    #LOC_RING, R2
        B       @@vd_ld
@@vd_rmt:
        MVII    #RMT_RING, R2
@@vd_ld:
        MVI     TICK_LO, R1
        MOVR    R1,     R3
        ADDR    R2,     R3
        MVI@    R3,     R0
        MVO     R0,     VD_CUR
        DECR    R3
        MVI     TICK_LO, R0
        TSTR    R0
        BNEQ    @@vd_p1
        ADDI    #256,   R3              ; tick 0: prev slot wraps
@@vd_p1:
        MVI@    R3,     R0
        MVO     R0,     VD_PREV
        ADDI    #RMT_KP-RMT_RING, R2    ; matching KP ring (same delta for LOC)
        MVI     TICK_LO, R1
        MOVR    R1,     R3
        ADDR    R2,     R3
        MVI@    R3,     R0
        MVO     R0,     VD_KP
        DECR    R3
        MVI     TICK_LO, R0
        TSTR    R0
        BNEQ    @@vd_p2
        ADDI    #256,   R3
@@vd_p2:
        MVI@    R3,     R0
        MVO     R0,     VD_KPPRE
        ; ---- action-button release (stock: slot cleared -> R0 = -1)
        MVI     VD_KPPRE, R0
        TSTR    R0
        BEQ     @@vd_kp
        CMPI    #3,     R0
        BGT     @@vd_kp
        CMP     VD_KP,  R0
        BEQ     @@vd_kp                 ; unchanged: no release
        SLL     R0,     1
        ADDI    #2,     R0
        MVO     R0,     VD_TMP
        CLRR    R0
        DECR    R0                      ; R0 = -1
        JSR     R5,     LS_VCALL
@@vd_kp:
        ; ---- action-button press / held re-fire (classes 4/6/8 =
        ; top/left/right; the $0121-family cell holds 1-3 while held)
        MVI     VD_KP,  R0
        TSTR    R0
        BEQ     @@vd_disc
        CMPI    #3,     R0
        BGT     @@vd_disc               ; sanity: stored class is 1-3
        SLL     R0,     1
        ADDI    #2,     R0              ; slot = kp*2 + 2
        MVO     R0,     VD_TMP
        MVI     VD_KP,  R0
        CMP     VD_KPPRE, R0
        BEQ     @@vd_kheld
        MVII    #1,     R0              ; fresh press
        B       @@vd_kcall
@@vd_kheld:
        CLRR    R0                      ; held re-fire
@@vd_kcall:
        JSR     R5,     LS_VCALL
@@vd_disc:
        ; ---- fresh $011F event (changed, bit 6 clear): keypad ($80|k) ->
        ; slot 2 with R0 = k; disc (0-15) -> slot 0 with R0 = direction
        ; (per the $5450 phase table: slot 0 = curve/disc, slot 2 = pitch).
        MVI     VD_CUR, R0
        CMP     VD_PREV, R0
        BEQ     @@vd_done
        ANDI    #$40,   R0
        BNEQ    @@vd_done
        MVI     VD_CUR, R0
        ANDI    #$80,   R0
        BEQ     @@vd_d0
        MVII    #2,     R0              ; keypad -> slot 2
        B       @@vd_ds
@@vd_d0:
        CLRR    R0                      ; disc -> slot 0
@@vd_ds:
        MVO     R0,     VD_TMP
        MVI     VD_CUR, R0
        ANDI    #$7F,   R0
        JSR     R5,     LS_VCALL
@@vd_done:
        PULR    R7

; LS_TBL_ADOPT -- if $035D holds anything but our null table, park it in
; GAME_TBL (an install happened since we last nulled).
LS_TBL_ADOPT:
        MVI     $35D,   R0
        CMPI    #NET_NULL_TBL+4, R0
        BEQ     @@ta_out
        MVO     R0,     GAME_TBL_LO
        SWAP    R0,     1
        MVO     R0,     GAME_TBL_HI
@@ta_out:
        MOVR    R5,     R7

; LS_VCALL -- invoke game handler [live table + VD_TMP] with event value
; R0, controller index = VD_SIDE.  No-op on a null entry.  Reads $035D
; directly so a handler-installed table applies to subsequent events in
; the same tick, exactly as the real scan would behave.
LS_VCALL:
        PSHR    R5
        PSHR    R0
        MVI     $35D,   R1
        TSTR    R1
        BEQ     @@vc_skip
        ADD     VD_TMP, R1
        MOVR    R1,     R4
        MVI@    R4,     R2
        ANDI    #$FF,   R2
        MVI@    R4,     R1
        SWAP    R1,     1
        ANDI    #$FF00, R1
        ADDR    R1,     R2              ; SDBD-equivalent pointer read
        TSTR    R2
        BEQ     @@vc_skip
        MVI     VD_SIDE, R1
        PULR    R0
        MVII    #@@vc_ret, R5
        MOVR    R2,     R7              ; enter the handler, EXEC-style
@@vc_ret:
        PULR    R7
@@vc_skip:
        PULR    R0
        PULR    R7

; LS_RING_INIT -- idle-fill all four input rings ($8400-$87FF): decoded
; cells to $40, keypad cells to 0.
LS_RING_INIT:
        PSHR    R5
        MVII    #RMT_RING, R4
        MVII    #512,   R1
        MVII    #$40,   R0
@@ri_a: MVO@    R0,     R4
        DECR    R1
        BNEQ    @@ri_a
        MVII    #512,   R1
        CLRR    R0
@@ri_b: MVO@    R0,     R4              ; R4 continues into RMT_KP/LOC_KP
        DECR    R1
        BNEQ    @@ri_b
        PULR    R7

; LS_IDLE_RMT -- fill the remote rings with idle values and pin the
; watermark far ahead (peer gone).
LS_IDLE_RMT:
        PSHR    R5
        MVII    #RMT_RING, R4
        MVII    #256,   R1
        MVII    #$40,   R0
@@li_f: MVO@    R0,     R4
        DECR    R1
        BNEQ    @@li_f
        MVII    #RMT_KP, R4
        MVII    #256,   R1
        CLRR    R0
@@li_k: MVO@    R0,     R4
        DECR    R1
        BNEQ    @@li_k
        MVI     TICK_HI, R0
        ADDI    #$40,   R0              ; T + ~16k ticks ahead
        MVO     R0,     RMT_WM_HI
        MVI     TICK_LO, R0
        MVO     R0,     RMT_WM_LO
        PULR    R7

; LS_CKSUM -- rotate-add checksum over the ISR-clean game state:
; $015D-$01EF + canonical RNG.  Result in R0.
LS_CKSUM:
        PSHR    R5
        CLRR    R0
        MVII    #$15D,  R4
@@lk_1: SLLC    R0,     1
        ADCR    R0
        ADD@    R4,     R0
        CMPI    #$1F0,  R4
        BLT     @@lk_1
        SLLC    R0,     1
        ADCR    R0
        ADD     RNG_LO, R0
        SLLC    R0,     1
        ADCR    R0
        ADD     RNG_HI, R0
        PULR    R7
