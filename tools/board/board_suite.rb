# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "optparse"
require_relative "board_run"
require_relative "run_format"
require_relative "serial_console"

# What the boards' suites share: the consoles that damage a runner's line,
# the parts of a report a case looks at, the checks no board changes, and
# the running of the cases. A check is given a run's report and the suite's
# context, and returns nil or what was wrong. A suite's module extends itself
# with this one.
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
  # it wrong, for the reason given. For the line's seed, the firmware that skips the checksum
  # runs its test on the damaged line.
  def seed(check, reason = //)
    lambda do |r, c = nil|
      next "the seed's test did not run: #{r.outcome}" unless began?(r)

      wrong = check.call(r, c)
      wrong&.match?(reason) ? nil : "the seed went unnoticed: #{wrong || r.outcome}"
    end
  end

  # A seeded firmware's own test failed, at one of the lines these name: more
  # than one where the moment of the fault decides which check sees it first.
  def failed_at(*lines)
    lambda do |r, _ = nil|
      outcome(:failed).call(r) ||
        (lines.any? { |line| word(r, line) } ? nil : "it failed at another line than #{lines.join(' or ')}")
    end
  end

  # The fault status bits the fault cases look for.
  HARD_FAULT = 3            # IPSR: the HardFault exception
  UNDEFINSTR = 0x0001_0000  # CFSR: an undefined instruction
  IACCVIOL = 0x0000_0001    # CFSR: an instruction fetched where none may be
  DACCVIOL = 0x0000_0002    # CFSR: a store or a load that a region refuses
  STKOF = 0x0010_0000       # CFSR: a stack-limit violation
  FORCED = 0x4000_0000      # HFSR: a fault escalated to HardFault

  # The undefined instruction's fault, escalated to HardFault, with the
  # instruction's address from the ELF as the frame's return address.
  def fault(report, context)
    wrong = outcome(:faulted).call(report)
    return wrong if wrong

    at = BoardRun.elf(context.elf).address("smlm_fault_undefined")
    return "exception #{word(report, 'fault exception').inspect}, not HardFault" if word(report, "fault exception") != HARD_FAULT
    return "cfsr shows no undefined instruction" if (word(report, "fault cfsr") || 0) & UNDEFINSTR == 0
    return "hfsr shows no escalation" if (word(report, "fault hfsr") || 0) & FORCED == 0

    pc = word(report, "fault pc") or return "the return address is missing"
    pc == at ? nil : format("return address %08x, not the instruction's %08x", pc, at)
  rescue BoardRun::Refusal, ElfImage::Malformed => e
    e.message
  end

  # The undefined instruction's fault on a stack outside the main stack's
  # range: the frame, stacked with no fault of its own, is reported missing,
  # never read.
  def frame_outside(report, _context = nil)
    outcome(:faulted).call(report) ||
      (word(report, "fault cfsr") == UNDEFINSTR ? nil : "cfsr shows no undefined instruction alone") ||
      (outs(report).include?("fault frame missing") && word(report, "fault pc").nil? ? nil : "the frame was not reported missing")
  end

  # A store into the interpreter's code in RAM refused, at the address of the
  # word.
  def loop_store(report, context)
    refused_access(report, context, DACCVIOL, "smlm_fault_in_loop", "fault mmfar", "store")
  end

  # Code copied into data refused where it was called.
  def data_run(report, context)
    refused_access(report, context, IACCVIOL, "smlm_fault_copied", "fault pc", "fetch")
  end

  # A fault with the bit of CFSR given, whose word of the record is the
  # address of the symbol given.
  def refused_access(report, context, bit, symbol, reported, access)
    wrong = outcome(:faulted).call(report)
    return wrong if wrong
    return "cfsr shows no refused #{access}" if (word(report, "fault cfsr") || 0) & bit == 0

    at = BoardRun.elf(context.elf).address(symbol) & ~1
    seen = word(report, reported) or return "the record has no #{reported}"
    seen == at ? nil : format("%s %08x, not %s's %08x", reported, seen, symbol, at)
  rescue BoardRun::Refusal, ElfImage::Malformed => e
    e.message
  end

  # RAM's access as the core's default map has it: the access passed.
  def passed_access(line)
    ->(report, _context = nil) { outcome(:failed).call(report) || (outs(report).include?(line) ? nil : "the run does not say: #{line}") }
  end

  # The overrun stopped by the limit: a stack-limit fault, the guard below
  # the stack intact.
  def stack_limit(report, _context = nil)
    wrong = outcome(:faulted).call(report)
    return wrong if wrong
    return "cfsr shows no stack-limit fault" if (word(report, "fault cfsr") || 0) & STKOF == 0
    return "the limit was not set" unless outs(report).include?("stack limit set")

    outs(report).include?("stack guard intact") ? nil : "the guard below the stack was not intact"
  end

  # The overrun with no limit came back, having written over the guard.
  def overwritten(report, _context = nil)
    outcome(:failed).call(report) || (outs(report).include?("stack guard overwritten") ? nil : "the guard was not overwritten")
  end

  # A case's verdict as a line of the suite's output.
  def verdict(name, wrong) = "== #{name}: #{wrong ? "WRONG: #{wrong}" : 'as expected'}"

  # What a case's check may use besides its report: the reports of the
  # cases before it by name, its firmware's ELF, the firmware's directory,
  # smlm for this host, and the directory where smlm's traces are kept.
  Context = Data.define(:earlier, :elf, :firmware, :smlm, :logs)

  # An ELF a check could not read is that case's own failure.
  def judge(kase, report, context)
    kase.expect.call(report, context)
  rescue BoardRun::Refusal, ElfImage::Malformed => e
    e.message
  end

  # Runs the cases in order, each over its firmware's ELF (prefix and the
  # case's firmware), the block giving its report, until one leaves a board
  # that needs a hand; returns whether every case was as expected.
  def run_cases(cases, prefix:, firmware:, smlm: nil, logs: nil, out: $stdout)
    reports = {}
    failures = 0
    cases.each do |c|
      elf = File.join(firmware, "#{prefix}#{c.firmware}.elf")
      report = reports[c.name] = yield(c, elf)
      wrong = judge(c, report, Context.new(earlier: reports, elf:, firmware:, smlm:, logs:))
      failures += 1 if wrong
      out.puts verdict(c.name, wrong)
      break if report.session.state == :needs_hand
    end
    left = cases.drop(reports.size).map(&:name)
    out.puts "not run, since the board needs a hand: #{left.join('; ')}" unless left.empty?
    out.puts "#{reports.size - failures} of #{cases.size} cases as expected"
    failures.zero? && left.empty?
  end

  # A suite's command line, whose four options are all needed.
  def suite_options(argv, program)
    options = {}
    OptionParser.new do |o|
      %i[config firmware logs smlm].each { |name| o.on("--#{name} VALUE") { options[name] = _1 } }
    end.parse!(argv)
    abort "#{program}: give --config, --firmware, --logs and --smlm" unless options.size == 4

    options
  end
end
