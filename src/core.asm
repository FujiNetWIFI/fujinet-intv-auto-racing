; Common assembly core: EXEC equates, RAM map, patched original ROM, hook.
; Build flags each top-level main_*.asm must define:
;   SPIKE_DELAY   input delay depth in game ticks (0 = pass-through)
;   SPIKE_SCRIPT  1 = feed deterministic fuzz inputs instead of controllers
;   SPIKE_TRACE   1 = per-tick state checksum ring + park at TRACE_STOP
;   STALL_N       freeze the sim for N frames out of every 64 (0 = never)
        INCLUDE "src/exec_equ.asm"
        INCLUDE "src/ram.asm"
        INCLUDE "build/baseball_patched.asm"
        INCLUDE "src/hook.asm"
        INCLUDE "src/netcode/mailbox.asm"
    IF SPIKE_TRACE <> 0
        INCLUDE "src/debug.asm"
    ENDI
    IF SPIKE_ECHO <> 0
        INCLUDE "src/echo.asm"
    ENDI
    IF NET_SESSION <> 0
        INCLUDE "src/netcode/server_cfg.asm"
        INCLUDE "build/srv_endpoint.asm"
        INCLUDE "src/ui/text.asm"
        INCLUDE "src/netcode/session.asm"
        INCLUDE "src/netcode/lockstep.asm"
        INCLUDE "src/netcode/resync.asm"
      IF NET_HUD <> 0
        INCLUDE "src/netcode/hud.asm"
      ENDI
    ENDI
