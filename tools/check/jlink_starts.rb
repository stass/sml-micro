# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative "comment_references"

# SEGGER's J-Link software is started at one place.  It moves a board's
# reset line by itself, at every connect that fails, so the bound on how
# often a run may reset the chip holds only while every process is started
# with the option that makes it one connect attempt.  This check fails on
# any other start: on a name by which the software or its command file is
# given to a process, in any source but the starter's; on the configured
# path of the program put to any use but making the starter's object, which
# never gives it back; and on a starter that uses the path, or starts a
# process, at more than one line.
#
# Usage: ruby tools/check/jlink_starts.rb [ROOT]
# Prints each finding as FILE:LINE: TEXT and exits 1 when there is one.
module JLinkStarts
  STARTER = "tools/board/jlink.rb"
  # They hold the names to look for them, and start nothing.
  NAMING = %w[tools/check/jlink_starts.rb tools/check/test_jlink_starts.rb
              tools/board/alif_hp_host.rb tools/board/test_alif_hp.rb].freeze

  NAMES = /JLink(?:Exe|GDB|RTT|SWO|Remote|GUI|Config|Mem|Reg|STM|\.exe)|JFlash\w*Exe|-Command(?:File|erScript)|_get\(:@program/i
  CONFIGURED = /\[["':]jlink["']?\]|fetch\(["':]jlink/
  HANDED_OVER = /JLink\.at\(values\["jlink"\]\)/
  STARTS = /\btool\.call\b|ToolRun\.run\b|\b(?:spawn|popen\d?|system|exec|capture\d\w*|pipeline\w*)\b[ (]|`[^`]+`|%x|@program\b/
  # What the starter does with the path beside starting it: keeps it, and
  # looks beside it for the release.
  KEPT = /@program = program$|File\.dirname\(@program\)/

  def self.findings(rel, text)
    return [] if NAMING.include?(rel)
    return second_starts(rel, text) if rel == STARTER

    elsewhere = lines_with(rel, text, NAMES) +
                lines_with(rel, text.b.gsub(HANDED_OVER, ""), CONFIGURED)
    elsewhere.map { "#{_1} (the J-Link software is started by #{STARTER} alone)" }
  end

  def self.second_starts(rel, text)
    found = lines_with(rel, text.b.lines.map { _1.sub(/^\s*#.*/n, "").sub(KEPT, "") }.join, STARTS)
    return ["#{rel}:1: starts no process"] if found.empty?

    found.drop(1).map { "#{_1} (a second start)" }
  end

  def self.lines_with(rel, text, pattern)
    text.b.each_line.with_index(1).filter_map { |line, n| "#{rel}:#{n}: #{line.strip}" if line.match?(pattern) }
  end

  def self.run(root)
    all = CommentReferences.files(root).flat_map do |path|
      findings(path.delete_prefix("#{root}/"), File.binread(path))
    end
    all.each { puts _1 }
    all.empty?
  end
end

exit(JLinkStarts.run(ARGV.fetch(0, ".")) ? 0 : 1) if $PROGRAM_NAME == __FILE__
