# SPDX-License-Identifier: BSD-2-Clause
#
# The scripted mode's schedules, for every port that replays them: the
# mode's directory, their names and files, and the board suites' seed, the
# follow schedule with one record changed (the clock its first observation
# reads), whose trace differs from smlm's of the follow schedule.

set(smlm_scripted ${CMAKE_CURRENT_LIST_DIR})
set(smlm_schedules follow malformed ring_full diverge load)
list(TRANSFORM smlm_schedules PREPEND ${smlm_scripted}/schedules/
    OUTPUT_VARIABLE smlm_schedule_files)
list(TRANSFORM smlm_schedule_files APPEND .sched)
file(READ ${smlm_scripted}/schedules/follow.sched smlm_follow)
string(REPLACE "observe at=0 clock=3" "observe at=0 clock=4" smlm_changed
    "${smlm_follow}")
if(smlm_changed STREQUAL smlm_follow)
	message(FATAL_ERROR "The scripted mode's seed changes the follow "
	    "schedule's first observation, which it no longer has")
endif()
set(smlm_changed_schedule ${CMAKE_CURRENT_BINARY_DIR}/seed_changed.sched)
file(WRITE ${smlm_changed_schedule} "${smlm_changed}")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
    ${smlm_scripted}/schedules/follow.sched)
# test_script.c links a schedule in by #embed.
set_source_files_properties(test_script.c PROPERTIES OBJECT_DEPENDS
    "${smlm_schedule_files};${smlm_changed_schedule}")
