# SPDX-License-Identifier: BSD-2-Clause
#
# What the Zephyr firmware of the nRF52840 Dongle links of ours beside the
# runtime: the port, the board's table with its drivers, and one program.
get_filename_component(smlm_app_images ${SMLM_APP_IMAGES} DIRECTORY)
set(smlm_app_sources ${smlm_zephyr}/app.c ${smlm_zephyr}/app_image.c
    ${smlm_zephyr}/pins.c ${smlm_zephyr}/pwm.c
    ${smlm_zephyr}/nrf52840dongle/board.c
    ${PROJECT_SOURCE_DIR}/ports/pins/pin_driver.c
    ${PROJECT_SOURCE_DIR}/ports/pins/input_driver.c
    ${PROJECT_SOURCE_DIR}/ports/pins/pwm_driver.c
    ${PROJECT_SOURCE_DIR}/ports/readymade/start.c)
foreach(program IN ITEMS blink colors)
	add_library(smlm_zephyr_dongle_${program} STATIC EXCLUDE_FROM_ALL
	    ${smlm_app_sources} ${smlm_zephyr}/port.c)
	# The same code in a test on QEMU's machine, whose main the run's frame calls.
	smlm_zephyr_archive(on_dongle_${program} ${smlm_zephyr}/test_dongle.c
	    ${smlm_app_sources})
	target_compile_definitions(smlm_zephyr_on_dongle_${program} PRIVATE
	    SMLM_ZEPHYR_APP_ENTRY=smlm_zephyr_app_main SMLM_ZEPHYR_NO_FAULT_RECORD)
	foreach(name IN ITEMS dongle on_dongle)
		set(name smlm_zephyr_${name}_${program})
		target_compile_options(${name} PRIVATE ${SMLM_FREESTANDING}
		    -ffunction-sections -fdata-sections
		    --embed-dir=${smlm_app_images})
		target_compile_definitions(${name} PRIVATE SMLM_PINS=64
		    SMLM_ZEPHYR_APP_IMAGE_FILE="dongle_${program}.img")
		target_include_directories(${name} PRIVATE ${smlm_zephyr}
		    ${smlm_zephyr}/nrf52840dongle ${PROJECT_SOURCE_DIR}/ports/pins
		    ${PROJECT_SOURCE_DIR}/ports/readymade)
		target_link_libraries(${name} PRIVATE smlmicro smlm_kinds smlm_slot)
	endforeach()
	set_property(SOURCE ${smlm_zephyr}/app_image.c APPEND PROPERTY
	    OBJECT_DEPENDS ${smlm_app_images}/dongle_${program}.img)
endforeach()
