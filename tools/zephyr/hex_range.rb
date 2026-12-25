# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Whether a firmware's file in Intel's HEX form writes a range of flash and
# nothing else:
#
#   ruby hex_range.rb FIRST END FILE
#
# Every byte of data has an address from FIRST on and below END, each record is
# whole with its checksum, and the file ends with the record that ends it. It
# prints the first and the last address that the file writes; a file that breaks
# a rule is refused by the line that does.
module HexRange
  class Refused < StandardError; end

  FILE_BYTES = 16 * 1024 * 1024
  DATA = 0
  END_OF_FILE = 1
  SEGMENT = 2
  SEGMENT_START = 3
  LINEAR = 4
  LINEAR_START = 5

  module_function

  # The type, the address and the data of a record's line.
  def record(line)
    raise Refused, "is no record" unless line.match?(/\A:(?:\h\h){5,}\z/)

    bytes = [line[1..]].pack("H*").bytes
    raise Refused, "states another length than it has" unless bytes.size == bytes.first + 5
    raise Refused, "has a wrong checksum" unless (bytes.sum & 0xff).zero?

    [bytes[3], bytes[1] << 8 | bytes[2], bytes[4...-1]]
  end

  # The address that the records after this one count from.
  def base(type, data)
    raise Refused, "has no base of two bytes" unless data.size == 2

    (data[0] << 8 | data[1]) << (type == LINEAR ? 16 : 4)
  end

  # The first and the last address of a record's data, both within the range. The
  # form's address of two bytes wraps, so what a loader makes of a record that runs
  # past them is its own.
  def place(first, data, range)
    raise Refused, "holds no data" if data.empty?
    raise Refused, "runs past its base's 64 KB" if (first & 0xffff) + data.size > 0x10000

    ends = [first, first + data.size - 1]
    ends.each { raise Refused, format("writes 0x%x, outside the range", _1) unless range.cover?(_1) }
  end

  # The first and the last address that the text writes.
  def written(text, range)
    from = 0
    places = []
    ended = false
    text.each_line.with_index(1) do |line, number|
      raise Refused, "follows the end" if ended

      type, address, data = record(line.chomp)
      case type
      when DATA then places.concat(place(from + address, data, range))
      when END_OF_FILE then ended = true
      when SEGMENT, LINEAR then from = base(type, data)
      when SEGMENT_START, LINEAR_START then next
      else raise Refused, "is of no known type"
      end
    rescue Refused => e
      raise Refused, "line #{number} #{e.message}"
    end
    raise Refused, "the file has no end" unless ended
    raise Refused, "the file writes nothing" if places.empty?

    places.minmax
  end

  def main(argv)
    abort "usage: hex_range.rb FIRST END FILE" unless argv.size == 3
    text = File.binread(argv[2], FILE_BYTES + 1) || ""
    raise Refused, "the file is too large" if text.bytesize > FILE_BYTES

    puts format("%s writes 0x%x to 0x%x", File.basename(argv[2]), *written(text, Integer(argv[0])...Integer(argv[1])))
    0
  rescue Refused => e
    warn "hex_range: #{argv[2]}: #{e.message}"
    1
  end
end

exit HexRange.main(ARGV) if $PROGRAM_NAME == __FILE__
