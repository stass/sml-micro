# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Replays one schedule on the AN547 firmware under QEMU and with smlm on
# this host, and checks that both wrote the same trace, byte for byte
# (design section 11, "Logical time"; section 15, "Logical time on the
# bare-metal ports").
#
#   ruby script_check.rb --smlm SMLM --schedule FILE --log FILE
#                        --expect-status N --expect-smlm-status M
#                        [--qemu PROGRAM] [--timeout SECONDS] ELF
#
# ELF is a firmware that replays FILE (test_script.c).  It runs through
# qemu_run.rb's runner, with its deadline, its output escaped into the log;
# each record of its trace is a line "trace " and the record's bytes in
# hex, and every other line of its own starts "schedule: ".  smlm runs the
# same FILE with --schedule, writing its trace to the log's path with
# ".smlm" appended.  The check passes, exit 0, when the firmware ended with
# status N and printed a "schedule: " line, smlm ended with status M, and
# the two traces are the same bytes, none when smlm wrote none.  Otherwise
# it says what differed on standard error and exits 1.
#
# The init record's build identifier names the native build that wrote a
# trace, the one field a replay's comparison leaves out (design section
# 17).  This runtime writes 0 on every build, so the bytes compare whole;
# tracker an547_script_build_id names the change once builds differ.

require "optparse"
require_relative "qemu_run"

module ScriptCheck
  module_function

  # The trace the firmware printed, as bytes.
  def device_trace(log_text)
    lines = log_text.lines.grep(/\Atrace [0-9a-f]*\n\z/)
    lines.map { |l| [l.split(" ", 2)[1].chomp].pack("H*") }.join.b
  end

  def smlm_trace(smlm, schedule, path)
    File.delete(path) if File.exist?(path)
    pid = Process.spawn(smlm, "--schedule", schedule, "--trace", path,
                        in: File::NULL, out: File::NULL)
    Process.wait(pid)
    [$?.exitstatus, File.exist?(path) ? File.binread(path) : "".b]
  end

  def first_difference(a, b)
    (0...[a.bytesize, b.bytesize].min).find { |i| a.getbyte(i) != b.getbyte(i) } ||
      [a.bytesize, b.bytesize].min
  end

  def parse(args)
    o = { qemu: "qemu-system-arm", timeout: 60 }
    OptionParser.new do |p|
      p.on("--qemu PROGRAM") { |v| o[:qemu] = v }
      p.on("--timeout SECONDS", Integer) { |v| o[:timeout] = v }
      p.on("--smlm SMLM") { |v| o[:smlm] = v }
      p.on("--schedule FILE") { |v| o[:schedule] = v }
      p.on("--log FILE") { |v| o[:log] = v }
      p.on("--expect-status N", Integer) { |v| o[:status] = v }
      p.on("--expect-smlm-status M", Integer) { |v| o[:smlm_status] = v }
    end.parse!(args)
    missing = %i[smlm schedule log status smlm_status].reject { |k| o.key?(k) }
    abort("script_check.rb: missing #{missing.join(', ')}") unless missing.empty?
    abort("script_check.rb: name one ELF") unless args.size == 1
    o.merge(elf: args[0])
  end

  def main(args)
    o = parse(args)
    log = File.open(o[:log], "w")
    status = QemuRun.run(QemuRun.command(o[:qemu], o[:elf]), o[:timeout],
                         $stdout, log)
    log.close
    code = QemuRun.report(status, o[:timeout])
    text = File.read(o[:log])
    failures = []
    failures << "firmware ended with #{code}, expected #{o[:status]}" if code != o[:status]
    failures << "firmware printed no \"schedule: \" line" unless text.match?(/^schedule: /)
    smlm_status, expected = smlm_trace(o[:smlm], o[:schedule], "#{o[:log]}.smlm")
    if smlm_status != o[:smlm_status]
      failures << "smlm ended with #{smlm_status.inspect}, expected #{o[:smlm_status]}"
    end
    got = device_trace(text)
    if got != expected
      failures << "the traces differ at byte #{first_difference(got, expected)} " \
                  "(firmware #{got.bytesize} bytes, smlm #{expected.bytesize})"
    end
    failures.each { |f| warn("script_check.rb: #{f}") }
    failures.empty? ? 0 : 1
  end
end

exit(ScriptCheck.main(ARGV)) if $PROGRAM_NAME == __FILE__
