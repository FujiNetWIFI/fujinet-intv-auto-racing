# Networked Intellivision Baseball over FujiNet

AS1600   ?= as1600
DIS1600  ?= dis1600
BIN2ROM  ?= bin2rom
JZINTV   ?= $(HOME)/Workspace/jzintv-20200712-src/bin/jzintv
PYTHON   ?= python3

ROM_ORG  := rom/Baseball.bin
EXEC     := rom/exec.bin
GROM     := rom/grom.bin
BUILD    := build

# Dummy SDL drivers for headless/automated runs; `make run*` targets use real video.
HEADLESS := SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy

JZFLAGS  := -e $(EXEC) -g $(GROM) -z 6

.PHONY: all verify-org run-org clean lobby rig peerleft m4 recon

all: verify-org

$(BUILD):
	mkdir -p $(BUILD)

# ---------------------------------------------------------------------------
# verify-org: regenerate an unpatched dump, assemble, require byte-identity
# with the original ROM.  Guards against dump/toolchain drift forever.
# ---------------------------------------------------------------------------
$(BUILD)/org_plain.asm: $(ROM_ORG) tools/dump_rom.py | $(BUILD)
	$(PYTHON) tools/dump_rom.py $(ROM_ORG) 5000 $@

$(BUILD)/org.bin: $(BUILD)/org_plain.asm
	$(AS1600) -o $@ -l $(BUILD)/org.lst $<

verify-org: $(BUILD)/org.bin
	cmp $(ROM_ORG) $(BUILD)/org.bin
	@echo "verify-org: byte-identical"

run-org: $(BUILD)/org.bin
	$(JZINTV) $(JZFLAGS) $(BUILD)/org.bin

# ---------------------------------------------------------------------------
# Hooked builds: patched original + netcode segment at $6000.
#   hook = pass-through shadow inputs (must feel stock)
#   lag  = 1-second input delay ring (interception proof)
# ---------------------------------------------------------------------------
$(BUILD)/baseball_patched.asm: $(ROM_ORG) tools/dump_rom.py tools/patches.py | $(BUILD)
	$(PYTHON) tools/dump_rom.py $(ROM_ORG) 5000 $@ tools/patches.py

# PiRTO II cart RAM.  Only up to $9BFF: the FujiNet mailbox owns $9C00-$9FFF
# and declaring it breaks jzIntv's --fujinet peripheral (AND-ed bus reads).
define CART_RAM_CFG
[memattr]
$$8000 - $$9BFF = RAM 8
endef
export CART_RAM_CFG

$(BUILD)/baseball_hook.bin: $(BUILD)/baseball_patched.asm src/main_hook.asm src/core.asm src/hook.asm src/ram.asm src/exec_equ.asm
	$(AS1600) -o $@ -l $(BUILD)/baseball_hook.lst -s $(BUILD)/baseball_hook.sym src/main_hook.asm
	echo "$$CART_RAM_CFG" >> $(BUILD)/baseball_hook.cfg

$(BUILD)/baseball_lag.bin: $(BUILD)/baseball_patched.asm src/main_lag.asm src/core.asm src/hook.asm src/ram.asm src/exec_equ.asm
	$(AS1600) -o $@ -l $(BUILD)/baseball_lag.lst -s $(BUILD)/baseball_lag.sym src/main_lag.asm
	echo "$$CART_RAM_CFG" >> $(BUILD)/baseball_lag.cfg

# Only the declared patch sites may differ from the original in $5000-$5FFF.
verify-patch: $(BUILD)/baseball_hook.bin $(BUILD)/org.bin
	$(PYTHON) tools/check_patch.py $(BUILD)/org.bin $(BUILD)/baseball_hook.bin tools/patches.py

hook: $(BUILD)/baseball_hook.bin verify-patch
lag: $(BUILD)/baseball_lag.bin

run-hook: hook
	$(JZINTV) $(JZFLAGS) $(BUILD)/baseball_hook.bin

run-lag: lag
	$(JZINTV) $(JZFLAGS) $(BUILD)/baseball_lag.bin

# ---------------------------------------------------------------------------
# Determinism spike: two builds, identical scripted inputs, run B stalls the
# sim 3/64 frames.  Per-sim-tick state checksums must match exactly.
# ---------------------------------------------------------------------------
$(BUILD)/baseball_det_%.bin: $(BUILD)/baseball_patched.asm src/main_det_%.asm src/core.asm src/hook.asm src/debug.asm src/ram.asm src/exec_equ.asm
	$(AS1600) -o $@ -l $(basename $@).lst -s $(basename $@).sym src/main_det_$*.asm
	echo "$$CART_RAM_CFG" >> $(basename $@).cfg

det: $(BUILD)/baseball_det_a.bin $(BUILD)/baseball_det_b.bin
	tools/run_det.sh a
	tools/run_det.sh b
	$(PYTHON) tools/crc_trace_diff.py $(BUILD)/det_a.out $(BUILD)/det_b.out

# ---------------------------------------------------------------------------
# Transport spike: TCP echo through jzintv --fujinet -> fujinet-pc (BOIP).
# Needs a running fujinet-pc rs232 build; port via FN_BOIP (default 9995,
# the workspace instance).
# ---------------------------------------------------------------------------
$(BUILD)/baseball_echo.bin: $(BUILD)/baseball_patched.asm src/main_echo.asm src/core.asm src/hook.asm src/echo.asm src/netcode/mailbox.asm src/ram.asm src/exec_equ.asm
	$(AS1600) -o $@ -l $(BUILD)/baseball_echo.lst -s $(BUILD)/baseball_echo.sym src/main_echo.asm
	echo "$$CART_RAM_CFG" >> $(BUILD)/baseball_echo.cfg

echo-test: $(BUILD)/baseball_echo.bin
	tools/run_echo.sh

# Record build: play interactively, F4 -> debugger, `m 8100 20` + `m 9000 800`,
# save the session log, then tools/mk_replay.py log > src/replay_data.asm
$(BUILD)/baseball_rec.bin: $(BUILD)/baseball_patched.asm src/main_rec.asm src/core.asm src/hook.asm src/netcode/mailbox.asm src/ram.asm src/exec_equ.asm
	$(AS1600) -o $@ -l $(BUILD)/baseball_rec.lst -s $(BUILD)/baseball_rec.sym src/main_rec.asm
	echo "$$CART_RAM_CFG" >> $(BUILD)/baseball_rec.cfg

run-rec: $(BUILD)/baseball_rec.bin
	$(JZINTV) -d $(JZFLAGS) $(BUILD)/baseball_rec.bin

# ---------------------------------------------------------------------------
# Netplay build (login/lobby + lockstep).  run-net1/run-net2 attach to the
# two BOIP instances of the local rig (see test/run_rig.sh).
# ---------------------------------------------------------------------------
# Netplay server endpoint compiled into the client.
SRV_HOST ?= fujinet.online
SRV_PORT ?= 9100

$(BUILD)/srv_endpoint.asm: FORCE | $(BUILD)
	@printf 'SRV_SPEC:\n        STRING  "N:TCP://%s:%s/"\nSRV_SPEC_LEN    EQU     %d\n' \
	    "$(SRV_HOST)" "$(SRV_PORT)" \
	    $$(printf 'N:TCP://%s:%s/' "$(SRV_HOST)" "$(SRV_PORT)" | wc -c) \
	    > $@.tmp
	@cmp -s $@.tmp $@ || mv $@.tmp $@
	@rm -f $@.tmp

FORCE:

NET_SRCS := src/main_net.asm src/core.asm src/hook.asm src/netcode/mailbox.asm \
            src/netcode/server_cfg.asm src/netcode/session.asm \
            src/netcode/lockstep.asm src/netcode/resync.asm \
            src/netcode/hud.asm \
            src/ui/text.asm src/ram.asm src/exec_equ.asm \
            $(BUILD)/srv_endpoint.asm

$(BUILD)/baseball_net.bin: $(BUILD)/baseball_patched.asm $(NET_SRCS)
	$(AS1600) -o $@ -l $(BUILD)/baseball_net.lst -s $(BUILD)/baseball_net.sym src/main_net.asm
	echo "$$CART_RAM_CFG" >> $(BUILD)/baseball_net.cfg

$(BUILD)/baseball_net%.bin: $(BUILD)/baseball_patched.asm src/main_net%.asm $(NET_SRCS)
	$(AS1600) -o $@ -l $(basename $@).lst -s $(basename $@).sym src/main_net$*.asm
	echo "$$CART_RAM_CFG" >> $(basename $@).cfg

net: $(BUILD)/baseball_net.bin

# .rom for real hardware (PiRTO II); build with SRV_HOST=<your server>
rom: $(BUILD)/baseball_net.bin
	$(BIN2ROM) $(BUILD)/baseball_net.bin
	@echo "hardware image: $(BUILD)/baseball_net.rom"

# The rig always builds/runs against the local server -- never the SRV_HOST
# default (a stale production endpoint here once sent fuzz inputs to the
# live server).  run_rig.sh independently refuses non-127.0.0.1 endpoints.
rig:
	$(MAKE) SRV_HOST=127.0.0.1 SRV_PORT=9100 $(BUILD)/baseball_net1.bin $(BUILD)/baseball_net2.bin
	test/run_rig.sh

# Peer-left screen: the rig, with console 2 walking out mid-game.  The verdict
# decodes console 1's BACKTAB back into text.  LEAVE_MODE=timeout kills only
# the emulator (fujinet-pc holds the socket open) to exercise the
# "CONNECTION LOST" path instead of the server's PEER_LEFT.
peerleft:
	$(MAKE) SRV_HOST=127.0.0.1 SRV_PORT=9100 $(BUILD)/baseball_net1.bin $(BUILD)/baseball_net2.bin
	test/run_peerleft.sh

# Lobby/matchmaking UI: one interactive console against three parked players,
# two of them already in a match.  Drives the menu from the debugger and
# decodes the BACKTAB (text + colour) after each keypress.
lobby:
	$(MAKE) SRV_HOST=127.0.0.1 SRV_PORT=9100 $(BUILD)/baseball_net.bin
	test/run_lobby.sh

# Desync recovery: fault-inject console 2, watch both re-baseline.  Also
# reports whether the deferred push fired at ball-dead or hit RS_PEND_MAX.
m4:
	$(MAKE) SRV_HOST=127.0.0.1 SRV_PORT=9100 $(BUILD)/baseball_net1.bin $(BUILD)/baseball_net2.bin
	test/run_m4.sh

run-net1: net
	$(JZINTV) $(JZFLAGS) --fujinet=localhost:9995 $(BUILD)/baseball_net.bin

run-net2: net
	$(JZINTV) $(JZFLAGS) --fujinet=localhost:19852 $(BUILD)/baseball_net.bin

# ---------------------------------------------------------------------------
# Disassembly references (regenerable analysis artifacts)
# ---------------------------------------------------------------------------
$(BUILD)/baseball.dis: $(ROM_ORG) | $(BUILD)
	$(DIS1600) $(ROM_ORG) $@ -f

$(BUILD)/exec.dis: $(EXEC) | $(BUILD)
	cp $(EXEC) $(BUILD)/exec_copy.bin
	printf '[mapping]\n$$0000 - $$0FFF = $$1000\n' > $(BUILD)/exec_copy.cfg
	$(DIS1600) -0 -e '$$1000' -e '$$1004' $(BUILD)/exec_copy.bin $@ -f

dis: $(BUILD)/baseball.dis $(BUILD)/exec.dis

# ---------------------------------------------------------------------------
# recon: port map for any EXEC cart -- hook points, tick rate, sites to patch.
# See PORTING.md.   make recon ROM="~/roms/NFL Football.bin"
# ---------------------------------------------------------------------------
ROM ?= $(ROM_ORG)

recon:
	$(PYTHON) tools/recon.py "$(ROM)"

clean:
	rm -rf $(BUILD)
