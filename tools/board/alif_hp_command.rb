# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "digest"
require "tmpdir"
require_relative "board_locks"
require_relative "board_run"
require_relative "jlink"
require_relative "tool_run"

# What every command that touches the Alif DevKit goes through, whatever it
# does there: the host's board configuration and the qualification record it
# names, the refusals before the board is touched, the locks, the mark that
# a command has begun, one debugger process at a time in a directory of its
# own, and the logs.
#
# A command marks the probe's lock as begun before its first debugger
# process and clears the mark once its report is written and the debugger
# has exited, so the report after a command that was killed says so.
#
# The two cores' access ports identify alike: the HP is known by its port's
# address, which the setup file states, so no debugger is started but with
# the setup file the qualification record names by SHA-256.
module AlifHp
  Refusal = BoardRun::Refusal

  ITCM = (0x0000_0000...0x0004_0000).freeze
  SETUP_FILE = File.join(BoardRun::TREE, "runtime/ports/alif-hp/hp_setup.jlinkscript")
  SETUP_BYTES = 65_536
  CONSOLE_CHANNEL = 3   # the bridge's second channel, by its device's last digit
  NOT_STARTED = "the J-Link software could not be started"
  LIST_SECONDS = 20
  LIST_PROBES = %w[ioreg -r -n J-Link -d 1 -l -w0].freeze

  # probe: its serial number; bridge: the USB bridge, as the name macOS
  # gives its devices less the channel's digit; jlink: the JLink there, nil
  # when none; qualification: the record's path. The console is always the
  # bridge's second channel, so no configuration can name the first, which
  # is the Secure Enclave's. The probe comes first of the devices: its lock
  # file carries the mark of a begun command.
  Config = Data.define(:probe, :bridge, :jlink, :qualification) do
    def console = "/dev/cu.#{bridge}#{CONSOLE_CHANNEL}"
    def devices = ["probe-#{probe}", "bridge-#{bridge}"]
  end

  # What a command may go through, as seen attended: the J-Link release, the
  # probe's firmware and the setup file.
  Qualification = Data.define(:release, :firmware, :setup_sha256)
  FINDINGS = %w[failed-connect address check-before-write pulse].freeze

  # What a debugger process that connects is started and read by, as
  # checked: the setup file's bytes and the qualification.
  Checked = Data.define(:setup, :qualification)

  module_function

  # The configuration: the lines "probe SERIAL", "bridge usbmodemNAME",
  # "jlink /PATH" and "qualification /PATH".
  def config(text)
    path = %r{\A/[A-Za-z0-9._/-]{1,512}\z}n
    values = BoardRun.values(text, { "probe" => /\A[1-9][0-9]{0,11}\z/n, "bridge" => /\Ausbmodem[0-9A-Za-z]{1,32}\z/n,
                                     "jlink" => path, "qualification" => path }, what: "the board configuration")
    Config.new(probe: values["probe"], bridge: values["bridge"], jlink: JLink.at(values["jlink"]),
               qualification: values["qualification"])
  end

  # The qualification record's lines: release, probe-firmware and
  # setup-file, and each of the four findings, whose only value is "shown".
  def qualification(text)
    values = BoardRun.values(text, { "release" => /\AV\d{1,3}\.\d\d[a-z]?\z/n, "probe-firmware" => /\A[ -~]{1,80}\z/n,
                                     "setup-file" => /\A[0-9a-f]{64}\z/n, **FINDINGS.to_h { [_1, /\Ashown\z/n] } },
                             what: "the qualification record")
    Qualification.new(release: values["release"], firmware: values["probe-firmware"], setup_sha256: values["setup-file"])
  end

  # Whether the host's list of attached J-Link probes names this serial
  # number, which the list pads to twelve digits.
  def attached?(list, serial)
    line = format("\"USB Serial Number\" = \"%s\"", serial.rjust(12, "0"))
    list.b.each_line.any? { _1.strip == line }
  end

  def reading_text(reading)
    reading.clean? ? "clean, the debugger's output names no reset" : "the chip may have been reset"
  end

  # Why the board needs a hand after a debugger process that did not read
  # clean.
  def cause(reading)
    return "the cause is unknown" unless reading.unreachable?

    "the HP did not answer on the expected debug port: no boot entry may release it, " \
      "or the probe's cable or the board's power may be at fault"
  end

  PREDECESSOR = "an earlier command left no report, or did not see its debugger exit: the chip may have been reset by it, " \
                "or by the release of a reset line it left low"

  # One command on the board, with everything it touches handed in: tool
  # (ToolRun's run), locks (their directory) and setup_file. name: the
  # command's, for its logs. A command says what it does:
  #
  #   work(tool)            its steps with the locks held, giving its report;
  #   ended(why, running:)  its report when a condition or a failure ended
  #                         the steps, running when a tool did not exit;
  #   interrupted           its report when a signal did;
  #   with_log(report, path) the report with the debugger's log in it.
  class Command
    def initialize(config:, logs:, name:, tool: ToolRun.method(:run), locks: BoardLocks::DIR, setup_file: SETUP_FILE)
      @config = config
      @logs = logs
      @name = name
      @tool = tool
      @locks = locks
      @setup_file = setup_file
      @transcript = BoardRun::Transcript.new
      @debugger = []
      @predecessor = false
      @interrupt = nil
      @debugging = false
    end

    # Yields the report once, and returns it. A command that touched the
    # board yields it with the locks still held: the mark that it has begun
    # is cleared only once the report is written and every debugger process
    # has been seen to exit. An interrupted command reports as any other,
    # and then the interrupt is raised again.
    def call(&publish)
      BoardRun.logs_checked(@logs)
      BoardLocks.hold(@config.devices, dir: @locks) do |held|
        @mark = held.first
        @predecessor = BoardLocks.begun?(@mark)
        report = report_to(publish, board_session(held))
        BoardLocks.finish(@mark) unless @debugging
        raise @interrupt if @interrupt

        report
      end
    rescue Refusal => e
      report_to(publish, ended(e.message, running: false))
    end

    private

    # Writes the logs and hands on the report that names them.
    def report_to(publish, report)
      full = with_log(report, write_logs)
      publish.call(full)
      full
    end

    def board_session(held)
      work(->(argv, seconds, **options) { @tool.call(argv, seconds, inherit: held, **options) })
    rescue Refusal => e
      ended(e.message, running: false)
    rescue SignalException => e
      @interrupt = e
      interrupted
    rescue ToolRun::Unreaped => e
      @interrupt = e.cause if e.cause.is_a?(SignalException)
      ended("a tool did not exit: #{e.message}", running: true)
    rescue SystemCallError, IOError => e
      ended("the console, a file or a tool failed: #{e.message}", running: false)
    end

    # What must hold before a debugger is started.
    def check_host(tool)
      qualification = AlifHp.qualification(read(@config.qualification, "the qualification record", BoardRun::CONFIG_BYTES))
      check_debugger(qualification)
      setup = read(@setup_file, "the setup file", SETUP_BYTES)
      raise Refusal, "the setup file is not the one the qualification record names" unless
        Digest::SHA256.hexdigest(setup) == qualification.setup_sha256

      check_attached(tool)
      Checked.new(setup:, qualification:)
    end

    # At most one byte past the bound, which the file's reader or checksum
    # then refuses.
    def read(path, what, bound)
      raise Refusal, "#{what} #{path} is absent" unless File.file?(path)

      File.binread(path, bound + 1) || ""
    end

    def check_debugger(qualification)
      raise Refusal, "the J-Link software is missing" if @config.jlink.nil?

      release = @config.jlink.release
      return if release == qualification.release

      found = release || "of no release that could be read"
      raise Refusal, "the J-Link software is #{found}, not the qualified #{qualification.release}"
    end

    def check_attached(tool)
      list = tool.call(LIST_PROBES, LIST_SECONDS)
      raise Refusal, "the host's J-Link probes could not be listed" unless list.ok? && !list.truncated
      raise Refusal, "the probe #{@config.probe} is not attached" unless AlifHp.attached?(list.output, @config.probe)
      raise Refusal, "the bridge's console #{@config.console} is absent" unless File.exist?(@config.console)
    end

    # One debugger process in a directory of its own, marked as begun first,
    # and its outcome, logged. @debugging stays set when the process was not
    # seen to exit, and then its output is in no log.
    def debug(name)
      BoardLocks.begin(@mark)
      @transcript.say "starting the debugger for a #{name}, which may reset the chip"
      @debugger << "starting the debugger for a #{name}"
      @debugging = true
      outcome = Dir.mktmpdir("#{name}-", @logs) { |dir| yield(dir) }
      @debugging = false
      log_debugger(outcome)
      outcome
    end

    # The reading of a process that connected: a load's, or that of a check
    # of so many bytes.
    def reading_of(outcome, qualification, checked: nil)
      JLink::Reading.of(outcome, checked:, release: qualification.release, firmware: qualification.firmware, serial: @config.probe)
    end

    # The debugger's saved file against the bytes it must hold: :verified,
    # :failed, or :unknown when it is missing or of another size.
    def compare(path, image)
      saved = File.file?(path) ? File.binread(path, image.bytesize + 1) : nil
      return :unknown unless saved&.bytesize == image.bytesize

      saved == image ? :verified : :failed
    end

    # The debugger's output whole, up to what ToolRun keeps, a line of the
    # log for each line of it.
    def log_debugger(outcome)
      ending = if outcome.missing then "not started"
               elsif outcome.timed_out then "stopped at its deadline"
               else "exit #{outcome.status.inspect}"
               end
      @debugger.push("$ #{outcome.argv.join(' ')}", *outcome.output.each_line.map { "  #{TargetText.new(_1).escaped}" },
                     *("  (output past #{ToolRun::OUTPUT_BYTES} bytes dropped)" if outcome.truncated), "  #{ending}")
      @transcript.say "debugger: #{ending}"
    end

    # Writes both logs and returns the path of the debugger's, nil when no
    # debugger process ended.
    def write_logs
      stem = BoardRun.log_stem(@name)
      BoardRun.write_log(@logs, "#{stem}.log", @transcript.lines)
      BoardRun.write_log(@logs, "#{stem}.debugger.log", @debugger) unless @debugger.empty?
    end
  end
end
