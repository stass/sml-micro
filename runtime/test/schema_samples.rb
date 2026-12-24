# frozen_string_literal: true

# The samples of schema_admission.rb: spec/codec's cases, a forbidden sample
# for each rule, and tables made at random.

class SchemaAdmission
  C = SchemaTables.method(:constructor)
  V = SchemaTables.method(:vector)

  def self.flat(layout, *alternatives) = Datatype[:flat, layout, alternatives]
  def self.nullable(*alternatives) = Datatype[:nullable, nil, alternatives]
  def self.boxed(*alternatives) = Datatype[:boxed, nil, alternatives]
  def self.inline(run, unused = 0) = Run[nil, run, unused]
  def self.box(tag, run, letters = SchemaTables.letters(run)) = Run[C.(tag, letters), run, 0]
  def self.option(run) = nullable(:null, inline(run))

  # The run inside depth options of a boxed datatype each.
  def self.nested(depth, run) = (1..depth).reduce(run) { |inside, _| [boxed(box(0, inside), box(1, [:u8]))] }

  # A flat datatype in itself, each around the next, so depth runs deep.
  def self.deep(depth) = (1..depth).reduce([:u8]) { |inside, n| [flat("s" * (n + 1), Empty[n], inline(inside))] }

  # The first word of the table of the one descriptor.
  TABLE = 4
  U8_VECTOR = Vector[V.(1, ""), [:u8]]
  PAIR = [flat("ss", Empty[1], inline([:u8]))].freeze
  BYTES = Vector[V.(0, "ss"), PAIR]
  WORDS = Vector[V.(0, "ss"), [flat("ss", Empty[1], inline([:u32]))]]

  # Each rule's sample: the run of a table whose figures are then made right,
  # and, for what no table of entries says, the words changed. A limit other
  # than 64 is stated.
  FORBIDDEN = {
    schema_section_size: [[:u8]],                       # and a byte more
    descriptor_count_differs: [[:u8], ->(w) { w[0] = 0 }],
    table_misplaced: [[:u8], ->(w) { w[1] += 1 }],
    table_cut_short: [PAIR, ->(w) { w.pop }],
    schema_word_malformed: [[:u8], ->(w) { w[TABLE] |= 1 << 8 }],
    schema_word_misplaced: [[:u8], ->(w) { w[TABLE] = (w[TABLE] & ~15) | 3 }],
    run_misplaced: [PAIR, ->(w) { w[TABLE] += 1 << 16 }],
    end_action_differs: [PAIR, ->(w) { w[-1] += 1 << 6 }],
    entry_type_unknown: [[:u8], ->(w) { w[TABLE] |= 0xFF << 16 }],
    table_too_large: [[flat("s", *[Empty[0]] * 4096)]],
    # One run more than the levels: the root's and one for each datatype.
    table_too_deep: [[boxed(box(0, nested(31, [:u8])), box(1, [:u8]))]],
    datatype_without_constructor: [[flat("s")]],
    entry_reads_nothing: [[flat("s", Empty[0])]],
    empty_run: [[flat("s", Empty[0], inline([]))]],
    table_too_wide: [[flat("s" * 129, Empty[128], Empty[128])]],
    alternative_unwritten: [[flat("s", :null, Empty[0])]],
    nullable_ctors_differ: [[nullable(:null, :null)]],
    null_constructor_differs: [[boxed(:null, :null)]],
    singleton_differs: [[boxed(:null, Singleton[C.(0, "")])]],
    nullable_payload_nullable: [[option([option([U8_VECTOR])])]],
    vector_shape_differs: [[Vector[V.(2, ""), [:u8]]]],
    element_holds_object: [[Vector[V.(0, "r"), [U8_VECTOR]]]],
    shape_differs: [[boxed(:null, box(1, [:u8], "r"))]],
    slot_kind_differs: [[flat("sn", Empty[1], inline([:u8]))]],
    alternative_slots_differ: [[flat("ss", Empty[0], inline([:u8]))]],
    too_many_slots: [[:u8] * 10],
    too_many_objects: [nested(9, [:u8])],
    too_many_words: [[Vector[V.(0, "ss"), PAIR]], nil, 68],
    no_value_within_limit: [[:u64], nil, 7],
    figure_differs: [[:bytes], ->(w) { w[2] -= 1 << 16 }]
  }.freeze

  # More of what must be refused, each by the rule before it.
  AGAIN = {
    "a unit vector" => [:empty_run, [Vector[V.(0, ""), []]]],
    "a closure's shape for a box" =>
      [:shape_differs, [boxed(Run[Shape.new(kind: :closure, link: 0, width: 0, letters: "s"), [:u8], 0], :null)]],
    "a box of another constructor's shape" => [:shape_differs, [boxed(:null, Run[C.(2, "s"), [:u8], 0])]],
    "a box with a word past its run" => [:shape_differs, [boxed(:null, box(1, [:u8], "ss"))]],
    "the array's shape for a vector" => [:vector_shape_differs, [Vector[V.(1, "").link, [:u8]]]],
    "a built-in shape for a vector" => [:vector_shape_differs, [U8_VECTOR], ->(w) { w[TABLE + 1] = 3 }],
    "a packed vector of a datatype" => [:vector_shape_differs, [Vector[V.(1, ""), [flat("s", Empty[0], Empty[0])]]]],
    "a null constructor past the last" =>
      [:null_constructor_differs, [option([U8_VECTOR])], ->(w) { w[TABLE + 1] += 2 << 16 }],
    "a null constructor that has a run" =>
      [:null_constructor_differs, [option([U8_VECTOR])], ->(w) { w[TABLE + 1] += 1 << 16 }],
    "a null alternative no constructor is stated for" =>
      [:null_constructor_differs, [option([U8_VECTOR])], ->(w) { w[TABLE + 1] -= 1 << 16 }],
    "a singleton inside another constant" =>
      [:singleton_differs, [boxed(:null, Singleton[C.(1, "")])], ->(w) { w[TABLE + 3] = 2 | (Writer::INSIDE << 3) }],
    "a singleton past the constants" =>
      [:singleton_differs, [boxed(:null, Singleton[C.(1, "")])], ->(w) { w[TABLE + 3] |= 0xFFFF << 3 }],
    "a singleton for the null constructor" => [:singleton_differs, [boxed(Singleton[C.(0, "")], box(1, [:u8]))]],
    "a boxed payload that may be null" => [:nullable_payload_nullable, [option([boxed(box(0, [:u8]), :null)])]],
    "a table cut between two entries" => [:figure_differs, %i[u8 u8], ->(w) { w.pop }],
    "a word more than the limit gives" => [:figure_differs, [:bytes], ->(w) { w[2] += 1 << 16 }],
    "the second word of a run's end" => [:schema_word_misplaced, [:u8], ->(w) { w[TABLE] = 5 | (1 << 6) }],
    "a boxed constructor alone without a payload" => [:entry_reads_nothing, [boxed(:null)]],
    "a singleton with a payload" => [:singleton_differs, [boxed(:null, Singleton[C.(1, "s")])]],
    "an end mark of the entry before" => [:run_misplaced, [:u8, *PAIR], ->(w) { w[-1] -= 1 << 16 }],
    "a layout with a bit past its slots" => [:schema_word_malformed, PAIR, ->(w) { w[TABLE + 2] |= 4 }],
    "null with an operand" => [:schema_word_malformed, [boxed(:null, box(1, [:u8]))], ->(w) { w[TABLE + 2] |= 8 }],
    "a box wider than a table may hold" => [:table_too_wide, [boxed(:null, box(1, [:u8], "s" * 129))]],
    "a tag where the layout has a reference" => [:slot_kind_differs, [flat("n", Empty[0], Empty[0])]],
    "a scalar in a nullable reference" => [:slot_kind_differs, [option([flat("s", Empty[0], Empty[0])])]],
    "a table that ends before it starts" =>
      [:table_misplaced, [:u8], ->(w) { w.replace([2, 7, 1, 0x10001, 3, 1, 0x10001, w.last]) }]
  }.freeze

  # Tables at the bounds, admitted.
  ACCEPTED = {
    "no entry" => [[]],
    "as deep as a table may be" => [nested(7, deep(24)), 256],
    "as large as a table may be" => [[flat("s", *[Empty[0]] * 4095)]],
    "a figure of the rarer alternative" => [[flat("srss", Empty[3], inline([:bytes]))]],
    "the most constructors of a tag of one byte" => [[flat("s", *[Empty[0]] * 256)]],
    "the fewest of a tag of two" => [[flat("s", *[Empty[0]] * 257)]],
    # Two growths that differ in their most bytes alone.
    "two growths" => [[BYTES, WORDS], 16],
    "two growths in the other order" => [[WORDS, BYTES], 16]
  }.freeze
end

require_relative "schema_hostile"
