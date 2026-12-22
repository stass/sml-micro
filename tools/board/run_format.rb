# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The console lines of a board run, as the board runners write and read
# them: the line kinds, their fields and forms, the checksums, the bounds
# and the reading, all taken from spec/run's checked model when this file
# loads, so the runner and the port's C (whose header tools/gen/gen.rb
# renders from the same model) cannot disagree on a tag, a width or a
# bound.
#
#   RunFormat.parse(text)       a line, without its newline, or nil
#   RunFormat.line(kind, ...)   a line of the runner's or the firmware's
#   RunFormat.block(...)        a whole block, its checksum computed
#   RunFormat::Reader           the reading of the bytes after a start line
#
# Everything a board sends is untrusted input. The reader holds at most
# one line of line_bytes, counts the bytes of the block and of the run
# against their bounds, decides at the first reason there is no result,
# and reads nothing after it. The lines it took are TargetText, which
# reach a sink only escaped.

$LOAD_PATH.unshift(File.expand_path("../strata/lib", __dir__))
require "strata"
require "zlib"
require_relative "target_text"

module RunFormat
  SPEC = File.expand_path("../../spec/run/run.dl", __dir__)
  MODEL = Strata.program(files: [SPEC]).database.check!

  CONSTANTS = MODEL.rows(:constant).to_h { [_1.name, _1.value] }.freeze

  Field = Data.define(:name, :form)
  # checksum: what the line's checksum covers (:line, :block), or nil.
  Kind = Data.define(:name, :tag, :from, :place, :fields, :checksum)

  KINDS = MODEL.rows(:line_kind).to_h do |row|
    fields = MODEL.rows(:field, kind: row.name).sort_by(&:position)
                  .map { Field.new(name: _1.name, form: _1.form) }.freeze
    covers = MODEL.rows(:checksum, kind: row.name).first&.covers
    [row.name, Kind.new(name: row.name, tag: row.tag, from: row.from, place: row.place,
                        fields:, checksum: covers)]
  end.freeze
  TAGGED = KINDS.values.reject { _1.tag.empty? }.to_h { [_1.tag, _1] }.freeze
  UNTAGGED = KINDS.values.find { _1.tag.empty? }

  DIGITS = MODEL.rows(:form).to_h { [_1.name, _1.digits] }.freeze
  # By word: the result's name and whether its status is the firmware's.
  RESULTS = MODEL.rows(:result).to_h { [_1.word, _1] }.freeze
  REFUSALS = MODEL.rows(:refusal).to_h { [_1.word, _1.name] }.freeze
  RANKS = MODEL.rows(:reason).to_h { [_1.name, _1.rank] }.freeze
  LIMITS = MODEL.rows(:limit_name).map(&:name).freeze

  # Whether a value is of a form. A hex form is its exact count of
  # lower-case digits; a form this file does not know fails loudly here.
  FORMS = DIGITS.to_h do |form, digits|
    test = if digits.positive?
             ->(v) { v.match?(/\A[0-9a-f]{#{digits}}\z/) }
           else
             case form
             in :flag then ->(v) { v == "0" || v == "1" }
             in :result then ->(v) { RESULTS.key?(v) }
             in :refusal then ->(v) { REFUSALS.key?(v) }
             in :point then ->(v) { v.match?(/\A[a-z0-9_]{1,#{CONSTANTS.fetch(:point_chars)}}\z/) }
             in :text then ->(v) { v.match?(/\A[\x20-\x7e]+\z/n) }
             in :record then ->(v) { v.match?(/\A(?:[0-9a-f]{2})+\z/) }
             end
           end
    [form, test]
  end.freeze

  ZERO_STATUS = "0" * DIGITS.fetch(:word)

  # The load token a ready line carries from a firmware no load gave one.
  TOKEN_PLACEHOLDER = format("%0*x", DIGITS.fetch(:identifier), CONSTANTS.fetch(:token_placeholder))

  # A line of the format: its kind's name and its fields' values by name.
  Line = Data.define(:kind, :values)

  # A run's reading: a result's name (:passed, :failed, :faulted), with the
  # firmware's status for one whose status is its own, or the reason there
  # is no result.
  Reading = Data.define(:outcome, :status) do
    def result? = RESULTS.values.any? { _1.name == outcome }
  end

  module_function

  def checksum_hex(bytes) = format("%0#{DIGITS.fetch(:word)}x", Zlib.crc32(bytes))

  # The line in text, newline excluded, or nil when it is no line of the
  # format. Bytes outside printable ASCII make no line.
  def parse(text)
    text = text.b
    return nil unless text.match?(/\A[\x20-\x7e]*\z/n)
    return Line.new(kind: UNTAGGED.name, values: { UNTAGGED.fields.first.name => text }) if
      FORMS.fetch(UNTAGGED.fields.first.form).call(text)

    tag, space, rest = text.partition(" ")
    kind = TAGGED[tag]
    return nil if kind.nil? || space.empty?

    parts = rest.split(/ /, kind.fields.size)
    return nil unless parts.size == kind.fields.size

    values = kind.fields.zip(parts).to_h { |field, value| [field.name, value] }
    return nil unless kind.fields.all? { FORMS.fetch(_1.form).call(values.fetch(_1.name)) }
    return nil unless status_fits?(values)

    Line.new(kind: kind.name, values: values.freeze)
  end

  # A result whose status is not the firmware's own has status zero.
  def status_fits?(values)
    return true unless values.key?(:result) && values.key?(:status)

    RESULTS.fetch(values[:result]).status == 1 || values[:status] == ZERO_STATUS
  end

  # The bytes of a line of kind before its checksum's digits: the tag, each
  # field but the checksum after one space, and the space before the
  # checksum. values holds every field but the checksum.
  def head(kind, values)
    names = kind.fields.map(&:name) - [:checksum]
    unless values.keys.sort == names.sort
      raise ArgumentError, "a #{kind.name} line takes #{names.join(', ')}"
    end

    words = [*(kind.tag unless kind.tag.empty?), *names.map { values.fetch(_1) }]
    words.join(" ") + (kind.checksum ? " " : "")
  end

  # A line of kind (one whose checksum, if any, covers the line alone),
  # newline included. A value not of its form raises.
  def line(kind_name, **values)
    kind = KINDS.fetch(kind_name)
    raise ArgumentError, "a #{kind_name} line closes a block; see block" if kind.checksum == :block

    text = head(kind, values)
    text += checksum_hex(text) if kind.checksum == :line
    checked(text)
  end

  # A block: the begin line, the body's lines (each newline included) and
  # the end line, whose checksum covers every byte before its digits.
  def block(build:, execution:, reasons:, result:, body: [], status: ZERO_STATUS)
    data = line(:begin, build:, execution:, reasons:) + body.join
    closing = KINDS.values.find { _1.place == :closes }
    text = data + head(closing, { execution:, result:, status: })
    data + checked(text.byteslice(data.bytesize..) + checksum_hex(text))
  end

  def checked(text)
    raise ArgumentError, "#{text.inspect} is no line of the format" unless parse(text)

    "#{text}\n".b
  end

  # The reading of the bytes a board sends after the runner's start line,
  # given as they arrive. feed returns the reading once there is one, and
  # finish gives it when the bytes end (the deadline, or the console
  # closing). The first reason there is no result decides: lines are taken
  # in order, the reasons found at one line by their rank, and nothing
  # after the reading is read. limits lowers a bound for a test.
  class Reader
    attr_reader :reading

    def initialize(build:, execution:, limits: {})
      unknown = limits.keys - LIMITS
      raise ArgumentError, "no bound named #{unknown.join(', ')}" unless unknown.empty?

      @limit = LIMITS.to_h { [_1, limits.fetch(_1, CONSTANTS.fetch(_1))] }
      @build = build
      @execution = execution
      @pending = "".b
      @run_bytes = 0
      @block_bytes = nil
      @crc = nil
      @lines = []
      @reading = nil
    end

    # Every line taken, the last one partial when the run ended inside it.
    def lines = @lines.dup

    def feed(bytes)
      bytes = bytes.b
      at = 0
      while @reading.nil? && at < bytes.bytesize
        newline = bytes.index("\n", at)
        stop = newline ? newline + 1 : bytes.bytesize
        if @pending.bytesize + stop - at > @limit.fetch(:line_bytes)
          decide([:line_too_long])
        elsif newline
          text = @pending + bytes.byteslice(at...stop)
          @pending = "".b
          take(text)
        else
          @pending << bytes.byteslice(at...stop)
        end
        at = stop
      end
      @reading
    end

    def finish
      return @reading if @reading

      unless @pending.empty?
        @lines << TargetText.new(@pending)
        reasons = []
        reasons << :run_too_large if @run_bytes + @pending.bytesize > @limit.fetch(:run_bytes)
        if @block_bytes && @block_bytes + @pending.bytesize > @limit.fetch(:block_bytes)
          reasons << :block_too_large
        end
        decide(reasons)
      end
      @reading ||= Reading.new(outcome: @block_bytes ? :interrupted : :no_block, status: nil)
    end

    private

    # One whole line, newline included.
    def take(text)
      @lines << TargetText.new(text)
      @run_bytes += text.bytesize
      parsed = RunFormat.parse(text.delete_suffix("\n"))
      kind = parsed && KINDS.fetch(parsed.kind)
      reasons = []
      reasons << :run_too_large if @run_bytes > @limit.fetch(:run_bytes)
      reasons << :restart if kind&.name == :ready
      if @block_bytes
        inside(text, parsed, kind, reasons)
      else
        outside(text, parsed, kind, reasons)
      end
    end

    def outside(text, parsed, kind, reasons)
      reasons << :refused if kind&.name == :refused
      if kind&.place == :opens
        @block_bytes = 0
        @crc = Zlib.crc32("")
        count(text, reasons)
        reasons << :other_build if parsed.values.fetch(:build) != @build
        reasons << :other_execution if parsed.values.fetch(:execution) != @execution
      end
      decide(reasons)
    end

    def inside(text, parsed, kind, reasons)
      before = @crc
      count(text, reasons)
      if kind.nil?
        reasons << :malformed
      elsif kind.place == :closes
        close(text, parsed, before, reasons)
      elsif kind.place != :body && kind.name != :ready
        reasons << :out_of_place
      end
      decide(reasons)
    end

    # The end line: its checksum against the block's bytes before its digits
    # (before: the running checksum without this line), its execution, and
    # the result it gives when nothing else is wrong.
    def close(text, parsed, before, reasons)
      digits = parsed.values.fetch(:checksum).bytesize
      covered = Zlib.crc32(text.byteslice(0, text.bytesize - digits - 1), before)
      reasons << :checksum if format("%0#{digits}x", covered) != parsed.values.fetch(:checksum)
      reasons << :other_execution if parsed.values.fetch(:execution) != @execution
      return unless reasons.empty?

      result = RESULTS.fetch(parsed.values.fetch(:result))
      status = parsed.values.fetch(:status).to_i(16) if result.status == 1
      @reading = Reading.new(outcome: result.name, status:)
    end

    # A line of the block: its bytes against the block's bound and into the
    # running checksum.
    def count(text, reasons)
      @block_bytes += text.bytesize
      @crc = Zlib.crc32(text, @crc)
      reasons << :block_too_large if @block_bytes > @limit.fetch(:block_bytes)
    end

    def decide(reasons)
      return if reasons.empty?

      @reading = Reading.new(outcome: reasons.min_by { RANKS.fetch(_1) }, status: nil)
    end
  end
end
