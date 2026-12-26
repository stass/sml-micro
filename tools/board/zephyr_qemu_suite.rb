# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "fileutils"
require "securerandom"
require_relative "board_suite"
require_relative "conversation"
require_relative "zephyr_nrf54l15_suite"

# The Zephyr port's cases on QEMU's mps2-an386, a Cortex-M4 with its FPU: each
# firmware is started anew, given its start line over the serial port, and its
# result judged by the expectations of the board's suite. Functional results
# alone: time there is the count of instructions, one in 32 ns, near what the core
# does at 64 MHz, so that a run of the engine fits a tick of the kernel's as on a
# board. The cases are those whose firmware is built for the machine (--cases): a
# device that it lacks has none, nor has a timer's ticks, whose figures are times.
module ZephyrQemuSuite
  extend BoardSuite

  S = Nrf54l15Suite
  QEMU = %w[qemu-system-arm -machine mps2-an386 -cpu cortex-m4 -display none -monitor none
            -serial stdio -icount shift=5,align=off,sleep=off -kernel].freeze

  # For every case, since the host decides how fast the machine is.
  SECONDS = 60

  # The machine's own account: it always leaves, and nothing of it needs a hand.
  Session = Data.define(:state)

  # A ready line of the firmware's own build is answered by the start line.
  class Opening < Conversation::Opening
    def initialize(build:, execution:)
      super(:await_ready)
      @build = build
      @execution = execution
    end

    def timeout_reason = :no_ready

    private

    def step(line)
      return fail_with(:refused) if line.kind == :refused
      return nil unless line.kind == :ready && line.values[:build] == @build

      @state = :started
      RunFormat.line(:start, execution: @execution)
    end
  end

  # QEMU's serial port, as the conversation reads and writes a board's.
  class Machine
    def initialize(elf)
      @io = IO.popen([*QEMU, elf, { err: File::NULL }], "r+b")
      @io.sync = true
    end

    # What has arrived within the seconds, or nil once the machine has ended.
    def read(seconds)
      return "" unless @io.wait_readable(seconds)

      @io.read_nonblock(4096, exception: false).then { _1 == :wait_readable ? "" : _1 }
    end

    def write(bytes) = @io.write(bytes)

    def close
      Process.kill("KILL", @io.pid)
      @io.close
    rescue Errno::ESRCH
      @io.close
    end
  end

  module_function

  def run(elf, seconds, log)
    transcript = BoardRun::Transcript.new
    build = BoardRun.build_of(elf)
    execution = SecureRandom.hex(8)
    machine = Machine.new(elf)
    heard = Conversation.new(opening: Opening.new(build:, execution:), build:, execution:, transcript:)
                        .hold(machine, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, seconds:)
    BoardRun::Report.heard(heard, execution:, session: Session.new(state: :left))
  ensure
    machine&.close
    File.write(log, transcript.lines.map { "#{_1}\n" }.join)
  end

  def main(argv)
    options = {}
    OptionParser.new do |o|
      %i[firmware logs smlm cases].each { |name| o.on("--#{name} VALUE") { options[name] = _1 } }
    end.parse!(argv)
    abort "zephyr_qemu_suite.rb: give --firmware, --logs, --smlm and --cases" unless options.size == 4
    built = options.delete(:cases).split
    FileUtils.mkdir_p(options[:logs])
    cases = [S.plain_case("the Dongle's code with blink", "on_dongle_blink", outcome(:passed)),
             S.plain_case("the Dongle's code with a fade", "on_dongle_colors", outcome(:passed)),
             *ZephyrNrf54l15Suite::CASES].select { built.include?(_1.firmware) }
    without = built - cases.map(&:firmware)
    abort "zephyr_qemu_suite.rb: no case for #{without.join(', ')}" unless without.empty?
    passed = BoardSuite.instance_method(:run_cases).bind_call(self, cases, prefix: "zephyr_", **options) do |kase, elf|
      run(elf, SECONDS, File.join(options[:logs], "#{kase.firmware}.log"))
    end
    passed ? 0 : 1
  end
end

exit ZephyrQemuSuite.main(ARGV) if $PROGRAM_NAME == __FILE__
