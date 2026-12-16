# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require_relative "errors"
require_relative "syntax"
require_relative "value"

module Strata
  BASE_TYPES = %i[integer symbol string].freeze

  # Column types other than a base type (R13). An interval keeps the base
  # its upper bound is written in, which R61 prints by.
  Interval = Data.define(:low, :high, :base)
  Domain = Data.define(:relation)

  # A declared column. type is a base type (a Symbol of BASE_TYPES), an
  # Interval or a Domain; base is its base type; root is what its domain
  # chain ends in, a base type or an Interval (the type itself for a
  # column that is not a domain column).
  Column = Data.define(:name, :type, :base, :root)

  # A clause of R15. key is the list of key columns, empty without `per`.
  Clause = Data.define(:word, :key, :at)

  # A reference of R13: the relation's columns, in the reference's order
  # (for a parent, the clause's), whose values must be the first values
  # of some row of the target relation. over? tells whether a key of R15
  # names exactly its columns, in any order.
  Reference = Data.define(:columns, :target) do
    def over?(key) = columns.sort == key.sort
  end

  # A parent clause of R63: k distinct columns of the relation, in the
  # clause's order, whose values must be the first k values of a row of
  # the parent relation: the clause's i-th column holds the parent row's
  # i-th value (docs/design-labels-blocks-and-text.md section 5.3).
  # reference builds its Reference, which Declarations.references stores
  # in the relation's list; to_s prints the clause as written.
  Parent = Data.define(:relation, :columns) do
    def reference = Reference.new(columns:, target: relation)
    def to_s = Syntax::ParentClause.new(relation:, columns:, at: nil).to_s
  end

  # What a some or one key ranges over (R15, R17): giving is the reference
  # whose target's first values give the combinations; filters are
  # references cut to the columns the key holds, each keeping only the
  # combinations whose values in its columns begin a row of its target.
  KeyRange = Data.define(:giving, :filters)

  # A declared relation. parent is its Parent, or nil when it has none.
  # references lists its references: one for each column typed by a
  # domain, in column order, then the parent's. row is its row class, Data
  # over the column names (docs/design.md section 5.2); by_name indexes
  # the columns, so a lookup costs the same in a relation of any width.
  Relation = Data.define(:name, :columns, :clauses, :parent, :references, :at, :row, :by_name) do
    def initialize(name:, columns:, clauses:, parent:, references:, at:, row:,
                   by_name: columns.to_h { [_1.name, _1] }.freeze) = super
    def column_names = columns.map(&:name)
    def find_column(name) = by_name[name]

    # R15, R17: the range of a some or one key. The first reference with
    # exactly the key's columns gives the combinations. Every other
    # reference filters them by its longest prefix of columns that the
    # key holds, so the range is what the references admit in the key's
    # columns, whichever reference gives; a combination in it may still
    # need values outside the key that no target admits. A filter has one
    # column unless it is the parent's prefix; a reference whose first
    # column is not in the key plays no part. R15 has refused a key no
    # reference is over.
    def key_range(key)
      giving = references.find { _1.over?(key) }
      filters = (references - [giving]).filter_map do |reference|
        prefix = reference.columns.take_while { key.include?(_1) }
        Reference.new(columns: prefix.freeze, target: reference.target) unless prefix.empty?
      end
      KeyRange.new(giving:, filters: filters.uniq)
    end
  end

  # Turns the declarations of a program into its relations (R12 to R15).
  # Every check runs before the first row class is built, so a program
  # refused here defines no class.
  module Declarations
    module_function

    # The relations by name, in declaration order. Every relation's
    # columns are resolved first, since a parent clause compares its
    # columns with the parent's.
    def resolve(declarations)
      by_name = unique(declarations)
      roots = Roots.new(by_name)
      columns = by_name.transform_values do |declaration|
        declaration.columns.map { column(_1, declaration, by_name, roots) }.freeze
      end
      by_name.transform_values do |declaration|
        own = columns.fetch(declaration.name)
        index = own.to_h { [_1.name, _1] }
        parent = parent(declaration, index, columns)
        references = references(own, parent)
        clauses = declaration.clauses.grep(Syntax::Clause).map { clause(_1, declaration, index, references) }
        distinct_keys(clauses, declaration)
        Relation.new(name: declaration.name, columns: own, clauses: clauses.freeze, parent:, references:,
                     at: declaration.at, row: nil)
      end.tap { forest(_1) }.tap { parent_keys(_1) }.then { |relations| relations.transform_values { row_class(_1) } }
    end

    # The relation with its row class, Data over the column names, whose
    # class method relation gives the relation back
    # (docs/design.md section 5.2). Building a row checks its columns and
    # values and keeps a copy of each string (R56), with new or with:
    # before Ruby 3.3, Data#with builds a row without initialize, so with
    # builds it through new.
    def row_class(relation)
      row = Data.define(*relation.column_names) do
        def initialize(**given) = super(**Value.row(self.class.relation, given))
        def with(**changes) = changes.empty? ? self : self.class.new(**to_h, **changes)
      end
      relation.with(row:).tap { |with_row| row.define_singleton_method(:relation) { with_row } }
    end

    # R14: a column named after a public method that Ruby itself gives
    # every Data, asked of the running Ruby, or beginning with initialize.
    def refused_column?(name) =
      name.start_with?("initialize") || PROTOCOLS.include?(name) || ruby_data_method?(name)

    # Methods Ruby's core calls on any object when it is there, so a row
    # answering to one stops behaving as a row: to_ary (puts, flatten,
    # multiple assignment), to_a (splat), to_str, to_hash (keyword
    # splat), to_proc (&), to_int, to_io, to_path, to_regexp, coerce
    # (arithmetic with a row as the right operand) and method_missing.
    PROTOCOLS = %i[to_ary to_a to_str to_hash to_proc to_int to_io to_path to_regexp coerce
                   method_missing].freeze

    # Ruby's own: owned by Data or a class or module Ruby makes every Data
    # inherit, and defined in C or an <internal:> file. A library may add
    # a method in C too (json does on some Ruby versions), but into a
    # module of its own, so the owner tells it apart.
    def ruby_data_method?(name)
      return false unless Data.public_method_defined?(name)

      method = Data.instance_method(name)
      location = method.source_location
      RUBY_OWNERS.include?(method.owner) && (location.nil? || location.first.start_with?("<internal:"))
    end

    RUBY_OWNERS = [Data, Object, Kernel, BasicObject].freeze

    def unique(declarations)
      declarations.each_with_object({}) do |declaration, by_name|
        name = declaration.name
        error(declaration, "relation #{name} is declared twice") if by_name.key?(name)
        error(declaration, "a relation may not be named #{name}") if BASE_TYPES.include?(name)
        error(declaration, "relation #{name} has no columns") if declaration.columns.empty?
        columns = declaration.columns.map(&:name)
        repeated = columns.tally.find { _2 > 1 }&.first
        error(declaration, "column #{repeated} is declared twice") if repeated
        refused = columns.find { refused_column?(_1) }
        error(declaration, "column #{refused} is refused: every row answers to #{refused}") if refused
        by_name[name] = declaration
      end
    end

    def column(column, declaration, by_name, roots)
      type = column_type(column.type, declaration, by_name)
      root = type.is_a?(Domain) ? roots.fetch(type.relation) : type
      Column.new(name: column.name, type:, base: root.is_a?(Interval) ? :integer : root, root:)
    end

    def column_type(type, declaration, by_name)
      case type
      in Syntax::Interval[low:, high:]
        error(declaration, "interval #{type} is empty") if low.value > high.value
        Interval.new(low: low.value, high: high.value, base: high.base)
      in Syntax::TypeName[name:] if BASE_TYPES.include?(name) then name
      in Syntax::TypeName[name:] if by_name.key?(name) then Domain.new(relation: name)
      in Syntax::TypeName[name:] then error(declaration, "type #{name} is no type and no relation")
      end
    end

    # R13 and R63: each domain column is a reference of that one column to
    # its domain, in column order, then the parent is a reference of its
    # columns. A parent that is also its one column's domain is one
    # reference, so a row missing from it dangles once. This order is
    # R52's last key for Dangling findings, after row, first column and
    # width: it puts a column's domain before a one-column parent on that
    # column, the one tie those keys leave.
    def references(columns, parent)
      domains = columns.select { _1.type.is_a?(Domain) }
                       .map { Reference.new(columns: [_1.name].freeze, target: _1.type.relation) }
      (domains + [parent&.reference].compact).uniq.freeze
    end

    # R63: the declaration's parent, or nil without a parent clause. index
    # maps the declaration's column names to its columns; columns maps
    # every relation's name to its columns. The clause's i-th column meets
    # the parent's i-th, whatever its place in the declaration.
    def parent(declaration, index, columns)
      clauses = declaration.clauses.grep(Syntax::ParentClause)
      error(declaration, "relation #{declaration.name} has #{clauses.size} parent clauses") if clauses.size > 1
      return nil if clauses.empty?

      clause = clauses.first
      target = columns.fetch(clause.relation) do
        clause_error(declaration, clause, "the parent clause names no declared relation: #{clause.relation}")
      end
      stranger = clause.columns.find { !index.key?(_1) }
      clause_error(declaration, clause, "the parent clause names no column of #{declaration.name}: #{stranger}") if stranger
      repeated = clause.columns.tally.find { _2 > 1 }&.first
      clause_error(declaration, clause, "the parent clause names a column twice: #{repeated}") if repeated
      if clause.columns.size > target.size
        clause_error(declaration, clause, "the parent clause names more columns than #{clause.relation} has")
      end
      clause.columns.map { index.fetch(_1) }.zip(target).each do |mine, theirs|
        next if mine.base == theirs.base

        clause_error(declaration, clause, "column #{mine.name} of #{declaration.name} is #{mine.base}, " \
                                          "column #{theirs.name} of #{clause.relation} is #{theirs.base}")
      end
      Parent.new(relation: clause.relation, columns: clause.columns)
    end

    # An error in one clause of a declaration (R15, R63). The reason comes
    # first, so a clause too wide for the message's limit
    # (Error::TEXT_LIMIT) loses only its own tail.
    def clause_error(declaration, clause, reason) = error(declaration, "#{reason}: #{clause}")

    # R63: the parents form a forest. Each relation's chain of parents is
    # walked once, without recursion; a chain that comes back to a
    # relation already passed raises at that relation.
    def forest(relations)
      rooted = {}
      relations.each_key do |start|
        path = {}
        name = start
        until name.nil? || rooted.key?(name)
          relation = relations.fetch(name)
          raise ProgramError.new("the parents of #{name} lead back to it", at: relation.at) if path.key?(name)

          path[name] = true
          name = relation.parent&.relation
        end
        rooted.merge!(path)
      end
    end

    # R63: a parent's first k columns, k its clause's columns, are a key
    # of the parent: it has exactly k columns, or a lone or one clause
    # over exactly those columns, in any order. The clause reads the
    # parent's resolved clauses, so it runs once all are resolved.
    def parent_keys(relations)
      relations.each_value do |relation|
        next if relation.parent.nil?

        parent = relations.fetch(relation.parent.relation)
        names = parent.column_names.take(relation.parent.columns.size)
        next if names.size == parent.columns.size || parent.clauses.any? { keyed_by?(_1, names) }

        first = names.size == 1 ? "column" : "#{names.size} columns"
        raise ProgramError.new("a parent needs a lone or one clause over its first #{first}, so that a row nests " \
                               "under one of its rows: #{parent_key_advice(parent, names)}: parent #{parent.name}: " \
                               "#{relation.parent}", at: relation.at)
      end
    end

    def keyed_by?(clause, names) = %i[lone one].include?(clause.word) && clause.key.sort == names.sort

    # The clause a parent without the key of R63 should declare: one in
    # place of a some clause it has over those columns, which a lone
    # beside it would repeat (R15), else lone. The reason comes before
    # this advice and every name, so a wide key or a long parent name cut
    # by the message limit (Error::TEXT_LIMIT) never loses the reason.
    def parent_key_advice(parent, names)
      some = parent.clauses.find { _1.word == :some && _1.key.sort == names.sort }
      return Syntax::Clause.new(word: :lone, key: names, at: nil).to_s if some.nil?

      "#{Syntax::Clause.new(word: :one, key: some.key, at: nil)} in place of " \
        "#{Syntax::Clause.new(word: :some, key: some.key, at: nil)}"
    end

    # index maps the declaration's column names to its columns.
    def clause(clause, declaration, index, references)
      key = (clause.key || []).freeze
      unknown = key.find { !index.key?(_1) }
      clause_error(declaration, clause, "the clause names no column of #{declaration.name}: #{unknown}") if unknown
      clause_error(declaration, clause, "the clause names a column twice") if key.uniq.size < key.size
      if %i[lone one].include?(clause.word) && key.size == index.size
        clause_error(declaration, clause, "the clause names every column, so it always holds")
      end
      if %i[some one].include?(clause.word) && clause.key && references.none? { _1.over?(key) }
        clause_error(declaration, clause, "the clause needs the columns of one reference, " \
                                          "such as a column typed by a relation or the relation's parent")
      end
      Clause.new(word: clause.word, key:, at: clause.at)
    end

    def distinct_keys(clauses, declaration)
      repeated = clauses.group_by { _1.key.sort }.find { _2.size > 1 }
      error(declaration, "clauses #{repeated.last.map(&:word).join(' and ')} have the same key") if repeated
    end

    def error(declaration, text) = raise ProgramError.new(text, at: declaration.at)

    # The root of each relation's first column, followed through domains
    # (R13), each found once and without recursion; a chain that comes
    # back to a relation already passed raises.
    class Roots
      def initialize(by_name)
        @by_name = by_name
        @roots = {}
      end

      def fetch(name)
        path = {}
        until @roots.key?(name)
          declaration = @by_name.fetch(name)
          raise ProgramError.new("the first columns of #{name} lead back to it", at: declaration.at) if path.key?(name)

          path[name] = true
          type = Declarations.column_type(declaration.columns.first.type, declaration, @by_name)
          if type.is_a?(Domain) then name = type.relation
          else @roots[name] = type
          end
        end
        @roots.fetch(name).tap { |root| path.each_key { @roots[_1] = root } }
      end
    end
  end
end
