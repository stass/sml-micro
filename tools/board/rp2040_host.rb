# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative "tool_run"

# What the RP2040's runner reads on the host (macOS): picotool's version, the
# USB devices ioreg lists, the console the firmware's device gave, and the
# record a test firmware left in SRAM, as picotool saved it. All of it is
# untrusted text or bytes about a device: a reader takes only what has its
# exact form and returns nil rather than guess, and nothing here displays any.
module Rp2040Host
  FLOOR = [2, 3, 1].freeze # the oldest picotool whose behavior was read

  # The host's USB devices, one entry each with its own properties alone.
  LIST = %w[ioreg -r -c IOUSBHostDevice -d 1 -l -w0].freeze
  # The firmware's device by its product string, with everything under it.
  CONSOLE = ["ioreg", "-r", "-n", "SMLMicro test firmware", "-l", "-w0"].freeze

  VENDOR = 0x2E8A  # Raspberry Pi's, of the boot ROM and of pico-sdk's console
  BOOTSEL = 0x0003 # the RP2040's boot ROM
  RUNNING = 0x000A # pico-sdk's console on an RP2040, which the firmware uses

  # session: what the host names one attachment by, another after each
  # re-enumeration.
  Device = Data.define(:product, :session) do
    def bootsel? = product == BOOTSEL
    def running? = product == RUNNING
  end

  WITNESS = 0x2004_0000 # the record's address
  FIELDS = %i[magic starts reason progress progress_us bootsel_magic bootsel_reason value early_left detail].freeze
  WITNESS_BYTES = 4 * FIELDS.size
  MAGIC = 0x534D_5701
  BOOTSEL_MAGIC = 0x534D_5742

  # The record: how many starts of the firmware reached its third phase,
  # its last progress mark, the reset reason the watchdog rule read when it
  # sent the board to BOOTSEL (nil when it did not), and the firmware's value.
  Witness = Data.define(:starts, :progress, :sent_for, :value)

  module_function

  def version_fits?(output)
    found = ToolRun.lines(output).first&.match(/\Apicotool v(\d{1,4})\.(\d{1,4})\.(\d{1,4})(?: |\z)/n)
    !found.nil? && (found.captures.map(&:to_i) <=> FLOOR) >= 0
  end

  # Every device of Raspberry Pi's vendor identifier, which takes in each one
  # that picotool could select; nil when the list is not whole or not settled:
  # a device in it does not have each of its four numbers once, as one that is
  # being enumerated has none yet, or two hang from one port, as the attachment
  # that ended and the new one do for a moment.
  def devices(outcome)
    return nil if !outcome.ok? || outcome.truncated

    entries = outcome.output.b.split(/^\+-o /n)
    return nil unless entries.shift.to_s.empty?

    found = entries.map { |text| %w[idVendor idProduct sessionID locationID].map { number(text, _1) } }
    return nil if found.any? { _1.include?(nil) } || found.map(&:last).uniq.size < found.size

    found.select { |vendor,| vendor == VENDOR }.map { |_, product, session, _| Device.new(product:, session:) }
  end

  # The one value of a device's numeric property, or nil.
  def number(text, name)
    values = text.scan(/^ *"#{name}" = (0|[1-9]\d{0,19})$/n)
    values.size == 1 ? values.first.first.to_i : nil
  end

  # The path of the one console under the firmware's one device, or nil.
  def console(outcome)
    return nil if !outcome.ok? || outcome.truncated

    text = outcome.output.b
    return nil unless text.scan(/^\+-o /n).size == 1
    return nil unless text.match?(/^ *"idVendor" = #{VENDOR}$/n) && text.match?(/^ *"idProduct" = #{RUNNING}$/n)

    paths = text.scan(%r{^[ |]*"IOCalloutDevice" = "(/dev/cu\.[A-Za-z0-9._-]{1,64})"$}n)
    paths.size == 1 ? paths.first.first : nil
  end

  # The record in the bytes picotool saved, or nil when it is not whole.
  def witness(bytes)
    return nil unless bytes&.bytesize == WITNESS_BYTES

    w = FIELDS.zip(bytes.unpack("V*")).to_h
    started = w[:magic] == MAGIC
    Witness.new(starts: started ? w[:starts] : 0, progress: started ? w[:progress] : 0,
                sent_for: w[:bootsel_magic] == BOOTSEL_MAGIC ? w[:bootsel_reason] : nil, value: w[:value])
  end
end
