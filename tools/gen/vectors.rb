#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The admission vectors: every program of spec/isa's program cases and
# refused samples, and every image of spec/image's form samples, with the
# verdict each specification's model derives for it, as a C header of test
# data for the runtime's admission test. The process vectors: every process
# of spec/isa's program cases that starts, with every point of its run, the
# payload of its end and its calls under every schedule the specification
# states, as a C header for the runtime's process and interpreter tests.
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
require_relative "../../spec/isa/instruction_layout"
require_relative "../../spec/image/samples"

module Gen
  module Vectors
    module_function

    # One vector: name, role, the two sections as bytes, and the verdict:
    # [:admitted, instrs], [:refused, refusal initializer text] or
    # [:well_formed] (no rule on form refuses it; spec/image says nothing of
    # its instructions); and for admitted code of spec/isa, the verifier's
    # verdict: [:verified], or [:breach, rule, function, pc], the first
    # verifier_breach by function, then PC (one rule breaks at a PC), or
    # [:constant, rule, offset] for a constant sample. A constant sample
    # also has its constant section and, when admitted, the word offsets
    # its start map marks.
    # A root-map sample also has its table and, when admitted, what a reader
    # finds in it: [pc, window, bits] for each window of a map that holds a
    # slot, from spec/image's root_map_slot.
    Vector = Data.define(:name, :role, :table, :code, :verdict, :shapes, :verifier, :constants, :starts,
                         :root_maps, :maps, :schemas) do
      def initialize(shapes: [], verifier: nil, constants: [], starts: [], root_maps: [], maps: [], schemas: [], **rest) = super
    end

    # One process: name, the name of its program's vector, its entry
    # function and scratch size, every point of its run in order of fuel spent (the
    # first is its start), the payload of its end (the halt value, the
    # count of words returned, or the
    # fault as a C name; nil when it does not end that way) and its runs.
    Process = Data.define(:name, :program, :entry, :scratch, :stack_words, :points, :value, :fault, :runs)

    # The state of a process at a point, the fuel it has spent: the PC, the
    # status (a C name), the frame base, the value of every word of its stack
    # by index, the depth, the ceiling and the ceiling each live mark saved,
    # the outermost first.
    Point = Data.define(:spent, :pc, :status, :base, :words, :depth, :ceiling, :marks)

    # A process under a schedule: the schedule's name, each call in order
    # (result as a C name, fuel left, fuel needed, fuel spent after it), and
    # the count of calls and the fuel spent after the last.
    Run = Data.define(:sched, :calls, :final_calls, :final_spent)
    Call = Data.define(:result, :left, :needed, :spent)

    # The vectors of programs without a shape table, then those of spec/image's
    # form rules; the programs with one are shaped_programs, which the
    # readers that need a shape section take apart.
    def vectors = isa_vectors.select { _1.shapes.empty? } + image_forms
    def shaped_programs = isa_vectors.reject { _1.shapes.empty? }
    def isa_vectors = @isa_vectors ||= isa_cases + isa_samples

    # The start of a process whose class has no argument words: its name,
    # its program's vector, its entry function, the count of words of its
    # stack and the class rule that refuses it as a C name (nil when it
    # starts).
    Start = Data.define(:name, :program, :entry, :stack_words, :refused)

    # A process starts only from an admitted program and a class the class
    # rules admit; the model gives the others no point. The runtime's start
    # writes no argument word, so a process
    # whose class has argument words has no vector.
    def processes
      IsaSamples::PROGRAM_CASES.flat_map do |file|
        model = case_model(file)
        model.rows(:started).map(&:proc).select { without_arguments?(model, _1) }
             .map { process(file, model, _1) }
      end
    end

    # Every start the runtime can make: each process of an admitted program
    # whose class has no argument words, started or refused by a class rule.
    def starts
      IsaSamples::PROGRAM_CASES.flat_map do |file|
        model = case_model(file)
        admitted = model.rows(:admitted).map(&:prog)
        model.rows(:process).select { admitted.include?(_1.prog) && without_arguments?(model, _1.id) }
             .map { start(file, model, _1) }
      end
    end

    def without_arguments?(model, proc) = model.fetch(:argument_words, proc:).words.zero?

    def start(file, model, row)
      refused = model.rows(:class_refusal, proc: row.id).first
      Start.new(name: "isa/#{file}/#{row.id}", program: "isa/#{file}/#{row.prog}", entry: row.entry,
                stack_words: model.fetch(:stack_words, proc: row.id).words,
                refused: refused && c_name("smlm_isa_class_rule", refused.rule))
    end

    def process(file, model, proc)
      row = model.fetch(:process, id: proc)
      points = model.rows(:point, proc:).map(&:spent).sort.map { point(model, proc, _1) }
      payload = model.rows(:halt_value, proc:).first&.value ||
                model.rows(:returned_count, proc:).first&.count
      fault = model.rows(:fault_name, proc:).first
      Process.new(name: "isa/#{file}/#{proc}", program: "isa/#{file}/#{row.prog}",
                  entry: row.entry, scratch: row.scratch,
                  stack_words: model.fetch(:stack_words, proc:).words, points:, value: payload,
                  fault: fault && c_name("smlm_isa_fault", fault.fault),
                  runs: runs(model, proc))
    end

    def point(model, proc, spent)
      at = model.fetch(:point, proc:, spent:)
      region = model.fetch(:region, proc:, spent:)
      words = model.rows(:stack_word, proc:, spent:).sort_by(&:index).map(&:value)
      marks = model.rows(:mark, proc:, spent:).sort_by(&:level).map(&:ceiling)
      Point.new(spent:, pc: at.pc, status: c_name("smlm_isa_status", at.status),
                base: model.fetch(:base, proc:, spent:).base, words:,
                depth: region.depth, ceiling: region.ceiling, marks:)
    end

    def runs(model, proc)
      model.rows(:final, proc:).sort_by(&:sched).map do |final|
        calls = model.rows(:call, proc:, sched: final.sched).sort_by(&:index).map do
          Call.new(result: c_name("smlm_isa_result", _1.result), left: _1.left,
                   needed: _1.needed, spent: _1.spent)
        end
        Run.new(sched: final.sched, calls:, final_calls: final.calls, final_spent: final.spent)
      end
    end

    # Every schedule by name, with its quanta in order. Each case's model
    # derives the schedules from the same rules; they must agree.
    def schedules
      IsaSamples::PROGRAM_CASES.map do |file|
        model = case_model(file)
        model.rows(:sched).sort_by(&:name).to_h do |sched|
          [sched.name, model.rows(:quantum, sched: sched.name).sort_by(&:index).map(&:size)]
        end
      end.uniq.then do |found|
        raise Error, "the program cases derive different schedules" unless found.size == 1

        found.first
      end
    end

    def isa_cases(files = IsaSamples::PROGRAM_CASES)
      files.flat_map do |file|
        model = case_model(file)
        model.rows(:program).map { isa_vector("isa/#{file}/#{_1.id}", model, _1.id) }
      end
    end

    # The model of a program case, checked once for both kinds of vector.
    def case_model(file) = (@case_models ||= {})[file] ||= IsaSamples.database(file).check!

    def isa_samples = sample_vectors(IsaSamples::SAMPLES.select { |_, (file, *)| IsaSamples::PROGRAM_CASES.include?(file) })

    def sample_vectors(samples)
      samples.keys.map do |name|
        database, prog = IsaSamples.sample(name)
        isa_vector("isa/sample/#{name}", database.check!, prog)
      end
    end

    # The programs of the cases that name message descriptors and the samples
    # derived from them, each with the schema section of its descriptors.
    def message_programs
      samples = IsaSamples::SAMPLES.select { |_, (file, *)| IsaSamples::DESCRIPTOR_CASES.include?(file) }
      isa_cases(IsaSamples::DESCRIPTOR_CASES) + sample_vectors(samples)
    end

    # The programs that call devices and the samples derived from them, whose
    # kinds and needs are those of the one case (render_kinds).
    def device_programs
      samples = IsaSamples::SAMPLES.select { |_, (file, *)| IsaSamples::DEVICE_CASES.include?(file) }
      isa_cases(IsaSamples::DEVICE_CASES) + sample_vectors(samples)
    end

    # The table of kinds of the case and the needs that its programs share. A kind's
    # identification is its place in the table, from one: spec/isa has none.
    def render_kinds
      model = case_model(IsaSamples::DEVICE_CASES.fetch(0))
      kinds = model.rows(:device_operation).group_by(&:kind).sort.to_h
      operations = kinds.map do |name, rows|
        list = rows.sort_by(&:number).map { "\t{ #{_1.arguments}, #{_1.results}, SMLM_FORM_#{_1.form.to_s.upcase}, #{_1.units} },\n" }
        "static const smlm_operation_t smlm_vector_#{name}_operations[] = {\n#{list.join}};\n"
      end
      table = kinds.each_with_index.map do |(name, rows), i|
        "\t{ .operations = smlm_vector_#{name}_operations, .operation_count = #{rows.size}, .end_count = 1,\n" \
          "\t    .identification = { #{i + 1} } },\n"
      end
      needs, *others = model.rows(:need).group_by(&:prog).values.map do |rows|
        rows.sort_by(&:number).map { kinds.keys.index(_1.kind) }
      end
      raise "the programs that call devices have different needs" unless others.all?(needs)

      <<~C
        #{operations.join.chomp}

        static const smlm_kind_t smlm_vector_kinds[] = {
        #{table.join}};

        /* The needs of each program that calls devices, as places in that table. */
        static const uint32_t smlm_vector_needs[] = { #{needs.join(', ')} };
      C
    end

    # The schema section that states a program's descriptors: a type of the
    # figures of each, a byte string where a decode creates words and else as
    # many u32 as it has slots.
    #
    # BYTE_STRING is the objects of a byte string and the fewest and the most
    # bytes that one encodes to, whatever the message limit: admission derives
    # them again and refuses a section that states others.
    BYTE_STRING = [1, 4, 508].freeze

    def isa_schemas(model, prog)
      rows = model.rows(:descriptor, prog:).sort_by(&:number)
      return [] if rows.empty?

      image = ImageSamples.program.database.check!
      leaf = ->(name) { image.fetch(:run_kind, name: :leaf).id | (image.fetch(:table_leaf, name:).id << 16) }
      tables = rows.map { _1.words.zero? ? [leaf.(:u32)] * _1.slots : [leaf.(:bytes)] }
      at = 1 + (3 * rows.size)
      heads = rows.zip(tables).flat_map do |row, table|
        objects, smallest, largest = row.words.zero? ? [0, row.largest, row.largest] : BYTE_STRING
        head = [at, row.slots | (objects << 8) | (row.words << 16), smallest | (largest << 16)]
        at += table.size
        head
      end
      [rows.size, *heads, *tables.flatten].flat_map { le(_1, 4) }
    end

    # spec/isa states a program's functions by entry and last slot;
    # spec/image packs them into function words.
    def isa_vector(name, model, prog)
      table = model.rows(:function, prog:).sort_by(&:id).flat_map do |function|
        entry = model.fetch(:span, prog:, fn: function.id).lo
        le(ImageSamples.function_word(entry, function.last_slot), function_word_bytes)
      end
      code = model.rows(:code_byte, prog:).sort_by(&:pc).map(&:value)
      verdict = isa_verdict(model, prog)
      constants, starts = isa_constants(model, prog)
      Vector.new(name:, role: model.fetch(:program, id: prog).role, table:, code:,
                 shapes: isa_shapes(name, model, prog), schemas: isa_schemas(model, prog), verdict:, constants:,
                 starts: verdict.first == :admitted ? starts : [],
                 verifier: verdict.first == :admitted ? verifier_verdict(model, prog) : nil)
    end

    # A program's byte string constants as spec/image lays a constant out,
    # one after another from word 0: its header, its count word and its
    # bytes, the first at a word's low end, zeros to the word's end; and the
    # word offsets of their headers, which spec/isa's byte_string states.
    def isa_constants(model, prog)
      word = ImageSamples.bound(:word_bytes)
      shape = ImageSamples.builtin(:byte_string)
      strings = model.rows(:byte_string, prog:).sort_by(&:at)
      bytes = strings.flat_map do |string|
        data = model.rows(:string_byte, prog:, at: string.at).sort_by(&:index).map(&:value)
        words = (data.size + word - 1) / word
        le(ImageSamples.header(shape, 1 + words), word) + le(data.size, word) + data + [0] * ((word * words) - data.size)
      end
      [bytes, strings.map(&:at)]
    end

    # The verifier's verdict on admitted code (6 "The balance"): spec/isa's
    # `verified`, or its first breach.
    def verifier_verdict(model, prog)
      return [:verified] if model.rows(:verified, prog:).any?

      first = model.rows(:verifier_breach, prog:).min_by { [_1.fn, _1.pc] }
      [:breach, first.rule, first.fn, first.pc]
    end

    # The shape section of a program's shape table, empty without one.
    # spec/isa states each shape's kind and payload words only, so the
    # entries take a layout spec/image admits: every bitmap shape reads
    # bitmap word 0, whose bits are clear (no field holds a reference); a
    # constructor's tag is its index in the table; a closure names function
    # 0; an array is packed at the width spec/isa's `packed` gives it, else a
    # run of elements of its words (spec/isa's element slots); and a vector
    # names the first array shape of the table of its words and width, so an
    # element row reads one element description through either. spec/image's model of that section
    # must find it well formed, so no vector carries a section C admission
    # would refuse for a reason the program's verdict does not state.
    def isa_shapes(name, model, prog)
      shapes = model.rows(:shape, prog:).sort_by(&:id)
      return [] if shapes.empty?

      width = model.rows(:packed, prog:).to_h { [_1.shape, _1.width] }
      array_of = ->(s) { shapes.find { _1.kind == :array && _1.words == s.words && width[_1.id] == width[s.id] } }
      entries = shapes.each_with_index.map do |s, x|
        case s.kind
        in :constructor then ImageSamples.entry(:constructor, slots: s.words, link: x)
        in :cell then ImageSamples.entry(:cell, slots: s.words)
        in :closure then ImageSamples.entry(:closure, slots: s.words, link: 0)
        in :array if width[s.id] then ImageSamples.entry(:array, width: width[s.id])
        in :array then ImageSamples.entry(:array, slots: s.words)
        in :vector if array_of.(s) then ImageSamples.entry(:vector, link: array_of.(s).id)
        end
      end
      bitmap_words = shapes.any? { _1.words.positive? && !width[_1.id] } ? 1 : 0
      image = ImageSamples.shapes(bitmap_words:, entries:)
      section = ImageSamples.form_database(**image).check!
      unless shape_verdict(section) == [:well_formed]
        raise Error, "#{name}: spec/image refuses the shape section laid out for it"
      end

      shape_bytes(section)
    end

    def isa_verdict(model, prog)
      first = model.rows(:first_refusal, prog:).first
      if first
        [:refused, refusal("SMLM_REFUSAL_INSTRUCTION", "instruction",
                           rule: c_name("smlm_isa_reason", first.reason), function: braced(first.fn),
                           pc: braced(first.pc))]
      else
        instrs = model.rows(:instr, prog:).sort_by(&:pc).map do
          [_1.pc, c_name("smlm_isa_opcode", _1.mnemonic), _1.a, _1.b, _1.imm, _1.bytes]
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

    # A shape sample's sections are those of a form sample, and its shape
    # section the bytes its model states: the count in the head when the
    # case has one, each entry's two words, and the bitmap words the case
    # names, each little-endian, in a section of the bytes the model
    # derives, so a sample shorter than its parts is cut.
    def image_shapes
      ImageSamples.shape_samples.map do |name, image|
        model = ImageSamples.form_database(**image).check!
        table = model.rows(:function_word, image: :f).sort_by(&:fn).flat_map { le(_1.value, function_word_bytes) }
        code = [0] * model.fetch(:code_section, image: :f).bytes
        Vector.new(name: "image/shape/#{name}", role: :test, table:, code:,
                   shapes: shape_bytes(model), verdict: shape_verdict(model))
      end
    end

    # The samples of the image's constant rules: each sample's table and
    # shape section, a code section of one HALT r0, which admission admits
    # in the test role, so that an image no rule refuses is admitted and
    # the verifier judges it, and the constant section the model states.
    # The verdict is admission's first refusal (form, shape, then constant
    # rules); else [:admitted] with the start map's word offsets, and the
    # verifier's: [:verified] or [:constant, rule, offset]. A sample whose
    # section is larger than CONSTANT_BYTES_CAP (the one past the bound) is
    # left out: its bytes would make a header of gigabytes.
    CONSTANT_BYTES_CAP = 4096

    def image_constants
      ImageSamples.constant_samples.filter_map do |name, image|
        model = ImageSamples.form_database(**image).check!
        bytes = model.fetch(:constant_section, image: :f).bytes
        next if bytes > CONSTANT_BYTES_CAP

        table = model.rows(:function_word, image: :f).sort_by(&:fn).flat_map { le(_1.value, function_word_bytes) }
        verdict, verifier = constant_verdict(model)
        verdict, starts = verdict.first == :admitted ? [[:admitted, []], verdict.last] : [verdict, []]
        Vector.new(name: "image/constant/#{name}", role: :test, table:, code: halt_code,
                   shapes: shape_bytes(model), constants: constant_bytes(model, bytes), starts:, verdict:, verifier:)
      end
    end

    # The samples of the root-map rules, each through admission.
    def image_root_maps
      ImageSamples.root_map_samples.map do |name, image|
        model = ImageSamples.form_database(**image).check!
        table = model.rows(:function_word, image: :f).sort_by(&:fn).flat_map { le(_1.value, function_word_bytes) }
        constants = constant_bytes(model, model.fetch(:constant_section, image: :f).bytes)
        Vector.new(name: "image/root_map/#{name}", role: :test, table:, code: halt_code, shapes: shape_bytes(model),
                   constants:, root_maps: root_map_bytes(model),
                   maps: root_map_reads(model), **root_map_verdict(model))
      end
    end

    def root_map_bytes(model)
      word = ImageSamples.program.database.check!.fetch(:bound, id: :word_bytes).n
      out = [0] * model.fetch(:root_map_section, image: :f).bytes
      model.rows(:root_map_entry, image: :f).each do |e|
        out[2 * word * e.index, 2 * word] = le(e.key, word) + le(e.bits, word)
      end
      out
    end

    def root_map_reads(model)
      model.rows(:root_map_slot, image: :f).group_by { [_1.pc, _1.slot / 32] }
           .map { |(pc, window), slots| [pc, window, slots.sum { 1 << (_1.slot % 32) }] }.sort
    end

    # Constants refused before the table, or the table's own verdict; an
    # admitted sample's verifier verdict is its constants'.
    def root_map_verdict(model)
      constants, verifier = constant_verdict(model)
      return { verdict: constants } unless constants.first == :admitted

      first = model.rows(:first_root_map_refusal, image: :f).first
      at = model.rows(:first_root_map_refusal_at, image: :f).first
      unless model.rows(:root_maps_admitted, image: :f).any?
        return { verdict: [:refused, refusal("SMLM_REFUSAL_ROOT_MAP", "root_map",
                                             rule: c_name("smlm_image_root_map_rule", first.rule),
                                             names_entry: at ? "true" : "false", entry: at ? at.index : 0)] }
      end
      { verdict: [:admitted, []], verifier:, starts: constants.last }
    end

    def halt_code
      InstructionLayout.new(IsaSamples.database.check!).bytes("HALT", 0, 0)
    end

    def constant_bytes(model, bytes)
      word = ImageSamples.program.database.check!.fetch(:bound, id: :word_bytes).n
      out = [0] * bytes
      model.rows(:constant_word, image: :f).each { out[word * _1.index, word] = le(_1.value, word) }
      out
    end

    def constant_verdict(model)
      shape = shape_verdict(model)
      return [shape, nil] unless shape == [:well_formed]

      first = model.rows(:first_constant_refusal, image: :f).first
      at = model.rows(:first_constant_refusal_at, image: :f).first
      word = ImageSamples.program.database.check!.fetch(:bound, id: :word_bytes).n
      starts = model.rows(:constant_start, image: :f).map { _1.offset / word }.sort
      unless model.rows(:constants_admitted, image: :f).any?
        return [[:refused, refusal("SMLM_REFUSAL_CONSTANT", "constant",
                                   rule: c_name("smlm_image_constant_rule", first.rule),
                                   names_constant: at ? "true" : "false", offset: at ? at.offset : 0)], nil]
      end
      [[:admitted, [], starts], first ? [:constant, first.rule, at.offset] : [:verified]]
    end

    def shape_bytes(model)
      facts = ImageSamples.program.database.check!
      word = facts.fetch(:bound, id: :word_bytes).n
      head = facts.fetch(:layout, name: :shape_head).bytes
      form = facts.fetch(:word, name: :shape_form).bytes
      names = facts.fetch(:word, name: :shape_names).bytes
      bytes = model.fetch(:shape_section, image: :f).bytes
      count = model.rows(:shape_count, image: :f).first
      entries = model.rows(:shape_entry, image: :f).sort_by(&:index)
      out = count ? le(count.count, head) : []
      entries.each { out += le(_1.form, form) + le(_1.names, names) }
      model.rows(:shape_bitmap, image: :f).each do |b|
        at = head + (form + names) * entries.size + word * b.index
        out += [0] * (at + word - out.size) if out.size < at + word
        out[at, word] = le(b.value, word)
      end
      (out + [0] * bytes).first(bytes)
    end

    # The verdict of a shape sample: the first shape rule by rank and the
    # least shape that breaks it, or well formed when no rule on form or
    # on shapes refuses it.
    def shape_verdict(model)
      form = form_verdict(model)
      return form unless form == [:well_formed]

      first = model.rows(:first_shape_refusal, image: :f).first
      return [:well_formed] unless first

      shape = model.rows(:first_shape_refusal_shape, image: :f).first
      [:refused, refusal("SMLM_REFUSAL_SHAPE", "shape",
                         rule: c_name("smlm_image_shape_rule", first.rule),
                         names_shape: shape ? "true" : "false", shape: braced(shape ? shape.shape : 0))]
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

    def render(vectors, processes, starts, schedules)
      { "smlm_admission_vectors.h" => render_admission(vectors, shaped_programs, image_shapes, image_constants,
                                                         image_root_maps, message_programs, device_programs),
        "smlm_process_vectors.h" => render_processes(vectors, processes, starts, schedules) }
    end

    # The vectors with a shape section are two arrays of their own, after
    # the others and numbered on from them: the programs of spec/isa with a
    # shape table, which the admission, verifier and smlm-verify tests and
    # the admission fuzz target read, and the samples of spec/image's shape
    # rules, which the admission test and the shape fuzz target read.
    def render_admission(vectors, shaped, shape_vectors, constant_vectors, root_map_vectors, message_vectors,
                         device_vectors)
      all = vectors + shaped + shape_vectors + constant_vectors + root_map_vectors + message_vectors + device_vectors
      arrays = all.each_with_index.flat_map { |v, i| arrays(v, i) }
      rows = vectors.each_with_index.map { |v, i| row(v, i) }
      shaped_rows = shaped.each_with_index.map { |v, i| row(v, vectors.size + i) }
      shape_rows = shape_vectors.each_with_index.map { |v, i| row(v, vectors.size + shaped.size + i) }
      constant_rows = constant_vectors.each_with_index.map { |v, i| row(v, vectors.size + shaped.size + shape_vectors.size + i) }
      before = vectors.size + shaped.size + shape_vectors.size + constant_vectors.size
      root_map_rows = root_map_vectors.each_with_index.map { |v, i| row(v, before + i) }
      message_rows = message_vectors.each_with_index.map { |v, i| row(v, before + root_map_vectors.size + i) }
      device_rows = device_vectors.each_with_index.map { |v, i| row(v, all.size - device_vectors.size + i) }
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

        #include <stdbool.h>
        #include <stddef.h>
        #include <stdint.h>

        #include "admission.h"
        #include "smlmicro.h"
        #include "verifier.h"

        typedef enum smlm_vector_verdict {
        \tSMLM_VECTOR_ADMITTED = 1,
        \tSMLM_VECTOR_REFUSED,
        \t/* No rule on form refuses it; the specification judges no more. */
        \tSMLM_VECTOR_WELL_FORMED,
        } smlm_vector_verdict_t;

        /*
         * An instruction of admitted code: its start, and its normal form as
         * runtime/src/admission.c's smlm_decoded_t defines it.
         */
        typedef struct smlm_vector_instr smlm_vector_instr_t;

        struct smlm_vector_instr {
        \tuint32_t\t\tpc;
        \tsmlm_isa_opcode_t\top;
        \tint32_t\t\t\timm;
        \tuint32_t\t\ta;
        \tuint32_t\t\tb;
        \tuint32_t\t\tbytes;
        };

        /* What a reader finds at a PC: the bits of one window of its map. */
        typedef struct smlm_vector_map smlm_vector_map_t;

        struct smlm_vector_map {
        \tuint32_t\tpc;
        \tuint32_t\twindow;
        \tuint32_t\tbits;
        };

        typedef struct smlm_vector smlm_vector_t;

        struct smlm_vector {
        \tconst char\t\t\t*name;
        \tconst uint8_t\t\t\t*table;
        \tconst uint8_t\t\t\t*code;
        \tconst smlm_vector_instr_t\t*instrs;
        \tsize_t\t\t\t\t table_bytes;
        \tsize_t\t\t\t\t code_bytes;
        \tconst uint8_t\t\t\t*shapes;
        \tsize_t\t\t\t\t shapes_bytes;
        \tconst uint8_t\t\t\t*constants;
        \tsize_t\t\t\t\t constants_bytes;
        \t/* Admitted constants: the word offsets the start map marks. */
        \tconst uint32_t\t\t\t*starts;
        \tsize_t\t\t\t\t start_count;
        \tconst uint8_t\t\t\t*root_maps;
        \tsize_t\t\t\t\t root_maps_bytes;
        \t/* The schema section, NULL when the program names no descriptor. */
        \tconst uint8_t\t\t\t*schemas;
        \tsize_t\t\t\t\t schemas_bytes;
        \t/* Admitted root maps: every window of a map that holds a slot. */
        \tconst smlm_vector_map_t\t\t*maps;
        \tsize_t\t\t\t\t map_count;
        \tsize_t\t\t\t\t instr_count;
        \tsmlm_refusal_t\t\t\t refusal;
        \tsmlm_isa_role_t\t\t\t role;
        \tsmlm_vector_verdict_t\t\t verdict;
        \t/*
        \t * Admitted code only: whether the verifier passes it, and if not
        \t * its first breach (runtime/src/verifier.h).
        \t */
        \tbool\t\t\t\t\t verified;
        \tsmlm_breach_t\t\t\t breach;
        };

        #{arrays.join("\n")}
        static const smlm_vector_t smlm_vectors[] = {
        #{rows.join}};

        /* The programs of spec/isa with a shape table. */
        static const smlm_vector_t smlm_shaped_programs[] = {
        #{shaped_rows.join}};

        /* The samples of spec/image's shape rules (part 4). */

        static const smlm_vector_t smlm_shape_vectors[] = {
        #{shape_rows.join}};

        /* The samples of the constant rules. */

        static const smlm_vector_t smlm_constant_vectors[] = {
        #{constant_rows.join}};

        /* The samples of the root-map rules. */

        static const smlm_vector_t smlm_root_map_vectors[] = {
        #{root_map_rows.join}};

        /* The programs that name message descriptors, each with its schemas. */
        static const smlm_vector_t smlm_message_vectors[] = {
        #{message_rows.join}};

        #{render_kinds.chomp}

        /* The programs that call devices, each with those needs. */
        static const smlm_vector_t smlm_device_vectors[] = {
        #{device_rows.join}};

        #endif /* !SMLM_ADMISSION_VECTORS_H */
      C
    end

    def render_processes(vectors, processes, starts, schedules)
      program = vectors.each_with_index.to_h { |v, i| [v.name, i] }
      schedule = schedules.keys.each_with_index.to_h
      quanta_arrays = schedules.values.each_with_index.filter_map do |quanta, i|
        words_array("smlm_schedule_#{i}_quanta", quanta) unless quanta.empty?
      end
      arrays = processes.each_with_index.flat_map { |p, i| process_arrays(p, i, schedule) }
      schedule_rows = schedules.each_with_index.map do |(name, quanta), i|
        list = quanta.empty? ? "NULL" : "smlm_schedule_#{i}_quanta"
        "\t{ \"#{Gen.plain(name, origin: 'schedule name')}\", #{list}, #{quanta.size} },\n"
      end
      rows = processes.each_with_index.map { |p, i| process_row(p, i, program.fetch(p.program)) }
      start_rows = starts.map do |s|
        verdict = s.refused ? ".starts = false, .refused = #{s.refused}" : ".starts = true"
        "\t{\n\t\t.name = \"#{Gen.plain(s.name, origin: 'process name')}\",\n" \
          "\t\t.program = &smlm_vectors[#{program.fetch(s.program)}],\n" \
          "\t\t.entry = #{s.entry}, .stack_words = #{s.stack_words},\n\t\t#{verdict},\n\t},\n"
      end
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
         * The state of a process at a point, the fuel it has spent: the
         * value of every word of its stack, the ceiling each live region
         * mark saved (depth of them, the outermost first; the bump offset
         * each saved is zero), the PC, the frame base, the count of region
         * marks in use, the ceiling and the status. The bump offset is zero
         * at every point of the slice.
         */
        typedef struct smlm_vector_point smlm_vector_point_t;

        struct smlm_vector_point {
        \tconst uint32_t\t\t*words;
        \tconst uint32_t\t\t*marks;
        \tsize_t\t\t\t word_count;
        \tuint32_t\t\t spent;
        \tuint32_t\t\t pc;
        \tuint32_t\t\t base;
        \tuint32_t\t\t depth;
        \tuint32_t\t\t ceiling;
        \tsmlm_isa_status_t\t status;
        };

        /* A schedule of spec/isa: its quanta, in order. */
        typedef struct smlm_vector_schedule smlm_vector_schedule_t;

        struct smlm_vector_schedule {
        \tconst char\t\t*name;
        \tconst uint32_t\t\t*quanta;
        \tsize_t\t\t\t count;
        };

        /*
         * One call of a run: its result, the fuel it left, the fuel needed
         * (0 unless out of fuel) and the fuel the process has spent after
         * it, which names the point of the saved state after the call.
         */
        typedef struct smlm_vector_call smlm_vector_call_t;

        struct smlm_vector_call {
        \tuint32_t\t\t left;
        \tuint32_t\t\t needed;
        \tuint32_t\t\t spent;
        \tsmlm_isa_result_t\t result;
        };

        /*
         * A process under a schedule: a call for each quantum, and the
         * count of calls and the fuel spent after the last.
         */
        typedef struct smlm_vector_run smlm_vector_run_t;

        struct smlm_vector_run {
        \tconst smlm_vector_schedule_t\t*schedule;
        \tconst smlm_vector_call_t\t*calls;
        \tsize_t\t\t\t\t call_count;
        \tuint32_t\t\t\t final_calls;
        \tuint32_t\t\t\t final_spent;
        };

        /*
         * A process of spec/isa: its program, every point of its run in order of
         * fuel spent (the first is its start), its runs under every
         * schedule, its entry function, its scratch size and the count of
         * words of its stack, and the payload
         * of its end: the value of its HALT or the count of words its RET
         * returned, or its fault (0 when it does not end that way).
         */
        typedef struct smlm_process_vector smlm_process_vector_t;

        struct smlm_process_vector {
        \tconst char\t\t\t*name;
        \tconst smlm_vector_t\t\t*program;
        \tconst smlm_vector_point_t\t*points;
        \tconst smlm_vector_run_t\t\t*runs;
        \tsize_t\t\t\t\t point_count;
        \tsize_t\t\t\t\t run_count;
        \tuint32_t\t\t\t entry;
        \tuint32_t\t\t\t scratch;
        \tuint32_t\t\t\t stack_words;
        \tuint32_t\t\t\t value;
        \tsmlm_isa_fault_t\t\t fault;
        };

        /*
         * The start of a process of spec/isa whose class has no argument
         * words: its program, its entry function, the count of words of its
         * stack, whether it starts, and, when it does not, the class rule that
         * refuses it.
         */
        typedef struct smlm_start_vector smlm_start_vector_t;

        struct smlm_start_vector {
        \tconst char\t\t\t*name;
        \tconst smlm_vector_t\t\t*program;
        \tuint32_t\t\t\t entry;
        \tuint32_t\t\t\t stack_words;
        \tbool\t\t\t\t starts;
        \tsmlm_isa_class_rule_t\t\t refused;
        };

        static const smlm_start_vector_t smlm_start_vectors[] = {
        #{start_rows.join}};

        #{quanta_arrays.join("\n")}
        static const smlm_vector_schedule_t smlm_vector_schedules[] = {
        #{schedule_rows.join}};

        #{arrays.join("\n")}
        static const smlm_process_vector_t smlm_process_vectors[] = {
        #{rows.join}};

        #endif /* !SMLM_PROCESS_VECTORS_H */
      C
    end

    # A process's arrays: the words and marks of every point, the
    # points, the calls of every run, and the runs.
    def process_arrays(process, index, schedule)
      name = "smlm_process_#{index}"
      out = []
      points = process.points.each_with_index.map do |point, j|
        out << words_array("#{name}_point_#{j}_words", point.words)
        out << words_array("#{name}_point_#{j}_marks", point.marks) unless point.marks.empty?
        marks = point.marks.empty? ? "NULL" : "#{name}_point_#{j}_marks"
        "\t{ #{name}_point_#{j}_words, #{marks}, #{point.words.size}, #{point.spent}, " \
          "#{point.pc}, #{point.base}, #{point.depth}, #{point.ceiling}, #{point.status} },\n"
      end
      out << "static const smlm_vector_point_t #{name}_points[] = {\n#{points.join}};\n"
      runs = process.runs.each_with_index.map do |run, j|
        unless run.calls.empty?
          calls = run.calls.map { "\t{ #{_1.left}, #{_1.needed}, #{_1.spent}, #{_1.result} },\n" }
          out << "static const smlm_vector_call_t #{name}_run_#{j}_calls[] = {\n#{calls.join}};\n"
        end
        list = run.calls.empty? ? "NULL" : "#{name}_run_#{j}_calls"
        "\t{ &smlm_vector_schedules[#{schedule.fetch(run.sched)}], #{list}, #{run.calls.size}, " \
          "#{run.final_calls}, #{run.final_spent} },\n"
      end
      out << "static const smlm_vector_run_t #{name}_runs[] = {\n#{runs.join}};\n"
      out
    end

    def process_row(process, index, program)
      name = "smlm_process_#{index}"
      "\t{\n\t\t.name = \"#{Gen.plain(process.name, origin: 'process name')}\",\n" \
        "\t\t.program = &smlm_vectors[#{program}],\n" \
        "\t\t.points = #{name}_points, .point_count = #{process.points.size},\n" \
        "\t\t.runs = #{name}_runs, .run_count = #{process.runs.size},\n" \
        "\t\t.entry = #{process.entry}, .scratch = #{process.scratch},\n" \
        "\t\t.stack_words = #{process.stack_words},\n" \
        "\t\t.value = #{process.value || 0}, .fault = #{process.fault || 0},\n\t},\n"
    end

    def words_array(name, words)
      lines = words.each_slice(4).map { |s| "\t#{s.map { format('0x%08X,', _1) }.join(' ')}\n" }
      "static const uint32_t #{name}[] = {\n#{lines.join}};\n"
    end

    def arrays(vector, index)
      out = []
      out << bytes_array("table", index, vector.table) unless vector.table.empty?
      out << bytes_array("code", index, vector.code) unless vector.code.empty?
      out << bytes_array("shapes", index, vector.shapes) unless vector.shapes.empty?
      out << bytes_array("constants", index, vector.constants) unless vector.constants.empty?
      out << bytes_array("root_maps", index, vector.root_maps) unless vector.root_maps.empty?
      out << bytes_array("schemas", index, vector.schemas) unless vector.schemas.empty?
      unless vector.maps.empty?
        lines = vector.maps.map { |pc, window, bits| "\t{ .pc = #{pc}, .window = #{window}, .bits = #{bits}u },\n" }
        out << "static const smlm_vector_map_t smlm_vector_#{index}_maps[] = {\n#{lines.join}};\n"
      end
      unless vector.starts.empty?
        lines = vector.starts.each_slice(8).map { |w| "\t#{w.map { "#{_1}," }.join(' ')}\n" }
        out << "static const uint32_t smlm_vector_#{index}_starts[] = {\n#{lines.join}};\n"
      end
      if vector.verdict.first == :admitted && !vector.verdict.last.empty?
        lines = vector.verdict.last.map do |pc, op, a, b, imm, bytes|
          "\t{ .pc = #{pc}, .op = #{op}, .imm = #{imm}, .a = #{a}, .b = #{b}, .bytes = #{bytes} },\n"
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
      shapes = vector.shapes.empty? ? "NULL" : "smlm_vector_#{index}_shapes"
      kind, detail = vector.verdict
      instrs = kind == :admitted && !detail.empty? ? "smlm_vector_#{index}_instrs" : "NULL"
      count = kind == :admitted ? detail.size : 0
      constants = vector.constants.empty? ? "NULL" : "smlm_vector_#{index}_constants"
      starts = vector.starts.empty? ? "NULL" : "smlm_vector_#{index}_starts"
      root_maps = vector.root_maps.empty? ? "NULL" : "smlm_vector_#{index}_root_maps"
      schemas = vector.schemas.empty? ? "NULL" : "smlm_vector_#{index}_schemas"
      maps = vector.maps.empty? ? "NULL" : "smlm_vector_#{index}_maps"
      refusal = kind == :refused ? detail : "{ .kind = SMLM_REFUSAL_FORM }"
      "\t{\n\t\t.name = \"#{Gen.plain(vector.name, origin: 'vector name')}\",\n" \
        "\t\t.table = #{table}, .table_bytes = #{vector.table.size},\n" \
        "\t\t.code = #{code}, .code_bytes = #{vector.code.size},\n" \
        "\t\t.shapes = #{shapes}, .shapes_bytes = #{vector.shapes.size},\n" \
        "\t\t.constants = #{constants}, .constants_bytes = #{vector.constants.size},\n" \
        "\t\t.starts = #{starts}, .start_count = #{vector.starts.size},\n" \
        "\t\t.root_maps = #{root_maps}, .root_maps_bytes = #{vector.root_maps.size},\n" \
        "\t\t.schemas = #{schemas}, .schemas_bytes = #{vector.schemas.size},\n" \
        "\t\t.maps = #{maps}, .map_count = #{vector.maps.size},\n" \
        "\t\t.instrs = #{instrs}, .instr_count = #{count},\n" \
        "\t\t.refusal = #{refusal},\n" \
        "\t\t.role = #{c_name('smlm_isa_role', vector.role)},\n" \
        "\t\t.verdict = #{c_name('smlm_vector', kind)},\n" \
        "#{verifier_fields(vector.verifier)}\t},\n"
    end

    def verifier_fields(verifier)
      case verifier
      in nil then ""
      in [:verified] then "\t\t.verified = true,\n"
      in [:breach, rule, fn, pc]
        "\t\t.breach = { .kind = SMLM_BREACH_INSTRUCTION, .instruction = {\n" \
          "\t\t    .rule = #{c_name('smlm_isa_verifier_rule', rule)},\n" \
          "\t\t    .function = #{braced(fn)}, .pc = #{braced(pc)} } },\n"
      in [:constant, rule, offset]
        "\t\t.breach = { .kind = SMLM_BREACH_CONSTANT, .constant = {\n" \
          "\t\t    .rule = #{c_name('smlm_image_constant_rule', rule)},\n" \
          "\t\t    .offset = #{offset} } },\n"
      end
    end

    def main(argv, err:)
      unless argv.size == 1
        err.puts "usage: vectors.rb DIR"
        return 2
      end

      Gen.write(argv.first, render(vectors, processes, starts, schedules))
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
