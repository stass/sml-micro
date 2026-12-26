# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative "tables"

module Gen
  # Renders the Tables of one specification as an OCaml module <spec> with
  # its interface, and <spec>_types.mli, which declares the module's
  # transparent types once (it has no implementation). Each constant is a
  # value; each enumeration a variant, an info record with one field per
  # column, a list of its members, their count, an info function and, when
  # it has a key column, the inverse of the key; each layout its size and a
  # field value (offset and size) per field.
  module OCaml
    module_function

    # What every part of a module needs: its tables, the enumerations whose
    # constructors carry a prefix, and the name of its types module.
    Context = Data.define(:tables, :prefixed, :types)

    def render(tables)
      mod = tables.spec.snake
      cx = Context.new(tables:, prefixed: clashing(tables.enums),
                       types: "#{mod.capitalize}_types")
      { "#{mod}_types.mli" => types_mli(cx), "#{mod}.mli" => mli(cx),
        "#{mod}.ml" => ml(cx) }
    end

    # Enumerations sharing a constructor name: their constructors carry the
    # type's name as a prefix (Operand_none, Trailing_none).
    def clashing(enums)
      names = enums.flat_map { |enum| enum.members.map { _1.name.snake }.uniq }
      shared = names.tally.select { |_, n| n > 1 }.keys
      enums.select { |e| e.members.any? { shared.include?(_1.name.snake) } }
           .map(&:name)
    end

    def constructor(cx, enum, member)
      (cx.prefixed.include?(enum) ? enum + member : member).capital
    end

    def types_mli(cx)
      tables = cx.tables
      variants = tables.enums.map do |enum|
        arms = enum.members.map do
          "  | #{constructor(cx, enum.name, _1.name)}\n"
        end
        "type #{enum.name.snake} =\n#{arms.join}"
      end
      records = tables.enums.map do |enum|
        fields = enum.columns.map do
          "  #{_1.name.snake} : #{ml_type(_1.type)};\n"
        end
        "type #{enum.name.snake}_info = {\n#{fields.join}}\n"
      end
      field = ["type field = { offset : int; size : int }\n"]
      field = [] if tables.layouts.empty?
      [banner(tables),
       doc("The types of #{tables.spec.capital}. This interface has no " \
           "implementation."),
       *variants, *records, *field].join("\n")
    end

    # A documentation comment stands before its item, with a blank line
    # before it, so it cannot attach to the item above.
    def mli(cx)
      tables = cx.tables
      parts = "constants, enumerations and record layouts"
      parts = "constants and enumerations" if tables.layouts.empty?
      constants = tables.constants.map { "val #{_1.name.snake} : #{_1.value.is_a?(String) ? "string" : "int"}\n" }.join
      [banner(tables),
       doc("The tables of #{tables.path}: its #{parts}, as the " \
           "specification states them."),
       aliases(cx), constants,
       *tables.enums.flat_map { enum_vals(_1) },
       *tables.layouts.flat_map { layout_vals(_1) }].reject(&:empty?).join("\n")
    end

    def enum_vals(enum)
      name = enum.name.snake
      order = (enum.key || enum.columns.first).name.snake
      vals = doc("Every #{name}, in order of #{order}.") +
             "val #{name}_list : #{name} list\n" \
             "val #{name}_count : int\n" \
             "val #{name}_info : #{name} -> #{name}_info\n"
      return [vals] unless enum.key

      key = enum.key.name.snake
      [vals, doc("The #{name} whose #{key} is the argument, if there is one.") +
             "val #{name}_of_#{key} : int -> #{name} option\n"]
    end

    # A field of no fixed size (the bytes a record carries) has an offset
    # alone.
    def layout_vals(layout)
      name = layout.name.snake
      carry = layout.max_carry &&
              doc("The most bytes a #{name} record carries.") +
              "val #{name}_max_carry : int\n"
      [doc("Size in bytes of a #{name} record.") + "val #{name}_size : int\n",
       *carry,
       *layout.fields.map do
         doc("#{_1.type}: #{_1.meaning}") +
           "val #{(layout.name + _1.name).snake}#{_1.size ? ' : field' : '_offset : int'}\n"
       end,
       *layout.fields.reject { _1.codes.empty? }.map do |field|
         doc("The codes of #{layout.name.snake}.#{field.name.snake}.") +
           field.codes.map { "val #{(layout.name + field.name + _1.name).snake} : int\n" }.join
       end]
    end

    def aliases(cx)
      tables = cx.tables
      names = tables.enums.flat_map { [_1.name.snake, "#{_1.name.snake}_info"] }
      names << "field" unless tables.layouts.empty?
      names.map { "type #{_1} = #{cx.types}.#{_1}\n" }.join
    end

    def ml(cx)
      tables = cx.tables
      constants = tables.constants.map do
        "let #{_1.name.snake} = #{_1.value.is_a?(String) ? "\"#{_1.value}\"" : number(_1.value, hex: _1.hex)}\n"
      end
      layouts = tables.layouts.map do |layout|
        fields = layout.fields.map do |field|
          name = (layout.name + field.name).snake
          next "let #{name}_offset = #{field.offset}\n" unless field.size

          "let #{name} : field =\n" \
            "  { offset = #{field.offset}; size = #{field.size} }\n"
        end
        carry = layout.max_carry &&
                "let #{layout.name.snake}_max_carry = #{layout.max_carry}\n"
        codes = layout.fields.flat_map do |field|
          field.codes.map do
            "let #{(layout.name + field.name + _1.name).snake} = #{_1.value}\n"
          end
        end
        "let #{layout.name.snake}_size = #{layout.size}\n#{carry}#{fields.join}" \
          "#{codes.join}"
      end
      [banner(tables),
       comment("The tables of #{tables.path}, as #{tables.spec.snake}.mli " \
               "describes them; #{cx.types.downcase}.mli declares their " \
               "types. Each info function is a match over every member."),
       aliases(cx), constants.join,
       *tables.enums.map { enum_lets(cx, _1) },
       *layouts].reject(&:empty?).join("\n")
    end

    def enum_lets(cx, enum)
      name = enum.name.snake
      cons = enum.members.map { constructor(cx, enum.name, _1.name) }
      infos = enum.members.zip(cons).map do |member, con|
        fields = enum.columns.zip(member.cells).map do |column, cell|
          "      #{column.name.snake} = #{value(cx, column.type, cell)};\n"
        end
        "  | #{con} ->\n    {\n#{fields.join}    }\n"
      end
      lets = ["let #{name}_list : #{name} list =\n  [\n" \
              "#{cons.map { "    #{_1};\n" }.join}  ]\n",
              "let #{name}_count = #{enum.members.size}\n",
              "let #{name}_info : #{name} -> #{name}_info = function\n" \
              "#{infos.join}"]
      if enum.key
        arms = enum.members.zip(cons).map do |member, con|
          "  | #{number(member.key, hex: enum.key.type.hex)} -> Some #{con}\n"
        end
        lets << "let #{name}_of_#{enum.key.name.snake} : int -> #{name} " \
                "option = function\n#{arms.join}  | _ -> None\n"
      end
      lets.join("\n")
    end

    def ml_type(type)
      case type
      in Flag then "bool"
      in Text then "string"
      in Int then "int"
      in Ref[enum:] then enum.snake
      end
    end

    def value(cx, type, cell)
      case type
      in Flag then cell == 1 ? "true" : "false"
      in Text then "\"#{cell}\""
      in Ref[enum:]
        constructor(cx, enum, Gen.target(cx.tables, type, cell).name)
      in Int[hex:] then number(cell, hex:)
      end
    end

    def number(value, hex:)
      text = hex ? format("0x%02X", value) : value.to_s
      value.negative? ? "(#{text})" : text
    end

    def banner(tables)
      comment("SPDX-License-Identifier: BSD-2-Clause. Generated by " \
              "tools/gen/gen.rb from #{tables.path}. Do not edit: change " \
              "the specification or the generator, and the build " \
              "regenerates this file.")
    end

    def comment(text) = block("(*", text)
    def doc(text) = block("(**", text)

    def block(open, text)
      lines = Gen.wrap(text, 76 - open.size)
      return "#{open} #{lines.first} *)\n" if lines.size == 1

      indent = " " * (open.size + 1)
      middle = lines[1..-2].map { "#{indent}#{_1}\n" }.join
      "#{open} #{lines.first}\n#{middle}#{indent}#{lines.last} *)\n"
    end
  end
end
