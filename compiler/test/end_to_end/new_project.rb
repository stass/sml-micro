#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# new_project.rb BIN APP_RUNNER WORK
#
# smlm new, with the smlmc that lies beside smlm in BIN: what it makes is the
# program of examples/blink, which smlm run builds as it stands, and which
# APP_RUNNER runs: its pin must be set after each pause, on and off in turn; and what
# it refuses changes nothing.  The smlm of BIN is the one that finds no board on
# any computer.
#
# Run by `make check-end-to-end`.  Prints a line for each failure and exits 1 if
# there was any.

require "fileutils"
require "open3"

class NewProject
  EXAMPLE = File.expand_path("../../../examples/blink/blink", __dir__)
  REFUSED = 118
  NEXT = "Made blink/blink.sml, the program, and blink/blink.toml, which names the LED's pin.\n" \
         "To put it on your board: cd blink && smlm run\n"
  # What a newcomer gets wrong first, each a change of the program, whose message
  # the page for newcomers quotes.
  PAGE = File.expand_path("../../../docs/first-blink.md", __dir__)
  SLIPS = [["Pin.set", "Pin.Set"], ["Milliseconds 250", "Milliseconds 2.5"], ["250);", "250)"], ["blink led)", "blink led"]].freeze
  # What smlm run says after the build, on a computer without boards or while
  # another command has the board.
  NO_BOARD = /\A(Another command is using the board|No board found\. )/
  # The ticks from one change of the pin to the next, of a millisecond each, by the
  # runner's clock, which is read at each wake time: a pause of 250 is over at the
  # first tick past it, counted from the first one past its start.
  HALF_BLINK = 252
  CHANGES = 8

  attr_reader :failures

  def initialize(bin, app_runner, work)
    @smlm = File.join(bin, "smlm")
    @smlmc = File.join(bin, "smlmc")
    @app_runner = app_runner
    @work = work
    @failures = 0
    FileUtils.rm_rf(work)
    FileUtils.mkdir_p(work)
  end

  def makes
    out, err, status = smlm("new", "blink")
    check("what it says", [out, err, status.exitstatus] == [NEXT, "", 0], [out, err, status])
    check("what it makes", tree == %w[blink blink/blink.sml blink/blink.toml], tree)
    %w[sml toml].each do |ending|
      made = File.binread(File.join(@work, "blink", "blink.#{ending}"))
      check("blink.#{ending} is not the example's", made == File.binread("#{EXAMPLE}.#{ending}"))
    end
  end

  def builds
    out, err, = smlm("run", chdir: File.join(@work, "blink"))
    check("the build", out.match?(/\ABuilt blink, (\d,)?\d{3} bytes\.\n\z/), out)
    check("the page's size of the program", page.include?(out.strip), out)
    check("the run with no board", err.match?(NO_BOARD), err)
  end

  # The program does not end, so the runner is left once it has shown enough.
  def blinks
    image = File.join(@work, "blink.img")
    built = run(@smlmc, "build", "#{EXAMPLE}.toml", "#{EXAMPLE}.sml", image)
    return check("smlmc build", false, built) unless built.last.success?

    changes = IO.popen([@app_runner, image, "1000", "0"]) { |lines| changes_of(lines) }
    levels = changes.map(&:last)
    check("the levels", levels == Array.new(CHANGES) { |i| i.even? ? 1 : 0 }, levels)
    spaces = changes.map(&:first).each_cons(2).map { |before, after| after - before }
    check("the time between changes", spaces == [HALF_BLINK] * (CHANGES - 1), spaces)
  end

  def refuses
    FileUtils.mkdir(File.join(@work, "taken"))
    File.write(File.join(@work, "file"), "kept")
    before = tree
    %w[blink taken file].each { |name| refused(name, /\AThere is already something named #{name} here/) }
    ["", ".", "..", "/tmp/x", "a/b", "../x", "a b", "1st", "_x", "a.b", "a\nb", "a\e[1m", "a" * 65].each do |name|
      refused(name, /\A[ -~]* cannot be a project's name\. .*: smlm new blink\n\z/)
    end
    refused("-x", /\Ausage: /)
    refused(nil, /\Ausage: /)
    check("a refusal changed a file", tree == before && File.read(File.join(@work, "file")) == "kept", tree)
  end

  def takes_the_longest_name
    name = "a" * 64
    *, status = smlm("new", name)
    out, = smlm("run", chdir: File.join(@work, name))
    check("the longest name", status.success? && out.start_with?("Built #{name}, "), out)
  end

  def is_quoted
    SLIPS.each do |right, wrong|
      program = File.join(@work, "blink.sml")
      File.write(program, File.read("#{EXAMPLE}.sml").sub(right, wrong))
      _, err, = run(@smlmc, "build", "#{EXAMPLE}.toml", program, File.join(@work, "slip.img"))
      said = err.delete_prefix("smlmc build: ").sub(/\A.*(?=blink\.sml:)/, "").strip
      check("the page does not quote", said.start_with?("blink.sml:") && page.include?(said), err)
    end
  end

  # A file that cannot be written: nothing of the project is left.
  def cleans_up
    previous = trap("XFSZ", "IGNORE")
    _, err, status = Open3.capture3(@smlm, "new", "full", chdir: @work, rlimit_fsize: 0)
    check("a write that failed", err.start_with?("full could not be made: ") && status.exitstatus == REFUSED, err)
    check("a write that failed left something", !File.exist?(File.join(@work, "full")))
  ensure
    trap("XFSZ", previous)
  end

  private

  def page = File.read(PAGE).split.join(" ")

  # The time and the level of the first changes of the pin.
  def changes_of(lines)
    now = 0
    changes = []
    lines.each_line do |line|
      case line
      when /\Aclock (\d+)$/ then now = Integer($1)
      when /\A\d+ \d+ called \d+ \d+ (\d+)/ then changes << [now, Integer($1)]
      end
      break if changes.size == CHANGES
    end
    changes
  end

  def refused(name, words)
    out, err, status = smlm(*["new", name].compact)
    check("#{name.inspect} was not refused", out.empty? && err.match?(words) && status.exitstatus == REFUSED, [out, err])
  end

  def tree = Dir.glob("**/*", File::FNM_DOTMATCH, base: @work).reject { |path| File.basename(path) == "." }.sort

  def smlm(*argv, chdir: @work) = run(@smlm, *argv, chdir:)

  def run(*argv, chdir: @work)
    Open3.capture3({ "PATH" => File.join(@work, "none") }, *argv, chdir:, stdin_data: "")
  end

  def check(what, holds, shown = nil)
    return if holds

    @failures += 1
    puts "new_project: #{what}#{": #{shown.inspect}" if shown}"
  end
end

abort "usage: new_project.rb BIN APP_RUNNER WORK" unless ARGV.size == 3
cases = NewProject.new(*ARGV.map { |path| File.expand_path(path) })
cases.makes
cases.builds
cases.blinks
cases.refuses
cases.cleans_up
cases.is_quoted
cases.takes_the_longest_name
puts "new_project: #{cases.failures} failures" if cases.failures.positive?
exit(cases.failures.zero? ? 0 : 1)
