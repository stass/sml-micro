# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative "run_format"
require_relative "target_text"

# A run's exchange with the board over its console, for every board's
# runner: the bytes split into lines, the boot lines shown, the opening
# that decides what is sent before the block, and the reading of the block.
class Conversation
  LINE_BYTES = RunFormat::CONSTANTS.fetch(:line_bytes)
  RUN_BYTES = RunFormat::CONSTANTS.fetch(:run_bytes)
  POLL = 0.2 # the longest one read of the console waits, in seconds

  # outcome: a result's name, or the reason there is none; status: the
  # firmware's, for a failed result; started: whether the start line was
  # sent, whole or not; unwritten: whether the console took a line only in
  # part or not at all; opened: the block's begin line as RunFormat::Line, or nil; shown:
  # the boot lines the board sent, and block: the lines read after the
  # start line, as TargetText; lost: whether the console went away or took no
  # line.
  Heard = Data.define(:outcome, :status, :started, :unwritten, :opened, :shown, :block, :lost) do
    def initialize(lost: false, **rest) = super
    def result? = RunFormat::RESULTS.each_value.any? { _1.name == outcome }
  end

  # The lines of console bytes, each at most line_bytes with its newline. A
  # longer line yields its first line_bytes marked long, and the rest of it
  # is dropped up to its newline.
  class Lines
    def initialize(line_bytes)
      @limit = line_bytes
      @pending = "".b
      @skipping = false
    end

    # The bytes of an unfinished line, which no newline has ended yet.
    def rest = @pending.dup

    def feed(bytes)
      bytes.b.each_line do |piece|
        if @skipping
          @skipping = !piece.end_with?("\n")
          next
        end
        @pending << piece
        if @pending.bytesize > @limit
          yield @pending.byteslice(0, @limit), true
          @skipping = !@pending.end_with?("\n")
          @pending = "".b
        elsif @pending.end_with?("\n")
          yield @pending, false
          @pending = "".b
        end
      end
    end
  end

  # The console before the start line: which lines to send, or the reason
  # the run ends without a start line. take is given each whole line and
  # returns the line to send or nil; reason is set once the opening has
  # failed. A board's opening gives step, which takes a line of the format,
  # moves @state and returns what to send; :started is the state in which
  # the start line has been sent.
  class Opening
    attr_reader :reason

    def initialize(state, run_bytes: RUN_BYTES)
      @state = state
      @run_bytes = run_bytes
      @bytes = 0
      @reason = nil
    end

    def started? = @state == :started
    def over? = started? || !@reason.nil?

    def take(text, long)
      return nil if over?

      @bytes += text.bytesize
      return fail_with(:line_too_long) if long
      return fail_with(:run_too_large) if @bytes > @run_bytes

      line = RunFormat.parse(text.delete_suffix("\n"))
      line && step(line)
    end

    private

    def fail_with(reason)
      @reason = reason
      nil
    end
  end

  # What the board showed: every boot line, as it arrived. hold bounds the
  # bytes they come from.
  class Showing
    attr_reader :lines

    def initialize = @lines = []

    def take(text, long)
      return if long

      line = RunFormat.parse(text.delete_suffix("\n"))
      @lines << TargetText.new(text.delete_suffix("\n")) if line && RunFormat::KINDS.fetch(line.kind).place == :boot
    end
  end

  # opening: a board's Opening, with timeout_reason, the reason when the
  # deadline passes before it is over. transcript: told every line heard
  # and sent.
  def initialize(opening:, build:, execution:, transcript:)
    @opening = opening
    @reader = RunFormat::Reader.new(build:, execution:)
    @transcript = transcript
    @showing = Showing.new
    @heard = Lines.new(LINE_BYTES)
    @before = Lines.new(LINE_BYTES)
    @after = Lines.new(LINE_BYTES)
    @opened = nil
    @unwritten = false
  end

  # Holds the exchange until the block gives a result, the console is lost
  # (a line that could not be written included) or seconds pass on clock. A run with no result keeps listening to the
  # deadline, so what the board does next is shown too.
  def hold(console, clock:, seconds:)
    ends = clock.call + seconds
    taken = 0
    lost = false
    while (left = ends - clock.call).positive? && taken <= 2 * RUN_BYTES
      bytes = console.read([left, POLL].min)
      break lost = true if bytes.nil?

      taken += bytes.bytesize
      hear(bytes) { |line| lost = !written?(console, line) }
      break if lost || @reader.reading&.result?
    end
    @transcript.console("< (unended)", @heard.rest) unless @heard.rest.empty?
    heard(lost:)
  end

  # What has been heard, also of an exchange that was cut short.
  def heard(lost: false)
    reading = @opening.started? ? @reader.finish : nil
    Heard.new(outcome: outcome(reading, lost), status: reading&.status, started: @opening.started?, unwritten: @unwritten,
              opened: @opened, shown: @showing.lines, block: @reader.lines, lost:)
  end

  private

  def written?(console, line)
    console.write(line)
    true
  rescue SystemCallError, IOError => e
    @transcript.say "the line was not written whole: #{e.message}"
    @unwritten = true
    false
  end

  def hear(bytes, &send_line)
    @heard.feed(bytes) do |text, long|
      @transcript.console(long ? "< (cut)" : "<", text)
      @showing.take(text, long)
    end
    @opening.started? ? hear_block(bytes) : hear_opening(bytes, &send_line)
  end

  def hear_block(bytes)
    @reader.feed(bytes) unless @reader.reading
    @after.feed(bytes) { |text, _| @opened ||= begin_line(text) }
  end

  def hear_opening(bytes)
    @before.feed(bytes) do |text, long|
      line = @opening.take(text, long) or next
      @transcript.console(">", line)
      yield line
    end
  end

  def begin_line(text)
    line = RunFormat.parse(text.delete_suffix("\n"))
    line if line&.kind == :begin
  end

  def outcome(reading, lost)
    return :console_lost if @unwritten
    return reading.outcome if reading

    @opening.reason || (lost ? :console_lost : @opening.timeout_reason)
  end
end
