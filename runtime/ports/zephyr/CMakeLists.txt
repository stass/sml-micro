# SPDX-License-Identifier: BSD-2-Clause
#
# SMLMicro as a Zephyr module: the glue, which Zephyr's toolchain compiles,
# and the runtime's archives, which its own compiler has built.
#
#   SMLMICRO_ARCHIVES   the archives to link, a list of paths, the firmware's
#                       own first

if(CONFIG_SMLMICRO)
	# The options that the port relies on.  One that a conflict or a
	# firmware's own configuration changed ends the build here, since
	# nothing later would show it.
	foreach(option IN ITEMS MULTITHREADING FPU FPU_SHARING FP_HARDABI ARM_MPU
	    HW_STACK_PROTECTION EXTRA_EXCEPTION_INFO REBOOT TIMEOUT_64BIT TICKLESS_KERNEL USE_DT_CODE_PARTITION)
		if(NOT CONFIG_${option})
			message(FATAL_ERROR "SMLMicro needs CONFIG_${option}, "
			    "which the resolved configuration leaves off")
		endif()
	endforeach()
	# What ends a thread that overruns its stack: the core's limit register, or
	# on a core without one a guard of the memory protection unit's.
	if(NOT CONFIG_BUILTIN_STACK_GUARD AND NOT CONFIG_MPU_STACK_GUARD)
		message(FATAL_ERROR "SMLMicro needs CONFIG_BUILTIN_STACK_GUARD or "
		    "CONFIG_MPU_STACK_GUARD, and the resolved configuration has "
		    "neither")
	endif()
	# Each breaks what the port rests on: another writer on the console, or
	# a thread as low as the engine's; a console that cannot be polled; a
	# handler that runs while the kernel masks interrupts; a walk of the
	# faulted stack before the fault is recorded; a core that may not write
	# the board's registers; a second core, on which a handler could still run
	# once the port is quiet; a clock that stops in a long sleep; memory of a
	# thread's stack that its size does not show, and a switch that saves
	# registers there.
	foreach(option IN ITEMS LOG PRINTK BOOT_BANNER UART_ASYNC_API
	    ZERO_LATENCY_IRQS EXCEPTION_STACK_TRACE TRUSTED_EXECUTION_NONSECURE
	    SMP SYSTEM_CLOCK_SLOPPY_IDLE THREAD_LOCAL_STORAGE USE_SWITCH)
		if(CONFIG_${option})
			message(FATAL_ERROR "SMLMicro needs CONFIG_${option} off, "
			    "which the resolved configuration turns on")
		endif()
	endforeach()

	zephyr_library_named(smlmicro_glue)
	zephyr_library_sources(glue/clock.c glue/fatal.c glue/flash.c
	    glue/memory.c glue/thread.c)
	if(CONFIG_SMLMICRO_CONSOLE)
		if(NOT CONFIG_UART_CONSOLE)
			message(FATAL_ERROR "SMLMicro needs CONFIG_UART_CONSOLE, "
			    "which the resolved configuration leaves off")
		endif()
		zephyr_library_sources(glue/console.c)
	endif()
	if(CONFIG_PWM)
		# Without it the driver stops a unit for a level that is high, and
		# the port would not know.
		if(CONFIG_PWM_NRFX AND NOT CONFIG_PWM_NRFX_NO_GLITCH_DUTY_100)
			message(FATAL_ERROR "SMLMicro needs "
			    "CONFIG_PWM_NRFX_NO_GLITCH_DUTY_100, which the "
			    "resolved configuration leaves off")
		endif()
		zephyr_library_sources(glue/pwm.c)
	endif()
	if(CONFIG_SMLMICRO_PINS)
		zephyr_library_sources(glue/pins.c)
	endif()
	if(CONFIG_SMLMICRO_ANALOG)
		# A wait by the clock could run out while a handler of the radio's
		# keeps the converter's out.
		if(NOT CONFIG_SOC_FAMILY_NORDIC_NRF OR
		    NOT CONFIG_ARCH_HAS_CUSTOM_BUSY_WAIT)
			message(FATAL_ERROR "SMLMicro has analog inputs only where "
			    "k_busy_wait counts the processor's instructions")
		endif()
		zephyr_library_sources(glue/analog.c)
	endif()
	if(CONFIG_SOC_NRF54L15)
		if(NOT CONFIG_NRF_SYS_EVENT)
			message(FATAL_ERROR "SMLMicro needs CONFIG_NRF_SYS_EVENT "
			    "on the nRF54L15, which the resolved configuration "
			    "leaves off")
		endif()
		zephyr_library_sources(glue/boards/nrf54l15.c)
	elseif(CONFIG_SOC_NRF52840)
		zephyr_library_sources(glue/boards/nrf52840.c)
	elseif(CONFIG_BOARD_MPS2_AN386)
		zephyr_library_sources(glue/boards/mps2_an386.c)
	else()
		message(FATAL_ERROR "SMLMicro has no board file for "
		    "${CONFIG_SOC}")
	endif()
	# The kernel copies its region for code in RAM at boot, and maps it to be
	# read and executed and not written.
	zephyr_linker_sources(RAMFUNC_SECTION glue/loop.ld)
	zephyr_linker_sources(SECTIONS glue/stack_sizes.ld)
	zephyr_library_include_directories(${CMAKE_CURRENT_SOURCE_DIR}
	    ${CMAKE_CURRENT_SOURCE_DIR}/nrf54l15)

	if(NOT SMLMICRO_ARCHIVES)
		message(FATAL_ERROR "Set SMLMICRO_ARCHIVES to the runtime's "
		    "archives for this core")
	endif()
	set(previous smlmicro_glue)
	foreach(archive IN LISTS SMLMICRO_ARCHIVES)
		if(NOT EXISTS ${archive})
			message(FATAL_ERROR "SMLMICRO_ARCHIVES names ${archive}, "
			    "which does not exist")
		endif()
		get_filename_component(name ${archive} NAME_WE)
		add_library(${name} STATIC IMPORTED GLOBAL)
		set_target_properties(${name} PROPERTIES
		    IMPORTED_LOCATION ${archive})
		# The firmware is linked anew when an archive changes.
		set_property(GLOBAL APPEND PROPERTY GLOBAL_LINK_DEPENDS ${archive})
		target_link_libraries(${previous} INTERFACE ${name})
		zephyr_link_libraries(${name})
		set(previous ${name})
	endforeach()
	# Our archives' enumerated types have the width of an int and Zephyr's
	# the least that holds them.  No interface between the two has one.
	zephyr_ld_options(-Wl,--no-enum-size-warning)
endif()
