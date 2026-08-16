; EXEC ROM entry points and RAM locations used by the netcode patch.
; Derived from build/exec.dis (dis1600 of the console EXEC) -- see
; spikes/NOTES.md for the analysis behind each.

X_MUSIC_TICK    EQU     $1A71   ; music note-timer routine (timer entry 0)
X_RAND1         EQU     $167D   ; LFSR random, state at EXEC_RNG
X_RAND2         EQU     $169E

EXEC_RNG        EQU     $035E   ; 16-bit LFSR state (System RAM)

; EXEC decoded per-controller input bytes, rewritten by the controller scan
; each main-loop pass.  The game originally polled these directly.
EXEC_IN_L       EQU     $011F   ; left controller decoded input
EXEC_IN_R       EQU     $0120   ; right controller decoded input
EXEC_KP_L       EQU     $0121   ; left controller keypad event cell
EXEC_KP_R       EQU     $0122
EXEC_HTBL       EQU     $035D   ; input-handler table pointer (game-managed)
EXEC_RAW_L      EQU     $0123   ; left controller raw (inverted port) value
EXEC_RAW_R      EQU     $0124

; Original game entry points we re-dispatch from the master tick.
BB_GAME_TICK    EQU     $5048   ; original game tick (was timer entry, per 2)
BB_AUX_TICK     EQU     $50AB   ; original aux routine (was one-shot, $30)
BB_START        EQU     $5034   ; original start-of-game vector target

; Ball-dead marker.  Baseball's phase is readable straight off the handler
; table it has installed in $035D (which the lockstep engine already parks in
; GAME_TBL every tick): $5335 is the pre-pitch table -- one live handler, slot
; 2, the pitcher's keypad -- so the pitcher is holding the ball and nothing is
; in flight.  $5450 is the pitch-in-flight table (slot 0 = disc curve control),
; and $591A hands control back to $5335 when a play ends.
BB_TBL_PREPITCH EQU     $5335
