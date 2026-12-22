# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# What a board runner reads from probe-rs's output: its version, whether
# a probe is attached, the words a read returned, and a verify's verdict.
# The output is untrusted text about the device: each reader looks only at
# the first LINES lines of at most LINE_BYTES, accepts a line only in its
# exact form, and returns nil (or :none) rather than guess. Nothing here
# displays the output; that goes through TargetText.
module ProbeRs
  LINES = 256
  LINE_BYTES = 512
  FLOOR = [0, 32, 0].freeze # the oldest release whose behavior was read

  module_function

  # The output's lines, newline and a trailing carriage return removed,
  # those past LINE_BYTES dropped whole.
  def lines(output)
    output.b.each_line.first(LINES)
          .map { _1.delete_suffix("\n").delete_suffix("\r") }
          .select { _1.bytesize <= LINE_BYTES }
  end

  # [major, minor, patch] from "probe-rs X.Y.Z ...", or nil.
  def version(output)
    found = lines(output).first&.match(/\Aprobe-rs (\d{1,4})\.(\d{1,4})\.(\d{1,4})(?: |\z)/n)
    found&.captures&.map(&:to_i)
  end

  def version_fits?(output)
    found = version(output)
    !found.nil? && (found <=> FLOOR) >= 0
  end

  # Whether probe-rs list names the probe with this selector
  # (VID:PID:serial) on a line of its own.
  def listed?(output, selector)
    lines(output).any? do |line|
      line.match(/\A\[\d{1,3}\]: .{1,64} -- ([0-9a-f]{4}:[0-9a-f]{4}:[0-9A-Za-z]{1,64})(?: |\z)/n)
        &.captures&.first == selector
    end
  end

  # The count words of a b32 read at address, as lower-case hex, from the
  # one line "aaaaaaaa: w0 w1 ..." that begins at it; nil unless exactly
  # one such line holds exactly count words.
  def words(output, address, count)
    head = format("%08x: ", address)
    found = lines(output).select { _1.start_with?(head) }
    return nil unless found.size == 1

    values = found.first.byteslice(head.bytesize..).split(" ", -1)
    return nil unless values.size == count && values.all? { _1.match?(/\A[0-9a-f]{8}\z/n) }

    values
  end

  # A verify's verdict from its text, never its exit status (probe-rs 0.32.0
  # exits 0 on a mismatch): :match on the line "Verification successful"
  # alone, :mismatch on a line that begins "Verification failed", :none
  # on anything else, both lines included.
  def verify_verdict(output)
    found = lines(output)
    success = found.include?("Verification successful")
    failure = found.any? { _1.start_with?("Verification failed") }
    return :none if success == failure

    success ? :match : :mismatch
  end
end
