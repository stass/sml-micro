# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The RP2040's stage 2 block: the first 256 bytes of flash, which the boot
# ROM copies into SRAM and runs only when their checksum holds.  The block
# is the stage 2's code, padded with zero bytes to 252, then a CRC-32 of
# those 252 bytes, little-endian.
#
# The boot ROM's CRC-32 is the one cataloged as CRC-32/MPEG-2: polynomial
# 0x04C11DB7, bits taken most significant first, neither the input nor the
# result reflected, initial value 0xFFFFFFFF and no final XOR.
#
#   ruby stage2.rb CODE BLOCK
#
# CODE is the stage 2's code as raw bytes, at most 252 of them; BLOCK is
# written with the 256-byte block.  A CODE too long to fit is refused on
# standard error with exit 1, and BLOCK is not written.
module Stage2
  class Error < StandardError; end

  BLOCK_BYTES = 256
  CRC_BYTES = 4
  CODE_BYTES = BLOCK_BYTES - CRC_BYTES

  CRC_POLYNOMIAL = 0x04C1_1DB7
  CRC_INITIAL = 0xFFFF_FFFF
  CRC_MASK = 0xFFFF_FFFF

  # The 256-byte block for code, a binary String of at most CODE_BYTES.
  def self.block(code)
    if code.bytesize > CODE_BYTES
      raise Error, "the stage 2 is #{code.bytesize} bytes; " \
                   "at most #{CODE_BYTES} fit before its checksum"
    end
    padded = code.b.ljust(CODE_BYTES, "\0")
    padded + [crc32(padded)].pack("V")
  end

  # The boot ROM's CRC-32 of a binary String.
  def self.crc32(bytes)
    bytes.each_byte.reduce(CRC_INITIAL) do |crc, byte|
      8.times.reduce(crc ^ (byte << 24)) { |value, _| shift(value) }
    end
  end

  # One bit of the division: the top bit leaves the register, and when it
  # was set the polynomial is subtracted (XORed) from what remains.
  def self.shift(value)
    shifted = (value << 1) & CRC_MASK
    value[31] == 1 ? shifted ^ CRC_POLYNOMIAL : shifted
  end
  private_class_method :shift

  def self.main(argv)
    code_path, block_path = argv
    abort "usage: ruby stage2.rb CODE BLOCK" unless argv.size == 2
    File.binwrite(block_path, block(File.binread(code_path)))
  rescue Error => e
    abort "stage2.rb: #{code_path}: #{e.message}"
  end
end

Stage2.main(ARGV) if $PROGRAM_NAME == __FILE__
