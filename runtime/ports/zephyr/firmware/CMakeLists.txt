# SPDX-License-Identifier: BSD-2-Clause
#
# The Zephyr port's test firmware.  What it runs is in the archive of its case,
# which SMLMICRO_ARCHIVES names, and source.c is what gives the engine work.
# SMLM_SEED makes what a case must refuse: `thread`, one more at the engine's
# priority; `priority`, the engine's own thread at another; and, each in place
# of the port's function that the link then calls by it, `idle`, one that never
# sees the doorbell, `window`, one that tests it and sleeps in two steps,
# `alarm`, one that drops a passed time, and `post`, one that drops a handler's
# record.  `registers` is a handler that changes a register of the FPU without
# saving it, `helper` a routine of the toolchain's library that flushes,
# `unprotected` the core's memory protection turned off, and `lock` a clock that
# masks interrupts for longer than the radio allows, and `hold` one that leaves
# too little of it.  `reach` and `storage` fail
# the link: a firmware past its range of flash, and an image in the storage.
# `domain` takes back what the board's file does for its silicon, and `input` has the
# converter connected to another pad.
cmake_minimum_required(VERSION 3.28)
find_package(Zephyr REQUIRED HINTS $ENV{ZEPHYR_BASE})
project(smlmicro_test)

target_include_directories(app PRIVATE ..)
target_sources(app PRIVATE source.c registers.c)
target_sources_ifdef(CONFIG_PWM app PRIVATE pad.c)
target_sources_ifdef(CONFIG_SMLMICRO_PINS app PRIVATE pads.c)
target_sources_ifdef(CONFIG_SMLMICRO_ANALOG app PRIVATE converter.c)
# The records that the bound of the engine thread's stack reads; what is loaded
# is the same without them.
zephyr_ld_options(-Wl,--emit-relocs)
if(SMLM_SEED)
	target_sources(app PRIVATE seed_${SMLM_SEED}.c)
endif()
set(replaced_idle smlm_zephyr_idle_until)
set(replaced_alarm smlm_zephyr_alarm)
set(replaced_post smlm_zephyr_post)
set(replaced_window smlm_zephyr_doorbell_ring smlm_zephyr_doorbell_clear
    smlm_zephyr_idle_until)
set(replaced_registers smlm_zephyr_write_registers)
set(replaced_helper __aeabi_dmul)
set(replaced_lock smlm_zephyr_now)
set(replaced_hold smlm_zephyr_now)
set(replaced_input nrfx_saadc_channel_config)
foreach(function IN LISTS replaced_${SMLM_SEED})
	zephyr_ld_options(-Wl,--wrap=${function})
endforeach()
if(SMLM_SEED STREQUAL "reach")
	# Nothing uses it, and the link would drop it.
	zephyr_ld_options(-Wl,--undefined=smlm_seed_reach)
elseif(SMLM_SEED STREQUAL "storage")
	zephyr_linker_sources(SECTIONS seed_storage.ld)
endif()
if(CONFIG_SMLMICRO_TEST_RADIO)
	target_sources(app PRIVATE radio.c)
	set(controller ${ZEPHYR_BASE}/subsys/bluetooth/controller)
	target_include_directories(app PRIVATE ${controller}
	    ${controller}/ll_sw ${controller}/ll_sw/nordic)
	zephyr_ld_options(-Wl,--wrap=radio_is_ready)
endif()
