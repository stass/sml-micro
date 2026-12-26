# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Run from the repository root:
#   ruby -I tools/strata/lib tools/gen/test_gen.rb
# Needs a C compiler ($CC, else cc) and ocamlopt. Scratch directories go
# under TMPDIR, which `make check C=gen` points into the build directory.
#
# The generated C and OCaml are compiled and run: each prints its tables,
# and the lines must be the rows of the checked Strata model, read here
# from the engine and the relations' declarations, not from the generator.

require "minitest/autorun"
require "fileutils"
require "open3"
require "tmpdir"
require_relative "gen"

class TestGen < Minitest::Test
  ROOT = File.expand_path("../..", __dir__)
  GEN = File.join(__dir__, "gen.rb")
  CC = ENV.fetch("CC", "cc")
  C_FLAGS = %w[-std=c23 -pedantic -Werror -Wall -Wextra -Wconversion
               -Wsign-conversion -Wshadow].freeze
  # The compiler flag set of the project's OCaml.
  OCAML_FLAGS = %w[-w @a-40-42-58 -strict-sequence -strict-formats
                   -short-paths -g].freeze

  Spec = Data.define(:source, :program, :model)

  # The specifications rendered in language.
  def specs(language = "c")
    @specs ||= Gen::SOURCES.map do |source|
      program = source.program(ROOT)
      Spec.new(source:, program:, model: program.database.check!)
    end
    @specs.select { _1.source.languages.include?(language) }
  end

  def run!(*argv, chdir: Dir.pwd)
    out, err, status = Open3.capture3(*argv, chdir:)
    assert status.success?, "#{argv.join(' ')} failed:\n#{err}#{out}"
    out
  end

  def generate(language, dir) = run!(RbConfig.ruby, GEN, language, dir)

  def tree(dir)
    Dir.children(dir).sort.map { [_1, File.binread(File.join(dir, _1))] }
  end

  # ---- the expected tables, from the engine -------------------------------

  # One line per constant, enumeration count and row, layout and field,
  # with every column of a row in declaration order. A symbol, including a
  # reference into another enumeration, prints as its name.
  def expected(language = "c")
    specs(language).flat_map do |spec|
      s = spec.source.spec
      m = spec.model
      constants = constant_rows(spec).map(&:to_h)
      [*constants.map { "#{s} constant #{_1[:name]} #{_1[:value]}" },
       *spec.source.enums.flat_map { enum_lines(spec, _1, language) },
       *layout_names(spec).flat_map { layout_lines(spec, _1) }]
    end.sort
  end

  # The C table leaves out the rows that the runtime has no step for.
  def enum_lines(spec, enum, language)
    rows = enum_rows(spec, enum)
    rows = running(spec, enum, rows) if language == "c"
    prefix = "#{spec.source.spec} #{enum.relation}"
    ["#{spec.source.spec} count #{enum.relation} #{rows.size}",
     *rows.map { |row| "#{prefix} #{row.map { "#{_1}=#{_2}" }.join(' ')}" }]
  end

  def running(spec, enum, rows)
    return rows unless enum.without_step

    stepless = spec.model.rows(enum.without_step).map(&:mnemonic)
    rows.reject { stepless.include?(_1.fetch(:mnemonic)) }
  end

  # The C header's lines beside `expected`: its list macros, which the
  # OCaml modules do not have.
  def c_expected
    lists = specs.flat_map do |spec|
      spec.source.enums.flat_map { list_lines(spec, _1) }
    end
    encoded = specs.flat_map do |spec|
      encoded_layouts(spec).map { encoded_line(spec, *_1) }
    end
    (expected + lists + encoded + specs.flat_map { text_lines(_1) }).sort
  end

  # The fields of each kind's line in the text form, from the model: each
  # field's text name, place, offset, size, most bytes carried, form and
  # one past its greatest named code, then each named code.
  def text_lines(spec)
    return [] unless spec.source.layouts == :indexed

    s = spec.source.spec
    m = spec.model
    m.rows(:text_field).flat_map do |row|
      code = m.rows(:kind, name: row.kind).first.code
      field = m.rows(:field, layout: row.layout, name: row.field).first
      offset = m.rows(:offset, layout: row.layout, index: field.index).first.offset
      carried = field.type == :bytes
      size = carried ? 0 : m.rows(:width, type: field.type).first.bytes
      carry = carried ? m.rows(:max_carry, layout: row.layout).first.bytes : 0
      form = m.rows(:field_form, layout: row.layout, field: row.field).first.form
      named = m.rows(:enum_value, layout: row.layout, field: row.field).to_a
      codes = named.empty? ? 0 : named.map(&:code).max + 1
      ["#{s} text_field #{code} #{row.position} name=#{row.name} " \
       "header=#{row.layout == :header ? 1 : 0} offset=#{offset} size=#{size} " \
       "max_carry=#{carry} form=#{form} codes=#{codes}",
       *named.map { "#{s} text_code #{code} #{row.position} #{_1.code} #{_1.name}" }]
    end
  end

  # The layouts of a specification with encoders, each with its fields of
  # fixed size as [name, offset, size].
  def encoded_layouts(spec)
    return [] unless spec.source.layouts == :indexed

    layout_names(spec).filter_map do |name|
      fixed = layout_facts(spec, name).last.select(&:last)
      [name, fixed] unless fixed.empty?
    end
  end

  # Byte b of field i of every encoded layout holds 16 * i + b + 1, so a
  # field stored at another offset or width, or a byte left unwritten (the
  # driver fills the buffer with 0xAA first), gives another line.
  def encoded_value(index, size) = (0...size).sum { ((16 * index + _1 + 1) & 0xFF) << (8 * _1) }

  def encoded_line(spec, name, fixed)
    bytes = Array.new(layout_facts(spec, name).first, 0xAA)
    fixed.each_with_index do |(_, offset, size), i|
      size.times { bytes[offset + _1] = (16 * i + _1 + 1) & 0xFF }
    end
    "#{spec.source.spec} encoded #{name} #{bytes.map { format('%02X', _1) }.join}"
  end

  # The C list macros of an enumeration keyed by a byte: each member's
  # value and lower-case name, the count of entries by key, and each
  # member's key at its own position.
  def list_lines(spec, enum)
    s = spec.source.spec
    rows = running(spec, enum, spec.model.rows(enum.relation).map(&:to_h))
    lines = rows.each_with_index.map do |row, i|
      value = enum.key ? row.fetch(enum.key) : i + 1
      name = row.fetch(enum.name).to_s.downcase.split(/[^a-z0-9]+/)
      "#{s} list #{enum.relation} #{value} #{name.reject(&:empty?).join('_')}"
    end
    return lines unless byte_key?(spec, enum)

    keys = rows.map { "#{s} by_key #{enum.relation} #{_1.fetch(enum.key)}" }
    [*lines, "#{s} by_key #{enum.relation} entries 256",
     *keys.map { "#{_1} #{_1.split.last}" }]
  end

  def byte_key?(spec, enum)
    enum.key && spec.program[enum.relation].find_column(enum.key).type in
      Strata::Interval[low: 0, high: 255]
  end

  # The rows of an enumeration, with the columns the generator adds to one
  # whose members name layouts: the layout's fixed bytes, and whether it
  # carries bytes, as 0 or 1.
  def enum_rows(spec, enum)
    m = spec.model
    m.rows(enum.relation).map(&:to_h).map do |row|
      next row unless enum.of_layouts

      layout = row.fetch(enum.name)
      row.merge(fixed_bytes: m.rows(:fixed_bytes, layout:).first.bytes,
                carries: m.rows(:carry, layout:).count)
    end
  end

  Extra = Data.define(:name, :type)
  LAYOUT_EXTRAS = [Extra.new(name: :fixed_bytes, type: :integer),
                   Extra.new(name: :carries, type: :flag)].freeze

  def enum_columns(spec, enum)
    [*spec.program[enum.relation].columns, *(LAYOUT_EXTRAS if enum.of_layouts)]
  end

  def enum_relation?(spec, relation)
    spec.source.enums.any? { _1.relation == relation }
  end

  # The layouts a specification's tables hold: none, or every layout.
  def layout_names(spec)
    m = spec.model
    case spec.source.layouts
    in false then []
    in :sized | :indexed then m.rows(:layout).map(&:name)
    end
  end

  # A layout's fixed size, the most bytes it carries (nil if none), and its
  # fields as [name, offset, size], size nil for carried bytes.
  def layout_facts(spec, name)
    m = spec.model
    if spec.source.layouts == :sized
      layout = m.rows(:layout, name:).first
      fields = m.rows(:field, layout: name).map { [_1.name, _1.offset, _1.size] }
      return [layout.bytes, nil, fields]
    end

    fields = m.rows(:field, layout: name).map do |f|
      size = f.type == :bytes ? nil : m.rows(:width, type: f.type).first.bytes
      [f.name, m.rows(:offset, layout: name, index: f.index).first.offset, size]
    end
    [m.rows(:fixed_bytes, layout: name).first.bytes,
     m.rows(:max_carry, layout: name).first&.bytes, fields]
  end

  def layout_lines(spec, name)
    s = spec.source.spec
    size, carry, fields = layout_facts(spec, name)
    ["#{s} layout #{name} #{size}",
     *("#{s} max_carry #{name} #{carry}" if carry),
     *fields.map { |f, o, z| "#{s} field #{name} #{f} #{o} #{z || 'carried'}" },
     *layout_codes(spec, name).map { |f, c, v| "#{s} code #{name} #{f} #{c} #{v}" }]
  end

  # The named codes of a layout's enumerated fields, as [field, name, value].
  def layout_codes(spec, name)
    return [] unless spec.source.layouts == :indexed

    spec.model.rows(:enum_value, layout: name).map { [_1.field, _1.name, _1.code] }
  end

  # ---- determinism and the owned directory --------------------------------

  def test_two_runs_are_byte_identical
    Dir.mktmpdir do |tmp|
      %w[c ocaml].each do |language|
        generate(language, "#{tmp}/#{language}-1")
        generate(language, "#{tmp}/#{language}-2")
        assert_equal tree("#{tmp}/#{language}-1"),
                     tree("#{tmp}/#{language}-2")
      end
    end
  end

  def test_owns_its_directory
    Dir.mktmpdir do |tmp|
      dir = "#{tmp}/c"
      generate("c", dir)
      header = File.join(dir, "smlm_isa.h")
      File.utime(Time.at(0), Time.at(0), header)
      File.write(File.join(dir, "stale.h"), "")
      generate("c", dir)
      assert_equal %w[.gitignore smlm_bluetooth.h smlm_budget.h smlm_codec.h smlm_image.h smlm_isa.h smlm_loop.h smlm_ops.h smlm_run.h smlm_sched.h smlm_slot.h smlm_trace.h],
                   Dir.children(dir).sort
      assert_equal Gen::OWNED, File.read(File.join(dir, ".gitignore"))
      assert_equal Time.at(0), File.mtime(header),
                   "an unchanged file is rewritten"
    end
  end

  # A directory with a plain `*` .gitignore belongs to someone else.
  def test_refuses_a_directory_it_does_not_own
    Dir.mktmpdir do |tmp|
      File.write("#{tmp}/.gitignore", "*\n")
      File.write("#{tmp}/keep", "")
      _, err, status = Open3.capture3(RbConfig.ruby, GEN, "c", tmp)
      assert_equal [1, %w[.gitignore keep]],
                   [status.exitstatus, Dir.children(tmp).sort], err
    end
  end

  # ---- C ------------------------------------------------------------------

  def test_c_compiles_and_agrees_with_the_specifications
    Dir.mktmpdir do |tmp|
      generate("c", "#{tmp}/gen")
      includes = specs.map { "#include \"smlm_#{_1.source.spec}.h\"\n" }.join
      File.write("#{tmp}/freestanding.c", includes)
      run!(CC, *C_FLAGS, "-ffreestanding", "-I", "gen", "-fsyntax-only",
           "freestanding.c", chdir: tmp)
      File.write("#{tmp}/driver.c", c_driver(includes))
      run!(CC, *C_FLAGS, "-I", "gen", "-o", "driver", "driver.c",
           chdir: tmp)
      lines = run!("./driver", chdir: tmp).lines(chomp: true).sort
      assert_equal c_expected, lines
    end
  end

  # A program printing what the headers say, in the lines of `expected`.
  # Each lookup is tried over the whole range of its key column (one past
  # the stated keys for an unbounded column, one past the members for an
  # enumeration without a key), and a key column prints the value looked
  # up, not the one returned: a lookup that answers for the wrong value
  # prints a line no row expects.
  def c_driver(includes)
    body = specs.flat_map do |spec|
      p = "smlm_#{spec.source.spec}"
      constants = constant_rows(spec)
      [*constants.map { c_constant_line(spec, _1, p) },
       *spec.source.enums.map { c_enum_lines(spec, _1, p) },
       *layout_names(spec).map { c_layout_lines(spec, _1, p) },
       *(c_text_lines(p) if spec.source.layouts == :indexed)]
    end
    <<~C
      #include <stdio.h>
      #include <string.h>

      #{includes}
      #{c_first_helpers.join("\n")}
      int
      main(void)
      {
      #{body.join.chomp}
      \treturn (0);
      }
    C
  end

  def constant_rows(spec) = [*spec.source.constants, *spec.source.texts].flat_map { spec.model.rows(_1).to_a }

  def c_constant_line(spec, row, p)
    format, cast = row.value.is_a?(String) ? ["%s", ""] : ["%lld", "(long long)"]
    "\tprintf(\"#{spec.source.spec} constant #{row.name} #{format}\\n\", " \
      "#{cast}#{p.upcase}_#{row.name.upcase});\n"
  end

  # For each enumeration a column refers to, a function giving the first
  # column of a member's row, which is what the model holds in a reference.
  def c_first_helpers
    specs.flat_map do |spec|
      p = "smlm_#{spec.source.spec}"
      columns = spec.source.enums.flat_map { spec.program[_1.relation].columns }
      targets = columns.map(&:type).grep(Strata::Domain).map(&:relation)
      spec.source.enums.select { targets.include?(_1.relation) }.map do |enum|
        rel = enum.relation
        first = spec.program[rel].columns.first
        type = text?(first) ? "const char *" : "long long"
        # A member of an enumeration keyed by a byte-sized column is its
        # key, which its lookup takes as a uint8_t.
        key = enum.key && spec.program[rel].find_column(enum.key).type
        arg = (key in Strata::Interval[low: 0.., high: ..255]) ? "(uint8_t)v" : "v"
        <<~C
          static #{type}
          first_#{spec.source.spec}_#{rel}(#{p}_#{rel}_t v)
          {
          \t#{p}_#{rel}_info_t info;

          \tif (!#{p}_#{rel}_lookup(#{arg}, &info))
          \t\treturn (0);
          \treturn ((#{type})info.#{first.name});
          }
        C
      end
    end
  end

  def c_enum_lines(spec, enum, p)
    rel = enum.relation
    low, high, arg = c_key_range(spec, enum, p)
    fields = enum_columns(spec, enum).map do |column|
      expr = column.name == enum.key ? "k" : "info.#{column.name}"
      c_field(spec, column, expr)
    end
    formats = fields.map(&:first).join(" ")
    count = "#{p.upcase}_#{rel.upcase}_COUNT"
    <<~C
      \tprintf("#{spec.source.spec} count #{rel} %d\\n", #{count});
      \tfor (long long k = #{low}; k <= #{high}; k++) {
      \t\t#{p}_#{rel}_info_t info;

      \t\tif (#{p}_#{rel}_lookup(#{arg}, &info))
      \t\t\tprintf("#{spec.source.spec} #{rel} #{formats}\\n",
      \t\t\t    #{fields.map(&:last).join(', ')});
      \t}
      #{c_list_lines(spec, enum, p).chomp}
    C
  end

  # Prints what the list macros hold, in the lines of list_lines.
  def c_list_lines(spec, enum, p)
    s = spec.source.spec
    rel = enum.relation
    macro = "#{p.upcase}_#{rel.upcase}"
    list = <<~C
      #define LIST_LINE(e, name) \\
      \tprintf("#{s} list #{rel} %lld %s\\n", (long long)(e), #name);
      \t#{macro}_LIST(LIST_LINE)
      #undef LIST_LINE
    C
    return list unless byte_key?(spec, enum)

    list + <<~C
      #define BY_KEY(e, name) (long long)(e),
      #define NONE(byte) -1LL,
      \t{
      \t\tstatic const long long by[] = {
      \t\t\t#{macro}_BY_#{enum.key.upcase}(BY_KEY, NONE)
      \t\t};

      \t\tprintf("#{s} by_key #{rel} entries %zu\\n", sizeof(by) / sizeof(by[0]));
      \t\tfor (size_t b = 0; b < sizeof(by) / sizeof(by[0]); b++)
      \t\t\tif (by[b] >= 0)
      \t\t\t\tprintf("#{s} by_key #{rel} %zu %lld\\n", b, by[b]);
      \t}
      #undef BY_KEY
      #undef NONE
    C
  end

  # The values a lookup is tried on, and the argument converting one.
  def c_key_range(spec, enum, p)
    rel = enum.relation
    unless enum.key
      return [0, spec.model.rows(rel).count + 1, "(#{p}_#{rel}_t)k"]
    end

    case spec.program[rel].find_column(enum.key).type
    in Strata::Interval[low:, high:] then [low, high, "(#{c_int(low, high)})k"]
    in :integer
      keys = spec.model.rows(rel).map { _1.to_h.fetch(enum.key) }
      [keys.min - 1, keys.max + 1, "(int32_t)k"]
    end
  end

  # A printf conversion and its argument for one column. A reference
  # prints the first column of the row it points to.
  def c_field(spec, column, expr)
    case column.type
    in :string | :symbol then ["#{column.name}=%s", expr]
    in Strata::Domain[relation:] unless enum_relation?(spec, relation)
      ["#{column.name}=%s", expr]
    in Strata::Domain[relation:]
      first = spec.program[relation].columns.first
      format = text?(first) ? "%s" : "%lld"
      ["#{column.name}=#{format}",
       "first_#{spec.source.spec}_#{relation}(#{expr})"]
    else ["#{column.name}=%lld", "(long long)#{expr}"]
    end
  end

  def text?(column) = %i[string symbol].include?(column.type)

  def c_int(low, high)
    "#{low.negative? ? '' : 'u'}int#{[8, 16, 32, 64].find { high < 2**_1 }}_t"
  end

  def c_layout_lines(spec, layout, p)
    s = spec.source.spec
    name = "#{p.upcase}_#{layout.upcase}"
    _, carry, facts = layout_facts(spec, layout)
    fields = facts.map do |field, _, size|
      macro = "#{name}_#{field.upcase}"
      next "\tprintf(\"#{s} field #{layout} #{field} %d carried\\n\", #{macro}_OFFSET);\n" unless size

      "\tprintf(\"#{s} field #{layout} #{field} %d %d\\n\", " \
        "#{macro}_OFFSET, #{macro}_SIZE);\n"
    end
    carried = carry ? "\tprintf(\"#{s} max_carry #{layout} %d\\n\", #{name}_MAX_CARRY);\n" : ""
    codes = layout_codes(spec, layout).map do |field, code, _|
      "\tprintf(\"#{s} code #{layout} #{field} #{code} %u\\n\", " \
        "#{name}_#{field.upcase}_#{code.upcase});\n"
    end
    "\tprintf(\"#{s} layout #{layout} %d\\n\", #{name}_SIZE);\n" \
      "#{carried}#{fields.join}#{codes.join}#{c_encoded_lines(spec, layout, p)}"
  end

  # Every field of every kind's line, and the name of every code from 0 to
  # one past the field's greatest, so a name a field does not have, or a
  # field past a line's last, prints a line no row expects.
  def c_text_lines(p)
    <<~C
      \tfor (unsigned k = 0; k <= UINT8_MAX; k++) {
      \t\tfor (size_t at = 0; at < 64; at++) {
      \t\t\t#{p}_text_field_t f;
      \t\t\t#{p}_value_form_info_t form = { .name = "none" };

      \t\t\tif (!#{p}_text_field((uint8_t)k, at, &f))
      \t\t\t\tcontinue;
      \t\t\t(void)#{p}_value_form_lookup(f.form, &form);
      \t\t\tprintf("trace text_field %u %zu name=%s header=%d offset=%d "
      \t\t\t    "size=%d max_carry=%d form=%s codes=%u\\n", k, at, f.name,
      \t\t\t    f.header, f.offset, f.size, f.max_carry, form.name, f.codes);
      \t\t\tfor (uint64_t v = 0; v <= f.codes + 1; v++) {
      \t\t\t\tconst char *name = #{p}_text_code((uint8_t)k, at, v);

      \t\t\t\tif (name != NULL)
      \t\t\t\t\tprintf("trace text_code %u %zu %llu %s\\n", k, at, (unsigned long long)v, name);
      \t\t\t}
      \t\t}
      \t}
    C
  end

  # Stores the values of encoded_value with the layout's encoder into a
  # buffer of 0xAA and prints it.
  def c_encoded_lines(spec, layout, p)
    fixed = encoded_layouts(spec).find { _1.first == layout }&.last
    return "" unless fixed

    octets = spec.model.rows(:field, layout:).select { spec.model.rows(:octets, type: _1.type).any? }.map(&:name)
    values = fixed.each_with_index.map do |(field, _, size), i|
      next ".#{field} = { #{(0...size).map { (16 * i + _1 + 1) & 0xFF }.join(', ')} }" if octets.include?(field)

      ".#{field} = #{encoded_value(i, size)}u"
    end
    <<~C
      \t{
      \t\tuint8_t out[#{p.upcase}_#{layout.upcase}_SIZE];
      \t\tconst #{p}_#{layout}_fields_t v = { #{values.join(', ')} };

      \t\tmemset(out, 0xAA, sizeof out);
      \t\t#{p}_put_#{layout}(out, &v);
      \t\tprintf("#{spec.source.spec} encoded #{layout} ");
      \t\tfor (size_t i = 0; i < sizeof out; i++)
      \t\t\tprintf("%02X", out[i]);
      \t\tprintf("\\n");
      \t}
    C
  end

  # ---- OCaml --------------------------------------------------------------

  def test_ocaml_compiles_and_agrees_with_the_specifications
    Dir.mktmpdir do |tmp|
      generate("ocaml", "#{tmp}/gen")
      units = specs("ocaml").flat_map do |spec|
        %w[_types.mli .mli .ml].map { "gen/#{spec.source.spec}#{_1}" }
      end
      File.write("#{tmp}/driver.mli", "")
      File.write("#{tmp}/driver.ml", ocaml_driver)
      run!("ocamlopt", *OCAML_FLAGS, "-I", "gen", "-o", "driver", *units,
           "driver.mli", "driver.ml", chdir: tmp)
      lines = run!("./driver", chdir: tmp).lines(chomp: true).sort
      assert_equal expected("ocaml"), lines
    end
  end

  # A program printing what the modules say, in the lines of `expected`. It
  # walks each enumeration's list; for one with a key it also checks that
  # the key's inverse finds each member, and finds exactly the members over
  # the key's range (one past the stated keys for an unbounded column).
  def ocaml_driver
    body = specs("ocaml").flat_map do |spec|
      s = spec.source.spec
      m = s.to_s.capitalize
      constants = constant_rows(spec)
      [*constants.map do
         "  Printf.printf \"#{s} constant #{_1.name} #{_1.value.is_a?(String) ? "%s" : "%d"}\\n\" #{m}.#{_1.name};\n"
       end,
       *spec.source.enums.map { ocaml_enum_lines(spec, _1, m) },
       *layout_names(spec).map { ocaml_layout_lines(spec, _1, m) }]
    end
    "let () =\n#{body.join}  ()\n"
  end

  def ocaml_enum_lines(spec, enum, m)
    s = spec.source.spec
    rel = enum.relation
    fields = enum_columns(spec, enum).map do
      # A key is a number, also where it is one of only two.
      _1.name == enum.key ? ["#{_1.name}=%d", "i.#{_1.name}"] : ocaml_field(spec, _1, "i.#{_1.name}", m)
    end
    inverse = ""
    range = ""
    if enum.key
      of_key = "#{m}.#{rel}_of_#{enum.key}"
      low, high = ocaml_key_range(spec, enum)
      inverse = "      assert (#{of_key} i.#{enum.key} = Some x);\n"
      range = "  assert (List.length (List.filter_map #{of_key}\n" \
              "    (List.init #{high - low + 1} (fun k -> k + (#{low}))))\n" \
              "    = #{m}.#{rel}_count);\n"
    end
    <<~ML
      \  Printf.printf "#{s} count #{rel} %d\\n" #{m}.#{rel}_count;
      \  assert (List.length #{m}.#{rel}_list = #{m}.#{rel}_count);
      #{range.chomp}
      \  List.iter
      \    (fun (x : #{m}.#{rel}) ->
      \      let (i : #{m}.#{rel}_info) = #{m}.#{rel}_info x in
      #{inverse.chomp}
      \      Printf.printf "#{s} #{rel} #{fields.map(&:first).join(' ')}\\n"
      #{fields.map { "        (#{_1.last})" }.join("\n")})
      \    #{m}.#{rel}_list;
    ML
  end

  def ocaml_key_range(spec, enum)
    rel = enum.relation
    case spec.program[rel].find_column(enum.key).type
    in Strata::Interval[low:, high:] then [low, high]
    in :integer
      keys = spec.model.rows(rel).map { _1.to_h.fetch(enum.key) }
      [keys.min - 1, keys.max + 1]
    end
  end

  # A format and its argument for one column of i. A reference prints the
  # first column of the row it points to.
  def ocaml_field(spec, column, expr, m)
    case column.type
    in :string | :symbol then ["#{column.name}=%s", expr]
    in Strata::Interval[low: 0, high: 1] | :flag
      ["#{column.name}=%d", "Bool.to_int #{expr}"]
    in Strata::Domain[relation:] unless enum_relation?(spec, relation)
      ["#{column.name}=%s", expr]
    in Strata::Domain[relation:]
      first = spec.program[relation].columns.first
      target = "(#{m}.#{relation}_info #{expr}).#{first.name}"
      format, arg = ocaml_field(spec, first, target, m)
      [format.sub(/\A\w+=/, "#{column.name}="), arg]
    else ["#{column.name}=%d", expr]
    end
  end

  def ocaml_layout_lines(spec, layout, m)
    s = spec.source.spec
    _, carry, facts = layout_facts(spec, layout)
    fields = facts.map do |field, _, size|
      value = "#{m}.#{layout}_#{field}"
      next "  Printf.printf \"#{s} field #{layout} #{field} %d carried\\n\" #{value}_offset;\n" unless size

      "  Printf.printf \"#{s} field #{layout} #{field} %d %d\\n\"" \
        " #{value}.offset #{value}.size;\n"
    end
    carried = carry ? "  Printf.printf \"#{s} max_carry #{layout} %d\\n\" #{m}.#{layout}_max_carry;\n" : ""
    codes = layout_codes(spec, layout).map do |field, code, _|
      "  Printf.printf \"#{s} code #{layout} #{field} #{code} %d\\n\" " \
        "#{m}.#{layout}_#{field}_#{code};\n"
    end
    "  Printf.printf \"#{s} layout #{layout} %d\\n\" " \
      "#{m}.#{layout}_size;\n#{carried}#{fields.join}#{codes.join}"
  end

  # ---- generator-side checks ----------------------------------------------

  # Seeded fault: text the generator would copy into a comment or a string
  # literal must not be able to end it.
  def test_refuses_text_that_could_end_a_comment
    source = Gen::SOURCES.find { _1.spec == :image }
    stated = File.read(File.join(ROOT, source.path))
    patched = stated.sub('meaning: "Zero in version 1."',
                         'meaning: "Zero */ in version 1."')
    refute_equal stated, patched
    program = source.program(ROOT, text: patched)
    error = assert_raises(Gen::Error) { Gen::Reader.read(source, program) }
    assert_match(/\Afield directory_record flags: /, error.message)
  end
end
