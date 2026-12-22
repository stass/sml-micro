# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "minitest/autorun"
require_relative "jlink_starts"

# Seeded faults: a start of the J-Link software planted in another source,
# and a second one in the starter, are each found; the tree's own starter
# is clean.
class TestJLinkStarts < Minitest::Test
  STARTER = File.binread(File.expand_path("../../#{JLinkStarts::STARTER}", __dir__))

  def found(rel, text) = JLinkStarts.findings(rel, text).map { _1[/\A[^:]+:\d+/] }

  def test_a_start_elsewhere_is_found
    assert_equal ["tools/board/x.rb:2"], found("tools/board/x.rb", "a = 1\nToolRun.run([\"JLinkExe\", \"-USB\", s], 5)\n")
    assert_equal ["Makefile:1"], found("Makefile", "\tJLinkGDBServerCLExe -device X\n")
    assert_equal ["bench/x.rb:1"], found("bench/x.rb", "run([path, \"-CommandFile\", file])\n")
  end

  def test_the_configured_path_only_makes_the_starters_object
    path = "tools/board/alif_hp.rb"
    assert_empty found(path, File.binread(File.expand_path("../../#{path}", __dir__)))
    assert_equal ["#{path}:1"], found(path, "ToolRun.run([values[\"jlink\"], \"-USB\", serial], 5)\n")
    assert_equal ["#{path}:1"], found(path, "jlink.instance_variable_get(:@program)\n")
  end

  def test_the_starter_starts_at_one_line
    assert_empty found(JLinkStarts::STARTER, STARTER)
    twice = "#{STARTER}def again(tool) = tool.call([@program], 5)\n"
    assert_equal ["#{JLinkStarts::STARTER}:#{twice.lines.size}"], found(JLinkStarts::STARTER, twice)
    aliased = "#{STARTER}def again(tool) = tool.([@program], 5)\n"
    assert_equal 1, found(JLinkStarts::STARTER, aliased).size
    spawned = "#{STARTER}Process.spawn(@program)\n"
    assert_equal 1, found(JLinkStarts::STARTER, spawned).size
    assert_equal 1, found(JLinkStarts::STARTER, "class JLink; end\n").size
  end

  def test_other_words_are_not_starts
    assert_empty found("tools/board/x.rb", "jlink.load(serial:, dir:, tool:) # the J-Link software\n")
  end
end
