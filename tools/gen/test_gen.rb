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
  # The flag set of docs/ocaml-style.md, "Compiler flags".
  OCAML_FLAGS = %w[-w @a-40-42-58 -strict-sequence -strict-formats
                   -short-paths -g].freeze

  Spec = Data.define(:source, :program, :model)

  def specs
    @specs ||= Gen::SOURCES.map do |source|
      program = source.program(ROOT)
      Spec.new(source:, program:, model: program.database.check!)
    end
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
  def expected
    specs.flat_map do |spec|
      s = spec.source.spec
      m = spec.model
      constants = m.rows(spec.source.constants).map(&:to_h)
      layouts = spec.source.layouts ? m.rows(:layout).to_a : []
      [*constants.map { "#{s} constant #{_1[:name]} #{_1[:value]}" },
       *spec.source.enums.flat_map { enum_lines(spec, _1) },
       *layouts.flat_map { layout_lines(s, m, _1) }]
    end.sort
  end

  def enum_lines(spec, enum)
    rows = enum_rows(spec, enum)
    prefix = "#{spec.source.spec} #{enum.relation}"
    ["#{spec.source.spec} count #{enum.relation} #{rows.size}",
     *rows.map { |row| "#{prefix} #{row.map { "#{_1}=#{_2}" }.join(' ')}" }]
  end

  # The C header's lines beside `expected`: its list macros, which the
  # OCaml modules do not have.
  def c_expected
    lists = specs.flat_map do |spec|
      spec.source.enums.flat_map { list_lines(spec, _1) }
    end
    (expected + lists).sort
  end

  # The C list macros of an enumeration keyed by a byte: each member's
  # value and lower-case name, the count of entries by key, and each
  # member's key at its own position.
  def list_lines(spec, enum)
    return [] unless byte_key?(spec, enum)

    s = spec.source.spec
    rows = spec.model.rows(enum.relation).map(&:to_h)
    lines = rows.each_with_index.map do |row, i|
      value = enum.key ? row.fetch(enum.key) : i + 1
      name = row.fetch(enum.name).to_s.downcase.split(/[^a-z0-9]+/)
      "#{s} list #{enum.relation} #{value} #{name.reject(&:empty?).join('_')}"
    end
    keys = rows.map { "#{s} by_key #{enum.relation} #{_1.fetch(enum.key)}" }
    [*lines, "#{s} by_key #{enum.relation} entries 256",
     *keys.map { "#{_1} #{_1.split.last}" }]
  end

  def byte_key?(spec, enum)
    enum.key && spec.program[enum.relation].find_column(enum.key).type in
      Strata::Interval[low: 0, high: 255]
  end

  # An enumeration's rows, each with the columns of its details after its
  # own: the details' rows joined here on their first column, by the
  # engine's query, not by the generator's reader.
  def enum_rows(spec, enum)
    first = spec.program[enum.relation].columns.first.name
    spec.model.rows(enum.relation).map do |row|
      enum.details.reduce(row.to_h) do |cells, detail|
        key = spec.program[detail].columns.first.name
        joined = spec.model.rows(detail, key => cells.fetch(first)).to_a
        assert_equal 1, joined.size, "#{detail} rows for #{cells.fetch(first)}"
        cells.merge(joined.first.to_h.except(key))
      end
    end
  end

  # An enumeration's declared columns, then each detail's after its first.
  def enum_columns(spec, enum)
    spec.program[enum.relation].columns +
      enum.details.flat_map { spec.program[_1].columns.drop(1) }
  end

  def layout_lines(s, m, layout)
    fields = m.rows(:field, layout: layout.name).map do
      "#{s} field #{layout.name} #{_1.name} #{_1.offset} #{_1.size}"
    end
    ["#{s} layout #{layout.name} #{layout.bytes}", *fields]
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
      assert_equal %w[.gitignore smlm_image.h smlm_isa.h],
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
      constants = spec.model.rows(spec.source.constants).map(&:name)
      layouts = spec.source.layouts ? spec.model.rows(:layout).to_a : []
      [*constants.map { c_constant_line(spec, _1, p) },
       *spec.source.enums.map { c_enum_lines(spec, _1, p) },
       *layouts.map { c_layout_lines(spec, _1, p) }]
    end
    <<~C
      #include <stdio.h>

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

  def c_constant_line(spec, name, p)
    "\tprintf(\"#{spec.source.spec} constant #{name} %lld\\n\", " \
      "(long long)#{p.upcase}_#{name.upcase});\n"
  end

  # For each enumeration a column refers to, a function giving the first
  # column of a member's row, which is what the model holds in a reference.
  def c_first_helpers
    specs.flat_map do |spec|
      p = "smlm_#{spec.source.spec}"
      columns = spec.source.enums.flat_map { enum_columns(spec, _1) }
      targets = columns.map(&:type).grep(Strata::Domain).map(&:relation)
      spec.source.enums.select { targets.include?(_1.relation) }.map do |enum|
        rel = enum.relation
        first = spec.program[rel].columns.first
        type = text?(first) ? "const char *" : "long long"
        <<~C
          static #{type}
          first_#{spec.source.spec}_#{rel}(#{p}_#{rel}_t v)
          {
          \t#{p}_#{rel}_info_t info;

          \tif (!#{p}_#{rel}_lookup(v, &info))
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
    return "" unless byte_key?(spec, enum)

    s = spec.source.spec
    rel = enum.relation
    macro = "#{p.upcase}_#{rel.upcase}"
    list = <<~C
      #define LIST_LINE(e, name) \\
      \tprintf("#{s} list #{rel} %lld %s\\n", (long long)(e), #name);
      \t#{macro}_LIST(LIST_LINE)
      #undef LIST_LINE
    C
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
    name = "#{p.upcase}_#{layout.name.upcase}"
    fields = spec.model.rows(:field, layout: layout.name).map do |field|
      macro = "#{name}_#{field.name.upcase}"
      "\tprintf(\"#{s} field #{layout.name} #{field.name} %d %d\\n\", " \
        "#{macro}_OFFSET, #{macro}_SIZE);\n"
    end
    "\tprintf(\"#{s} layout #{layout.name} %d\\n\", #{name}_SIZE);\n" \
      "#{fields.join}"
  end

  # ---- OCaml --------------------------------------------------------------

  def test_ocaml_compiles_and_agrees_with_the_specifications
    Dir.mktmpdir do |tmp|
      generate("ocaml", "#{tmp}/gen")
      units = specs.flat_map do |spec|
        %w[_types.mli .mli .ml].map { "gen/#{spec.source.spec}#{_1}" }
      end
      File.write("#{tmp}/driver.mli", "")
      File.write("#{tmp}/driver.ml", ocaml_driver)
      run!("ocamlopt", *OCAML_FLAGS, "-I", "gen", "-o", "driver", *units,
           "driver.mli", "driver.ml", chdir: tmp)
      lines = run!("./driver", chdir: tmp).lines(chomp: true).sort
      assert_equal expected, lines
    end
  end

  # A program printing what the modules say, in the lines of `expected`. It
  # walks each enumeration's list; for one with a key it also checks that
  # the key's inverse finds each member, and finds exactly the members over
  # the key's range (one past the stated keys for an unbounded column).
  def ocaml_driver
    body = specs.flat_map do |spec|
      s = spec.source.spec
      m = s.to_s.capitalize
      constants = spec.model.rows(spec.source.constants).map(&:name)
      layouts = spec.source.layouts ? spec.model.rows(:layout).to_a : []
      [*constants.map do
         "  Printf.printf \"#{s} constant #{_1} %d\\n\" #{m}.#{_1};\n"
       end,
       *spec.source.enums.map { ocaml_enum_lines(spec, _1, m) },
       *layouts.map { ocaml_layout_lines(spec, _1, m) }]
    end
    "let () =\n#{body.join}  ()\n"
  end

  def ocaml_enum_lines(spec, enum, m)
    s = spec.source.spec
    rel = enum.relation
    fields = enum_columns(spec, enum).map do
      ocaml_field(spec, _1, "i.#{_1.name}", m)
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
    in Strata::Interval[low: 0, high: 1]
      ["#{column.name}=%d", "Bool.to_int #{expr}"]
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
    fields = spec.model.rows(:field, layout: layout.name).map do |field|
      value = "#{m}.#{layout.name}_#{field.name}"
      "  Printf.printf \"#{s} field #{layout.name} #{field.name} %d %d\\n\"" \
        " #{value}.offset #{value}.size;\n"
    end
    "  Printf.printf \"#{s} layout #{layout.name} %d\\n\" " \
      "#{m}.#{layout.name}_size;\n#{fields.join}"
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

  # Seeded fault: a detail that a specification declares `lone` and leaves
  # without a row for some member would render that member without the
  # detail's columns.
  def test_refuses_a_member_without_its_detail
    source = Gen::SOURCES.find { _1.spec == :isa }
    stated = File.read(File.join(ROOT, source.path))
    lone = stated.sub("writes: 0..1) one per mnemonic.",
                      "writes: 0..1) lone per mnemonic.")
    refute_equal stated, lone
    patched = lone.sub(%(sem(mnemonic: "OR",    flow: :seq,   writes: 1).\n), "")
    refute_equal lone, patched
    program = source.program(ROOT, text: patched)
    error = assert_raises(Gen::Error) { Gen::Reader.read(source, program) }
    assert_equal 'sem has 0 rows for "OR"; a detail needs one', error.message
  end
end
