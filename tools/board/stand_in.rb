# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative "run_format"

# What the runners' host cases put in place of a board: a clock that moves
# only when the console waits, a console with a firmware behind it, and an
# ELF of the segments and symbols a case names.
module StandIn
  class Clock
    attr_accessor :now

    def initialize = @now = 0.0
    def call = @now
  end

  # The board's side of the console: bytes queued at a time, a reply to
  # each runner line, and every line the runner wrote. reset and start_line
  # take the line's value and give the reply, or [seconds, reply] for one
  # that comes later.
  class Console
    attr_reader :written
    attr_writer :log

    def initialize(clock, start: "", reset: nil, start_line: nil)
      @clock = clock
      @queue = []
      @written = []
      @reset = reset
      @start_line = start_line
      later(0, start)
    end

    def later(delay, bytes) = (@queue << [@clock.now + delay, bytes.b] unless bytes.empty?)

    def read(seconds)
      due = @queue.find { _1[0] <= @clock.now }
      return @queue.delete(due)[1] if due

      @clock.now += seconds
      "".b
    end

    def write(bytes)
      @log&.push([:write])
      @written << bytes
      line = RunFormat.parse(bytes.delete_suffix("\n"))
      reply = case line&.kind
              when :reset then @reset&.call(line.values[:reset_value])
              when :start then @start_line&.call(line.values[:execution])
              end
      reply.is_a?(Array) ? later(*reply) : later(0, reply.to_s)
    end

    def close = nil
  end

  module_function

  # A 32-bit little-endian Arm ELF whose PT_LOAD segments are given as
  # [vaddr, paddr, filesz, memsz], their bytes in contents, one string per
  # segment, and its symbols as [name, value, size].
  def elf(segments, contents: [], symbols: [])
    data_at = 52 + (32 * segments.size)
    offsets = contents.map { |bytes| data_at.tap { data_at += bytes.bytesize } }
    names = "\0" + symbols.map { "#{_1[0]}\0" }.join
    starts = symbols.each_with_object([1]) { |(name, *), at| at << (at.last + name.bytesize + 1) }
    table = ("\0" * 16).b + symbols.zip(starts).map { |(_, value, size), at| [at, value, size, 0x11, 0, 1].pack("V3CCv") }.join
    sections = [[0] * 10,
                [0, 2, 0, 0, data_at, table.bytesize, 2, 1, 4, 16],
                [0, 3, 0, 0, data_at + table.bytesize, names.bytesize, 0, 0, 1, 0]]
    shoff = data_at + table.bytesize + names.bytesize
    header = "\x7fELF\x01\x01\x01".b + ("\0" * 9) +
             [2, 40, 1, 0, 52, shoff, 0, 52, 32, segments.size, 40, sections.size, 2].pack("vvVVVVVvvvvvv")
    headers = segments.each_with_index.map { |(v, p, f, m), i| [1, offsets[i] || 0, v, p, f, m, 5, 4].pack("V8") }
    [header, *headers, *contents.map(&:b), table, names.b, *sections.map { _1.pack("V10") }].join
  end
end
