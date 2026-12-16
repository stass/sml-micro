#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The admission vectors: every program of spec/isa's program cases and
# refused samples, and every image of spec/image's form samples, with the
# verdict each specification's model derives for it, as a C header of test
# data for the runtime's admission test. The process vectors: every process
# of spec/isa's program cases that starts, with the state the model derives
# for its start, as a C header for the runtime's process test.
#
#   ruby tools/gen/vectors.rb DIR   smlm_admission_vectors.h
#                                   smlm_process_vectors.h
#
# DIR is owned as gen.rb owns its directories. The specifications are the
# oracle: no verdict here is computed by the generator, which only reads
# the model's rows and lays out the bytes the model states.

$LOAD_PATH.unshift(File.expand_path("../strata/lib", __dir__))
require_relative "gen"
require_relative "../../spec/isa/samples"
require_relative "../../spec/image/samples"

module Gen
  module Vectors
    module_function

    # One vector: name, role, the two sections as bytes, and the verdict:
    # [:admitted, instrs], [:refused, refusal initializer text] or
    # [:well_formed] (no rule on form refuses it; spec/image says nothing of
    # its instructions).
    Vector = Data.define(:name, :role, :table, :code, :verdict)

    # One process: name, the name of its program's vector, its entry
    # function and scratch size, its test byte object (owner 0 and no bytes
    # when it has none), and its state at its start.
    Process = Data.define(:name, :program, :entry, :scratch, :owner, :bytes, :start)

    # The state of a process at a point: the PC, the status (a C name), the
    # value of every slot of its frame by index, the depth and the ceiling.
    Point = Data.define(:pc, :status, :slots, :depth, :ceiling)

    def vectors = isa_cases + isa_samples + image_forms

    # A process starts only from an admitted program; the model gives the
    # others no point.
    def processes
      IsaSamples::PROGRAM_CASES.flat_map do |file|
        model = case_model(file)
        model.rows(:started).map { process(file, model, _1.proc) }
      end
    end

    def process(file, model, proc)
      row = model.fetch(:process, id: proc)
      object = model.rows(:object, proc:).first
      bytes = model.rows(:object_byte, proc:).sort_by(&:index).map(&:value)
      Process.new(name: "isa/#{file}/#{proc}", program: "isa/#{file}/#{row.prog}",
                  entry: row.entry, scratch: row.scratch, owner: object ? object.owner : 0,
                  bytes:, start: point(model, proc, 0))
    end

    def point(model, proc, spent)
      at = model.fetch(:point, proc:, spent:)
      region = model.fetch(:region, proc:, spent:)
      slots = model.rows(:slot, proc:, spent:).sort_by(&:slot).map(&:value)
      Point.new(pc: at.pc, status: c_name("smlm_isa_status", at.status), slots:,
                depth: region.depth, ceiling: region.ceiling)
    end

    def isa_cases
      IsaSamples::PROGRAM_CASES.flat_map do |file|
        model = case_model(file)
        model.rows(:program).map { isa_vector("isa/#{file}/#{_1.id}", model, _1.id) }
      end
    end

    # The model of a program case, checked once for both kinds of vector.
    def case_model(file) = (@case_models ||= {})[file] ||= IsaSamples.database(file).check!

    def isa_samples
      IsaSamples::SAMPLES.keys.map do |name|
        database, prog = IsaSamples.sample(name)
        isa_vector("isa/sample/#{name}", database.check!, prog)
      end
    end

    # spec/isa states a program's functions by entry and last slot;
    # spec/image packs them into function words.
    def isa_vector(name, model, prog)
      table = model.rows(:function, prog:).sort_by(&:id).flat_map do |function|
        entry = model.fetch(:span, prog:, fn: function.id).lo
        le(ImageSamples.function_word(entry, function.last_slot), function_word_bytes)
      end
      code = model.rows(:code_byte, prog:).sort_by(&:offset).map(&:value)
      Vector.new(name:, role: model.fetch(:program, id: prog).role, table:, code:,
                 verdict: isa_verdict(model, prog))
    end

    def isa_verdict(model, prog)
      first = model.rows(:first_refusal, prog:).first
      if first
        [:refused, refusal("SMLM_REFUSAL_INSTRUCTION", "instruction",
                           rule: c_name("smlm_isa_reason", first.reason), function: braced(first.fn),
                           pc: braced(first.pc))]
      else
        instrs = model.rows(:instr, prog:).sort_by(&:pc).map do
          [_1.pc, c_name("smlm_isa_opcode", _1.mnemonic), _1.a, _1.b, _1.imm, _1.units]
        end
        [:admitted, instrs]
      end
    end

    # A form sample's table is its function words, then zero bytes up to
    # the size of the section; its code is zero bytes.
    def image_forms
      ImageSamples::FORMS.map do |name, image|
        model = ImageSamples.form_database(**image).check!
        table = model.rows(:function_word, image: :f).sort_by(&:fn).flat_map { le(_1.value, function_word_bytes) }
        table += [0] * (model.fetch(:function_table, image: :f).bytes - table.size)
        code = [0] * model.fetch(:code_section, image: :f).bytes
        Vector.new(name: "image/#{name}", role: :test, table:, code:, verdict: form_verdict(model))
      end
    end

    def form_verdict(model)
      first = model.rows(:first_refusal, image: :f).first
      return [:well_formed] unless first

      function = model.rows(:first_refusal_function, image: :f).first
      [:refused, refusal("SMLM_REFUSAL_FORM", "form",
                         rule: c_name("smlm_image_form_rule", first.rule),
                         names_function: function ? "true" : "false", function: braced(function ? function.fn : 0))]
    end

    # The initializer of a member of one of the runtime's unit types
    # (runtime/src/units.h), a struct of one integer: the value in braces.
    def braced(value) = "{ #{value} }"

    # The initializer of an expected smlm_refusal_t, inside a vector's row.
    def refusal(kind, member, **fields)
      lines = fields.map { |name, value| "\t\t\t\t.#{name} = #{value},\n" }
      "{\n\t\t\t.kind = #{kind},\n\t\t\t.#{member} = {\n#{lines.join}\t\t\t},\n\t\t}"
    end

    def function_word_bytes = @function_word_bytes ||= ImageSamples.program.database.check!.fetch(:word, name: :function).bytes

    def le(value, bytes) = (0...bytes).map { (value >> (8 * _1)) & 0xFF }

    def c_name(type, member) = (Name.of(type) + Name.of(member)).upper

    def render(vectors, processes)
      { "smlm_admission_vectors.h" => render_admission(vectors),
        "smlm_process_vectors.h" => render_processes(vectors, processes) }
    end

    def render_admission(vectors)
      arrays = vectors.each_with_index.flat_map { |v, i| arrays(v, i) }
      rows = vectors.each_with_index.map { |v, i| row(v, i) }
      <<~C
        /*
         * SPDX-License-Identifier: BSD-2-Clause
         *
         * Generated by tools/gen/vectors.rb from spec/isa and spec/image. Do
         * not edit: change the specification, its samples or the generator,
         * and the build regenerates this file.
         */

        #ifndef SMLM_ADMISSION_VECTORS_H
        #define\tSMLM_ADMISSION_VECTORS_H

        #include <stddef.h>
        #include <stdint.h>

        #include "admission.h"

        typedef enum smlm_vector_verdict {
        \tSMLM_VECTOR_ADMITTED = 1,
        \tSMLM_VECTOR_REFUSED,
        \t/* No rule on form refuses it; the specification judges no more. */
        \tSMLM_VECTOR_WELL_FORMED,
        } smlm_vector_verdict_t;

        /* An instruction of admitted code, at its start. */
        typedef struct smlm_vector_instr smlm_vector_instr_t;

        struct smlm_vector_instr {
        \tuint32_t\tpc;
        \tsmlm_instr_t\tinstr;
        };

        typedef struct smlm_vector smlm_vector_t;

        struct smlm_vector {
        \tconst char\t\t\t*name;
        \tconst uint8_t\t\t\t*table;
        \tconst uint8_t\t\t\t*code;
        \tconst smlm_vector_instr_t\t*instrs;
        \tsize_t\t\t\t\t table_bytes;
        \tsize_t\t\t\t\t code_bytes;
        \tsize_t\t\t\t\t instr_count;
        \tsmlm_refusal_t\t\t\t refusal;
        \tsmlm_role_t\t\t\t role;
        \tsmlm_vector_verdict_t\t\t verdict;
        };

        #{arrays.join("\n")}
        static const smlm_vector_t smlm_vectors[] = {
        #{rows.join}};

        #endif /* !SMLM_ADMISSION_VECTORS_H */
      C
    end

    def render_processes(vectors, processes)
      program = vectors.each_with_index.to_h { |v, i| [v.name, i] }
      arrays = processes.each_with_index.flat_map { |p, i| process_arrays(p, i) }
      rows = processes.each_with_index.map { |p, i| process_row(p, i, program.fetch(p.program)) }
      <<~C
        /*
         * SPDX-License-Identifier: BSD-2-Clause
         *
         * Generated by tools/gen/vectors.rb from spec/isa. Do not edit:
         * change the specification, its samples or the generator, and the
         * build regenerates this file.
         */

        #ifndef SMLM_PROCESS_VECTORS_H
        #define\tSMLM_PROCESS_VECTORS_H

        #include <stddef.h>
        #include <stdint.h>

        #include "smlm_admission_vectors.h"
        #include "smlm_isa.h"

        /*
         * The state of a process at a point: the value of every slot of
         * the frame of its entry function, the PC, the count of region
         * marks in use, the ceiling and the status. The bump offset is zero
         * at every point of the slice.
         */
        typedef struct smlm_vector_point smlm_vector_point_t;

        struct smlm_vector_point {
        \tconst uint32_t\t\t*slots;
        \tsize_t\t\t\t slot_count;
        \tuint32_t\t\t pc;
        \tuint32_t\t\t depth;
        \tuint32_t\t\t ceiling;
        \tsmlm_isa_status_t\t status;
        };

        /*
         * A process of spec/isa: its program, its test byte object (owner 0
         * and no bytes when it has none), its state at its start, its entry
         * function and its scratch size.
         */
        typedef struct smlm_process_vector smlm_process_vector_t;

        struct smlm_process_vector {
        \tconst char\t\t*name;
        \tconst smlm_vector_t\t*program;
        \tconst uint8_t\t\t*bytes;
        \tsize_t\t\t\t byte_count;
        \tsmlm_vector_point_t\t start;
        \tuint32_t\t\t owner;
        \tuint32_t\t\t entry;
        \tuint32_t\t\t scratch;
        };

        #{arrays.join("\n")}
        static const smlm_process_vector_t smlm_process_vectors[] = {
        #{rows.join}};

        #endif /* !SMLM_PROCESS_VECTORS_H */
      C
    end

    def process_arrays(process, index)
      out = [words_array("smlm_process_#{index}_start_slots", process.start.slots)]
      out << bytes_array("bytes", "process_#{index}", process.bytes) unless process.bytes.empty?
      out
    end

    def process_row(process, index, program)
      bytes = process.bytes.empty? ? "NULL" : "smlm_vector_process_#{index}_bytes"
      start = process.start
      "\t{\n\t\t.name = \"#{Gen.plain(process.name, origin: 'process name')}\",\n" \
        "\t\t.program = &smlm_vectors[#{program}],\n" \
        "\t\t.bytes = #{bytes}, .byte_count = #{process.bytes.size},\n" \
        "\t\t.start = {\n\t\t\t.slots = smlm_process_#{index}_start_slots,\n" \
        "\t\t\t.slot_count = #{start.slots.size},\n" \
        "\t\t\t.pc = #{start.pc}, .depth = #{start.depth},\n" \
        "\t\t\t.ceiling = #{start.ceiling}, .status = #{start.status},\n\t\t},\n" \
        "\t\t.owner = #{process.owner},\n" \
        "\t\t.entry = #{process.entry}, .scratch = #{process.scratch},\n\t},\n"
    end

    def words_array(name, words)
      lines = words.each_slice(4).map { |s| "\t#{s.map { format('0x%08X,', _1) }.join(' ')}\n" }
      "static const uint32_t #{name}[] = {\n#{lines.join}};\n"
    end

    def arrays(vector, index)
      out = []
      out << bytes_array("table", index, vector.table) unless vector.table.empty?
      out << bytes_array("code", index, vector.code) unless vector.code.empty?
      if vector.verdict.first == :admitted
        lines = vector.verdict.last.map do |pc, op, a, b, imm, units|
          "\t{ #{pc}, { .op = #{op}, .imm = #{imm}, .a = #{a}, .b = #{b}, .units = #{braced(units)} } },\n"
        end
        out << "static const smlm_vector_instr_t smlm_vector_#{index}_instrs[] = {\n#{lines.join}};\n"
      end
      out
    end

    def bytes_array(what, index, bytes)
      lines = bytes.each_slice(8).map { |s| "\t#{s.map { format('0x%02X,', _1) }.join(' ')}\n" }
      "static const uint8_t smlm_vector_#{index}_#{what}[] = {\n#{lines.join}};\n"
    end

    def row(vector, index)
      table = vector.table.empty? ? "NULL" : "smlm_vector_#{index}_table"
      code = vector.code.empty? ? "NULL" : "smlm_vector_#{index}_code"
      kind, detail = vector.verdict
      instrs = kind == :admitted ? "smlm_vector_#{index}_instrs" : "NULL"
      count = kind == :admitted ? detail.size : 0
      refusal = kind == :refused ? detail : "{ .kind = SMLM_REFUSAL_FORM }"
      "\t{\n\t\t.name = \"#{Gen.plain(vector.name, origin: 'vector name')}\",\n" \
        "\t\t.table = #{table}, .table_bytes = #{vector.table.size},\n" \
        "\t\t.code = #{code}, .code_bytes = #{vector.code.size},\n" \
        "\t\t.instrs = #{instrs}, .instr_count = #{count},\n" \
        "\t\t.refusal = #{refusal},\n" \
        "\t\t.role = #{c_name('smlm_role', vector.role)},\n" \
        "\t\t.verdict = #{c_name('smlm_vector', kind)},\n\t},\n"
    end

    def main(argv, err:)
      unless argv.size == 1
        err.puts "usage: vectors.rb DIR"
        return 2
      end

      Gen.write(argv.first, render(vectors, processes))
      0
    rescue Strata::Rejected => e
      e.findings.each { err.puts(_1) }
      1
    rescue Error, Strata::Error, SystemCallError => e
      err.puts "vectors.rb: #{e.message}"
      1
    end
  end
end

exit Gen::Vectors.main(ARGV, err: $stderr) if $PROGRAM_NAME == __FILE__
