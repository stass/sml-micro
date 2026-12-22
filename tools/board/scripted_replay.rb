# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "digest"
require_relative "board_run"
require_relative "tool_run"

# What the boards' suites check of the scripted mode: the trace a block
# carries against the one smlm, built for this host, writes for the same
# schedule. A suite's module extends itself with this one beside BoardSuite,
# and its Context gives smlm's path and the directory where smlm's traces are
# kept.
module ScriptedReplay
  SCHEDULES = File.join(BoardRun::TREE, "runtime/ports/scripted/schedules")
  TOOL_SECONDS = 30 # smlm's replay of a schedule

  # Each schedule, how its replay ends on a board, smlm's exit status and,
  # for one refused before it runs, whose traces are empty, what both say of
  # the refusal.
  SCRIPTS = [["follow", [:passed, nil], 0], ["malformed", [:failed, 2], 118, /refused at record 2: out_of_place/],
             ["ring_full", [:failed, 2], 118], ["diverge", [:failed, 4], 120],
             ["load", [:failed, 2], 118, /record 1:?(?: it)? loads an image, which this build does not run/]].freeze

  # The trace the block carries, its untagged lines' records in order, as
  # bytes; nil when the report has no result, since only the end line's
  # checksum vouches for the block's lines, or may list fewer lines than
  # the block had.
  def device_trace(report)
    return nil unless %i[passed failed].include?(report.outcome) && report.block.size < BoardRun::BLOCK_LINES

    block_lines(report).select { _1.kind == :trace }.map { [_1.values[:record]].pack("H*") }.join.b
  end

  # smlm's replay of the schedule on this host: [exit status, its trace, what
  # it said].
  def smlm_trace(context, name)
    path = File.join(context.logs, "smlm_#{name}.trace")
    File.delete(path) if File.exist?(path) # raises when it cannot, so no old trace is read as new
    run = ToolRun.run([context.smlm, "--schedule", File.join(SCHEDULES, "#{name}.sched"), "--trace", path], TOOL_SECONDS)
    [run.status, File.exist?(path) ? File.binread(path) : "".b, run.output]
  end

  def described(trace) = "#{trace.bytesize} bytes, SHA-256 #{Digest::SHA256.hexdigest(trace)}"

  # A schedule's replay on the board ends as the AN547's does (result:
  # [outcome, status]) and smlm's with smlm_status, and the two traces are
  # the same bytes. The comparison is whole, init's build identifier
  # included, since both builds write 0 there; the suite prints both
  # traces' sizes and digests for the record.
  def script(name, result, smlm_status, refusal = nil)
    lambda do |report, context|
      status, expected, said = smlm_trace(context, name)
      got = device_trace(report)
      puts "trace of #{name}: board #{got ? described(got) : 'none'}; smlm #{described(expected)}"
      return "#{[report.outcome, report.status]}, not #{result}" if [report.outcome, report.status] != result
      return "smlm ended with #{status.inspect}, not #{smlm_status}" if status != smlm_status
      return "the block may list fewer lines than it had" if got.nil?
      return "the replay wrote no schedule: line" if outs(report).none? { _1.start_with?("schedule: ") }
      return "smlm wrote no trace" if refusal.nil? && expected.empty?
      return "the two refusals are not #{refusal.inspect}" if refusal && !(outs(report).any?(refusal) && said.match?(refusal))

      got == expected ? nil : "the traces differ (board #{got.bytesize} bytes, smlm #{expected.bytesize})"
    end
  end

  # The seed: a firmware replaying the follow schedule with one record
  # changed writes a trace other than smlm's of the follow schedule.
  # The changed schedule still follows, so the firmware passes, and smlm
  # replays the follow schedule whole: only the changed record can make
  # the traces differ.
  def script_seed(report, context)
    status, expected = smlm_trace(context, "follow")
    got = device_trace(report)
    return "#{report.outcome}, not passed" if report.outcome != :passed || got.nil?
    return "smlm ended with #{status.inspect} and #{expected.bytesize} bytes" if status != 0 || expected.empty?

    got == expected ? "the changed schedule's trace equals smlm's" : nil
  end
end
