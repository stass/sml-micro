# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The reader's vectors: spec/run's cases written as the bytes a board
# sends, each with the run it belongs to, the bounds it lowers and the
# reading the checked model gives for it. The encoder lays each line out
# from the case's values with RunFormat's writers; a line of no kind
# (garbled) is bytes no line of the format holds, an escape sequence among
# them, and a partial line is bytes with no newline. Each line must have
# the length the model derives for it (arrived), or loading fails, so the
# writer and the model agree on every line's layout.

require_relative "run_format"

module RunVectors
  CASES = Dir[File.join(File.dirname(RunFormat::SPEC), "cases", "*.dl")].sort.freeze
  PROGRAM = Strata.program(files: [RunFormat::SPEC])

  Vector = Data.define(:name, :build, :execution, :limits, :bytes, :reading)

  module_function

  def all
    CASES.flat_map do |path|
      model = PROGRAM.database(text: File.read(path), name: path).check!
      model.rows(:run).sort_by(&:id).map { vector(model, _1) }
    end
  end

  def vector(model, run)
    lines = model.rows(:arrived, run: run.id).sort_by(&:ord).map { [_1.ord, _1.bytes] }
    opened = model.rows(:opened, run: run.id).first&.ord
    block = "".b
    bytes = lines.map do |ord, size|
      text = line(model, run.id, ord, size, opened && ord >= opened ? block : "".b)
      raise "#{run.id} line #{ord}: #{text.bytesize} bytes, the model says #{size}" unless text.bytesize == size

      block << text if opened && ord >= opened
      text
    end.join
    reading = model.rows(:reading, run: run.id).first.outcome
    limits = model.rows(:limit, run: run.id).to_h { [_1.name, _1.value] }
    Vector.new(name: run.id, build: run.build, execution: run.execution, limits:, bytes:, reading:)
  end

  # One line's bytes. An end line's checksum covers before, the block's
  # bytes ahead of it, and is the right one with its low bit flipped when
  # the case says it is damaged.
  def line(model, run, ord, size, before)
    if (row = model.rows(:got, run:, ord:).first)
      values = model.rows(:value, run:, ord:).to_h { [_1.field, _1.text] }
      kind = RunFormat::KINDS.fetch(row.kind)
      return RunFormat.line(row.kind, **values) unless kind.checksum == :block

      head = RunFormat.head(kind, values)
      crc = Zlib.crc32(head, Zlib.crc32(before))
      crc ^= 1 unless model.rows(:damaged, run:, ord:).none?
      return "#{head}#{format("%0#{RunFormat::DIGITS.fetch(:word)}x", crc)}\n".b
    end
    return "#" * size unless model.rows(:partial, run:, ord:).none?

    garbled(size)
  end

  # size bytes, newline included, that are no line: an escape sequence
  # where room allows, then filler that no tag starts with.
  def garbled(size)
    head = size >= 3 ? "\e[" : ""
    (head + "?" * (size - 1 - head.bytesize) + "\n").b
  end
end
