# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative "tool_run"

# SEGGER's J-Link software, as the Alif DevKit's commands use it: the one
# place that starts it, and the reading of what it printed about its
# connect. It is a closed program that moves the board's reset line by
# itself: when a connect fails it pulses the line and tries again. So every
# process is started with the option that ends it at its first failed
# command, which makes it one connect attempt, and with a command file
# fixed here; and after it has exited its output is read for whether the
# chip may have been reset.
#
# No other code is given the program's path to start, though an outcome's
# argument vector names it.
class JLink
  DEVICE = "AE302F80F55D5_HP"
  SPEED = "4000" # kHz

  # The names a load uses in its directory: the image it writes, the bytes
  # it reads back, and the setup file.
  IMAGE = "image.bin"
  READ_BACK = "readback.bin"
  SETUP = "setup.jlinkscript"

  # Halts the core, writes the image, saves the whole range as read back,
  # resets the core and lets it run. The core is halted from before the
  # write until the reset, and the reset keeps the memory, so the bytes
  # saved are the bytes the reset starts.
  LOAD = <<~COMMANDS
    connect
    halt
    loadbin #{IMAGE} 0x0
    savebin #{READ_BACK} 0x0 0x40000
    r
    go
    exit
  COMMANDS
  LOAD_SECONDS = 60

  # Halts the core, saves the given number of bytes from the base of its
  # memory and lets it run on. It writes nothing and asks for no reset.
  CHECK = <<~COMMANDS
    connect
    halt
    savebin #{READ_BACK} 0x0 0x%<bytes>x
    go
    exit
  COMMANDS
  CHECK_SECONDS = 60

  # Holds the board's reset line low and lets it go. Neither command needs a
  # target, so the process makes no connect.
  PULSE = <<~COMMANDS
    r0
    sleep 200
    r1
    sleep 500
    exit
  COMMANDS
  PULSE_SECONDS = 20

  # path: the program's, resolved once, so what is checked is what runs.
  # nil when there is no program there.
  def self.at(path)
    program = File.realpath(path)
    new(program) if File.file?(program) && File.executable?(program)
  rescue SystemCallError
    nil
  end
  private_class_method :new

  def initialize(program) = @program = program

  # The installed release ("V10.14", "V10.14a"), from the version in the
  # name of the one library beside the program, or nil. Nothing is started,
  # so no probe is touched.
  def release
    found = Dir.children(File.dirname(@program)).filter_map do |name|
      name.match(/\Alibjlinkarm\.(?:so\.)?(\d{1,3})\.(\d{1,3})\.(\d{1,2})(?:\.dylib)?\z/)
    end
    return nil unless found.size == 1

    major, minor, patch = found.first.captures.map(&:to_i)
    return nil if patch > 26

    format("V%d.%02d%s", major, minor, patch.zero? ? "" : (96 + patch).chr)
  end

  # Loads the image in dir through the probe with this serial number, under
  # the setup file there, by tool (ToolRun's run, or a caller's own over it),
  # and returns the process's ToolRun::Outcome.
  def load(serial:, dir:, tool:)
    connecting(tool, serial, "load.jlink", LOAD, dir, LOAD_SECONDS)
  end

  # Saves the first bytes of the core's memory in dir, under the setup file
  # there, and returns the process's ToolRun::Outcome.
  def check(serial:, dir:, tool:, bytes:)
    connecting(tool, serial, "check.jlink", format(CHECK, bytes:), dir, CHECK_SECONDS)
  end

  # Pulses the board's reset line once, which cold-boots the chip, and
  # returns the process's ToolRun::Outcome. The process is given no device
  # and no setup file.
  def pulse(serial:, dir:, tool:)
    start(tool, serial, [], "pulse.jlink", PULSE, File.realpath(dir), PULSE_SECONDS)
  end

  private

  # A process that connects to the core.
  def connecting(tool, serial, name, commands, dir, seconds)
    dir = File.realpath(dir)
    start(tool, serial, ["-device", DEVICE, "-if", "SWD", "-speed", SPEED, "-autoconnect", "1",
                         "-JLinkScriptFile", File.join(dir, SETUP)], name, commands, dir, seconds)
  end

  # The only start of the J-Link software. dir is absolute: the process runs
  # in it, so a relative path to a file there would name another place, and
  # a debugger that does not find the setup file may take whichever core
  # answers.
  def start(tool, serial, connect, name, commands, dir, seconds)
    raise ArgumentError, "the directory #{dir} is not absolute" unless File.absolute_path?(dir)

    file = File.join(dir, name)
    File.write(file, commands)
    tool.call([@program, "-USB", serial, *connect, "-ExitOnError", "1", "-NoGui", "1", "-CommandFile", file],
              seconds, chdir: dir)
  end

  # What a debugger process's output says of its connect, one of KINDS.
  # :clean, the process ran every command, exited with success and printed
  # the one form recorded for a connect that attached at its first attempt.
  # :unreachable, the output has the one form recorded for a connect that
  # failed with the debug port identified as the expected kind and nothing
  # attached. :unknown, anything else. After every reading but the clean one
  # the chip may have been reset.
  #
  # The output is untrusted text. A form is every line of it, in order, so
  # text no form expects makes it unknown; ToolRun bounds its size, and
  # MATCH_SECONDS the time a match may take.
  class Reading < Data.define(:kind)
    KINDS = %i[clean unreachable unknown].freeze

    # The reading of a process's ToolRun::Outcome, for the release, the
    # probe's firmware and the serial number its output must name. checked:
    # the number of bytes a check was to save, nil for a load.
    def self.of(outcome, checked: nil, **names)
      return UNKNOWN if outcome.status.nil? || outcome.timed_out || outcome.truncated

      clean = checked ? CLEAN_CHECK : CLEAN_LOAD
      form, reading = outcome.ok? ? [clean, CLEAN] : [FAILED_CONNECT, UNREACHABLE]
      Form.new(form, bytes: checked.to_s, hex_bytes: "0x#{checked.to_i.to_s(16)}", **names).match?(outcome.output) ? reading : UNKNOWN
    end

    def initialize(kind:)
      raise ArgumentError, "no reading #{kind.inspect}" unless KINDS.include?(kind)

      super
    end

    def clean? = kind == :clean
    def unreachable? = kind == :unreachable

    CLEAN = new(kind: :clean)
    UNREACHABLE = new(kind: :unreachable)
    UNKNOWN = new(kind: :unknown)
  end

  # A form of the output: text whose lines stand for themselves but for its
  # {names}. A name in PIECES stands for characters of a line, one in BLOCKS
  # alone on a line for the lines it describes, and the others for the
  # values given.
  class Form
    MATCH_SECONDS = 2
    PIECES = {
      time: /\d{1,6}(?:\.\d{1,3})?(?:us|ms|s)/, hex: /[0-9A-F]{8}/, text: /[ -~]{1,80}/,
      number: /[0-9.]{1,8}/, uptime: /\d{1,5}d \d\dh \d\dm \d\ds/
    }.freeze
    BLOCKS = {
      components: /(?:\[0\]\[\d{1,2}\]: [ -~]{1,120}\n){1,16}/,
      handshake: /(?:hp_setup: PPU-HP PTCR after 0x[0-9A-F]{8}\n)?/,
      registers: /(?:(?:(?:PC|XPSR|CFBP|R\d{1,2}|SP\(R13\)|FPS\d{1,2}|FPSCR|(?:MSP|PSP|MSPLIM|PSPLIM|CONTROL)(?:_N?S)?)[ ]{0,2}=
                     [ 0-9A-Za-z_,:=()]{1,110}|Security\ extension\ regs:)?\n){1,64}/x
    }.freeze

    def initialize(text, **values)
      lines = text.lines.map do |line|
        block = line.match(/\A\{(\w+)\}\n\z/)&.then { BLOCKS[_1[1].to_sym] }
        block ? block.to_s : line.split(/(\{\w+\})/).map { piece(_1, values) }.join
      end
      @regexp = Regexp.new("\\A#{lines.join}\\z", Regexp::NOENCODING, timeout: MATCH_SECONDS)
    end

    def match?(output)
      @regexp.match?(output.b)
    rescue Regexp::TimeoutError
      false
    end

    private

    def piece(text, values)
      name = text[/\A\{(\w+)\}\z/, 1]&.to_sym
      return Regexp.escape(text) if name.nil?

      PIECES.key?(name) ? PIECES.fetch(name).to_s : Regexp.escape(values.fetch(name))
    end
  end

  # The lines every process that connects prints up to the setup file's
  # first word, as recorded.
  OPENING = <<~FORM
    SEGGER J-Link Commander {release} (Compiled {text})
    DLL version {release}, compiled {text}

    J-Link Commander will now exit on Error

    J-Link Command File read successfully.
    Processing script file...
    J-Link>connect
    J-Link connection not established yet but required for command.
    Connecting to J-Link ...O.K.
    Firmware: {firmware}
    Hardware version: V{number}
    J-Link uptime (since boot): {uptime}
    S/N: {serial}
    License(s): {text}
    USB speed mode: {text}
    VTref={number}V
    Device "#{DEVICE}" selected.


    Connecting to target via SWD
  FORM

  # One attempt's start, up to what the HP's access port answered.
  ATTEMPT = <<~FORM
    ConfigTargetSettings() start
    ConfigTargetSettings() end - Took {time}
    InitTarget() start
    hp_setup: DPIDR 0x{hex}
    hp_setup: access port at 0x00200000
    hp_setup:   IDR 0x{hex}
    hp_setup:   BASE 0x{hex}
  FORM

  CORE_RESET = <<~FORM
    Reset type: NORMAL (https://kb.segger.com/J-Link_Reset_Strategies)
    Reset: ARMv8M core with Security Extension enabled detected. Switch to secure domain.
    Reset: Halt core after reset via DEMCR.VC_CORERESET.
    Reset: Reset device via AIRCR.SYSRESETREQ.
  FORM

  # A connect that attached at its first attempt, and the halt after it.
  HALTED = <<~FORM
    #{OPENING}#{ATTEMPT}hp_setup: identification passed
    InitTarget() end - Took {time}
    Found SW-DP with ID 0x{hex}
    DPIDR: 0x{hex}
    CoreSight SoC-600 or later (DPv3 detected)
    AP map detection skipped. User specified AP map and usage.
    AP[0]: Core found
    AP[0]: AHB-AP ROM base: 0xE00FF000
    CPUID register: 0x411FD220. Implementer code: 0x41 (ARM)
    Feature set: Mainline
    Cache: L1 I/D-cache present
    Found Cortex-M55 r1p0, Little endian.
    FPUnit: 8 code (BP) slots and 0 literal slots
    Security extension: implemented
    Secure debug: enabled
    PACBTI extension: not implemented
    CoreSight components:
    ROMTbl[0] @ E00FF000
    {components}
    I-Cache L1: 32 KB, 512 Sets, 32 Bytes/Line, 2-Way
    D-Cache L1: 32 KB, 256 Sets, 32 Bytes/Line, 4-Way
    SetupTarget() start
    hp_setup: PPU-HP PTCR before 0x{hex}
    {handshake}
    SetupTarget() end - Took {time}
    Memory zones:
      Zone: "Default" Description: Default access mode
    Cortex-M55 identified.
    J-Link>halt
    OK
    {registers}
  FORM

  FINISHED = <<~FORM
    J-Link>go
    Memory map 'after startup completion point' is active
    OK
    J-Link>exit

    Script processing completed.

  FORM

  CLEAN_LOAD = <<~FORM + FINISHED
    #{HALTED}J-Link>loadbin #{IMAGE} 0x0
    'loadbin': Performing implicit reset & halt of MCU.
    #{CORE_RESET}Downloading file [#{IMAGE}]...
    O.K.
    J-Link>savebin #{READ_BACK} 0x0 0x40000
    Opening binary file for writing... [#{READ_BACK}]
    Reading 262144 bytes from addr 0x00000000 into file...O.K.
    J-Link>r
    Reset delay: 0 ms
    #{CORE_RESET.chomp}
  FORM

  # Of a check, for the number of bytes it saves, in both of its spellings.
  CLEAN_CHECK = <<~FORM + FINISHED
    #{HALTED}J-Link>savebin #{READ_BACK} 0x0 {hex_bytes}
    Opening binary file for writing... [#{READ_BACK}]
    Reading {bytes} bytes from addr 0x00000000 into file...O.K.
  FORM

  REFUSED_ATTEMPT = <<~FORM
    #{ATTEMPT}hp_setup: refused: the HP access port does not answer as expected
    InitTarget() end - Took {time}
  FORM

  FAILED_CONNECT = <<~FORM
    #{OPENING}#{REFUSED_ATTEMPT}Connect failed. Resetting via Reset pin and trying again.
    #{REFUSED_ATTEMPT}
    ****** Error: J-Link script file function InitTarget() returned with error code -1

    Error occurred: Could not connect to the target device.
    For troubleshooting steps visit: https://kb.segger.com/J-Link_Troubleshooting

    Script processing completed.

  FORM
end
