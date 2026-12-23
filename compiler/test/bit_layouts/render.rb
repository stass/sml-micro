# frozen_string_literal: true

# The layouts of the bit-syntax specification as source text, with the
# verdicts the specification gives them, for the compiler's layout check
# to be compared with.
#
#   ruby -I STRATA_LIB render.rb SPEC_DIR > OUT
#   ruby -I STRATA_LIB render.rb SPEC_DIR vectors > OUT
#   ruby -I STRATA_LIB render.rb SPEC_DIR matches > OUT
#
# Every pattern and builder of every case file of SPEC_DIR/cases is
# written as one record:
#
#   layout FILE ID
#   form pattern | form builder DEST    (DEST the builder's destination)
#   subject bytes | subject bits        (a pattern whose subject is stated)
#   variable NAME TYPE                  (each name in scope)
#   constant NAME TYPE VALUE            (each top-level val of the case)
#   source <<TERM:FORMAT, ...>>
#   finding RULE FIELD NAME             (FIELD and NAME "-" where unbound)
#   schedule                            (a pattern of a case with no finding)
#   check FIELD CHECK DUE               (its size, start and end checks)
#   end
#
# The findings are the specification's own, from checking the case file
# with the specification: every violation of a rule the layout check
# makes, FIELD the segment it binds as j and NAME the diagnostic r or the
# name x.  A pattern of a case file with no finding also has its
# schedule: each size, start and end check of a field, with the field it
# falls due at, or `static`.  Every other violation must be of a rule
# named as not compared, and the case must have no finding but
# violations; anything else stops the renderer with a message naming it.
# After the layouts, one line per pairing of a form, a format and a term:
#
#   pair FORM KIND TERM legal | pair FORM KIND TERM DIAGNOSTIC
#
# and one line per reason a parse gives in its `Bad` arm:
#
#   reason ID
#
# With `vectors`, it writes instead every parse input and every build of
# the cases, each with its layout as above (its findings left out: a case
# with a vector has none but violations of the rules not compared), the
# values the case gives and the results the specification states:
#
#   input FILE ID | build FILE ID
#   form ... / subject ... / variable ... / constant ... / source ...
#   owner HEX AT BITS                   (an input's view of its owner)
#   given NAME VALUE                    (each value the case gives a name)
#   operand ORD HEX AT BITS             (a build's bytes or bits operand)
#   expect OUTCOME N REASON             (an input's parse: done, need, bad)
#   value NAME VALUE | view NAME AT BITS  (what Done binds)
#   fault FAULT | built HEX BITS        (a build's fault or its value)
#   end
#
# With `matches`, it writes instead every match of the cases, with the
# names in scope of its clauses' layouts, each clause's layout as source
# text in clause order, and the specification's complete verdicts on it:
#
#   match FILE ID TYPE                  (TYPE the subject's: bytes or bits)
#   variable ... / constant ...         (as above, each name once)
#   clause SOURCE                       (each clause, in order from 0)
#   redundant ORD                       (each clause found redundant)
#   not_exhaustive                      (when the match is found so)
#   end
#
# Nothing here judges a layout or runs one; it only writes the
# specification's facts and verdicts in the compiler's notation.

require "strata"

module BitLayouts
  # A case the renderer cannot write faithfully.
  class Error < StandardError; end

  # The rules of the layout check: the verdicts a compiler gives on a
  # layout's text and the types in scope, before anything runs.
  RULES = %i[
    width_out_of_range little_endian_width unsized_not_last segment_refused
    literal_out_of_field bytes_field_over_bits_subject binder_repeated
    pin_names_own_binder pin_not_in_scope pin_type_differs
    binder_shadows_integer_variable binder_reuses_other_integer_type
    size_forward_reference size_names_enclosing_variable
    size_names_non_integer term_type_differs static_size_invalid
    static_misaligned static_end_beyond_int static_not_whole
    max_not_constant size_literal_out_of_int
  ].freeze

  # The rules the layout check is not compared on: the verdicts on a match
  # as a whole, and the checks of a case's own vectors.
  NOT_COMPARED = %i[
    clause_redundant match_not_exhaustive parse_differs binding_differs
    build_differs writer_differs reassembly_differs
  ].freeze

  OPERATORS = { add: "+", sub: "-", mul: "*", div: "div", mod: "mod" }.freeze

  # A case's facts by relation, each row a hash of its columns.
  class Facts
    def initialize(program, database)
      @rows = Hash.new { |hash, key| hash[key] = [] }
      database.stated.each do |row|
        columns = program[row.relation].column_names
        @rows[row.relation] << columns.zip(row.values).to_h
      end
    end

    def all(relation, **where)
      @rows[relation].select do |row|
        where.all? { |key, value| row[key] == value }
      end
    end

    def one(relation, **where) = all(relation, **where).first
  end

  module_function

  def integer(value) = value.negative? ? "~#{-value}" : value.to_s

  def size_text(facts, layout, node)
    if (literal = facts.one(:size_lit, layout: layout, node: node))
      integer(literal[:value])
    elsif (ref = facts.one(:size_ref, layout: layout, node: node))
      ref[:name].to_s
    else
      op = facts.one(:size_op, layout: layout, node: node)
      left = size_text(facts, layout, op[:left])
      right = size_text(facts, layout, op[:right])
      "(#{left} #{OPERATORS.fetch(op[:fn])} #{right})"
    end
  end

  def format_text(facts, layout, seg)
    ord = seg[:ord]
    case seg[:kind]
    when :uint, :sint
      format = facts.one(:int_format, layout: layout, ord: ord)
      sign = seg[:kind] == :uint ? "u" : "i"
      "#{sign}#{format[:width]}#{format[:endian] == :le ? "le" : ""}"
    else
      size = facts.one(:seg_size, layout: layout, ord: ord)
      return seg[:kind].to_s unless size

      max = facts.one(:seg_max, layout: layout, ord: ord)
      bound = max ? " max #{size_text(facts, layout, max[:node])}" : ""
      "#{seg[:kind]}(#{size_text(facts, layout, size[:node])}#{bound})"
    end
  end

  def term_text(facts, layout, seg)
    ord = seg[:ord]
    case seg[:term]
    when :name then facts.one(:seg_name, layout: layout, ord: ord)[:name].to_s
    when :pin then "^#{facts.one(:seg_name, layout: layout, ord: ord)[:name]}"
    when :skip then "_"
    when :literal
      integer(facts.one(:seg_literal, layout: layout, ord: ord)[:value])
    when :word
      "0wx#{facts.one(:seg_literal, layout: layout, ord: ord)[:value].to_s(16).upcase}"
    when :real then "1.5"
    when :char then '#"a"'
    when :expr
      "(#{integer(facts.one(:seg_literal, layout: layout, ord: ord)[:value])})"
    when :string then "\"ab\""
    end
  end

  def source(facts, layout)
    segments = facts.all(:seg, layout: layout).sort_by { _1[:ord] }
    fields = segments.map do |seg|
      "#{term_text(facts, layout, seg)}:#{format_text(facts, layout, seg)}"
    end
    "<<#{fields.join(", ")}>>"
  end

  # The subject types the case gives a pattern: stated, or those of its
  # inputs and of the matches it is a clause of. A bits subject is the one
  # a bytes field is refused over, so it wins.
  def subject(facts, layout)
    types = facts.all(:subject, layout: layout).map { _1[:type] }
    types += facts.all(:input, layout: layout).map { _1[:type] }
    types += facts.all(:clause, layout: layout).map do |clause|
      facts.one(:match, id: clause[:match])[:type]
    end
    types.include?(:bits) ? :bits : types.first
  end

  def form(facts, layout)
    builder = facts.one(:builder, id: layout)
    return "pattern" unless builder

    "builder #{builder[:dest]}"
  end

  # The case's violations of the rules the layout check makes. Every
  # finding is a violation, of a rule either compared or named as not
  # compared; any other finding raises.
  def compared(findings, file)
    findings.select do |finding|
      unless finding.is_a?(Strata::Violation)
        raise Error, "#{file}: a #{finding.class} finding, not a violation: " \
                     "#{finding.inspect}"
      end
      if RULES.include?(finding.label)
        next true if finding.bindings.key?(:l)

        raise Error, "#{file}: a violation of #{finding.label} names no layout"
      end
      next false if NOT_COMPARED.include?(finding.label)

      raise Error, "#{file}: a violation of #{finding.label}, a rule " \
                   "neither compared nor named as not compared"
    end
  end

  def finding_lines(violations, layout)
    violations
      .select { _1.bindings[:l] == layout }
      .map do |violation|
        bindings = violation.bindings
        name = bindings[:r] || bindings[:x]
        "finding #{violation.label} #{bindings.fetch(:j, "-")} #{name || "-"}"
      end
      .uniq.sort
  end

  def layout_record(out, file, facts, violations, layout, model)
    out.puts "layout #{file} #{layout}"
    layout_lines(out, facts, layout)
    finding_lines(violations, layout).each { out.puts _1 }
    if model && facts.one(:pattern, id: layout)
      schedule_lines(model, layout).each { out.puts _1 }
    end
    out.puts "end"
  end

  # The schedule of a pattern: each check it has with its due field.
  def schedule_lines(model, layout)
    dues = model.query("due(layout: l, ord: j, check: c, field: d)")
                .select { _1.l == layout }.to_h { [[_1.j, _1.c], _1.d] }
    checks = model.query("has_check(layout: l, ord: j, check: c)")
                  .select { _1.l == layout }
                  .map do |check|
                    due = dues.fetch([check.j, check.c], "static")
                    "check #{check.j} #{check.c} #{due}"
                  end
    ["schedule", *checks.sort]
  end

  # A layout's form, subject, names in scope and source.
  def layout_lines(out, facts, layout)
    out.puts "form #{form(facts, layout)}"
    subject = subject(facts, layout) unless facts.one(:builder, id: layout)
    out.puts "subject #{subject}" if subject
    facts.all(:variable, layout: layout).each do |variable|
      out.puts "variable #{variable[:name]} #{variable[:type]}"
    end
    facts.all(:constant).each do |constant|
      out.puts "constant #{constant[:name]} #{constant[:type]} " \
               "#{constant[:value]}"
    end
    out.puts "source #{source(facts, layout)}"
  end

  def view_text(facts, id)
    view = facts.one(:view, id: id)
    hex = view[:owner].delete(" ").upcase
    "#{hex.empty? ? "-" : hex} #{view[:at]} #{view[:bits]}"
  end

  def given_lines(out, facts, context)
    facts.all(:given, context: context).sort_by { _1[:name] }.each do |given|
      out.puts "given #{given[:name]} #{given[:value]}"
    end
  end

  def input_record(out, file, facts, input)
    out.puts "input #{file} #{input[:id]}"
    layout_lines(out, facts, input[:layout])
    out.puts "owner #{view_text(facts, input[:view])}"
    given_lines(out, facts, input[:id])
    expected = facts.one(:expect_parse, input: input[:id])
    raise Error, "#{file}: input #{input[:id]} states no result" unless expected

    out.puts "expect #{expected[:outcome]} #{expected[:n]} #{expected[:reason]}"
    facts.all(:expect_value, input: input[:id]).sort_by { _1[:name] }.each do |value|
      out.puts "value #{value[:name]} #{value[:value]}"
    end
    facts.all(:expect_view, input: input[:id]).sort_by { _1[:name] }.each do |view|
      out.puts "view #{view[:name]} #{view[:at]} #{view[:bits]}"
    end
    out.puts "end"
  end

  def build_record(out, file, facts, build)
    out.puts "build #{file} #{build[:id]}"
    layout_lines(out, facts, build[:layout])
    given_lines(out, facts, build[:id])
    facts.all(:operand, build: build[:id]).sort_by { _1[:ord] }.each do |operand|
      out.puts "operand #{operand[:ord]} #{view_text(facts, operand[:view])}"
    end
    fault = facts.one(:expect_fault, build: build[:id])
    built = facts.one(:expect_built, build: build[:id])
    if fault
      out.puts "fault #{fault[:fault]}"
    elsif built
      out.puts "built #{view_text(facts, built[:view])}"
    else
      raise Error, "#{file}: build #{build[:id]} states no result"
    end
    out.puts "end"
  end

  # Every parse input and build of the cases, in file and id order.
  def render_vectors(spec_dir, out)
    program = Strata.program(files: [File.join(spec_dir, "bitsyntax.dl")])
    Dir[File.join(spec_dir, "cases", "*.dl")].sort.each do |path|
      file = File.basename(path, ".dl")
      database = program.database(text: case_text(path), name: file)
      facts = Facts.new(program, database)
      next if facts.all(:input).empty? && facts.all(:build).empty?

      compared(database.check.findings, file).each do |violation|
        raise Error, "#{file}: a case with vectors and the finding " \
                     "#{violation.label}"
      end
      facts.all(:input).sort_by { _1[:id] }.each do |input|
        input_record(out, file, facts, input)
      end
      facts.all(:build).sort_by { _1[:id] }.each do |build|
        build_record(out, file, facts, build)
      end
    end
  end

  MATCH_RULES = %i[clause_redundant match_not_exhaustive].freeze

  # The specification's verdicts on match ID among a case's findings.
  def verdict_lines(findings, id)
    findings
      .select { MATCH_RULES.include?(_1.label) && _1.bindings[:m] == id }
      .map do |finding|
        if finding.label == :clause_redundant
          "redundant #{finding.bindings.fetch(:b)}"
        else
          "not_exhaustive"
        end
      end
      .uniq.sort
  end

  def match_record(out, file, facts, findings, match)
    id = match[:id]
    clauses = facts.all(:clause, match: id).sort_by { _1[:ord] }
    unless clauses.map { _1[:ord] } == (0...clauses.size).to_a
      raise Error, "#{file}: the clauses of match #{id} are not numbered from 0"
    end

    out.puts "match #{file} #{id} #{match[:type]}"
    layouts = clauses.map { _1[:layout] }
    layouts.flat_map { facts.all(:variable, layout: _1) }
           .uniq { _1[:name] }.each do |variable|
      out.puts "variable #{variable[:name]} #{variable[:type]}"
    end
    facts.all(:constant).each do |constant|
      out.puts "constant #{constant[:name]} #{constant[:type]} #{constant[:value]}"
    end
    layouts.each { out.puts "clause #{source(facts, _1)}" }
    verdict_lines(findings, id).each { out.puts _1 }
    out.puts "end"
  end

  # Every match of the cases, in file and id order. A case with a match
  # has no finding of the layout check.
  def render_matches(spec_dir, out)
    program = Strata.program(files: [File.join(spec_dir, "bitsyntax.dl")])
    Dir[File.join(spec_dir, "cases", "*.dl")].sort.each do |path|
      file = File.basename(path, ".dl")
      database = program.database(text: case_text(path), name: file)
      facts = Facts.new(program, database)
      next if facts.all(:match).empty?

      findings = database.check.findings
      compared(findings, file).each do |violation|
        raise Error, "#{file}: a case with matches and the finding " \
                     "#{violation.label}"
      end
      facts.all(:match).sort_by { _1[:id] }.each do |match|
        match_record(out, file, facts, findings, match)
      end
    end
  end

  def case_text(path)
    File.read(path).gsub(/ZEROS(\d+)/) do
      (["00"] * Integer(Regexp.last_match(1))).join(" ")
    end
  end

  # Every writer of the cases that acts, one line each: its capacity, then
  # each action in order as OP N OUTCOME, up to the one that faulted.
  def render_writers(spec_dir, out)
    program = Strata.program(files: [File.join(spec_dir, "bitsyntax.dl")])
    Dir[File.join(spec_dir, "cases", "*.dl")].sort.each do |path|
      facts = Facts.new(program, program.database(text: case_text(path), name: File.basename(path, ".dl")))
      facts.all(:writer).sort_by { _1[:id] }.each do |writer|
        actions = facts.all(:action, writer: writer[:id]).sort_by { _1[:ord] }.filter_map do |action|
          stated = facts.all(:expect_action, writer: writer[:id], ord: action[:ord]).first
          "#{action[:op]} #{action[:n]} #{stated[:outcome]}" if stated
        end
        out.puts [writer[:id], writer[:capacity], *actions].join(" ") unless actions.empty?
      end
    end
  end

  def render(spec_dir, out)
    program = Strata.program(files: [File.join(spec_dir, "bitsyntax.dl")])
    Dir[File.join(spec_dir, "cases", "*.dl")].sort.each do |path|
      file = File.basename(path, ".dl")
      database = program.database(text: case_text(path), name: file)
      facts = Facts.new(program, database)
      findings = database.check.findings
      violations = compared(findings, file)
      model = database.check! if findings.empty?
      layouts = facts.all(:pattern).map { _1[:id] } +
                facts.all(:builder).map { _1[:id] }
      layouts.sort.each do |layout|
        layout_record(out, file, facts, violations, layout, model)
      end
    end
    pairs(program, out)
    reasons(program, out)
  end

  # The reasons of the specification's parse, which the compiler's
  # datatype of reasons must name each of.
  def reasons(program, out)
    model = program.database(text: "", name: "reasons").check!
    model.query("reason(id: r)").map(&:r).sort.each do |reason|
      out.puts "reason #{reason}"
    end
  end

  # The verdict on every pairing, from the specification's own tables.
  def pairs(program, out)
    model = program.database(text: "", name: "pairs").check!
    legal = model.query("legal(form: f, kind: k, term: t)")
                 .map { [_1.f, _1.k, _1.t] }
    refusals = model
               .query("refusal(form: f, kind: k, term: t, diagnostic: r)")
               .to_h { [[_1.f, _1.k, _1.t], _1.r] }
    model.query("form(id: f), kind(id: k), term(id: t)")
         .map { [_1.f, _1.k, _1.t] }.sort.each do |pair|
      verdict = legal.include?(pair) ? "legal" : refusals.fetch(pair)
      out.puts "pair #{pair.join(" ")} #{verdict}"
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    case ARGV
    in [spec_dir] then BitLayouts.render(spec_dir, $stdout)
    in [spec_dir, "vectors"] then BitLayouts.render_vectors(spec_dir, $stdout)
    in [spec_dir, "writers"] then BitLayouts.render_writers(spec_dir, $stdout)
    in [spec_dir, "matches"] then BitLayouts.render_matches(spec_dir, $stdout)
    else abort "usage: render.rb SPEC_DIR [vectors | matches | writers]"
    end
  rescue BitLayouts::Error => e
    abort "render.rb: #{e.message}"
  end
end
