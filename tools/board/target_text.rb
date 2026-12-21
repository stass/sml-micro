# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Text that came from a board: its console bytes, a line a board tool
# printed about the device. It reaches a terminal, a log or a report only
# through escaped, the one funnel for target output: printable ASCII other
# than the backslash passes, and every other byte, tab and newline included, is
# written as \xNN. So no control sequence, bidirectional override,
# invisible format character or invalid UTF-8 from a board reaches the
# sink, and a line of the sink holds exactly one line of the board's.
class TargetText
  # Bytes as they arrived; kept as a frozen binary copy.
  def initialize(bytes)
    @bytes = bytes.b.freeze
  end

  def escaped
    @bytes.each_byte.map do |b|
      b >= 0x20 && b <= 0x7e && b != 0x5c ? b.chr : format("\\x%02X", b)
    end.join
  end

  def to_s = escaped
  def inspect = "#<TargetText #{escaped}>"
  def ==(other) = other.is_a?(TargetText) && other.escaped == escaped
end
