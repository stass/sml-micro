#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# board_run.rb BIN WORK
#
# smlm run on projects, with the smlmc that lies beside smlm in BIN.  PATH leads
# to nothing but a picotool that says no version, so no board is ever reached: a
# project that builds ends there, once smlm has read the image and the places
# that smlmc wrote; one that does not build ends with smlmc's own words and exit
# status, and picotool is not started.
#
# Run by `make check-end-to-end`.  Prints a line for each failure and exits 1 if
# there was any.

require "fileutils"
require "open3"

class BoardRun
  PROGRAM = <<~SML
    datatype msg = Tick
    fun blink (self, led, lit) : unit =
      case Process.receive self of
        Tick => (Pin.set (led, lit); blink (self, led, not lit))
    fun main ({led : Pin.output}, self) =
      (ignore (Process.sendEvery (self, Time.fromSeconds 1, Tick)); blink (self, led, true))
  SML
  PROJECT = "[devices]\nled = \"D7\"\n"
  # What smlm says where the board is in use, or picotool gives no version.
  NO_BOARD = /\A(Another command is using the board|picotool is older than )/

  attr_reader :failures

  def initialize(bin, work)
    @smlm = File.join(bin, "smlm")
    @smlmc = File.join(bin, "smlmc")
    @work = work
    @asked = File.join(work, "asked")
    @failures = 0
    FileUtils.rm_rf(work)
    FileUtils.mkdir_p(File.join(work, "path"))
    picotool = File.join(work, "path", "picotool")
    File.write(picotool, "#!/bin/sh\n: > '#{@asked}'\nexit 1\n")
    File.chmod(0o700, picotool)
  end

  def builds
    out, err, status = smlm(project("blink", PROGRAM, PROJECT))
    check("a project's build", out.match?(/\ABuilt blink, (\d,)?\d{3} bytes\.\n\z/), out)
    check("a project with no board", err.match?(NO_BOARD) && status.exitstatus != 0, err)
    check("what the build leaves", Dir.children(File.join(@work, "blink")).sort == %w[blink.sml blink.toml])
  end

  def build_error(name, program, manifest, status)
    into = project(name, program, manifest)
    FileUtils.rm_f(@asked)
    expected = run(@smlmc, "build", "#{name}.toml", "#{name}.sml", File.join(@work, "image"), chdir: into)
    found = smlm(into)
    check("#{name}: smlmc's words", found[0, 2] == expected[0, 2] && !found[1].empty?, found[1])
    check("#{name}: smlmc's status", [found, expected].all? { |run| run[2].exitstatus == status })
    check("#{name}: picotool was started", !File.exist?(@asked))
  end

  private

  def project(name, program, manifest)
    into = File.join(@work, name)
    FileUtils.mkdir_p(into)
    File.write(File.join(into, "#{name}.sml"), program)
    File.write(File.join(into, "#{name}.toml"), manifest)
    into
  end

  def smlm(into) = run(@smlm, "run", chdir: into)

  def run(*argv, chdir:)
    Open3.capture3({ "PATH" => File.join(@work, "path") }, *argv, chdir:, stdin_data: "")
  end

  def check(what, holds, shown = nil)
    return if holds

    @failures += 1
    puts "board_run: #{what}#{": #{shown.inspect}" if shown}"
  end
end

abort "usage: board_run.rb BIN WORK" unless ARGV.size == 2
cases = BoardRun.new(*ARGV.map { |path| File.expand_path(path) })
cases.builds
cases.build_error("type", "fun main ({led : Pin.output}, _) = Pin.set (led, 1)\n", BoardRun::PROJECT, 1)
cases.build_error("device", BoardRun::PROGRAM, "[devices]\nlamp = \"D7\"\n", 1)
puts "board_run: #{cases.failures} failures" if cases.failures.positive?
exit(cases.failures.zero? ? 0 : 1)
