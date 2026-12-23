# frozen_string_literal: true

# Tables made at random, and the runs of schema_admission.rb.

class SchemaAdmission
  # Tables whose every part agrees with the rest, and what breaks one.
  class Hostile
    include SchemaTables

    SCALARS = %i[u8 i8 char u16 i16 u32 i32 u64 i64 f32 real pid service reply_to].freeze
    LEAVES = [*SCALARS, :bytes, :bytes, :string].freeze

    def initialize(seed) = @random = Random.new(seed)

    def pick(list) = list[@random.rand(list.length)]
    def chance(n) = @random.rand(n).zero?

    # The specification follows each choice of constructors, so a table has few.
    MOST_CHOICES = 60

    def table(depth)
      loop do
        run = run(depth)
        return run if choices(run) <= MOST_CHOICES
      end
    end

    def choices(run)
      run.reduce(1) do |product, entry|
        product * case entry
                  when Vector then choices(entry.run)
                  when Datatype then entry.alternatives.sum { _1.is_a?(Run) ? choices(_1.run) : 1 }
                  else 1
                  end
      end
    end

    def run(depth, scalar: false, most: 3)
      Array.new(@random.rand(1..most)) { entry(depth, scalar) }
    end

    def entry(depth, scalar)
      return pick(scalar ? SCALARS : LEAVES) if depth.zero? || chance(3)
      return flat(depth, scalar) if scalar || chance(3)

      case @random.rand(3)
      when 0 then vector(depth)
      when 1 then nullable(depth)
      else boxed(depth)
      end
    end

    def vector(depth)
      return Vector[SchemaTables.vector(1, ""), [pick(%i[u8 i8 char])]] if chance(4)
      return Vector[SchemaTables.vector(2, ""), [pick(%i[u16 i16])]] if chance(4)

      run = chance(8) ? [] : run(depth - 1, scalar: true, most: 2)
      Vector[SchemaTables.vector(0, SchemaTables.letters(run)), run]
    end

    # The widest payload gives the layout, and another is left out where a
    # slot of it is of another kind.
    def flat(depth, scalar)
      runs = Array.new(@random.rand(2..4)) { chance(3) ? nil : run(depth - 1, scalar:, most: 2) }
      letters = runs.map { SchemaTables.letters(_1.to_a).tr("r", "n") }
      widest = letters.max_by(&:length)
      alternatives = runs.zip(letters).map do |run, own|
        next Empty[widest.length] unless run && widest.start_with?(own)

        Run[nil, run, widest.length - own.length]
      end
      Datatype[:flat, "s#{widest}", alternatives]
    end

    def nullable(depth)
      payload = chance(2) ? vector(depth) : boxed(depth, null: false)
      Datatype[:nullable, nil, [:null, Run[nil, [payload], 0]].shuffle(random: @random)]
    end

    def boxed(depth, null: chance(2))
      seen = !null
      alternatives = Array.new(@random.rand(2..4)) do |tag|
        if null && chance(2)
          next Singleton[SchemaTables.constructor(tag, "")] if seen

          seen = true
          next :null
        end
        run = run(depth - 1, most: 2)
        Run[SchemaTables.constructor(tag, SchemaTables.letters(run)), run, 0]
      end
      Datatype[:boxed, nil, alternatives]
    end

    # The run with one part changed, at any depth.
    def broken(run)
      return [pick(LEAVES)] if run.empty?

      at = @random.rand(run.length)
      entry = run[at]
      case @random.rand(entry.is_a?(Symbol) ? 4 : 12)
      when 0 then run.dup.tap { _1.delete_at(at) }
      when 1 then run.dup.insert(at, pick(LEAVES))
      when 2, 3 then run.dup.tap { _1[at] = pick(LEAVES) }
      else run.dup.tap { _1[at] = broken_entry(entry) }
      end
    end

    def broken_entry(entry)
      case entry
      when Vector
        chance(3) ? entry.with(shape: broken_shape(entry.shape)) : entry.with(run: broken(entry.run))
      when Datatype
        case @random.rand(8)
        when 0 then entry.with(repr: pick(%i[flat nullable boxed]), layout: pick([nil, "s", "sn", "ss"]))
        when 1 then entry.with(layout: entry.layout && broken_letters(entry.layout))
        when 2 then entry.with(alternatives: entry.alternatives.dup.tap { _1.delete_at(@random.rand(_1.length)) })
        when 3 then entry.with(alternatives: entry.alternatives.shuffle(random: @random))
        else
          at = @random.rand(entry.alternatives.length)
          entry.with(alternatives: entry.alternatives.dup.tap { _1[at] = broken_alternative(_1[at]) })
        end
        # A flat datatype has a layout, if an empty one, and no other has.
        .then { _1.with(layout: _1.repr == :flat ? _1.layout.to_s : nil) }
      else entry
      end
    end

    def broken_letters(letters)
      return "#{letters}s" if letters.empty? || chance(3)
      return letters.chop if chance(2)

      letters.dup.tap { |l| i = @random.rand(l.length); l[i] = l[i] == "s" ? "n" : "s" }
    end

    def broken_shape(shape)
      return broken_vector_shape(shape) if shape.kind == :vector

      case @random.rand(3)
      when 0 then shape.with(kind: pick(%i[closure cell]), link: 0)
      when 1 then shape.with(link: shape.link + 1)
      else shape.with(letters: broken_letters(shape.letters).tr("n", "r"))
      end
    end

    def broken_vector_shape(shape)
      case @random.rand(3)
      when 0 then shape.link
      when 1 then SchemaTables.vector(pick([0, 1, 2]), "")
      else SchemaTables.vector(0, broken_letters(shape.link.letters).tr("n", "r"))
      end
    end

    def broken_alternative(alternative)
      case alternative
      when Empty then chance(2) ? Empty[alternative.unused + 1] : pick([:null, Empty[[alternative.unused - 1, 0].max]])
      when Singleton then chance(2) ? :null : Singleton[broken_shape(alternative.shape).with(letters: "")]
      when Run
        case @random.rand(6)
        when 0 then alternative.with(unused: alternative.unused + 1)
        when 1 then pick([:null, Empty[0]])
        when 2 then alternative.shape ? alternative.with(shape: broken_shape(alternative.shape)) : alternative
        else alternative.with(run: broken(alternative.run))
        end
      else pick([Empty[0], Run[SchemaTables.constructor(0, "s"), [:u8], 0]])
      end
    end

    # The words of a section with a bit, a field or a word changed.
    def broken_words(words)
      at = @random.rand(words.length)
      words = words.dup
      case @random.rand(5)
      when 0 then words[at] ^= 1 << @random.rand(32)
      when 1 then words[at] = (words[at] + pick([1, -1, 1 << 16, -(1 << 16), 8, -8])) & 0xFFFFFFFF
      when 2 then words.delete_at(at)
      when 3 then words.insert(at, words[@random.rand(words.length)])
      else words[at] = words[@random.rand(words.length)]
      end
      words
    end
  end

  class Runs < SchemaAdmission
    # Whether every verdict is the one wanted, as an exit status.
    def all(count, seed)
      cases
      forbidden
      hostile(count, seed)
      puts "schema_admission: #{@failures} verdicts differ" if @failures.positive?
      @failures.zero?
    end

    # The samples with the figures the specification derives, and its findings
    # for each.
    def right(samples)
      judge(samples).zip(samples).map { |judged, sample| [judged, judged ? stated(sample, judged.figures) : sample] }
    end

    def write_seeds(dir)
      (cases_wanted + forbidden_wanted).each_with_index do |(name, sample, _), i|
        File.binwrite(File.join(dir, format("%<i>03d-%<name>s", i:, name: name.gsub(/\W+/, "_"))), sample.frame)
      end
    end

    def cases
      wanted = cases_wanted
      expect(wanted)
      puts "schema_admission: #{wanted.length} tables of spec/codec's cases and at the bounds admitted"
    end

    def forbidden
      wanted = forbidden_wanted
      expect(wanted)
      missing = RULES - FORBIDDEN.keys
      fail("no forbidden sample of #{missing.join(", ")}", nil) if missing.any?
      puts "schema_admission: #{wanted.length} forbidden samples refused, each by its rule"
    end

    # Each table the specification admits: its name, its sample and the verdict.
    def cases_wanted
      bounds = right(ACCEPTED.values.map { |run, limit| sample(run, limit: limit || 64) })
      codec_tables.map { |name, sample| ["case #{name}", sample, "admitted"] } +
        bounds.zip(ACCEPTED.keys).map { |(_, sample), name| [name, sample, "admitted"] }
    end

    # The tables of spec/codec's cases, with the figures the cases state.
    def codec_tables
      # A receive names descriptors of other files, and is no part of a table.
      texts = Dir[File.join(SPEC, "codec/cases/*.dl")].sort.map { |path| File.read(path).gsub(/^receive\(.*/, "") }
      texts.grep(/^descriptor\(/).flat_map do |text|
        model = CODEC.database(text:, name: "case").check!
        limits = model.rows(:app).to_h { [_1.id, _1.limit] }
        figures = model.rows(:figures).to_h { [_1.descriptor, _1] }
        runs = Reader.new(model).tables
        model.rows(:descriptor).map do |d|
          f = figures.fetch(d.id)
          stated = [d.slots, f.objects, f.words, f.smallest, f.largest]
          [d.id, sample(runs.fetch(d.id), limit: limits.fetch(d.app), figures: stated)]
        end
      end
    end

    def forbidden_wanted
      wanted = FORBIDDEN.map { |rule, (run, change, limit)| [rule.to_s, rule, run, change, limit] } +
               AGAIN.map { |name, (rule, run, change)| [name, rule, run, change, nil] }
      made = right(wanted.map { |*, run, _, limit| sample(run, limit: limit || 64) })
      wanted.zip(made).map do |(name, rule, _, change), (_, sample)|
        words = sample.words.dup
        change&.call(words)
        [name, sample.with(words:, tail: rule == :schema_section_size ? "\0" : ""), rule.to_s]
      end
    end

    def expect(wanted)
      verdicts(wanted.map { _2 }).zip(wanted) do |verdict, (name, sample, rule)|
        fail("#{name}: #{verdict}, not #{rule}", sample) unless verdict.split.first == rule
      end
    end

    def hostile(count, seed)
      make = Hostile.new(seed)
      tally = Hash.new(0)
      samples = Array.new(count) do
        run = make.table(4)
        make.pick([0, 0, 1, 1, 1, 2]).times { run = make.broken(run) }
        made = sample(run, limit: make.pick([8, 32, 64, 64, 256]))
        make.chance(4) ? made.with(words: make.broken_words(made.words)) : made
      end
      judged = right(samples)
      made = judged.map do |what, sample|
        off = [0] * 5
        off[make.pick([0, 1, 2, 3, 4])] = make.pick([1, -1]) if what && make.chance(8)
        changed = what ? stated(sample, what.figures, off) : sample
        [what, changed, changed.words == sample.words]
      end
      verdicts(made.map { _2 }).zip(made) do |verdict, (what, sample, exact)|
        compare(verdict.split.first, what, sample, exact)
        tally[verdict.split.first] += 1
      end
      puts "schema_admission: #{count} tables at random (seed #{seed}): " +
           tally.sort_by { |name, n| [-n, name] }.map { |name, n| "#{name} #{n}" }.join(", ")
      quiet = RULES.map(&:to_s) - tally.keys
      puts "schema_admission: refused by none of them: #{quiet.join(", ")}" if quiet.any?
    end

    def compare(verdict, what, sample, exact)
      findings = what ? what.findings + (exact && what.figures.none?(&:nil?) ? [] : [:figure_differs]) : []
      admitted = !what.nil? && findings.empty?
      return if verdict == "refused" # by its shapes or constants, before any table
      if admitted != (verdict == "admitted")
        return fail("#{verdict}, and the specification finds #{what ? findings : "no table"}", sample)
      end
      return if admitted

      rule = verdict.to_sym
      # What a table states twice is no finding of a rule's name (:unstated).
      named = !what || (!LAYOUT.include?(rule) && (findings.include?(rule) || findings.include?(:unstated)))
      fail("#{verdict}, and the specification finds #{findings}", sample) unless named
    end
  end
end
