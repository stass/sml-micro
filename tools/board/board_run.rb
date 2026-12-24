# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "optparse"
require_relative "elf_image"
require_relative "target_text"
require_relative "tool_run"

# What every board's runner shares around its own steps: the refusal, the
# host's configuration files, the ELF and its build identifier, the logs
# outside the tree, the report's parts that are no board's own, and the
# command line.
module BoardRun
  TREE = File.expand_path("../..", __dir__)
  CONFIG_BYTES = 4096
  PRINTED_LINES = 200          # lines of each kind that a report's text shows
  DEFAULT_DEADLINE = 20        # seconds from the reset to the run's end
  DEADLINES = (1..3600).freeze

  # Why a run goes no further, for a condition its runner checks. Before the
  # board has been touched the run is refused; after, the runner says what
  # state it left.
  class Refusal < StandardError; end

  # outcome: a result's name, or the reason there is none; status: the
  # firmware's for a failed result; shown: the boot lines the board sent,
  # and block: the lines read after the start line, as TargetText; session:
  # the board's own account of the board session.
  Report = Data.define(:outcome, :status, :shown, :block, :session, :execution) do
    def self.not_run(session) = new(outcome: :not_run, status: nil, shown: [], block: [], execution: nil, session:)

    def self.heard(heard, execution:, session:, outcome: heard.outcome)
      new(outcome:, status: outcome == :failed ? heard.status : nil, shown: heard.shown,
          block: heard.block, execution: heard.started ? execution : nil, session:)
    end

    def passed? = outcome == :passed
  end

  # The record of one run that a person reads later: the runner's own words
  # and every console line, escaped whole, newline included, so a line of
  # the log is a line of the board's.
  class Transcript
    attr_reader :lines

    def initialize = @lines = []
    def say(text) = @lines << text
    def console(direction, bytes) = @lines << "#{direction} #{TargetText.new(bytes).escaped}"

    # A host tool's run: its command, its output's lines and how it ended.
    def tool(outcome)
      say "$ #{outcome.argv.join(' ')}"
      kept = ToolRun.lines(outcome.output)
      kept.each { say "  #{TargetText.new(_1).escaped}" }
      dropped = outcome.output.b.each_line.count - kept.size
      say "  (#{dropped} lines of output dropped: past #{ToolRun::LINES} lines or #{ToolRun::LINE_BYTES} bytes)" if dropped.positive?
      say "  (output past #{ToolRun::OUTPUT_BYTES} bytes dropped)" if outcome.truncated
      say "  #{outcome.ending}"
    end
  end

  module_function

  # The values of a file of lines "key value", each key of forms exactly
  # once, in any order, each value of its key's form. what: the file, as a
  # refusal names it.
  def values(text, forms, what:)
    raise Refusal, "#{what} is larger than #{CONFIG_BYTES} bytes" if text.bytesize > CONFIG_BYTES

    pairs = text.b.lines.map(&:strip).reject(&:empty?).map { _1.split(" ", 2) }
    pairs.each do |key, value|
      raise Refusal, "#{what} has a line #{TargetText.new(key).escaped} that is not one of #{forms.keys.join(', ')}" unless forms.key?(key)
      raise Refusal, "#{what}'s #{key} is not of its form" unless value&.match?(forms.fetch(key))
    end
    raise Refusal, "#{what} names each of #{forms.keys.join(', ')} once" unless pairs.map(&:first).sort == forms.keys.sort

    pairs.to_h
  end

  # At most one byte past the bound, so an oversized file is refused unread.
  def config_text(path) = File.binread(path, CONFIG_BYTES + 1) || ""

  def elf(path)
    raise Refusal, "the ELF #{path} is absent" unless File.file?(path)

    ElfImage.new(File.binread(path, ElfImage::BYTES + 1) || "")
  rescue ElfImage::Malformed => e
    raise Refusal, "the ELF #{path}: #{e.message}"
  end

  # The ELF's build identifier, from the file the firmware's build writes
  # beside it.
  def build_of(path)
    text = File.file?("#{path}.build") ? File.binread("#{path}.build", 64).to_s.chomp : ""
    raise Refusal, "#{path}.build does not hold the ELF's eight-digit build identifier" unless text.match?(/\A[0-9a-f]{8}\z/n)

    text
  end

  def outside_tree?(dir)
    !File.join(File.realpath(dir), "").start_with?(File.join(File.realpath(TREE), ""))
  end

  def logs_checked(dir)
    raise Refusal, "the log directory #{dir} does not exist" unless File.directory?(dir)
    raise Refusal, "the log directory #{dir} is inside the tree" unless outside_tree?(dir)
  end

  # A log name of its own for a run of this ELF.
  def log_stem(elf) = "#{File.basename(elf.to_s, '.elf')}-#{Time.now.utc.strftime('%Y%m%dT%H%M%S.%N')}"

  # Writes a log and returns its path; an existing file is never
  # overwritten. A log that cannot be written is warned of, and the report
  # stands.
  def write_log(dir, name, lines)
    return unless dir && File.directory?(dir) && outside_tree?(dir)

    path = File.join(dir, name)
    File.open(path, File::WRONLY | File::CREAT | File::EXCL) { |file| file.write(lines.map { "#{_1}\n" }.join) }
    path
  rescue SystemCallError, IOError => e
    warn "#{File.basename($PROGRAM_NAME)}: the log #{name} was not written: #{e.message}"
  end

  # By whether the run ended before it listened to the board.
  SILENCES = { true => " the console was not listened to", false => " nothing" }.freeze

  # The report's result and what the board showed, as lines of text. Board
  # text appears only escaped.
  def describe_run(report)
    result = case report.outcome
             when :passed, :faulted then report.outcome.to_s
             when :failed then format("failed, status %08x", report.status)
             when :not_run then "none: the run ended before a result could be read"
             else "none: #{report.outcome}"
             end
    out = ["result: #{result}"]
    out << "execution: #{report.execution}" if report.execution
    out << "board showed:#{SILENCES[report.outcome == :not_run] if report.shown.empty?}"
    out.concat(printed(report.shown))
    out.push("after the start line:", *printed(report.block)) unless report.block.empty?
    out
  end

  # The first of the lines, escaped, and how many it leaves out.
  def printed(lines)
    more = lines.size - PRINTED_LINES
    out = lines.first(PRINTED_LINES).map { "  #{_1.escaped}" }
    out << "  (#{more} more #{more == 1 ? "line" : "lines"} not shown)" if more.positive?
    out
  end

  # A runner's command line: config, elfs (each --elf, in order), logs and
  # deadline.
  def options(argv, program)
    options = { deadline: DEFAULT_DEADLINE, elfs: [] }
    OptionParser.new do |o|
      o.on("--config FILE") { options[:config] = _1 }
      o.on("--elf ELF") { options[:elfs] << _1 }
      o.on("--logs DIR") { options[:logs] = _1 }
      o.on("--deadline SECONDS") { options[:deadline] = Integer(_1, 10, exception: false) }
    end.parse!(argv)
    abort "#{program}: --deadline is whole seconds in #{DEADLINES}" unless DEADLINES.cover?(options[:deadline])
    missing = [*(:config unless options.key?(:config)), *(:elf if options[:elfs].empty?), *(:logs unless options.key?(:logs))]
    abort "#{program}: give --#{missing.join(', --')}" unless missing.empty?

    options
  end
end
