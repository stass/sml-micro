# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Link-level rules of the portable runtime, read from the symbol table of its
# archive:
#
#   static_state       no mutable static-storage object: every symbol the
#                      runtime defines, other than file and section names
#                      and Arm mapping symbols, lies in a read-only section of
#                      its object format, so .data, .bss and thread-local
#                      storage stay empty and all state lives in the engine
#                      context
#   unprefixed_global  every global symbol the runtime defines starts with
#                      smlm_, so it cannot collide with the host's
#
# The check reads symbols, not section contents, and judges sections by name:
# it misses a writable datum that has no symbol, an object that a section
# attribute places in a writable section with a read-only name, and absolute
# symbols, which only assembly defines.  The target link closes these by
# asserting on the sections themselves.
#
# CTest runs this file with OBJDUMP and four archives in the environment:
# SMLM_RUNTIME, the runtime, which must break no rule, and one seed archive
# per fault (link_seeds/), each breaking one rule alone, which proves the rule
# bites.
require "minitest/autorun"
require "open3"

module LinkCheck
  Error = Class.new(StandardError)

  # A defined symbol: global (global, unique or weak), and its kind
  # (:function, :object, :file, :section or :other, which ELF uses for
  # thread-local objects).
  Entry = Data.define(:name, :section, :global, :kind)
  Finding = Data.define(:rule, :symbol, :section)

  # Sections that are not written after loading, by object format. ELF:
  # .text, .rodata, and .data.rel.ro for tables of addresses in
  # position-independent code. Mach-O: the __TEXT segment and the __const
  # sections of __DATA.
  READ_ONLY = {
    elf: [/\A\.text(\.|\z)/, /\A\.rodata(\.|\z)/, /\A\.data\.rel\.ro(\.|\z)/],
    mach_o: [/\A__TEXT,/, /\A__DATA(_CONST)?,__const\z/]
  }.freeze

  # objdump -t as GNU objdump prints ELF and LLVM objdump prints ELF and
  # Mach-O: address, seven flag columns, section, the size on ELF only, an ELF
  # visibility mark, name. The flag columns are scope (l, g, u, !), weak (w),
  # three that do not matter here, debugging (d) and kind (F, f, O).
  SYMBOL_LINE = /\A\h+[ ](?<scope>.)(?<weak>.)...(?<debugging>.)(?<kind>.)[ ]
                 (?<section>\S+)\s+(?:\h+\s+)?
                 (?:\.(?:hidden|internal|protected)\s+)?(?<name>\S+)\z/x
  MEMBER_LINE = /file format (?<format>\S+)/
  TABLE_LINE = "SYMBOL TABLE:"
  UNDEFINED = %w[*UND* *ABS*].freeze
  KINDS = { "F" => :function, "f" => :file, "O" => :object }.freeze

  # Arm ELF marks where code and data start ($a, $t, $x, $d); LLVM objdump
  # lists these marks, GNU objdump hides them.
  MAPPING_SYMBOL = /\A\$[adtx](\.|\z)/

  def self.findings(archive, objdump:)
    out, err, status = Open3.capture3(objdump, "-t", archive)
    raise Error, "#{objdump} -t #{archive} failed: #{err}" unless status.success?

    members(out).flat_map do |format, lines|
      entries = lines.filter_map { |line| entry(line, format) }
      entries.flat_map { |entry| broken_rules(entry, format) }
    end
  end

  # Each archive member: its object format and the lines of its symbol table.
  def self.members(table)
    chunks = table.lines(chomp: true).slice_before(MEMBER_LINE)
    member_chunks = chunks.drop_while { |chunk| !MEMBER_LINE.match?(chunk.first) }
    member_chunks.map do |member|
      header, symbols = member.slice_before(TABLE_LINE).to_a
      raise Error, "no symbol table after #{header.first}" if symbols.nil?

      format = object_format(header.first[MEMBER_LINE, :format])
      [format, symbols.drop(1).reject(&:empty?)]
    end
  end

  # LLVM names Mach-O "mach-o 64-bit ..."; GNU's "mach-o-x86-64" is another
  # layout and is refused.
  def self.object_format(name)
    case name.downcase
    when /\Aelf/ then :elf
    when "mach-o" then :mach_o
    else raise Error, "unknown object format #{name}"
    end
  end

  # A defined symbol, or nil for an undefined symbol or a mapping symbol. A
  # line that does not parse is an error: a dump in another layout must not
  # pass as clean.
  def self.entry(line, format)
    m = SYMBOL_LINE.match(line)
    raise Error, "unrecognized symbol line: #{line}" if m.nil?
    return nil if UNDEFINED.include?(m[:section])
    return nil if format == :elf && m[:name].match?(MAPPING_SYMBOL)

    name = format == :mach_o ? m[:name].delete_prefix("_") : m[:name]
    global = "gu!".include?(m[:scope]) || m[:weak] == "w"
    kind = KINDS.fetch(m[:kind]) { m[:debugging] == "d" ? :section : :other }
    Entry.new(name:, section: m[:section], global:, kind:)
  end

  def self.broken_rules(entry, format)
    rules = []
    rules << :static_state if state?(entry, format)
    rules << :unprefixed_global if entry.global && !entry.name.start_with?("smlm_")
    rules.map { |rule| Finding.new(rule:, symbol: entry.name, section: entry.section) }
  end

  def self.state?(entry, format)
    return false if %i[file section].include?(entry.kind)

    READ_ONLY.fetch(format).none? { |pattern| entry.section.match?(pattern) }
  end

  private_class_method :members, :object_format, :entry, :broken_rules, :state?
end

class TestLinkCheck < Minitest::Test
  def findings(variable)
    LinkCheck.findings(ENV.fetch(variable), objdump: ENV.fetch("OBJDUMP"))
  end

  def rules_broken(variable)
    findings(variable).map { |finding| [finding.rule, finding.symbol] }
  end

  def test_runtime_breaks_no_rule
    assert_equal [], rules_broken("SMLM_RUNTIME")
  end

  def test_mutable_static_breaks_static_state
    assert_equal [[:static_state, "calls"]],
                 rules_broken("SMLM_SEED_STATIC_STATE")
  end

  # Mach-O gives a thread-local object a descriptor and a separate
  # initial-value symbol, so the findings are counted by rule.
  def test_thread_local_breaks_static_state
    assert_equal [:static_state],
                 findings("SMLM_SEED_THREAD_STATE").map(&:rule).uniq
  end

  def test_unprefixed_function_breaks_unprefixed_global
    assert_equal [[:unprefixed_global, "seed_twice"]],
                 rules_broken("SMLM_SEED_UNPREFIXED_GLOBAL")
  end
end
