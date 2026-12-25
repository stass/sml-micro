#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# fault_lines.rb BIN WORK
#
# The line that smlm gives for a fault, with the smlmc and the smlm of BIN: each
# program here has a mark on the line that is to be named, and the optimizer has
# something to move, copy, merge or drop on the way to it.
#
# Run by `make check-end-to-end`.  Prints a line for each failure and exits 1 if
# there was any.

require "fileutils"
require "open3"

class FaultLines
  MARK = "(* here *)"
  # The exit status of smlm where a process ended by a fault.
  FAILED = 123

  # What keeps a program's result from being dropped as unused.
  USE = "fun use (self, n) = ignore (Process.sendAfter (self, Time.fromMilliseconds 1, Go n))"

  # Each program, by its name, with the words that follow its line.
  PROGRAMS = {
    # The figure comes from a message, so that no division is done by the build.
    "division" => [<<~SML, "it divided by zero (DivideByZero)."],
      datatype msg = Go of int
      #{USE}
      fun main ({}, self) =
        ( ignore (Process.sendAfter (self, Time.fromMilliseconds 1, Go 0))
        ; case Process.receive self of
            Go n =>
              use (self, (100 div n)) (* here *)
        )
    SML
    # A helper copied into both of its callers: the copy that stops names the
    # helper's line, not that of its call nor of the code beside it.
    "copied" => [<<~SML, "it divided by zero (DivideByZero)."],
      datatype msg = Go of int
      #{USE}
      fun share (total, parts) =
        let val whole = total + 1
        in
          whole div parts (* here *)
        end
      fun main ({}, self) =
        ( ignore (Process.sendAfter (self, Time.fromMilliseconds 1, Go 0))
        ; case Process.receive self of
            Go n =>
              let val a = share (40, n + 1)
                  val b = share (50, n)
              in use (self, (a + b)) end
        )
    SML
    # Two functions of one shape stand in two places, and the second stops.
    "twins" => [<<~SML, "it divided by zero (DivideByZero)."],
      datatype msg = Go of int
      #{USE}
      fun first (0, x, y) = x div y
        | first (n, x, y) = 1 + first (n - 1, x, y)
      fun second (0, x, y) = x div y (* here *)
        | second (n, x, y) = 1 + second (n - 1, x, y)
      fun main ({}, self) =
        ( ignore (Process.sendAfter (self, Time.fromMilliseconds 1, Go 0))
        ; case Process.receive self of
            Go n => use (self, (first (3, 9, n + 1) + second (3, 9, n)))
        )
    SML
    # What two branches share, and a value computed on one line and used on others.
    "forwarded" => [<<~SML, "a number left the range of its type (Overflow)."],
      datatype msg = Go of int
      #{USE}
      fun main ({}, self) =
        ( ignore (Process.sendAfter (self, Time.fromMilliseconds 1, Go 2147483647))
        ; case Process.receive self of
            Go n =>
              let
                val small = n div 2
                val large =
                  n + small (* here *)
                val again = n - small
              in
                if small > 7 then use (self, (large + again))
                else use (self, (large - again))
              end
        )
    SML
    # The library stops: the line is that of the program's call of it.
    "library" => [<<~SML, %r{\Ait went past the end of something \(Bounds\), in \w+, basis/list\.sml:\d+, reached from \w+\.\z}],
      datatype msg = Go of int
      #{USE}
      fun pick (items, n) =
        List.nth (items, n) (* here *)
      fun main ({}, self) =
        ( ignore (Process.sendAfter (self, Time.fromMilliseconds 1, Go 7))
        ; case Process.receive self of
            Go n => use (self, (pick ([1, 2, 3], n)))
        )
    SML
    # The library's function has a frame of its own, being called from two of the
    # program's, and the second stops in it.
    "below" => [<<~SML, %r{\Ait went past the end of something \(Bounds\), in nth, basis/list\.sml:\d+, reached from \w+\.\z}],
      datatype msg = Go of int
      #{USE}
      fun first (0, _) = 0
        | first (n, items) = List.nth (items, n) + first (n - 1, items)
      fun second (0, _) = 1
        | second (n, items) =
            List.nth (items, n + 1) * (* here *)
            second (n - 1, items)
      fun main ({}, self) =
        ( ignore (Process.sendAfter (self, Time.fromMilliseconds 1, Go 2))
        ; case Process.receive self of
            Go n => use (self, first (n, [1, 2, 3]) + second (n, [1, 2, 3]))
        )
    SML
    # Two calls of one function of the library stand side by side: the line is that
    # of the one made.
    "branches" => [<<~SML, %r{\Ait went past the end of something \(Bounds\), in nth, basis/list\.sml:\d+, reached from \w+\.\z}],
      datatype msg = Go of int
      #{USE}
      fun main ({}, self) =
        ( ignore (Process.sendAfter (self, Time.fromMilliseconds 1, Go 7))
        ; case Process.receive self of
            Go n =>
              use (self,
                if n > 9 then List.nth ([n], n)
                else List.nth ([n, 2], n)) (* here *)
        )
    SML
    # Two functions that differ in nothing but the line of their call: they are not
    # merged, or the line would be that of the one kept.
    "siblings" => [<<~SML, %r{\Ait went past the end of something \(Bounds\), in hd, basis/list\.sml:\d+, reached from right\.\z}],
      datatype msg = Go of int
      datatype chosen = Chosen of int list -> int
      #{USE}
      fun left (items : int list) =
        hd items
      fun right (items : int list) =
        hd items (* here *)
      fun pick 0 = Chosen left
        | pick _ = Chosen right
      fun main ({}, self) =
        ( ignore (Process.sendAfter (self, Time.fromMilliseconds 1, Go 7))
        ; case Process.receive self of
            Go n =>
              let val Chosen f = pick (n - 7)
                  val Chosen g = pick (n + 1)
              in use (self, f [1, 2, 3] + g (List.take ([1, 2, 3], n - 7))) end
        )
    SML
    # The program's function stops, called by the library's.
    "given" => [<<~SML, "it divided by zero (DivideByZero)."],
      datatype msg = Go of int
      #{USE}
      fun main ({}, self) =
        ( ignore (Process.sendAfter (self, Time.fromMilliseconds 1, Go 0))
        ; case Process.receive self of
            Go n =>
              let val shares = List.map
                    (fn x => 60 div (x + n)) (* here *)
                    [3, 2, 1, 0]
              in use (self, (List.length shares)) end
        )
    SML
    "stack" => [<<~SML, "it ran out of stack (StackLimit)."],
      datatype msg = Go of int
      #{USE}
      fun depth (0, _) = 0
        | depth (n, k) =
            k + depth (n - 1, k) (* here *)
      fun main ({}, self) =
        ( ignore (Process.sendAfter (self, Time.fromMilliseconds 1, Go 1000000))
        ; case Process.receive self of
            Go n => use (self, (depth (n, 0)))
        )
    SML
    "heap" => [<<~SML, "it ran out of heap (HeapLimit)."],
      datatype msg = Go of int
      #{USE}
      fun keep (0, items) = List.length items
        | keep (n, items) =
            keep (n - 1, n :: items) (* here *)
      fun main ({}, self) =
        ( ignore (Process.sendAfter (self, Time.fromMilliseconds 1, Go 1000000))
        ; case Process.receive self of
            Go n => use (self, (keep (n, [])))
        )
    SML
  }.freeze

  attr_reader :failures

  def initialize(bin, work)
    @bin = bin
    @work = work
    @failures = 0
    FileUtils.rm_rf(work)
    FileUtils.mkdir_p(work)
  end

  def program(name, text, words)
    line = text.lines.index { _1.include?(MARK) } + 1
    error = stopped(name, text, "--debug")
    said = error.lines.first.to_s.chomp
    start = "#{name}.sml:#{line}: the process 0 stopped: "
    ends = said.delete_prefix(start)
    check("the line of #{name}", said.start_with?(start) && words === ends, error)
  end

  # An image without lines gives the place in the code, and says why.
  def without_lines
    name = "division"
    error = stopped(name, PROGRAMS.fetch(name).first)
    check("an image without lines", error.match?(
      /\Asmlm: .*: the process 0 stopped: it divided by zero \(DivideByZero\), at code offset \d+\.\nThe image was built without the lines of its source\. smlmc build --debug keeps them\.\n\z/
    ), error)
  end

  private

  # What smlm says on standard error of the program, which is to end by a fault.
  def stopped(name, text, *options)
    File.write(File.join(@work, "#{name}.sml"), text)
    File.write(File.join(@work, "empty.toml"), "")
    _, error, status = Open3.capture3(File.join(@bin, "smlmc"), "build", *options, "empty.toml",
                                      "#{name}.sml", "#{name}.img", chdir: @work)
    return "not built: #{error}" unless status.success?

    _, error, status = Open3.capture3(File.join(@bin, "smlm"), "#{name}.img", chdir: @work)
    status.exitstatus == FAILED ? error : "ended otherwise: #{status.exitstatus} #{error}"
  end

  def check(what, passed, said)
    return if passed

    @failures += 1
    puts "fault_lines: #{what}: #{said}"
  end
end

if $PROGRAM_NAME == __FILE__
  abort "usage: fault_lines.rb BIN WORK" unless ARGV.length == 2
  lines = FaultLines.new(File.expand_path(ARGV[0]), File.expand_path(ARGV[1]))
  FaultLines::PROGRAMS.each { |name, (text, words)| lines.program(name, text, words) }
  lines.without_lines
  puts "fault_lines: #{FaultLines::PROGRAMS.length} programs" if lines.failures.zero?
  exit(lines.failures.zero? ? 0 : 1)
end
