# SPDX-License-Identifier: BSD-2-Clause
#
# The Zephyr port's checks that need no Zephyr: its clock over a fake of the
# kernel, and which sources include Zephyr's headers and a device's,
# and which name its flash
# interface (chokepoint_check.rb).  Each rule's seed tree holds
# the allowed source beside one that breaks it.
add_executable(zephyr_clock ${CMAKE_CURRENT_LIST_DIR}/host/test_clock.c
    ${CMAKE_CURRENT_LIST_DIR}/glue/clock.c)
target_include_directories(zephyr_clock PRIVATE ${CMAKE_CURRENT_LIST_DIR}
    ${CMAKE_CURRENT_LIST_DIR}/host)
add_test(NAME zephyr_clock COMMAND zephyr_clock)
# The outputs, from each board's table to Zephyr's interface.  The seeds: a high
# time above the period passed on; a start that does not wait until the unit is
# still; a new period written under a wave; a light's sense forgotten; and a unit
# without the second channel that keeps it running.
function(smlm_zephyr_pwm_test name board)
	add_executable(${name} ${smlm_zephyr_dir}/host/test_pwm.c
	    ${smlm_zephyr_dir}/glue/pwm.c ${smlm_zephyr_dir}/pwm.c
	    ${smlm_zephyr_dir}/pins.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/input_driver.c
	    ${smlm_zephyr_dir}/${board}/board.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/pin_driver.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/pwm_driver.c)
	if(board STREQUAL "nrf54l15")
		target_sources(${name} PRIVATE
		    ${PROJECT_SOURCE_DIR}/ports/pins/analog_driver.c
		    ${smlm_zephyr_dir}/analog.c)
		target_compile_definitions(${name} PRIVATE SMLM_FAKE_OUTPUTS=2
		    SMLM_TEST_LIT_LOW=false SMLM_FAKE_IDLE_LEVEL=true)
	else()
		target_compile_definitions(${name} PRIVATE SMLM_FAKE_OUTPUTS=3
		    SMLM_TEST_LIT_LOW=true SMLM_FAKE_IDLE_LEVEL=false)
	endif()
	target_include_directories(${name} PRIVATE ${smlm_zephyr_dir}
	    ${smlm_zephyr_dir}/host ${smlm_zephyr_dir}/${board}
	    ${PROJECT_SOURCE_DIR}/ports/pins ${PROJECT_SOURCE_DIR}/src
	    ${PROJECT_SOURCE_DIR}/test)
	target_link_libraries(${name} PRIVATE smlm_container_samples
	    smlm_test_base smlmicro smlm_tables smlm_kinds)
	target_compile_definitions(${name} PRIVATE ${ARGN})
	add_test(NAME ${name} COMMAND ${name})
endfunction()
set(smlm_zephyr_dir ${CMAKE_CURRENT_LIST_DIR})
smlm_zephyr_pwm_test(zephyr_pwm nrf54l15)
smlm_zephyr_pwm_test(zephyr_pwm_seed_passed_on nrf54l15 SMLM_PWM_SEED_PASSED_ON)
smlm_zephyr_pwm_test(zephyr_pwm_seed_not_still nrf54l15
    SMLM_ZEPHYR_SEED_NOT_STILL)
smlm_zephyr_pwm_test(zephyr_pwm_seed_period_at_once nrf54l15
    SMLM_ZEPHYR_SEED_PERIOD_AT_ONCE)
set(smlm_second_channel CONFIG_SMLMICRO_PWM_SECOND_CHANNEL)
smlm_zephyr_pwm_test(zephyr_dongle_pwm nrf52840dongle ${smlm_second_channel})
smlm_zephyr_pwm_test(zephyr_dongle_pwm_seed_lit_high nrf52840dongle
    ${smlm_second_channel} SMLM_ZEPHYR_SEED_LIT_HIGH)
smlm_zephyr_pwm_test(zephyr_dongle_pwm_seed_one_channel nrf52840dongle)
set_tests_properties(zephyr_pwm_seed_passed_on PROPERTIES
    PASS_REGULAR_EXPRESSION "the driver refused a wave")
set_tests_properties(zephyr_pwm_seed_not_still PROPERTIES
    PASS_REGULAR_EXPRESSION "the call waits for the stop")
set_tests_properties(zephyr_pwm_seed_period_at_once PROPERTIES
    PASS_REGULAR_EXPRESSION "a new period under a wave")
set_tests_properties(zephyr_dongle_pwm_seed_lit_high PROPERTIES
    PASS_REGULAR_EXPRESSION "ended.unit, i, 16000, 4000")
set_tests_properties(zephyr_dongle_pwm_seed_one_channel PROPERTIES
    PASS_REGULAR_EXPRESSION "a unit stopped for a level")
# The plain pins, from the board's table to Zephyr's interface.
add_executable(zephyr_pins ${smlm_zephyr_dir}/host/test_pins.c
    ${smlm_zephyr_dir}/glue/pins.c ${smlm_zephyr_dir}/pins.c
    ${smlm_zephyr_dir}/nrf54l15/board.c
    ${PROJECT_SOURCE_DIR}/ports/pins/pin_driver.c
    ${PROJECT_SOURCE_DIR}/ports/pins/input_driver.c
    ${PROJECT_SOURCE_DIR}/ports/pins/pwm_driver.c
    ${PROJECT_SOURCE_DIR}/ports/pins/analog_driver.c ${smlm_zephyr_dir}/analog.c)
target_include_directories(zephyr_pins PRIVATE ${smlm_zephyr_dir}
    ${smlm_zephyr_dir}/host ${smlm_zephyr_dir}/nrf54l15
    ${PROJECT_SOURCE_DIR}/ports/pins)
target_link_libraries(zephyr_pins PRIVATE smlmicro smlm_tables smlm_kinds)
add_test(NAME zephyr_pins COMMAND zephyr_pins)
# The nRF52840 Dongle's table, and the firmware that holds one program over it,
# whose images are the compiler's, so make app-images runs that part.  The seed:
# an LED's entry that stands for its pad.
foreach(name IN ITEMS zephyr_dongle zephyr_dongle_seed_lit_high)
	add_executable(${name} ${smlm_zephyr_dir}/host/test_app.c
	    ${smlm_zephyr_dir}/app.c ${smlm_zephyr_dir}/port.c
	    ${smlm_zephyr_dir}/pins.c ${smlm_zephyr_dir}/pwm.c
	    ${smlm_zephyr_dir}/nrf52840dongle/board.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/pin_driver.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/pwm_driver.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/input_driver.c
	    ${PROJECT_SOURCE_DIR}/ports/readymade/start.c)
	target_include_directories(${name} PRIVATE ${smlm_zephyr_dir}
	    ${smlm_zephyr_dir}/nrf52840dongle ${PROJECT_SOURCE_DIR}/ports/pins
	    ${PROJECT_SOURCE_DIR}/ports/readymade)
	target_link_libraries(${name} PRIVATE smlmicro smlm_kinds smlm_slot)
	add_test(NAME ${name} COMMAND ${name})
endforeach()
target_compile_definitions(zephyr_dongle_seed_lit_high PRIVATE
    SMLM_ZEPHYR_SEED_LIT_HIGH)
set_tests_properties(zephyr_dongle_seed_lit_high PROPERTIES
    PASS_REGULAR_EXPRESSION "pads.pad. == on")

# The analog input, from the board's table to Zephyr's interface.  The seeds: a
# driver that shifts a count into the scale where it should spread it, a glue that
# waits for the converter for good, and one that asks for a conversion beside one
# that has not ended.
function(smlm_zephyr_analog_test name)
	add_executable(${name} ${smlm_zephyr_dir}/host/test_analog.c
	    ${smlm_zephyr_dir}/glue/analog.c ${smlm_zephyr_dir}/analog.c
	    ${smlm_zephyr_dir}/pins.c ${smlm_zephyr_dir}/nrf54l15/board.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/pin_driver.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/input_driver.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/pwm_driver.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/analog_driver.c)
	target_include_directories(${name} PRIVATE ${smlm_zephyr_dir}
	    ${smlm_zephyr_dir}/host ${smlm_zephyr_dir}/nrf54l15
	    ${PROJECT_SOURCE_DIR}/ports/pins ${PROJECT_SOURCE_DIR}/src
	    ${PROJECT_SOURCE_DIR}/test)
	target_link_libraries(${name} PRIVATE smlm_container_samples
	    smlm_test_base smlmicro smlm_tables smlm_kinds)
	target_compile_definitions(${name} PRIVATE ${ARGN})
	add_test(NAME ${name} COMMAND ${name})
endfunction()
smlm_zephyr_analog_test(zephyr_analog)
smlm_zephyr_analog_test(zephyr_analog_seed_shifted SMLM_ANALOG_SEED_SHIFTED)
smlm_zephyr_analog_test(zephyr_analog_seed_waits SMLM_ZEPHYR_SEED_WAITS_FOR_GOOD)
smlm_zephyr_analog_test(zephyr_analog_seed_asks_again SMLM_ZEPHYR_SEED_ASKS_AGAIN)
set_tests_properties(zephyr_analog_seed_shifted PROPERTIES
    PASS_REGULAR_EXPRESSION "read_part.. == nearest")
set_tests_properties(zephyr_analog_seed_waits PROPERTIES
    PASS_REGULAR_EXPRESSION "a wait for good")
set_tests_properties(zephyr_analog_seed_asks_again PROPERTIES
    PASS_REGULAR_EXPRESSION "asked beside another")
set(smlm_check ${SMLM_RUBY} ${PROJECT_SOURCE_DIR}/test/chokepoint_check.rb)
set(smlm_seeds ${PROJECT_SOURCE_DIR}/test/chokepoint_seeds/zephyr)
add_test(NAME zephyr_chokepoint COMMAND ${smlm_check} zephyr
    ${PROJECT_SOURCE_DIR} ports/zephyr/glue/thread.c ports/zephyr/glue
    ports/zephyr/firmware test/chokepoint_seeds)
add_test(NAME zephyr_chokepoint_seed_refused COMMAND ${smlm_check} zephyr
    ${smlm_seeds} glue/thread.c)
set_tests_properties(zephyr_chokepoint_seed_refused PROPERTIES
    PASS_REGULAR_EXPRESSION
    "run.c: includes zephyr/kernel.h")
add_test(NAME zephyr_device_chokepoint COMMAND ${smlm_check} zephyr_device
    ${PROJECT_SOURCE_DIR}/ports/zephyr
    glue/boards/nrf54l15.c,firmware/source.c,firmware/pad.c,firmware/pads.c,firmware/converter.c,firmware/seed_input.c,firmware/seed_unprotected.c,firmware/seed_domain.c,firmware/radio.c,measure/measure_port.h)
add_test(NAME zephyr_device_chokepoint_seed_refused COMMAND ${smlm_check}
    zephyr_device ${smlm_seeds} glue/board.c)
set_tests_properties(zephyr_device_chokepoint_seed_refused PROPERTIES
    PASS_REGULAR_EXPRESSION
    "glue/thread.c: includes hal/nrf_grtc.h")
add_test(NAME zephyr_flash_chokepoint COMMAND ${smlm_check} zephyr_flash
    ${PROJECT_SOURCE_DIR}/ports/zephyr firmware/radio.c)
add_test(NAME zephyr_flash_chokepoint_seed_refused COMMAND ${smlm_check}
    zephyr_flash ${smlm_seeds} glue/board.c)
set_tests_properties(zephyr_flash_chokepoint_seed_refused PROPERTIES
    PASS_REGULAR_EXPRESSION "glue/store.c: names flash_area_write")
