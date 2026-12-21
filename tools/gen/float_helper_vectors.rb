#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The vectors that qualify a build's floating-point helpers, from the float
# vectors of spec/isa and the build's helper list:
#
#   ruby tools/gen/float_helper_vectors.rb LIST DIR
#                                       smlm_float_helper_vectors.h
#
# A build for a core with no hardware for a float format computes that
# format's steps through run-time ABI helpers. Each vector of a step whose
# helper the list names becomes a row: the helper, its operands and the
# result the vector states.
# A comparison's vector also gives the mirrored helper its operands swapped
# (A < B is B > A, A <= B is B >= A). A conversion to an i32 that the vector
# says overflows gives no row: the step tests the range first and never
# calls the helper there, so the helper's domain is the operands the step
# admits. A result the vector states as a NaN is the canonical NaN, which
# the step makes of any NaN, so the row asks the helper for a NaN of any
# sign and payload; every other result is asked for bit for bit.
#
# The list's lines are "helper qualification [evidence]". A helper marked
# qualified states its evidence as "COUNT vectors ..." first, and COUNT must
# be the number of rows here, so the list cannot claim a run of vectors
# other than the ones the firmware applies. A listed helper with no row is
# refused: nothing could qualify it.
$LOAD_PATH.unshift(File.expand_path("../strata/lib", __dir__))
require_relative "gen"
require_relative "../../spec/isa/samples"

module Gen
  module FloatHelperVectors
    module_function

    # The helper of each float step whose meaning is one helper call, and
    # for a comparison the helper that computes it with the operands
    # swapped. The other float steps compute with the runtime's own integer
    # routines (square roots, 64-bit conversions, roundings to an integral
    # value) or through the helpers below at operands their vectors do not
    # state (the roundings to an i32 other than toward zero).
    STEP = {
      "FADD" => "fadd", "FSUB" => "fsub", "FMUL" => "fmul", "FDIV" => "fdiv",
      "FADD64" => "dadd", "FSUB64" => "dsub", "FMUL64" => "dmul", "FDIV64" => "ddiv",
      "FEQ" => "fcmpeq", "FLT" => "fcmplt", "FLE" => "fcmple",
      "FEQ64" => "dcmpeq", "FLT64" => "dcmplt", "FLE64" => "dcmple",
      "F2D" => "f2d", "D2F" => "d2f", "I2F" => "i2f", "I2D" => "i2d",
      "F2IZ" => "f2iz", "D2IZ" => "d2iz"
    }.freeze
    SWAPPED = { "FLT" => "fcmpgt", "FLE" => "fcmpge", "FLT64" => "dcmpgt", "FLE64" => "dcmpge" }.freeze

    # Every helper a list may name: the closed set the qualification
    # firmware dispatches over, whichever of them a build's list names.
    HELPERS = (STEP.values + SWAPPED.values).map { "__aeabi_#{_1}" }.freeze

    # The helpers whose result is an i32, never a NaN.
    INTEGER_RESULT = %w[f2iz d2iz].freeze

    # The float result patterns that are NaNs, by the number of words a
    # result spans: an f32's or a real's exponent all ones and fraction not
    # zero.
    NAN = { 1 => ->(x) { (x & 0x7FFF_FFFF) > 0x7F80_0000 },
            2 => ->(x) { (x & 0x7FFF_FFFF_FFFF_FFFF) > 0x7FF0_0000_0000_0000 } }.freeze

    Row = Data.define(:helper, :a, :b, :result, :nan, :mnemonic)
    Line = Data.define(:helper, :qualification, :evidence)

    def rows(vectors)
      vectors.select { STEP.key?(_1.mnemonic) }.reject(&:faults?).flat_map do |v|
        helper = STEP.fetch(v.mnemonic)
        nan = !v.compares && !INTEGER_RESULT.include?(helper) && NAN.fetch(v.a_words).(v.result)
        row = Row.new("__aeabi_#{helper}", v.a || 0, v.b, v.result, nan, v.mnemonic)
        swapped = SWAPPED[v.mnemonic]
        [row] + (swapped ? [row.with(helper: "__aeabi_#{swapped}", a: v.b, b: v.a, mnemonic: "#{v.mnemonic}, operands swapped")] : [])
      end
    end

    def lines(path)
      File.readlines(path, chomp: true).filter_map do |line|
        helper, qualification, *evidence = line.sub(/#.*/, "").split
        next if helper.nil?
        unless %w[qualified unqualified].include?(qualification)
          raise Error, "#{path}: #{helper} is neither qualified nor unqualified"
        end

        Line.new(helper, qualification, evidence)
      end
    end

    # The rows of the listed helpers, in list order, each helper's rows in
    # the vectors' order; refused when a helper has none or a qualified
    # helper's count differs.
    def table(lines, rows)
      lines.flat_map do |line|
        own = rows.select { _1.helper == line.helper }
        raise Error, "no float vector exercises #{line.helper}" if own.empty?

        count = line.evidence.first
        if line.qualification == "qualified" && count != own.size.to_s
          raise Error, "#{line.helper} is qualified by #{count.inspect} vectors; " \
                       "the float vectors give it #{own.size}: rerun the qualification and state its count"
        end
        own
      end
    end

    def header(table)
      enum = HELPERS.map { "\tSMLM_HELPER_#{_1.delete_prefix('__aeabi_').upcase},\n" }.join
      names = HELPERS.map { "\t\"#{_1}\",\n" }.join
      rows = table.map do |r|
        format("\t{ SMLM_HELPER_%s, 0x%016XU, 0x%016XU, 0x%016XU, %s },\t/* %s */\n",
               r.helper.delete_prefix("__aeabi_").upcase, r.a, r.b, r.result, r.nan, r.mnemonic)
      end.join
      <<~C
        /* Generated by tools/gen/float_helper_vectors.rb; do not edit. */

        #ifndef SMLM_FLOAT_HELPER_VECTORS_H
        #define SMLM_FLOAT_HELPER_VECTORS_H

        #include <stdbool.h>
        #include <stdint.h>

        /*
         * Every helper of a float step.  The table below holds rows for the
         * helpers the build's list names, in its order, and none for the
         * others.
         */
        typedef enum smlm_helper {
        #{enum}} smlm_helper_t;

        static const char *const smlm_helper_names[] = {
        #{names}};

        /*
         * One application of a helper: its operands (an f32 or an i32 in the
         * low word, A zero for a helper of one operand), the result the float
         * vector states, and whether that result is a NaN, of which the
         * helper may give any.  The comment names the vector's step.
         */
        typedef struct smlm_helper_vector {
        \tsmlm_helper_t\thelper;
        \tuint64_t\ta;
        \tuint64_t\tb;
        \tuint64_t\tresult;
        \tbool\t\tnan;
        } smlm_helper_vector_t;

        static const smlm_helper_vector_t smlm_helper_vectors[] = {
        #{rows}};

        #endif
      C
    end

    def main(argv, err:)
      unless argv.size == 2
        err.puts "usage: float_helper_vectors.rb LIST DIR"
        return 2
      end

      list, dir = argv
      model = IsaSamples.program.database.check!
      lines = lines(list)
      Gen.write(dir, { "smlm_float_helper_vectors.h" => header(table(lines, rows(FloatVectors.vectors(model)))) })
      0
    rescue Strata::Rejected => e
      e.findings.each { err.puts(_1) }
      1
    rescue Error, Strata::Error, SystemCallError => e
      err.puts "float_helper_vectors.rb: #{e.message}"
      1
    end
  end
end

exit Gen::FloatHelperVectors.main(ARGV, err: $stderr) if $PROGRAM_NAME == __FILE__
