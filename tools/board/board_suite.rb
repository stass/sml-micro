# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative "board_run"
require_relative "run_format"
require_relative "serial_console"

# What the boards' suites share: the consoles that damage a runner's line,
# the parts of a report a case looks at, and the checks no board changes. A
# check is given a run's report and the suite's context, and returns nil or
# what was wrong. A suite's module extends itself with this one.
module BoardSuite
  # The console with each runner line of one kind replaced by what damage
  # makes of it; every other line and every read pass through.
  class Replacing
    def initialize(console, kind, damage)
      @console = console
      @kind = kind
      @damage = damage
    end

    def read(seconds) = @console.read(seconds)
    def close = @console.close

    def write(bytes)
      @console.write(RunFormat.parse(bytes.delete_suffix("\n"))&.kind == @kind ? @damage.call(bytes) : bytes)
    end
  end

  # The runner's line with the last digit of its CRC-32 changed.
  def self.wrong_crc(line) = line.sub(/.(?=\n\z)/) { _1 == "0" ? "1" : "0" }

  DAMAGE = {
    truncated: ->(line) { line.byteslice(0, line.bytesize - 4) },
    wrong_crc: method(:wrong_crc),
    second_line: ->(line) { wrong_crc(line) + line },
    stale_bytes: ->(line) { "xx#{line}" }
  }.freeze

  def replacing(kind, damage)
    ->(path, **options) { Replacing.new(SerialConsole.open(path, **options), kind, damage) }
  end

  def outcome(want) = ->(r, _ = nil) { r.outcome == want ? nil : "#{r.outcome}, not #{want}" }

  def parsed(report) = report.shown.filter_map { RunFormat.parse(_1.escaped) }

  def shown(report) = parsed(report).select { _1.kind == :ready }

  # The block's lines as the format reads them; a line with a byte the
  # funnel escaped reads as no line of the format, or as one carrying the
  # escape, never as the bytes it stands for.
  # Lines before the begin line, which no checksum covers, are left out.
  def block_lines(report)
    report.block.filter_map { RunFormat.parse(_1.escaped.delete_suffix('\x0A')) }.drop_while { _1.kind != :begin }
  end

  def began?(report) = block_lines(report).any? { _1.kind == :begin }

  # The text of each of the block's out lines.
  def outs(report) = block_lines(report).select { _1.kind == :out }.map { _1.values[:text] }

  # The value of the block's first out line "PREFIX HHHHHHHH", or nil.
  def word(report, prefix) = outs(report).filter_map { _1[/\A#{prefix} ([0-9a-f]{8})\z/, 1]&.hex }.first

  # A damaged line is refused or never read, and the test does not run:
  # no begin line arrives.
  def not_run(want) = ->(r, _ = nil) { outcome(want).call(r) || (began?(r) ? "the test ran" : nil) }

  # A seed's run: its test runs, and the check of the case it seeds finds
  # it wrong. For the line's seed, the firmware that skips the checksum
  # runs its test on the damaged line.
  def seed(check) = ->(r, c = nil) { began?(r) && check.call(r, c) ? nil : "the seed went unnoticed: #{r.outcome}" }

  # A case's verdict as a line of the suite's output.
  def verdict(name, wrong) = "== #{name}: #{wrong ? "WRONG: #{wrong}" : 'as expected'}"
end
