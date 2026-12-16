# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require_relative "errors"
require_relative "source"
require_relative "parser"
require_relative "fact_reader"
require_relative "program"
require_relative "findings"
require_relative "evaluator"
require_relative "memo"
require_relative "reading"
require_relative "query"

module Strata
  # A program and the rows it states (docs/design.md section 5.1):
  # the program's own facts, then those of its facts sources, then the
  # rows edits added, edit by edit (R22's statement order). sources lists
  # the name of every source; edits count after them as sources of their
  # own (R51, R52), and @edits counts the source positions the edits that
  # made it took: one for an edit by rows, one for each text of an edit
  # from text (R64). A database keeps the result of each check it
  # completes, one for each limits value (design section 8), so checking
  # it again, with check or check!, does not evaluate again. A database
  # an edit made keeps no other database. It keeps @earlier: for each
  # limits value, the Record of an earlier check in its line of edits and
  # the relations its edits changed since. Its check reuses every node
  # those relations do not reach (design section 6.2). It reads the rows
  # it states as a model does (Reading), without evaluating anything,
  # for every relation no rule derives.
  class Database
    include Reading

    attr_reader :program, :stated, :sources

    # The database of a program and its facts sources: files, read from
    # disk, then text. Like a program, it is built stage by stage (R46):
    # every source is read, then parsed as facts (R2), then its rows are
    # checked against the declarations. A facts source may state rows of
    # any relation (R23).
    # The texts and names are checked before any file is read, so a wrong
    # argument raises ValueError whatever the files hold (R51).
    def self.build(program, files: [], text: [], name: Source::TEXT_NAME)
      texts = Source.from_texts(text, name:)
      sources = Source.numbered([*files.map { Source.from_file(_1) }, *texts], first: program.sources.size)
      rows = FactReader.rows(sources, relations: program.relations)
      new(program, (program.facts + rows).freeze, (program.sources + sources.map(&:name)).freeze)
    end

    def initialize(program, stated, sources, edits: 0, earlier: {}.freeze)
      @program = program
      @stated = stated
      @sources = sources
      @edits = edits
      @earlier = earlier
      @results = Memo.new
      @sorted = Memo.new
      @indexes = Memo.new
      @statements = Memo.new
      freeze
    end

    # R55: a database that also states the rows; one that states none of
    # them, every statement of each removed; and one stating new in place
    # of old. A row given as a Ruby object is located at the call (R51).
    # with(text:, name:) states instead the rows of facts text, each
    # located at its fact (R64). R64 gives with(row) and with(row, text:
    # nil) one meaning: a keyword whose value is nil is not given. Any
    # other value is checked as a database's text: and name: are
    # (Source.from_texts). A keyword other than text: and name: raises
    # ValueError even when its value is nil. The receiver is unchanged.
    def with(*rows, **keywords)
      unknown = keywords.keys - %i[text name]
      unless unknown.empty?
        raise ValueError.new("with takes no keyword #{Strata.printable(unknown.first.to_s)}", value: unknown.first)
      end

      text, name = keywords.values_at(:text, :name)
      return edit(add: stated_at(caller_locations(1, 1).first, rows)) if NilClass === text && NilClass === name
      raise ValueError.new("with takes name: only with text:", value: name) if NilClass === text
      raise ValueError.new("with takes rows or text:, not both", value: rows) unless rows.empty?

      with_text(text, name: NilClass === name ? Source::TEXT_NAME : name)
    end

    def without(*rows) = edit(remove: rows.map { key(_1) })

    # old is taken through R56 before new, as the edit reads them.
    def replace(old, new)
      removing = key(old)
      edit(remove: [removing], add: stated_at(caller_locations(1, 1).first, [new]))
    end

    # Every finding, the skipped names (R49 to R52) and what the check
    # counted (Stats); raises only LimitError.
    def check(limits: Limits.new) = result(limits).report

    # The model when the check has no findings, else raises Rejected (R54).
    def check!(limits: Limits.new)
      kept = result(limits)
      raise Rejected, kept.report.findings unless kept.model

      kept.model
    end

    private

    # A completed check: its report; when it has no findings, its model,
    # nil otherwise; and its Evaluator::Record, for a database an edit of
    # this one makes to reuse.
    Result = Data.define(:report, :model, :record)
    private_constant :Result

    def result(limits) = @results.fetch(limits) { evaluate(limits) }

    # The Stated rows given as Ruby objects to an edit, each taken
    # through R56 (key) and located at the call, column 0, with the
    # edit's one source position (R51, R52).
    def stated_at(call, rows)
      at = Location.new(file: call.path, line: call.lineno, column: 0, source: edit_source)
      rows.map { key(_1) }.map { |relation, values| Stated.new(relation:, values:, at:) }
    end

    # The edit adding the rows of facts texts, read as facts sources are
    # read (FactReader.rows), each text a source position of its own after
    # every source and every earlier edit (R52, R64). A text stating no
    # row changes nothing and is refused by name, and by its place in the
    # list when the edit has several texts.
    def with_text(text, name:)
      texts = Source.numbered(Source.from_texts(text, name:), first: edit_source)
      rows = FactReader.rows(texts, relations: program.relations)
      stating = rows.to_h { [_1.at.source, true] }
      empty = texts.find { !stating.key?(_1.order) }
      refuse_empty(empty, texts) if empty

      edit(add: rows, positions: texts.size)
    end

    def refuse_empty(empty, texts)
      which = texts.size > 1 ? "text #{empty.order - texts.first.order + 1} of #{texts.size}" : "a text"
      raise RowError.new("#{which} stating no row changes nothing", relation: nil, file: empty.name)
    end

    # The database an edit makes; the receiver is unchanged (R55).
    #
    # * remove holds the keys of rows given as Ruby objects and add their
    #   Stated rows, or the rows of facts text; the caller took every row
    #   given as a Ruby object through R56 before the edit (R46), so the
    #   database holds only values R56 passed, whatever built the row.
    # * A row removed is one no rules source states (R57), is stated, and
    #   is given once.
    # * A row added, of any relation, is neither stated by the receiver
    #   nor given twice. The RowError refusing a row read from text is
    #   located at its fact (R51); a fact's column counts from 1 (R3),
    #   and a row given as a Ruby object, located at its call column 0,
    #   gives an unlocated RowError.
    #
    # replace(old, new) is one edit, its new row located at the replace
    # call. replace(old, old) adds a row the receiver states, so the check
    # of added rows refuses it (R55) unless a rules source states old,
    # when the check of removed rows refuses it first (R57). The edit
    # takes positions source positions: one for rows given as Ruby objects,
    # one for each text (R52).
    def edit(remove: [], add: [], positions: 1)
      raise RowError.new("an edit of no row changes nothing", relation: nil) if remove.empty? && add.empty?

      gone = remove.each_with_object({}) do |key, seen|
        refuse(key, "no edit may remove a row a rules source states") if program.rules_stated.key?(key)
        refuse(key, "an edit removing a row not stated changes nothing") unless statements.key?(key)
        refuse(key, "an edit removing a row twice changes nothing more") if seen.key?(key)
        seen[key] = true
      end
      added = add.each_with_object({}) do |row, seen|
        at = row.at.column.zero? ? nil : row.at
        refuse(row.key, "an edit adding a row already stated changes nothing", at:) if statements.key?(row.key)
        refuse(row.key, "an edit adding a row twice changes nothing more", at:) if seen.key?(row.key)
        seen[row.key] = row
      end
      changed = [*remove, *added.keys].to_h { [_1.first, true] }.freeze
      self.class.new(program, [*unstate(stated, gone), *added.values].freeze, sources, edits: @edits + positions,
                                                                                    earlier: earlier_for(changed))
    end

    # What a database an edit of this one makes reuses, by limits value:
    # this database's own result, else the one it reuses itself, with the
    # relations changed since joined by those the edit changes.
    def earlier_for(changed)
      inherited = @earlier.transform_values { _1.with(changed: _1.changed.merge(changed).freeze) }
      own = @results.to_h.transform_values { Evaluator::Earlier.new(record: _1.record, changed:) }
      inherited.merge(own).freeze
    end

    # The key, [relation, values], of a row given to an edit; anything
    # but a row of this program's relations raises ValueError.
    def key(row)
      relation = program.relations.each_value.find { _1.row === row }
      raise ValueError.new("a #{row.class} is not a row of this program", value: row) unless relation

      [relation.name, Value.row(relation, row.to_h).values.freeze]
    end

    # Raises the RowError of a row an edit may not take: the reason, then
    # the row, so a long row cut by Error's limit leaves the reason whole.
    # The row and the pattern are built from the key's checked values, not
    # from the row the caller gave.
    def refuse(key, reason, at: nil)
      row = program[key.first].row.new(**pattern(key))
      raise RowError.new("#{reason}: #{Finding.row_text(row)}", relation: key.first, pattern: pattern(key), at:)
    end

    # A key's values by column name.
    def pattern((name, values)) = program[name].column_names.zip(values).to_h

    # Every row the database states, by key, built on the first edit.
    def statements = @statements.fetch(:keys) { stated.to_h { [_1.key, true] } }

    # The statements left when every statement of each row gone, by key,
    # is removed.
    def unstate(rows, gone) = gone.empty? ? rows : rows.reject { gone.key?(_1.key) }

    # The source position of the rows the next edit adds, or of its first
    # text: after every source and every earlier edit.
    def edit_source = sources.size + @edits

    # The distinct rows the database states of a relation, in R11's order.
    # A relation a rule derives has rows only a model knows.
    def ordered(relation, pattern)
      name = relation.name
      if program.derived?(name)
        raise RowError.new("#{name} is derived by rules; read it from a model", relation: name, pattern:)
      end

      @sorted.fetch(name) do
        distinct = stated.filter_map { _1.values if _1.relation == name }.uniq
        Order.sort_rows(distinct).freeze
      end
    end

    def evaluate(limits)
      report, _, record = Evaluator.new(program, stated, limits:, earlier: @earlier[limits]).call
      Result.new(report:, model: (Model.new(program, record.rows, limits:) if report.findings.empty?), record:)
    end

    attr_reader :indexes
  end

  # Every relation's rows of a database without findings, in R11's order,
  # and the limits of the check that made it, which its queries count
  # against (R60).
  class Model
    include Reading

    attr_reader :program

    # rows maps each relation's name to its rows in any order; a
    # relation's rows are put in order the first time they are read, and
    # kept.
    def initialize(program, rows, limits:)
      @program = program
      @rows = rows
      @limits = limits
      @sorted = Memo.new
      @indexes = Memo.new
      @answers = Memo.new
      freeze
    end

    # The answers of a query (R58): an Enumerator of Data, one for each
    # distinct combination of the values of the query's variables that
    # no keyword binds.
    def query(text, **bindings) = Query.answers(program, @rows, text, bindings, limits: @limits, classes: @answers)

    private

    attr_reader :indexes

    def ordered(relation, _pattern) = @sorted.fetch(relation.name) { Order.sort_rows(@rows.fetch(relation.name)).freeze }
  end
end
