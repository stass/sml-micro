#!/usr/bin/env ruby
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The loader vectors, as a C header of test data: what spec/slot's loader
# makes of each line in each state of a transfer, where a line that is taken
# leads, what each mode does with a request, and how each start goes on; and
# one line of each kind, spelled here from its fields.
#
#   ruby tools/gen/loader_vectors.rb DIR   smlm_loader_vectors.h
#
# DIR is owned as gen.rb owns its directories. The specification is the
# oracle: the generator adds arrivals, every line below in every state below,
# to those of cases/arrivals.dl, and the specification judges them. The lines'
# checks and their base64 are Ruby's own.

$LOAD_PATH.unshift(File.expand_path("../strata/lib", __dir__))
require "zlib"
require "strata"
require_relative "gen"

module Gen
  module LoaderVectors
    module_function

    SPEC = File.expand_path("../../spec/slot", __dir__)
    FILES = %w[slot.dl loader.dl].map { File.join(SPEC, _1) }
    CASES = File.join(SPEC, "cases/arrivals.dl")
    LIMITS = Strata::Limits.new(rows: 200_000, steps: 40_000_000)

    CHIP = :nrf54l15
    OWN = 7
    OTHER = 9

    # The transfers of the arrivals: each length that a begin below states,
    # with each offset that the data below leads to; nil before a begin.
    OFFSETS = { 0 => [0], 10 => [0, 10], 384 => [0, 384], 1000 => [0, 384, 768, 1000] }.freeze
    TRANSFERS = [nil, *OFFSETS.flat_map { |length, offsets| offsets.map { [length, _1] } }].freeze
    STARTS = [[0, nil], *TRANSFERS.map { [OWN, _1] }].freeze

    Line = Data.define(:kind, :number, :spelled, :offset, :bytes) do
      def initialize(kind:, number: OWN, spelled: 1, offset: 0, bytes: 0) = super
    end

    def lines(capacity)
      kinds = [Line.new(kind: :request), Line.new(kind: :begin, bytes: 384), Line.new(kind: :data, bytes: 384),
               Line.new(kind: :end), Line.new(kind: :clear)]
      begins = [0, 10, 1000, capacity + 1].map { Line.new(kind: :begin, bytes: _1) }
      data = [0, 384, 768, 1000, 0xFFFFFFFF].product([10, 232, 384])
                                            .map { |offset, bytes| Line.new(kind: :data, offset:, bytes:) }
      (kinds + kinds.map { _1.with(number: OTHER) } + kinds.map { _1.with(number: 0) } +
        kinds.map { _1.with(spelled: 0) } + begins + data).uniq
    end

    def arrivals(capacity)
      STARTS.product(lines(capacity)).each_with_index.map do |((mine, transfer), line), i|
        length, have = transfer || [0, 0]
        "arrival(id: :order_#{i}, chip: :#{CHIP}, mine: #{mine}, begun: #{transfer ? 1 : 0}, " \
          "length: #{length}, have: #{have}, line: :#{line.kind}, number: #{line.number}, " \
          "spelled: #{line.spelled}, offset: #{line.offset}, bytes: #{line.bytes})."
      end
    end

    def render
      program = Strata.program(files: FILES)
      capacity = program.database.check!.rows(:chip, name: CHIP).first.capacity
      model = program.database(files: [CASES], text: arrivals(capacity).join("\n")).check!(limits: LIMITS)
      { "smlm_loader_vectors.h" => header(*judged(model), leads(model), requests(model), starts(model),
                                           after_failure(model), samples(model), misspelled) }
    end

    # The arrivals of every line in every state, and those of the cases.
    def judged(model)
      verdicts = model.rows(:judged).to_h { [_1.arrival, _1.verdict] }
      states = model.rows(:arrives_in).to_h { [_1.arrival, _1.state] }
      model.rows(:arrival).partition { _1.id.start_with?("order_") }.map do |rows|
        rows.map { |a| arrival(a, states.fetch(a.id), verdicts.fetch(a.id)) }.uniq.sort
      end
    end

    def arrival(a, state, verdict)
      raise Error, "#{a.id} is of another chip" unless a.chip == CHIP

      "{ #{[a.mine, a.begun, a.length, a.have, slot(:loader_line, a.line), a.number, a.spelled,
            "0x#{a.offset.to_s(16)}", a.bytes, state(state), *verdict(verdict)].join(', ')} }"
    end

    # Whether the line is taken, whether it is answered, and by which rule
    # it is refused.
    def verdict(name)
      case name
      when :taken then ["SMLM_LOADER_TAKEN", 0]
      when :dropped then ["SMLM_LOADER_DROPPED", 0]
      else ["SMLM_LOADER_REFUSED", slot(:refusal, name)]
      end
    end

    def leads(model)
      model.rows(:leads).map { "{ #{state(_1.state)}, #{slot(:loader_line, _1.line)}, #{state(_1.to)} }" }.sort
    end

    def requests(model)
      model.rows(:request_outcome).map do
        "{ #{slot(:start_mode, _1.mode)}, #{_1.own}, SMLM_LOADER_REQUEST_#{_1.outcome.to_s.upcase} }"
      end.sort
    end

    def starts(model)
      model.rows(:start).map do |row|
        mark = row.mark == :no_mark ? 0 : slot(:mark_kind, row.mark)
        "{ #{slot(:reset_reason, row.reason)}, #{mark}, #{slot(:start_mode, row.mode)}, #{row.numbered} }"
      end.sort
    end

    def after_failure(model) = state(model.rows(:after_failure).first.state)

    # A value of each shape, and a line of each kind made of them.
    VALUES = { word: "0123cdef", digest: (0..31).map { format("%02x", _1 * 7) }.join, bytes: ["smlm"].pack("m0"),
               brought_by: "request", refusal: "too_long", name: "0.1.0", text: "Some board, rev 2" }.freeze

    # Lines whose check is right and one of whose fields is not of its form.
    def misspelled
      word, digest = VALUES.values_at(:word, :digest)
      bytes = ["", "c21sbR==", "c21sbW1=", "c2=sbQ==", "c21sb===", "c21sbQ=", "c21s-Q==", "=21s", "c21s bQ=="]
      { to_board: ["load", "load ", "load #{word} ", "load #{word} #{word}", "load  #{word}", "load #{word.upcase}",
                   "load #{word}0", "load #{word[1..]}", "begin #{word} #{word}", "begin #{word} #{word} ",
                   "begin #{word} #{word} #{digest[2..]}", "begin #{word} #{word} #{digest.upcase}",
                   "begin #{word} #{word} #{digest} 0", "publish #{word} 0", "clear", "loads #{word}",
                   *bytes.map { "data #{word} #{word} #{_1}" }],
        to_host: ["expects #{word}", "refuses #{word} none", "refuses #{word} too_longer", "refuses #{word} ",
                  "loader #{word} hand #{word} 0.1.0 board", "loader #{word} request #{word} 0.1.0",
                  "loader #{word} request #{word} 0.1.0 ", "loader #{word} request #{word} #{'v' * 49} board",
                  "result #{word} #{word}  board", "result #{word} #{word} 0.1.0 a\tboard",
                  "result #{word} #{word} 0.1.0 #{'b' * 49}"] }.flat_map do |side, lines|
        lines.map { "{ #{slot(:loader_line, :request)}, #{slot(:side, side)}, #{checked(_1).dump} }" }
      end
    end

    # The line with its check behind its tag.
    def checked(line)
      tag, rest = line.split(" ", 2)
      [tag, format("%08x", Zlib.crc32(line)), *rest].join(" ")
    end

    def samples(model)
      model.rows(:loader_line).map do |line|
        fields = model.rows(:loader_field, line: line.name).sort_by(&:position).drop(1).map { VALUES.fetch(_1.shape) }
        "{ #{slot(:loader_line, line.name)}, #{slot(:side, line.side)}, #{checked([line.tag, *fields].join(' ')).dump} }"
      end
    end

    def slot(enum, member) = "SMLM_SLOT_#{enum.to_s.upcase}_#{member.to_s.upcase}"
    def state(name) = "SMLM_LOADER_#{name.to_s.upcase}"
    def rows(rows) = rows.map { "\t#{_1}," }.join("\n")

    def header(orders, cases, leads, requests, starts, after_failure, samples, misspelled)
      <<~C
        /*
         * Generated by tools/gen/loader_vectors.rb from spec/slot.
         * Do not edit.
         */

        #ifndef SMLM_LOADER_VECTORS_H
        #define SMLM_LOADER_VECTORS_H

        #include <stdint.h>

        #include "smlm_slot.h"

        /* The states of the load mode, and the reset that a line may lead to. */
        typedef enum {
        \tSMLM_LOADER_UNASKED = 1,
        \tSMLM_LOADER_ASKED,
        \tSMLM_LOADER_RECEIVING,
        \tSMLM_LOADER_COMPLETE,
        \tSMLM_LOADER_RESET,
        } smlm_loader_state_t;

        typedef enum {
        \tSMLM_LOADER_TAKEN = 1,
        \tSMLM_LOADER_DROPPED,
        \tSMLM_LOADER_REFUSED,
        } smlm_loader_verdict_t;

        /*
         * A line as it arrives at a loader of the number mine, in a transfer of
         * length bytes of which have have come if begun; spelled: its check and its
         * forms are right.  bytes: of a begin the length it states, of data the
         * bytes it brings.  Then the state it finds and what becomes of it.
         */
        typedef struct {
        \tuint32_t\t\tmine, begun, length, have;
        \tsmlm_slot_loader_line_t\tline;
        \tuint32_t\t\tnumber, spelled, offset, bytes;
        \tsmlm_loader_state_t\tstate;
        \tsmlm_loader_verdict_t\tverdict;
        \tuint32_t\t\trule;\t/* a smlm_slot_refusal_t, or 0 */
        } smlm_loader_arrival_t;

        /*
         * Every line of a set in every state of a set of transfers, which its lines
         * do not lead out of.
         */
        static const smlm_loader_arrival_t smlm_loader_arrivals[] = {
        #{rows(orders)}
        };

        /* The specification's own cases, in other transfers as well. */
        static const smlm_loader_arrival_t smlm_loader_cases[] = {
        #{rows(cases)}
        };

        /* Where a line that is taken may lead. */
        typedef struct {
        \tsmlm_loader_state_t\tstate;
        \tsmlm_slot_loader_line_t\tline;
        \tsmlm_loader_state_t\tto;
        } smlm_loader_leads_t;

        static const smlm_loader_leads_t smlm_loader_leads[] = {
        #{rows(leads)}
        };

        /* Where an erase or a write that failed leads. */
        #define SMLM_LOADER_AFTER_FAILURE\t#{after_failure}

        typedef enum {
        \tSMLM_LOADER_REQUEST_ENTER = 1,
        \tSMLM_LOADER_REQUEST_DROP,
        \tSMLM_LOADER_REQUEST_OPENING,
        } smlm_loader_request_outcome_t;

        /* What a mode does with a request; own: its number is the start's. */
        typedef struct {
        \tsmlm_slot_start_mode_t\t\tmode;
        \tuint32_t\t\t\town;
        \tsmlm_loader_request_outcome_t\toutcome;
        } smlm_loader_request_t;

        static const smlm_loader_request_t smlm_loader_requests[] = {
        #{rows(requests)}
        };

        /* How a start goes on; mark is the kind of the mark found, or 0. */
        typedef struct {
        \tsmlm_slot_reset_reason_t\treason;
        \tuint32_t\t\t\tmark;
        \tsmlm_slot_start_mode_t\t\tmode;
        \tuint32_t\t\t\tnumbered;
        } smlm_loader_start_t;

        static const smlm_loader_start_t smlm_loader_starts[] = {
        #{rows(starts)}
        };

        /* A line of each kind, without its newline. */
        typedef struct {
        \tsmlm_slot_loader_line_t\tkind;
        \tsmlm_slot_side_t\tside;
        \tconst char\t\t*text;
        } smlm_loader_sample_t;

        static const smlm_loader_sample_t smlm_loader_samples[] = {
        #{rows(samples)}
        };

        /* Lines whose check is right and one of whose fields is not of its form. */
        static const smlm_loader_sample_t smlm_loader_misspelled[] = {
        #{rows(misspelled)}
        };

        #endif
      C
    end

    def main(argv, err:)
      unless argv.size == 1
        err.puts "usage: loader_vectors.rb DIR"
        return 2
      end

      Gen.write(argv.first, render)
      0
    rescue Strata::Rejected => e
      e.findings.each { err.puts(_1) }
      1
    rescue Error, Strata::Error, SystemCallError => e
      err.puts "loader_vectors.rb: #{e.message}"
      1
    end
  end
end

exit Gen::LoaderVectors.main(ARGV, err: $stderr) if $PROGRAM_NAME == __FILE__
