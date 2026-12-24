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
#   unlisted_import    every symbol the runtime references and does not
#                      define is one its toolchain references for code with
#                      no floating point (link_imports.c: the memory
#                      functions, integer division, multiplication and
#                      shifts, the shared words' three access functions where
#                      they are not lock-free, the stack protector) or a
#                      floating-point helper the build's list names, so no
#                      other floating-point helper, atomic function, C math
#                      function or other C library function is linked
#   unused_helper      every floating-point helper the build's list names is
#                      one the runtime references, so the list admits no
#                      helper beyond those the build links
#   unqualified_helper every floating-point helper the build's list names is
#                      marked qualified, so the runtime links no helper
#                      that has not passed the float vectors as linked
#
# A build for a core with both float formats in hardware has no list and
# admits no floating-point helper.  A build for a core without them names
# its list in SMLM_FLOAT_HELPERS: one helper per line, first word, then its
# qualification, qualified or unqualified, then the evidence; # starts a
# comment.
#
# The check reads symbols, not section contents, and judges sections by name:
# it misses a writable datum that has no symbol, an object that a section
# attribute places in a writable section with a read-only name, and absolute
# symbols, which only assembly defines.  The target link closes these by
# asserting on the sections themselves.
#
# CTest runs this file with OBJDUMP and archives in the environment:
# SMLM_RUNTIME, the runtime, which must break no rule; SMLM_IMPORTS, the
# archive of link_imports.c built with the runtime's flags; and one seed
# archive per fault (link_seeds/), each breaking one rule alone, which proves
# the rule bites.
require "minitest/autorun"
require "open3"
require "tmpdir"

module LinkCheck
  Error = Class.new(StandardError)

  # A symbol: its section (*UND* for one the member references and does not
  # define), global (global, unique or weak), and its kind (:function,
  # :object, :file, :section or :other, which ELF uses for thread-local
  # objects).
  Entry = Data.define(:name, :section, :global, :kind) do
    def defined? = section != UNDEFINED
  end
  Finding = Data.define(:rule, :symbol, :section)

  # Sections that are not written after loading, by object format. ELF:
  # .text, .rodata, .data.rel.ro for tables of addresses in
  # position-independent code, and the interpreter's loop and its table, which
  # a port runs from RAM. Mach-O: the __TEXT segment and the __const
  # sections of __DATA.
  READ_ONLY = {
    elf: [/\A\.text(\.|\z)/, /\A\.rodata(\.|\z)/, /\A\.data\.rel\.ro(\.|\z)/,
          /\A\.smlm_loop(?:_table)?\z/],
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
  UNDEFINED = "*UND*"
  ABSOLUTE = "*ABS*"
  KINDS = { "F" => :function, "f" => :file, "O" => :object }.freeze

  # Arm ELF marks where code and data start ($a, $t, $x, $d); LLVM objdump
  # lists these marks, GNU objdump hides them.
  MAPPING_SYMBOL = /\A\$[adtx](\.|\z)/

  # An intrinsic of LLVM's own, which no code calls by name.  It is written
  # among the symbols of an archive built by a profile, whose notes for the
  # linker, never linked, weigh the calls of each function.
  INTRINSIC = "llvm."

  # The rules archive breaks; imports_archive is that of link_imports.c, and
  # helpers the floating-point helpers the build's list names.
  def self.findings(archive, objdump:, imports_archive:, helpers: [])
    entries = symbols(archive, objdump)
    referenced = imports(entries)
    listed = helpers.map(&:name)
    unlisted = referenced - imports(symbols(imports_archive, objdump)) - listed
    entries.flat_map { |format, entry| broken_rules(entry, format) } +
      unlisted.map { |name| Finding.new(rule: :unlisted_import, symbol: name, section: UNDEFINED) } +
      (listed - referenced).map { |name| Finding.new(rule: :unused_helper, symbol: name, section: UNDEFINED) } +
      helpers.reject(&:qualified).map { Finding.new(rule: :unqualified_helper, symbol: _1.name, section: UNDEFINED) }
  end

  # The run-time ABI's floating-point helpers: arithmetic, comparisons and
  # conversions of f32 (f) and real (d). A list can name only these, so it
  # never admits an atomic function, a math function or another import.
  FLOAT_HELPER = /\A__aeabi_(?:[fd](?:add|sub|rsub|mul|div|cmp[a-z]+|2[a-z]+)|u?[il]2[fd]|ul2[fd])\z/
  QUALIFICATIONS = %w[qualified unqualified].freeze

  # A helper a list names, and whether the list marks it qualified.
  Helper = Data.define(:name, :qualified)

  # The helpers a list file names: the first word of each line that is not
  # blank or a comment, each a floating-point helper followed by its
  # qualification.
  def self.helpers(path)
    File.readlines(path, chomp: true).filter_map do |line|
      name, qualification = line.sub(/#.*/, "").split
      next if name.nil?
      raise Error, "#{path}: #{name} is not a floating-point helper" unless FLOAT_HELPER.match?(name)
      raise Error, "#{path}: #{name} has no qualification" unless QUALIFICATIONS.include?(qualification)

      Helper.new(name, qualification == "qualified")
    end
  end

  # Each symbol of each member of archive, with the member's object format.
  def self.symbols(archive, objdump)
    out, err, status = Open3.capture3(objdump, "-t", archive)
    raise Error, "#{objdump} -t #{archive} failed: #{err}" unless status.success?

    # An archive whose dump shows no member would break no rule.
    tables = members(out)
    raise Error, "#{objdump} -t #{archive} shows no member" if tables.empty?

    tables.flat_map do |format, lines|
      lines.filter_map { |line| entry(line, format) }.map { |entry| [format, entry] }
    end
  end

  # The names an archive references that none of its members defines as a
  # global (a local of the same name does not resolve the reference), sorted.
  def self.imports(symbols)
    defined, undefined = symbols.map(&:last).partition(&:defined?)
    (undefined.map(&:name) - defined.select(&:global).map(&:name)).uniq.sort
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

  # A symbol, or nil for an absolute symbol or a mapping symbol. A line that
  # does not parse is an error: a dump in another layout must not pass as
  # clean.
  def self.entry(line, format)
    m = SYMBOL_LINE.match(line)
    raise Error, "unrecognized symbol line: #{line}" if m.nil?
    return nil if m[:section] == ABSOLUTE
    return nil if format == :elf && m[:name].match?(MAPPING_SYMBOL)
    return nil if m[:section] == UNDEFINED && m[:name].start_with?(INTRINSIC)

    name = format == :mach_o ? m[:name].delete_prefix("_") : m[:name]
    global = "gu!".include?(m[:scope]) || m[:weak] == "w"
    kind = KINDS.fetch(m[:kind]) { m[:debugging] == "d" ? :section : :other }
    Entry.new(name:, section: m[:section], global:, kind:)
  end

  # The rules a symbol the archive defines breaks.
  def self.broken_rules(entry, format)
    return [] unless entry.defined?

    rules = []
    rules << :static_state if state?(entry, format)
    rules << :unprefixed_global if entry.global && !entry.name.start_with?("smlm_")
    rules.map { |rule| Finding.new(rule:, symbol: entry.name, section: entry.section) }
  end

  def self.state?(entry, format)
    return false if %i[file section].include?(entry.kind)

    READ_ONLY.fetch(format).none? { |pattern| entry.section.match?(pattern) }
  end

  private_class_method :symbols, :imports, :members, :object_format, :entry,
                       :broken_rules, :state?
end

class TestLinkCheck < Minitest::Test
  HELPERS = ENV.key?("SMLM_FLOAT_HELPERS") ? LinkCheck.helpers(ENV.fetch("SMLM_FLOAT_HELPERS")) : []

  def findings(variable, helpers: [])
    LinkCheck.findings(ENV.fetch(variable), objdump: ENV.fetch("OBJDUMP"),
                                           imports_archive: ENV.fetch("SMLM_IMPORTS"), helpers:)
  end

  def rules_broken(variable, helpers: [])
    findings(variable, helpers:).map { |finding| [finding.rule, finding.symbol] }
  end

  def test_runtime_breaks_no_rule
    assert_equal [], rules_broken("SMLM_RUNTIME", helpers: HELPERS)
  end

  # A helper the list names that the runtime does not reference.
  def test_extra_helper_breaks_unused_helper
    unreferenced = LinkCheck::Helper.new("__aeabi_unreferenced", true)
    assert_equal [[:unused_helper, "__aeabi_unreferenced"]],
                 rules_broken("SMLM_RUNTIME", helpers: HELPERS + [unreferenced])
  end

  # The build's own list with its first helper marked unqualified.
  unless HELPERS.empty?
    def test_unqualified_helper_breaks_unqualified_helper
      Dir.mktmpdir do |dir|
        path = File.join(dir, "helpers.txt")
        first = HELPERS.first.name
        text = File.read(ENV.fetch("SMLM_FLOAT_HELPERS"))
        File.write(path, text.sub(/^#{first}\s+\Kqualified\b/, "unqualified"))
        assert_equal [[:unqualified_helper, first]],
                     rules_broken("SMLM_RUNTIME", helpers: LinkCheck.helpers(path))
      end
    end
  end

  # A list naming an atomic function, which would admit it, is refused.
  def test_list_admits_only_float_helpers
    Dir.mktmpdir do |dir|
      path = File.join(dir, "helpers.txt")
      File.write(path, "__aeabi_fadd qualified\n__atomic_fetch_add_4 unqualified\n")
      error = assert_raises(LinkCheck::Error) { LinkCheck.helpers(path) }
      assert_match(/__atomic_fetch_add_4 is not a floating-point helper/, error.message)
    end
  end

  # On a build whose port supplies the shared words' access functions, a
  # fourth atomic function, an update in place, is refused.
  if ENV.key?("SMLM_SEED_ATOMIC_UPDATE")
    def test_atomic_update_breaks_unlisted_import
      assert_equal [[:unlisted_import, "__atomic_fetch_add_4"]],
                   rules_broken("SMLM_SEED_ATOMIC_UPDATE")
    end
  end

  def test_mutable_static_breaks_static_state
    assert_equal [[:static_state, "calls"]],
                 rules_broken("SMLM_SEED_STATIC_STATE")
  end

  # Mach-O gives a thread-local object a descriptor and a separate
  # initial-value symbol, so the findings are counted by rule. Under some
  # models of thread-local storage, reaching the object references the
  # platform's accessor (__tls_get_addr, __aeabi_read_tp, _tlv_bootstrap),
  # which no code without such an object references, so unlisted_import may
  # name it as well.
  def test_thread_local_breaks_static_state
    rules = findings("SMLM_SEED_THREAD_STATE").map(&:rule).uniq
    assert_includes rules, :static_state
    assert_empty rules - %i[static_state unlisted_import]
  end

  def test_unprefixed_function_breaks_unprefixed_global
    assert_equal [[:unprefixed_global, "seed_twice"]],
                 rules_broken("SMLM_SEED_UNPREFIXED_GLOBAL")
  end

  def test_math_function_breaks_unlisted_import
    assert_equal [[:unlisted_import, "sqrt"]],
                 rules_broken("SMLM_SEED_UNLISTED_IMPORT")
  end
end
