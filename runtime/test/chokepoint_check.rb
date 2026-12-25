# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The runtime's chokepoints by name: only the allowed sources may name what
# a rule matches.
#
# container: only the container reader reads an image's header and directory
# (runtime/src/container.h). A C source that names a field or the size of
# either layout, a generated name SMLM_IMAGE_HEADER_* or
# SMLM_IMAGE_DIRECTORY_RECORD_*, decodes one.
#
# object_access: only the object memory and the interpreter include
# object_access.h, where the object memory's type is complete and its
# accesses are inline, and steps.h, where the process type is. Each header
# refuses an includer that has not defined SMLM_OBJECT_ACCESS or
# SMLM_INTERPRETER first, so a source or build file that defines either
# (#define, -D, or a CMake compile definition) opens them.
#
# shape_table: only admission defines SMLM_ADMISSION, which with the two
# macros above opens shape_table.h, where the shape table view is complete
# and a literal of one can be written; matched as object_access's are.
#
# trace_record: only the trace writer names smlm_trace_build_*, the functions
# that build a record, whole or as the prefix a macro pastes a kind to. Every other source writes one through
# SMLM_TRACE_WRITE(), which asks first whether the trace has a reader, so no
# record is built for nobody.
#
# counter: only the nRF54L15 port's one start of the GRTC's system counter
# (runtime/ports/nrf54l15/counter.c) names the counter's enable (the GRTC's
# MODE register or its SYSCOUNTEREN field), its clear or stop task, or a
# shortcut that triggers the clear (SHORTS), or the RRAM controller's write
# configuration: the engine's
# clock never wraps only while the counter is never cleared or stopped, and
# an image in RRAM stays unchanged while an engine lives only while no
# firmware path programs RRAM.  The task and shortcut members are matched
# by their bare names, so a pointer alias or a dereference still names them;
# no other source of the tree triggers a task of either name on any device.
# The vendor's driver headers (nrf_grtc.h, nrf_rramc.h and their nrfy_
# forms), which reach every guarded register, are refused by name.
#
# mpu: only the Alif HP port's startup (runtime/ports/alif-hp/startup.c)
# writes the memory protection unit's control, regions or attributes, by
# the unit's members or by a function of CMSIS-Core's: MRAM is read-only
# to the core, and the registers Device memory, only while the unit holds
# what startup put there.  Reading it, and selecting a region to read, are
# free.
#
# zephyr: only the Zephyr port's glue and the application it is tested with
# include a header of Zephyr's, so no other source sees its data model.
# zephyr_device, over that port alone: only a board's file includes a header of
# the device's vendor or of CMSIS, since the port is a guest of the kernel and
# touches no hardware beside what a board's errata ask for.  Three files of its
# test firmware are named beside it, which read the core's own counter and stack
# pointer, and turn its memory protection off as a seed.
#
# ready_flag: only the watches' module (runtime/src/watches.c), and tests of the
# drivers, name the word of a device's ready flag: a driver sets it through the one
# function there, and an observation clears it in the one exchange.
#
# zephyr_flash, over that port alone: no source of the port names a function or a
# header of Zephyr's flash interface or of what stores by it, since the bytes lent
# to an engine lie in flash.  The test firmware's radio is named, which has Zephyr
# load its settings and reads where they are kept.
#
# window: only the window's module (runtime/src/fuel_window.h) names the members
# of the window and of the reserve behind it: fuel leaves a call only
# through the module's one operation that pays, and the window is filled
# only behind a poll.  window_open: only the interpreter (interp.c), where a
# call begins, opens one with a whole quantum.
#
# timers_set: only the timers' module and the one function of an app's processes
# (peers.c) that settles whether the source of timers is ready change a due time.
#
# stop_flag: only the engine (runtime/src/engine.c) names its stop flag, and
# three times: the store of a request, its address in the reader that its polls
# and those of a call go through, and the exchange with which a run consumes a
# request.  stop_load: only the module of the poll (runtime/src/stop_poll.h)
# reads a reader's pointer to its flag, once: the one load, which each poll
# makes once.  stop_poll: only the window's module, in a draw, and the engine,
# between calls, poll.
#
# What the check sees is names: a source that reads a field at a literal
# offset, includes a source that defines the macro (#include "object.c"), or
# defines it through a variable or a shell or Ruby harness passes it, and
# review is what refuses that.
#
#   ruby chokepoint_check.rb RULE ROOT ALLOWED[,ALLOWED...] EXEMPT...
#
# Every file of the rule's set under ROOT is scanned (C-family sources; for
# object_access and shape_table also CMake files and Makefiles), except files in directories
# whose names start with a dot (.git, .claude), the ALLOWED sources and the
# files under each EXEMPT directory. Paths are relative to ROOT. Each ALLOWED source must
# exist, so a renamed one fails the check instead of emptying it. Exit 0
# when no other file matches; exit 1 listing each file and the first match
# otherwise.  A rule that states how many times the ALLOWED sources match
# fails too when they match more or fewer times.
module ChokepointCheck
  Rule = Data.define(:files, :pattern, :verb, :guards, :times) do
    def initialize(times: nil, **) = super
  end

  # The files that can open a private header: sources and build files.
  OPENING_FILES = "**/{*.c,*.h,*.inc,*.def,CMakeLists.txt,*.cmake,Makefile}"

  # Defining SMLM_<one of names> by #define, -D or a CMake compile definition.
  def self.defining(names)
    /(?:\#[ \t]*define[ \t]+|-D[ \t]*|_definitions\([^)]*?\b)
     (?<name>SMLM_(?:#{names}))\b/x
  end

  RULES = {
    "container" => Rule.new(
      files: "**/*.{c,h,inc,def}",
      pattern: /(?<name>\bSMLM_IMAGE_(?:HEADER|DIRECTORY_RECORD)_[A-Z0-9_]+)/,
      verb: "names",
      guards: "read the image header and directory"
    ),
    "object_access" => Rule.new(
      files: OPENING_FILES,
      pattern: defining("OBJECT_ACCESS|INTERPRETER"),
      verb: "defines",
      guards: "open object_access.h and steps.h"
    ),
    "trace_record" => Rule.new(
      files: "**/*.{c,h,inc,def}",
      pattern: /\b(?<name>smlm_trace_build_\w*)/,
      verb: "names",
      guards: "build a trace record"
    ),
    "counter" => Rule.new(
      files: "**/*.{c,h,inc,def}",
      pattern: /(?<name>\b(?:TASKS_CLEAR|TASKS_STOP|SHORTS)\b|
                NRF_GRTC\w*[ \t]*->[ \t]*MODE\b|
                \bGRTC_(?:MODE_SYSCOUNTEREN|TASKS_CLEAR|TASKS_STOP|SHORTS)\w*|
                \bNRF_GRTC_TASK_(?:CLEAR|STOP)\b|\bnrfy?_(?:grtc|rramc)\w*|
                NRF_RRAMC\w*[ \t]*->[ \t]*CONFIG\b|\bRRAMC_CONFIG_WEN\w*)/x,
      verb: "names",
      guards: "name the GRTC counter's enable, clear or stop or RRAM's write enable"
    ),
    "mpu" => Rule.new(
      files: "**/*.{c,h,inc,def}",
      pattern: /(?<name>\bMPU(?:_NS)?[ \t]*->[ \t]*(?:CTRL|RBAR|RLAR|MAIR)\w*
                (?:\[\w+\])?(?=\s*[|&^+-]?=(?!=))|\bARM_MPU_\w+)/x,
      verb: "names",
      guards: "write the memory protection unit"
    ),
    "zephyr" => Rule.new(
      files: "**/*.{c,h,inc,def}",
      pattern: /^[ \t]*\#[ \t]*include[ \t]*[<"](?<name>zephyr\/[^>"\n]*)/,
      verb: "includes",
      guards: "include Zephyr's headers"
    ),
    "zephyr_device" => Rule.new(
      files: "**/*.{c,h,inc,def}",
      pattern: /^[ \t]*\#[ \t]*include[ \t]*[<"]
                (?<name>(?:[\w.-]+\/)*(?:nrf|soc|cmsis|core_c)\w*(?:\.h|\/[^>"\n]*))/x,
      verb: "includes",
      guards: "include a device's headers"
    ),
    "zephyr_flash" => Rule.new(
      files: "**/*.{c,h,inc,def}",
      pattern: %r{\b(?<name>(?:flash|nvs|zms|fcb|fs|settings|stream_flash)_\w+(?=[ \t]*\()|
                  zephyr/(?:drivers/flash|storage/|fs/|kvss/|settings/)[\w./]*)}x,
      verb: "names",
      guards: "reach Zephyr's flash interface"
    ),
    "shape_table" => Rule.new(
      files: OPENING_FILES,
      pattern: defining("ADMISSION"),
      verb: "defines",
      guards: "open shape_table.h for admission"
    ),
    "window" => Rule.new(
      files: "**/*.{c,h,inc,def}",
      pattern: /\b(?<name>window_only|reserve_only|smlm_fuel_window_fill)\b/,
      verb: "names",
      guards: "change the window and the reserve"
    ),
    "stop_poll" => Rule.new(
      files: "**/*.{c,h,inc,def}",
      pattern: /\b(?<name>smlm_stop_poll)(?=[ \t]*\()/,
      verb: "names",
      guards: "poll the stop flag"
    ),
    "stop_load" => Rule.new(
      files: "**/*.{c,h,inc,def}",
      pattern: /(?:->|\.)[ \t]*(?<name>flag_only)\b(?![ \t]*=[^=])/,
      verb: "reads",
      guards: "load a stop flag through its reader",
      times: 1
    ),
    "timers_set" => Rule.new(
      files: "**/*.{c,h,inc,def}",
      pattern: /\b(?<name>smlm_timers_set)\(/,
      verb: "names",
      guards: "change a due time",
      times: 3
    ),
    "ready_flag" => Rule.new(
      files: "**/*.{c,h,inc,def}",
      pattern: /(?:->|\.)[ \t]*(?<name>signaled)\b/,
      verb: "names",
      guards: "set or clear the ready flag of a device"
    ),
    "window_open" => Rule.new(
      files: "**/*.{c,h,inc,def}",
      pattern: /\b(?<name>smlm_fuel_window_open)\(/,
      verb: "names",
      guards: "open the window of a call",
      times: 2
    ),
    "stop_flag" => Rule.new(
      files: "**/*.{c,h,inc,def}",
      pattern: /(?:->|\.)[ \t]*(?<name>stop_flag)\b/,
      verb: "names",
      guards: "name the stop flag",
      times: 3
    )
  }.freeze

  def self.offenders(rule, root, allowed, exempt)
    Dir.glob(rule.files, base: root).sort
       .reject { allowed.include?(_1) }
       .reject { |path| exempt.any? { path.start_with?("#{_1}/") } }
       .filter_map do |path|
         found = File.read(File.join(root, path)).match(rule.pattern)
         "#{path}: #{rule.verb} #{found[:name]}" if found
       end
  end

  # What the allowed sources break of the count that the rule states.
  def self.miscounts(rule, root, allowed)
    return [] if rule.times.nil?

    found = allowed.sum do |path|
      File.read(File.join(root, path)).scan(rule.pattern).size
    end
    return [] if found == rule.times

    ["#{allowed.join(' and ')}: may #{rule.guards} #{rule.times} times, " \
     "not #{found}"]
  end

  def self.main(argv)
    name, root, allowed, *exempt = argv
    rule = RULES[name]
    if rule.nil? || allowed.nil?
      warn "usage: chokepoint_check.rb #{RULES.keys.join('|')} ROOT " \
           "ALLOWED[,ALLOWED...] EXEMPT..."
      return 2
    end
    allowed = allowed.split(",")
    missing = allowed.reject { File.file?(File.join(root, _1)) }
    unless missing.empty?
      warn "chokepoint_check.rb: #{missing.join(', ')} does not exist"
      return 1
    end
    found = offenders(rule, root, allowed, exempt)
    found.each do
      warn "only #{allowed.join(' and ')} may #{rule.guards}; #{_1}"
    end
    miscounts = miscounts(rule, root, allowed)
    miscounts.each { warn _1 }
    found.empty? && miscounts.empty? ? 0 : 1
  end
end

exit ChokepointCheck.main(ARGV) if $PROGRAM_NAME == __FILE__
