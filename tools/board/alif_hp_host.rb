# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require_relative "fuzz_alif_hp"
require_relative "stand_in"

# What the host cases of the Alif DevKit's commands share: a directory of
# each case's own with an ELF, a qualification record and a program in the
# debugger's place, the configuration that names them, and the debugger as a
# case tells it to answer.
module AlifHpHost
  BUILD = "a36657bb"
  PROBE = "852002742"
  LOADED = AlifHpFuzz::LOADED
  CHECKED = AlifHpFuzz::CHECKED
  FAILED = AlifHpFuzz::FAILED
  TOKEN_PLACE = 0x48

  # The debugger as told: load is given the run's directory and returns
  # [status, output], :timeout or :unreaped, or is the output of a load that
  # saves the image it wrote; an array of them answers one load after the
  # other. pulse is the answer of the pulse's process. Every call is
  # recorded, with the directory's files as the process found them.
  class Tool
    attr_reader :debugger, :options, :files, :lost

    def initialize(list: [0, "      \"USB Serial Number\" = \"000#{PROBE}\"\n"], load: LOADED, pulse: [0, ""], &loaded)
      @list = list
      @loads = [*load]
      @pulse = pulse
      @loaded = loaded
      @debugger = []
      @options = []
      @files = []
      @lost = []
    end

    def call(argv, _seconds, **options)
      return outcome(argv, *@list) if argv.first == "ioreg"

      dir = options.fetch(:chdir)
      @debugger << argv
      @options << options
      paths = argv.each_cons(2).filter_map { |option, path| path if option.end_with?("File") }
      @lost.concat(paths.reject { File.file?(File.expand_path(_1, dir)) })
      @files << Dir.children(dir).to_h { [_1, File.binread(File.join(dir, _1))] }
      return answered(argv, @pulse) if pulse?(argv)

      image = @files.last[JLink::IMAGE]
      load = @loads.size > 1 ? @loads.shift : @loads.first
      answer = load.is_a?(String) ? saved(dir, image, load) : load.call(dir, image)
      @loaded&.call(format("%016x", image.byteslice(TOKEN_PLACE, 8).unpack1("Q<")))
      answered(argv, answer)
    end

    def pulse?(argv) = !argv.include?("-device")
    def loads = @debugger.reject { pulse?(_1) }
    def pulses = @debugger.select { pulse?(_1) }

    def answered(argv, answer)
      raise ToolRun::Unreaped, "the debugger: process 1 did not exit" if answer == :unreaped

      answer == :timeout ? outcome(argv, nil, "", timed_out: true) : outcome(argv, *answer)
    end

    def saved(dir, image, output)
      File.binwrite(File.join(dir, JLink::READ_BACK), image)
      [0, output]
    end

    def outcome(argv, status, output, timed_out: false)
      ToolRun::Outcome.new(argv:, status:, timed_out:, missing: false, output: output.b, truncated: false)
    end
  end

  def setup
    @dir = Dir.mktmpdir("alif-hp-test")
    @logs = File.join(@dir, "logs").tap { Dir.mkdir(_1) }
    @elf = File.join(@dir, "case.elf")
    write_elf
    File.write("#{@elf}.build", "#{BUILD}\n")
    @record = File.join(@dir, "qualification.txt")
    write_record
    @program = install("V10.14", "libjlinkarm.10.14.0.dylib")
    @clock = StandIn::Clock.new
  end

  def teardown = FileUtils.rm_rf(@dir)

  # An ELF of 64 bytes of code and a 16-byte data segment that runs in DTCM
  # and holds the token's field.
  def write_elf(code: 0, token: "\0" * 8)
    File.binwrite(@elf, StandIn.elf([[code, code, 0x40, 0x40], [0x2000_0000, 0x40, 0x10, 0x100]],
                                    contents: ["code" * 16, ("d" * 8) + token],
                                    symbols: [[AlifHp::TOKEN_FIELD, 0x2000_0008, 8]]))
  end

  def write_record(**changes)
    lines = AlifHpFuzz::RECORD.lines.to_h { _1.chomp.split(" ", 2) }
    lines["setup-file"] = Digest::SHA256.file(AlifHp::SETUP_FILE).hexdigest
    lines = lines.merge(changes.transform_keys { _1.to_s.tr("_", "-") }).compact
    File.write(@record, lines.map { "#{_1} #{_2}\n" }.join)
  end

  # A program in a directory of its own beside a library of this name.
  def install(name, library)
    dir = File.join(@dir, name).tap { FileUtils.mkdir_p(_1) }
    FileUtils.touch(File.join(dir, library))
    File.join(dir, "debugger").tap { |path| File.write(path, "#!/bin/sh\n", perm: 0o755) }
  end

  # A configuration whose console is a device every host has, and one whose
  # console is absent.
  class HostConfig < AlifHp::Config
    def console = "/dev/null"
  end

  class AbsentConfig < AlifHp::Config
    def console = "/dev/smlm-absent"
  end

  def config(kind = HostConfig, **changes)
    kind.new(probe: PROBE, bridge: "usbmodem220", jlink: JLink.at(@program), qualification: @record).with(**changes)
  end

  # What every debugger process that connects is started with.
  def assert_connecting(argv, commands)
    assert_equal File.realpath(@program), argv.first
    pairs = argv.drop(1).each_slice(2).to_h
    assert_equal({ "-USB" => PROBE, "-device" => "AE302F80F55D5_HP", "-if" => "SWD", "-ExitOnError" => "1" },
                 pairs.slice("-USB", "-device", "-if", "-ExitOnError"))
    assert_equal JLink::SETUP, File.basename(pairs.fetch("-JLinkScriptFile"))
    assert_equal commands, File.basename(pairs.fetch("-CommandFile"))
  end
end
