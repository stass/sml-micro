# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require "minitest/autorun"
require_relative "hex_range"

# The check of a firmware's file: it takes the file that lies in the range, and
# refuses each other for the line that is wrong.
class TestHexRange < Minitest::Test
  RANGE = 0x1000...0x76000

  # A record's line, with its checksum.
  def line(type, address, *data)
    bytes = [data.size, address >> 8, address & 0xff, type, *data]
    ":#{(bytes << (-bytes.sum & 0xff)).pack('C*').unpack1('H*').upcase}\n"
  end

  def finish = line(1, 0)
  def refusal(text) = assert_raises(HexRange::Refused) { HexRange.written(text, RANGE) }.message

  def test_a_file_in_the_range
    text = line(0, 0x1000, 1, 2, 3, 4) + line(4, 0, 0, 7) + line(5, 0, 0, 0, 0x10, 1) + line(0, 0x5ffe, 1, 2) + finish
    assert_equal [0x1000, 0x75fff], HexRange.written(text, RANGE)
  end

  def test_a_byte_outside_the_range
    assert_equal "line 1 writes 0xfff, outside the range", refusal(line(0, 0xfff, 1, 2) + finish)
    assert_equal "line 2 writes 0x76000, outside the range", refusal(line(4, 0, 0, 7) + line(0, 0x5fff, 1, 2) + finish)
    assert_equal "line 2 writes 0x10001014, outside the range", refusal(line(4, 0, 0x10, 0) + line(0, 0x1014, 0, 0, 0, 0) + finish)
    assert_equal "line 2 writes 0xe0000, outside the range", refusal(line(2, 0, 0xe0, 0) + line(0, 0, 1) + finish)
  end

  def test_a_file_that_is_not_whole
    assert_equal "the file has no end", refusal(line(0, 0x1000, 1))
    assert_equal "the file writes nothing", refusal(finish)
    assert_equal "line 2 follows the end", refusal(finish + line(0, 0x1000, 1))
  end

  def test_a_record_that_is_none
    assert_equal "line 1 is no record", refusal("hello\n")
    assert_equal "line 1 states another length than it has", refusal(":0210000001ED\n")
    assert_equal "line 1 has a wrong checksum", refusal(line(0, 0x1000, 1).sub(/..\n/, "00\n"))
    assert_equal "line 1 is of no known type", refusal(line(9, 0))
    assert_equal "line 1 holds no data", refusal(line(0, 0x1000))
    assert_equal "line 2 runs past its base's 64 KB", refusal(line(4, 0, 0, 1) + line(0, 0xffff, 1, 2) + finish)
    assert_equal "line 1 has no base of two bytes", refusal(line(4, 0, 1))
  end
end
