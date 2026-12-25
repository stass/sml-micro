# SPDX-License-Identifier: BSD-2-Clause
#
# The Zephyr port's checks that need no Zephyr: its clock over a fake of the
# kernel, and which sources include Zephyr's headers and a device's
# (chokepoint_check.rb).  Each rule's seed tree holds
# the allowed source beside one that breaks it.
add_executable(zephyr_clock ${CMAKE_CURRENT_LIST_DIR}/host/test_clock.c
    ${CMAKE_CURRENT_LIST_DIR}/glue/clock.c)
target_include_directories(zephyr_clock PRIVATE ${CMAKE_CURRENT_LIST_DIR}
    ${CMAKE_CURRENT_LIST_DIR}/host)
add_test(NAME zephyr_clock COMMAND zephyr_clock)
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
    glue/boards/nrf54l15.c,firmware/source.c,firmware/seed_unprotected.c,measure/measure_port.h)
add_test(NAME zephyr_device_chokepoint_seed_refused COMMAND ${smlm_check}
    zephyr_device ${smlm_seeds} glue/board.c)
set_tests_properties(zephyr_device_chokepoint_seed_refused PROPERTIES
    PASS_REGULAR_EXPRESSION
    "glue/thread.c: includes hal/nrf_grtc.h")
