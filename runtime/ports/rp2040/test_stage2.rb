# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The stage 2 block's checksum against the boot ROM's convention, and the
# block this build made against pico-sdk's.
#
#   ruby test_stage2.rb BLOCK
#
# BLOCK is the block stage2.rb wrote for the stage 2 this build assembled.
# The fixture stage2_w25q080.hex is a block that pico-sdk's own tool padded
# (its header says where it came from).  The seeded fault: one flipped bit
# of the fixture's code makes the checksum differ from the one pico-sdk
# stored, so a checksum computed over the wrong bytes, or a wrong one, is
# caught.
# Taken before minitest/autorun reads ARGV as its own options.
BLOCK_PATH = ARGV.shift or abort "usage: ruby test_stage2.rb BLOCK"

require "minitest/autorun"
require_relative "stage2"

class TestStage2 < Minitest::Test
  FIXTURE = File.join(__dir__, "stage2_w25q080.hex")

  # The fixture's bytes: every whitespace-separated hex pair outside the
  # comments.
  def self.read_hex(path)
    File.readlines(path, chomp: true)
        .flat_map { |line| line.sub(/#.*/, "").split }
        .map { |pair| pair.match?(/\A\h\h\z/) ? pair.to_i(16) : raise("#{path}: #{pair.inspect} is not a byte in hex") }
        .pack("C*")
  end

  SDK_BLOCK = read_hex(FIXTURE).freeze

  def sdk_code = SDK_BLOCK.byteslice(0, Stage2::CODE_BYTES)
  def sdk_crc = SDK_BLOCK.byteslice(Stage2::CODE_BYTES, Stage2::CRC_BYTES)

  # The catalog's check value of CRC-32/MPEG-2, the CRC of "123456789":
  # an oracle independent of pico-sdk.
  def test_crc_matches_the_catalog
    assert_equal 0x0376_E6E7, Stage2.crc32("123456789")
  end

  def test_block_reproduces_the_sdk_block
    assert_equal Stage2::BLOCK_BYTES, SDK_BLOCK.bytesize
    assert_equal SDK_BLOCK, Stage2.block(sdk_code)
  end

  # Seeded fault: a flipped bit at each end of the code changes the CRC.
  def test_flipped_bit_changes_the_crc
    [0, Stage2::CODE_BYTES - 1].each do |offset|
      flipped = sdk_code.dup
      flipped.setbyte(offset, flipped.getbyte(offset) ^ 0x01)
      refute_equal sdk_crc, Stage2.block(flipped).byteslice(Stage2::CODE_BYTES, Stage2::CRC_BYTES),
                   "a bit flipped at #{offset} left the CRC unchanged"
    end
  end

  def test_code_is_padded_with_zeros
    block = Stage2.block("\x01\x02".b)
    assert_equal Stage2::BLOCK_BYTES, block.bytesize
    assert_equal "\x01\x02".b + ("\0" * (Stage2::CODE_BYTES - 2)), block.byteslice(0, Stage2::CODE_BYTES)
  end

  def test_code_too_long_is_refused
    error = assert_raises(Stage2::Error) { Stage2.block("\0" * (Stage2::CODE_BYTES + 1)) }
    assert_match(/253 bytes; at most 252 fit/, error.message)
  end

  # The block this build made, from pico-sdk 2.3.1's source assembled by
  # clang, is pico-sdk's block byte for byte.
  def test_built_block_is_the_sdk_block
    assert_equal SDK_BLOCK.unpack("C*"), File.binread(BLOCK_PATH).unpack("C*")
  end
end
