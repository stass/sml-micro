# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require_relative "errors"
require_relative "syntax"
require_relative "declarations"
require_relative "checker"
require_relative "compile"

module Strata
  # A row a source or an edit states (R19, R21, R23, R55): the relation,
  # the values in column order and the location of its statement (R51).
  # A Stated says nothing of which source stated it; Program#rules_stated
  # holds the keys of the rows a rules source states.
  Stated = Data.define(:relation, :values, :at) do
    # The row's key, [relation, values]: what identifies a stated row
    # whatever states it.
    def key = [relation, values].freeze
  end

  # A program: declarations, stated rows, rules and constraints, parsed,
  # resolved, typed and stratified (docs/design.md section 7.1).
  # relations maps each name to its Relation in declaration order; facts
  # lists the stated rows in statement order (R22). rules_stated holds the
  # key of each of them: the rows no edit may remove (R57). rules and
  # constraints hold one Checked each; nodes lists the nodes of R44, each
  # a Node with its compiled chains, every node after the nodes it depends
  # on; checks holds one compiled Check for each constraint, in statement
  # order; sources names the rules sources in order. Every chain is
  # compiled when the program is built and shared by every database and
  # check of the program (design section 6.2). The nodes and checks are
  # derived from the rules and constraints, so a program is built only by
  # build and never copied with members changed.
  Program = Data.define(:relations, :facts, :rules_stated, :rules, :constraints, :nodes, :checks, :sources) do
    # The relation of a name, with its row class (docs/design.md section
    # 5.2); raises ProgramError when no relation has that name.
    def [](name) = relations.fetch(name) { raise ProgramError, "no relation #{name.inspect} is declared" }

    def with(**) = raise(Error, "a program is built from its sources, never copied with members changed")

    # The database of this program and its facts sources (R2, R23).
    def database(files: [], text: [], name: Source::TEXT_NAME) = Database.build(self, files:, text:, name:)

    # Whether a rule derives rows of the relation of this name (R24).
    def derived?(name) = rules.any? { _1.statement.head.relation == name }

    # The program of a list of statements, in the order the sources give
    # them.
    def self.build(statements, sources:)
      relations = Declarations.resolve(statements.grep(Syntax::Declaration)).freeze
      facts = Facts.new(relations).call(Facts.of(statements))
      known = known_values(relations, facts, statements.grep(Syntax::Rule))
      rules = statements.grep(Syntax::Rule).map { Checker.rule(_1, relations, known:) }
      constraints = statements.grep(Syntax::Forbid).map { Checker.constraint(_1, relations, known:) }
      refuse_relation_labels(constraints.map(&:statement), relations)
      graph = Graph.new(relations, rules)
      by_head = rules.each_with_index.group_by { |checked, _| checked.statement.head.relation }
      nodes = graph.nodes.map do |names|
        deriving = names.flat_map { by_head.fetch(_1, []) }.sort_by(&:last)
        Compile.node(names, reads: graph.reads(names), deriving:, relations:)
      end
      checks = constraints.map { Compile.constraint(_1, relations:) }
      rules_stated = facts.to_h { [_1.key, true] }.freeze
      new(relations:, facts:, rules_stated:, rules: rules.freeze, constraints: constraints.freeze,
          nodes: nodes.freeze, checks: checks.freeze, sources: sources.freeze)
    end

    # R47: a label is no relation's name, so that Report#skipped can list
    # both kinds of name in one list (R50). Any number of constraints may
    # carry one label.
    def self.refuse_relation_labels(forbids, relations)
      clash = forbids.find { relations.key?(_1.label) }
      raise ProgramError.new("label #{clash.label} is also the name of the relation #{clash.label}", at: clash.at) if clash
    end
    private_class_method :refuse_relation_labels

    # R62: the known values of every closed domain, a relation that types
    # some column, that the rules sources state and that no rule derives,
    # each a Hash keyed by the first-column values of its stated rows.
    def self.known_values(relations, facts, rules)
      domains = relations.values.flat_map(&:columns).filter_map { _1.type.relation if _1.type.is_a?(Domain) }
      derived = rules.to_h { [_1.head.relation, true] }
      closed = domains.reject { derived.key?(_1) }.to_h { [_1, true] }
      facts.select { closed.key?(_1.relation) }.group_by(&:relation)
           .transform_values { |rows| rows.to_h { [_1.values.first, true] }.freeze }.freeze
    end
    private_class_method :known_values
  end

  # The rows that facts and blocks state, checked against the
  # declarations (R19, R21).
  class Facts
    # One expanded fact statement (docs/design-labels-blocks-and-text.md
    # section 1) as Facts checks it: the relation, the column and value of
    # each argument in written order, where its atom starts, and head, the
    # distance back (at least 1) in the expanded list from this Stating to
    # that of the block head immediately enclosing it, or nil for a
    # statement in no block. A block head is a Stating like any other,
    # before its inner facts. A distance names the head within the
    # statements of the one source both are in, so lists of the statements
    # of separate sources concatenate into the list Facts#call maps.
    Stating = Data.define(:relation, :pairs, :at, :head)

    # The expanded statements of the facts and blocks among statements, in
    # text order, each block flattened in place by one loop over a stack.
    def self.of(statements)
      statements.each_with_object([]) do |statement, statings|
        case statement
        in Syntax::Fact[atom:] then statings << stating(atom, nil)
        in Syntax::Block then expand(statement, statings)
        else nil
        end
      end
    end

    # Appends a block's expanded statements: its head, then each inner
    # fact, a nested block's in its place. Each pending node carries the
    # position of its head in statings, from which the node's distance
    # back is measured when it is appended.
    def self.expand(block, statings)
      pending = [[block, nil]]
      until pending.empty?
        node, position = pending.pop
        head = position && (statings.size - position)
        case node
        in Syntax::Block[head: atom, facts:]
          statings << stating(atom, head)
          pending.concat(facts.reverse.map { [_1, statings.size - 1] })
        in Syntax::Atom then statings << stating(node, head)
        end
      end
    end

    def self.stating(atom, head) =
      Stating.new(relation: atom.relation, pairs: atom.args.map { [_1.column, _1.value.value] }, at: atom.at, head:)
    private_class_method :expand, :stating

    def initialize(relations)
      @relations = relations
    end

    # The row of each Stating, in order: an inner fact's head comes before
    # it, so its row is there, head rows back, when the inner fact takes
    # from it. A head of 0 would wrongly name the first row; Facts.of and
    # FactReader measure each distance from a position before the fact's,
    # so none is.
    def call(statings)
      statings.each_with_object([]) do |stating, rows|
        rows << (stating.head ? inner_row(stating, rows.fetch(-stating.head)) : row(stating, stating.pairs))
      end.freeze
    end

    private

    # An inner fact takes from its head's row the columns it shares with
    # that head (R21) and gives the rest; giving one it takes is an error
    # naming the first such column in column order.
    def inner_row(stating, head_row)
      relation = relation(stating)
      taken = taken_columns(relation, head_row.relation).zip(head_row.values)
      given = relation.column_names.find { |name| taken.assoc(name) && stating.pairs.assoc(name) }
      error(stating, "an inner fact of #{stating.relation} takes #{given} from its block") if given
      row(stating, [*taken, *stating.pairs])
    end

    # Under a head of its parent (R63) an inner fact takes the columns
    # its parent clause names, the clause's i-th the head's i-th value;
    # under any other head, its first column, the head's first value.
    def taken_columns(relation, head) =
      relation.parent&.relation == head ? relation.parent.columns : [relation.columns.first.name]

    def row(stating, pairs)
      relation = relation(stating)
      values = pairs.to_h
      unknown = pairs.find { !relation.find_column(_1.first) }&.first
      error(stating, "relation #{stating.relation} has no column #{unknown}") if unknown
      error(stating, "a fact of #{stating.relation} gives a column twice") if values.size < pairs.size
      missing = relation.column_names.find { !values.key?(_1) }
      error(stating, "a fact of #{stating.relation} lacks column #{missing}") if missing
      Stated.new(relation: stating.relation, values: relation.column_names.map { values.fetch(_1) }.freeze, at: stating.at)
    end

    def relation(stating) = @relations.fetch(stating.relation) { error(stating, "relation #{stating.relation} is not declared") }

    def error(stating, text) = raise ProgramError.new(text, at: stating.at)
  end

  # The dependency graph of R44 and the stratification check of R45. A
  # relation depends on the target of each of its references and on every
  # relation in the body of a rule that derives it.
  class Graph
    def initialize(relations, rules)
      @relations = relations
      @rules = rules
      @edges = relations.to_h { |name, relation| [name, relation.references.map(&:target)] }
      rules.each { @edges[_1.statement.head.relation].concat(Syntax.relations(_1.statement.body)) }
    end

    # The nodes, each after the nodes it depends on; raises when a rule
    # negates or folds over its own node.
    def nodes
      components = strongly_connected
      node_of = components.each_with_index.with_object({}) { |(names, index), map| names.each { map[_1] = index } }
      @rules.each { stratified(_1.statement, node_of) }
      components
    end

    # The relations outside a node that its relations depend on, each
    # once: its edges to other nodes.
    def reads(names) = (names.flat_map { @edges.fetch(_1) }.uniq - names).freeze

    private

    def atom_relation(literal)
      case literal
      in Syntax::Atom[relation:] then relation
      in Syntax::Negation[atom:] then atom.relation
      else nil
      end
    end

    # R45: no negated atom, and nothing inside aggregate braces, names a
    # relation of the head's own node.
    def stratified(rule, node_of)
      node = node_of.fetch(rule.head.relation)
      guarded = rule.body.flat_map do |literal|
        case literal
        in Syntax::Negation[atom:] then [atom.relation]
        in Syntax::Aggregate[body:] then body.filter_map { atom_relation(_1) }
        else []
        end
      end
      looped = guarded.find { node_of.fetch(_1) == node }
      return unless looped

      raise ProgramError.new("#{rule.head.relation} depends on #{looped} through not or an aggregate", at: rule.at)
    end

    # Tarjan's algorithm with an explicit stack, so a long chain of
    # relations cannot exhaust the Ruby stack. A component is emitted after
    # every component it reaches, which is the evaluation order.
    def strongly_connected
      index = {}
      low = {}
      stack = []
      on_stack = {}
      components = []
      @edges.each_key do |root|
        next if index.key?(root)

        work = [[root, 0]]
        until work.empty?
          vertex, next_edge = work.last
          if next_edge.zero?
            index[vertex] = low[vertex] = index.size
            stack << vertex
            on_stack[vertex] = true
          end
          successors = @edges.fetch(vertex)
          if next_edge < successors.size
            work[-1] = [vertex, next_edge + 1]
            successor = successors[next_edge]
            if !index.key?(successor) then work << [successor, 0]
            elsif on_stack[successor] then low[vertex] = [low[vertex], index[successor]].min
            end
          else
            work.pop
            low[work.last.first] = [low[work.last.first], low[vertex]].min unless work.empty?
            next unless low[vertex] == index[vertex]

            component = []
            component << stack.pop.tap { on_stack.delete(_1) } until component.last == vertex
            components << component.reverse.freeze
          end
        end
      end
      components.freeze
    end
  end
end
