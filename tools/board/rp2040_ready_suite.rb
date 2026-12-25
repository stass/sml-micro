#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The KB2040's cases of the ready-made firmware: what it says of each state of the
# app slot, what it does with a program there, and that the board always comes back.
#
#   ruby tools/board/rp2040_ready_suite.rb --config FILE --firmware DIR
#        --logs DIR --smlm PROGRAM --images DIR --files DIR --slot HEADER
#
# DIR of --firmware holds rp2040_ready*.elf, --images the programs that the build
# compiled for it (lamp, crowd, spin and fault, and blink_D77_none_main, which
# asks for a pin that no board has), --files the one file of the KB2040 that a
# person drags onto a board, and --slot names the generated header of the slot's
# format. A case puts bytes into the slot or loads that file through picotool, or
# has smlm put or remove a program; restarts the board, which stands for power
# coming on; reads one report from the console; and asks the board back into its
# loader. The first case and the last are of a board with an empty slot, which is
# how the suite leaves it. No case follows one that left a board that needs a hand.

require "digest"
require "optparse"
require_relative "app_slot"
require_relative "rp2040"

module Rp2040Ready
  # name; firmware: the one to load first, or nil for the one that is there; slot:
  # the slot's new bytes as [address, bytes] pairs, or nil to keep it; seconds: how
  # long the board runs after its report; mute: the console stays open and unread for
  # those seconds before the report that counts; alone: it comes back unasked;
  # file: the file that a person drags, to load in firmware's place;
  # smlm: arguments of an smlm command to run first, what it says and whether it succeeds; expect: a check
  # of the report's lines after the identity line and of the witness.
  Case = Data.define(:name, :firmware, :file, :slot, :seconds, :mute, :alone, :smlm, :expect) do
    def initialize(name:, expect:, firmware: nil, file: nil, slot: nil, seconds: 0, mute: false, alone: false, smlm: nil) = super
  end

  # One case on the board, by the runner's own steps: its lock, its count of the
  # devices before each command and its way back.
  class Run < Rp2040::Run
    REPORT_SECONDS = 15
    LINES = 200

    attr_reader :lines, :answered

    def initialize(kase:, **rest)
      super(unasked: kase.alone, **rest)
      @case = kase
      @lines = nil
    end

    private

    def on_board(_build)
      board = one_board
      unless board.bootsel?
        ask
        return ended(:needs_hand, "the firmware the board ran did not give it up") unless wait_for_bootsel(board, Rp2040::RETURN_SECONDS)
      end
      return come_back(one_board, "the board was not prepared") unless prepared?

      board = one_board
      @loaded_at = @clock.call
      return come_back(board, "the board was not restarted") unless command(:reboot, "reboot")

      @case.alone ? nil : converse_with(board)
      @asked_at = @clock.call
      come_back(board)
    end

    def prepared?
      return false unless clear_witness
      from = @case.file || (@elf if @case.firmware)
      return false if from && !command(:load, "load", "-v", from)

      (@case.slot || []).all? do |address, bytes|
        with_file(bytes) { |path| command(:load, "load", "-v", path, "-t", "bin", "-o", format("0x%x", address)) }
      end
    end

    def converse_with(board)
      path = console_path(board) or return @transcript.say("no console")
      console = @open_console.call(path, tool: method(:tool))
      if @case.mute
        @sleep.call(@case.seconds)
        console.close
        console = @open_console.call(path, tool: method(:tool))
      end
      @lines = read_report(console)
      @sleep.call(@case.seconds) unless @case.mute
    rescue SystemCallError, IOError, BoardRun::Refusal => e
      @transcript.say "the console failed: #{e.message}"
    ensure
      console&.close
    end

    # The lines of the first whole report, or what came until the time was up. A
    # report starts at an identity line, whatever stood before it.
    def read_report(console)
      ends = @clock.call + REPORT_SECONDS
      text = +""
      while @clock.call < ends && text.bytesize < LINES * 128
        text << (console.read(0.2) || break)
        report = text[/^smlmicro (?:(?!^smlmicro ).)*?^end\n/m]
        break if report
      end
      lines = (report || text).lines(chomp: true)
      lines.each { @transcript.say "board: #{TargetText.new(_1)}" }
      lines
    end

    def returned(way, failure)
      super.tap { @answered = @back_at - @asked_at if @asked_at }
    end

    # The record is read however the board came back.
    def ended(state, why)
      @record ||= read_witness if state == :bootsel && @back
      super
    end
  end

  # What smlm said and how it ended.
  Said = Data.define(:text, :status)

  module_function

  # The report must be exactly these lines after the identity line and before the
  # closing one.
  def says(*want)
    lambda do |lines, _|
      return "no whole report: #{lines.inspect}" unless lines && lines.last == "end" && lines.first.match?(IDENTITY)

      lines[1...-1] == want ? nil : "it says #{lines[1...-1].inspect}"
    end
  end

  IDENTITY = /\Asmlmicro 00000001 [0-9.]+ KB2040\z/

  def present(image) = "present #{Digest::SHA256.hexdigest(image)}"
  def both(*checks) = ->(lines, witness) { checks.filter_map { _1.call(lines, witness) }.first }

  # The changes of the pin that the watching firmware counted.
  def toggles(range)
    ->(_, witness) { range.cover?(witness&.value || -1) ? nil : "the pin changed #{witness&.value.inspect} times, not #{range}" }
  end

  # What the board leaves an app, which the watching firmware states as its progress.
  def room
    ->(_, witness) { (witness&.progress || 0) >= 128 * 1024 ? nil : "an app has only #{witness&.progress.inspect} bytes" }
  end

  def refuses_the_pin(image)
    lambda do |lines, _|
      return "no whole report: #{lines.inspect}" unless lines && lines.last == "end"

      names = lines.grep(/\Aname /).map { _1.delete_prefix("name ") }
      wrong = lines[1..3] != [present(image), "refused request_finds_no_entry", "need 00000000"] || !(%w[D7 7 A3 TX] - names).empty? ||
              lines.size != names.size + 5 || lines.any? { _1.include?("D77") }
      wrong ? "it says #{lines.inspect}" : nil
    end
  end

  LIVE = "process 00000000 00000000 live 00000000"
  # What a report says of a program whose one process has ended, by a fault or not.
  STOPPED = ["app stopped", "process 00000000 00000000 stopped 00000000"].freeze

  def faults(image)
    lambda do |lines, _|
      return "no whole report: #{lines.inspect}" unless lines && lines.last == "end"

      lines[1, 3] == [present(image), *STOPPED] && lines[4..]&.join("\n")&.match?(/\Afaulted divide_by_zero \h{8}\nend\z/) ? nil :
        "it says #{lines.inspect}"
    end
  end

  def cases(slot, images, file)
    lamp, spin, fault, crowd, unknown = %w[lamp spin fault crowd blink_D77_none_main].map { File.binread(File.join(images, "#{_1}.img")) }
    damaged = lamp.dup.tap { |bytes| bytes.setbyte(bytes.bytesize / 2, bytes.getbyte(bytes.bytesize / 2) ^ 1) }
    other = lamp.dup.tap { |bytes| bytes.setbyte(4, bytes.getbyte(4) + 1) }
    longest = lamp.ljust(slot.capacity, "\0")
    running = says(present(lamp), "app running", LIVE)
    empty = says("none")
    path = ->(name) { File.join(images, "#{name}.img") }
    # Programs that state no size: two that fault under the least heap, and one that is
    # refused its last color and faults if the color LED does not say when to try again.  Each runs to its end.
    ending = { "numbers" => "numbers in a shared heap", "words" => "words in a shared heap",
               "event" => "a color sent while the LED is busy" }.map do |name, does|
      Case.new(name: "smlm run, #{does}", smlm: [["run", path[name]], /^The program came to its end\. The board is ready\.$/, true],
               expect: says(present(File.binread(path[name])), *STOPPED, "returned"))
    end
    [
      Case.new(name: "no program", firmware: "ready", slot: slot.empty, expect: empty),
      Case.new(name: "bytes that are no header", slot: [[slot.header_address, "not a header".ljust(slot.unit, "\0").b]], expect: says("foreign")),
      Case.new(name: "a header past the capacity", slot: [[slot.header_address, slot.header(lamp, length: 0x7FFF_FFFF)]], expect: says("foreign")),
      Case.new(name: "one bit of the image changed", slot: slot.holding(damaged, header: slot.header(lamp)), expect: says(present(lamp), "damaged")),
      Case.new(name: "an image of another version", slot: slot.holding(other), expect: says(present(other), "refused image")),
      Case.new(name: "bytes that fill the slot, the digest theirs", slot: slot.holding(longest), expect: says(present(longest), "refused image")),
      Case.new(name: "a pin that the board lacks", slot: slot.holding(unknown), expect: refuses_the_pin(unknown)),
      Case.new(name: "a lamp", firmware: "ready_watched", slot: slot.holding(lamp), seconds: 5, expect: both(running, toggles(40..200), room)),
      Case.new(name: "the lamp, power on again", seconds: 5, expect: both(running, toggles(40..200))),
      # The lamp blinks on beside some 25 KiB of reports that nobody reads. The
      # Mac's driver takes them from the board all the same, so a console without
      # room is the host test's case and not this one's.
      Case.new(name: "a program that opened the console and does not read", slot: slot.holding(crowd), seconds: 12, mute: true,
               expect: toggles(100..200)),
      Case.new(name: "a program that spins", firmware: "ready", slot: slot.holding(spin), seconds: 10,
               expect: says(present(spin), "app running", LIVE)),
      Case.new(name: "a program that faults at every start", slot: slot.holding(fault), seconds: 10, expect: faults(fault)),
      Case.new(name: "a program that faults, power on again", expect: faults(fault)),
      Case.new(name: "the firmware itself faults", firmware: "ready_seed_fault", slot: slot.holding(lamp), alone: true,
               expect: ->(_, w) { w&.sent_for == 2 ? nil : "sent to the loader for #{w&.sent_for.inspect}, not by the fault" }),
      Case.new(name: "smlm run, a lamp", firmware: "ready_watched", slot: slot.empty, expect: empty),
      Case.new(name: "smlm run, the lamp, power on again", smlm: [["run", path["lamp"]], /^Running\. It starts by itself/, true], seconds: 5,
               expect: both(running, toggles(40..200))),
      Case.new(name: "the firmware's file, over the lamp", file:, expect: empty),
      Case.new(name: "smlm run, a lamp after the firmware's file", smlm: [["run", path["lamp"]], /^Running\. It starts by itself/, true], expect: running),
      Case.new(name: "smlm run, a pin that the board lacks", smlm: [["run", path["blink_D77_none_main"]], /refused the program: request_finds_no_entry, need 0\. It has: D0 /, false],
               expect: refuses_the_pin(unknown)),
      Case.new(name: "smlm run, a program that spins", smlm: [["run", path["spin"]], /^Running\./, true], expect: says(present(spin), "app running", LIVE)),
      Case.new(name: "smlm run, a program that faults", smlm: [["run", path["fault"]], /process 0 stopped: it divided by zero \(DivideByZero\), at code offset \d+\.\n/, false],
               expect: faults(fault)),
      *ending,
      Case.new(name: "smlm stop, power on again", smlm: [["stop"], /^Stopped\. The board has no program/, true], seconds: 2, expect: both(empty, toggles(0..0))),
      Case.new(name: "no program, the last", firmware: "ready", slot: slot.empty, expect: empty)
    ]
  end

  def run_smlm(program, kase)
    arguments, text, succeeds = kase.smlm
    said = ToolRun.run([program, *arguments], 120)
    puts "smlm #{arguments.map { File.basename(_1) }.join(' ')}:", TargetText.new(said.output).to_s
    return "smlm did not end in time" if said.timed_out
    return "smlm said otherwise" unless said.output.match?(text)

    said.ok? == succeeds ? nil : "smlm ended by another status"
  end

  def judge(kase, run, report)
    s = report.session
    return "the board is not in its loader: #{s.state}: #{s.why}" unless s.state == :bootsel
    return s.why if s.why
    return "back #{s.back}" unless s.back == (kase.alone ? :unasked : :asked)

    kase.expect.call(run.lines, s.witness)
  end

  def main(argv)
    options = {}
    OptionParser.new { |o| %i[config firmware logs smlm images files slot].each { |name| o.on("--#{name} VALUE") { options[name] = _1 } } }.parse!(argv)
    abort "rp2040_ready_suite.rb: give --config, --firmware, --logs, --smlm, --images, --files and --slot" unless options.size == 7

    file, *others = Dir.glob("smlmicro-*-kb2040.uf2", base: options[:files]).map { File.join(options[:files], _1) }
    abort "rp2040_ready_suite.rb: --files holds #{file ? 'several files' : 'no file'} of the KB2040" if file.nil? || others.any?

    config = Rp2040.config(BoardRun.config_text(options[:config]))
    all = cases(AppSlot.new(File.read(options[:slot])), options[:images], file)
    firmware = nil
    done = all.map do |kase|
      firmware = kase.file ? "ready" : kase.firmware || firmware
      run = Run.new(kase:, config:, elf: File.join(options[:firmware], "rp2040_#{firmware}.elf"), logs: options[:logs])
      wrong = run_smlm(options[:smlm], kase) if kase.smlm
      report = run.call
      wrong = [wrong, judge(kase, run, report)].compact.join("; ")
      puts format("== %s: %s%s", kase.name, wrong.empty? ? "as expected" : "WRONG: #{wrong}", run.answered && !kase.alone ? format(" (in its loader %.1f s after the request)", run.answered) : "")
      puts run.lines.map { "   #{TargetText.new(_1)}" } if run.lines
      puts "   #{Rp2040.witnessed(report.session.witness).first}" if firmware != "ready" && report.session.witness
      break [false] if report.session.state != :bootsel

      wrong.empty?
    end
    puts "#{done.count(true)} of #{all.size} cases as expected"
    done.size == all.size && done.all? ? 0 : 1
  end
end

exit Rp2040Ready.main(ARGV) if $PROGRAM_NAME == __FILE__
