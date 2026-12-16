# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require_relative "errors"
require_relative "lexer"
require_relative "parser"
require_relative "program"

module Strata
  # Reads facts sources (R2) straight to the Statings Facts checks, with
  # no tokens and no syntax tree between: a table of thousands of facts
  # is most of what a database reads, and the general lexer and parser
  # spend most of their time building objects a fact does not keep.
  #
  # It reads only what a plain fact or block is made of: names, columns,
  # symbol, integer and string literals, an integer's touching minus,
  # punctuation and trivia; every valid facts source is made of nothing
  # else. Anything else, or anything malformed among those, makes read
  # give nil, and the caller parses the sources with Parser instead,
  # which raises the error the language asks for. So it is a fast parser
  # for valid sources and Parser the one source of errors: the reader
  # must read exactly what Parser reads, never a source Parser refuses,
  # which test/test_strata_fact_reader.rb checks on random sources. A
  # change to the facts grammar, the tokens or the reserved words
  # changes both.
  #
  # It is a Lexer for its literals, trivia and locations, so both read
  # those by the same code, on the Lexer's terms: next_line is the one
  # way across a line feed, the scanner only moves forward, and
  # start_token marks a literal's start before integer or string reads
  # it.
  #
  # FactReader.rows is the one way from facts sources to rows: this
  # reader, else Parser, then Facts. A database's facts sources and the
  # texts of an edit from text (R64) both go through it, so the two
  # accept, refuse and locate exactly alike. It lives here rather than in
  # Database because a database reads with it from its instances, which
  # a private class method of Database cannot serve.
  class FactReader < Lexer
    COLUMN = /(#{NAME}):/
    OPEN_PAREN = "(".ord
    CLOSE_PAREN = ")".ord
    OPEN_BRACE = "{".ord
    CLOSE_BRACE = "}".ord
    COMMA = ",".ord
    DOT = ".".ord
    MINUS = "-".ord
    COLON_BYTE = ":".ord

    # The rows facts sources state, in statement order, each a Stated
    # located at its fact (R2, R19, R21, R23, R51): the one way facts text
    # becomes rows, for the sources a database is built from and for the
    # texts of an edit (R64). The reader reads the sources, or Parser does
    # when the reader gives up, and raises the error the language asks
    # for; Facts then checks every fact against the declarations.
    def self.rows(sources, relations:) =
      Facts.new(relations).call(read(sources) || Facts.of(Parser.parse(sources, role: :facts)))

    # The expanded statements of the sources in order (Facts::Stating), or
    # nil if one of them holds anything but plain facts and blocks. Each
    # source's reader builds a list of its own; a head's distance is
    # within its source, so the lists concatenate (Facts#call). Reading
    # stops at the first source unread.
    def self.read(sources)
      sources.each_with_object([]) do |source, statings|
        read = new(source).read
        return nil unless read

        statings.concat(read)
      end
    end

    private_class_method :new

    def initialize(source)
      super
      @statings = []
    end

    # The source's expanded statements, or nil when the source is to go to
    # Parser, which is so three ways: the reader meets what it does not
    # read and throws :unread, a literal is malformed and the Lexer's
    # helper raises ParseError, or a string is too long and the helper
    # records a LimitError.
    def read
      @statings if catch(:unread) { statements } && !limit_error
    rescue ParseError
      nil
    end

    private

    def unread = throw(:unread, false)

    # One loop over the stack of the open blocks, each the position of its
    # head in @statings, as Parser#block reads them: an atom is a fact
    # under the innermost open head, its distance back to that head
    # measured as it is appended, a `{` after it opens its block, a `}`
    # closes the innermost. A block opened under MAX_DEPTH others, a
    # source ending inside a block and a stray `}` all go to Parser.
    def statements
      open = []
      loop do
        skip_trivia
        if @scanner.eos?
          return true if open.empty?

          unread
        elsif !open.empty? && accept(CLOSE_BRACE)
          open.pop
        else
          @statings << atom(open.last && (@statings.size - open.last))
          next if accept(DOT)

          expect(OPEN_BRACE)
          unread if open.size == Parser::MAX_DEPTH
          open << (@statings.size - 1)
        end
      end
    end

    def atom(head)
      skip_trivia
      start_token
      relation = @scanner.scan(NAME)&.to_sym
      unread if relation.nil? || Parser::RESERVED.include?(relation)
      at = token_at
      expect(OPEN_PAREN)
      pairs = []
      unless accept(CLOSE_PAREN)
        pairs << pair
        pairs << pair while accept(COMMA)
        expect(CLOSE_PAREN)
      end
      Facts::Stating.new(relation:, pairs:, at:, head:)
    end

    def pair
      skip_trivia
      unread unless @scanner.skip(COLUMN)
      column = @scanner[1].to_sym
      unread if Parser::RESERVED.include?(column)
      [column, value]
    end

    # A constant (R6 to R8): a minus counts only touching an integer.
    def value
      skip_trivia
      start_token
      case @text.getbyte(@scanner.pos)
      when COLON_BYTE then @scanner.scan(SYMBOL)&.then { _1[1..].to_sym } || unread
      when DIGIT then integer(@scanner.scan(NUMERAL)).first
      when QUOTE_BYTE then string
      when MINUS then negative
      else unread
      end
    end

    def negative
      @scanner.pos += 1
      unread unless DIGIT.cover?(@text.getbyte(@scanner.pos))
      -integer(@scanner.scan(NUMERAL)).first
    end

    # Takes the punctuation of this byte if it is next, and says whether
    # it did. A dot followed by a dot is the Lexer's token `..`, never `.`.
    def accept(byte)
      skip_trivia
      return false unless @text.getbyte(@scanner.pos) == byte
      return false if byte == DOT && @text.getbyte(@scanner.pos + 1) == DOT

      @scanner.pos += 1
      true
    end

    def expect(byte) = accept(byte) || unread
  end
end
