# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The build check on opcode names (design section 9, "Dispatch strategies",
# "One definition of each step"): no runtime source names an opcode except
# the step definitions (src/steps.h), admission's rules (src/admission.c,
# which states a rule of one opcode, as spec/isa does) and the tables
# generated from spec/isa, which are build outputs and not scanned.  A
# dispatch strategy reaches every step through the generated list of
# opcodes, so a special case for one instruction under one strategy fails
# the build.
#
#   opcode_named  a source names an opcode: its enumerator
#                 (SMLM_ISA_OPCODE_<MNEMONIC>) or its step function
#                 (step_<mnemonic>)
#
# The opcodes are the members of the generated enumeration, so a new row of
# spec/isa is covered when it lands.  The check reads names, not meaning: a
# special case written with an opcode's number escapes it, and code review
# catches that.
#
# CTest runs this file with SMLM_ISA_HEADER, the generated smlm_isa.h, and
# SMLM_RUNTIME_ROOT, the runtime's source directory; the seed
# (source_seeds/opcode_in_dispatch.c) breaks the rule once, which proves it
# bites.
require "minitest/autorun"

module OpcodeNames
  Finding = Data.define(:rule, :path, :line, :name)

  # The runtime sources that may name an opcode, relative to the runtime.
  ALLOWED = %w[src/steps.h src/admission.c].freeze
  # The directories of runtime sources.
  SOURCES = %w[src include ports].freeze

  module_function

  # The mnemonics of the enumeration in the generated header, upper case.
  def opcodes(header)
    File.read(header).scan(/^\tSMLM_ISA_OPCODE_([A-Z0-9_]+) = /).flatten
  end

  def sources(root)
    SOURCES.flat_map { Dir.glob("#{root}/#{_1}/**/*.{c,h}") }.sort
           .reject { ALLOWED.include?(_1.delete_prefix("#{root}/")) }
  end

  def findings(opcodes, paths)
    spellings = opcodes.to_h do |name|
      [name, /\b(?:SMLM_ISA_OPCODE_#{name}|step_#{name.downcase})\b/]
    end
    paths.flat_map do |path|
      File.readlines(path).each_with_index.flat_map do |text, i|
        spellings.select { |_, pattern| text.match?(pattern) }.map do |name, _|
          Finding.new(rule: :opcode_named, path:, line: i + 1, name:)
        end
      end
    end
  end
end

class TestOpcodeNames < Minitest::Test
  HEADER = ENV.fetch("SMLM_ISA_HEADER")
  ROOT = ENV.fetch("SMLM_RUNTIME_ROOT")

  def opcodes = OpcodeNames.opcodes(HEADER)

  def test_the_header_lists_opcodes
    assert_includes opcodes, "JNZ"
  end

  def test_runtime_sources_name_no_opcode
    sources = OpcodeNames.sources(ROOT)
    assert_includes sources, "#{ROOT}/src/interp.c"
    findings = OpcodeNames.findings(opcodes, sources)
    assert_empty findings, findings.map { "#{_1.path}:#{_1.line}: names " \
                                          "#{_1.name}" }.join("\n")
  end

  def test_a_special_case_in_a_strategy_is_refused
    seed = File.join(__dir__, "source_seeds", "opcode_in_dispatch.c")
    found = OpcodeNames.findings(opcodes, [seed])
    assert_equal [[:opcode_named, "JNZ"], [:opcode_named, "JNZ"]],
                 found.map { [_1.rule, _1.name] }
  end
end
