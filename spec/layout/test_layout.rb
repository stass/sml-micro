# frozen_string_literal: true

# Tests of spec/layout, the representation of datatypes.
#
#   ruby -I tools/strata/lib spec/layout/test_layout.rb
#
# Every file in cases/ has one expectation here: either the exact rows of
# the result relations (and then no finding at all), or the complete list
# of findings. The expected rows were checked by hand against the design;
# they are the layout vectors.

require "minitest/autorun"
require "strata"

class TestLayout < Minitest::Test
  DIR = __dir__
  OBJECT = File.join(DIR, "object.dl")
  RULES = File.join(DIR, "layout.dl")
  PROGRAM = Strata.program(files: [OBJECT, RULES])

  # The relations a vector lists, besides scalar_only.
  RESULTS = %i[
    repr layout slot expansion inactive boxed wide mixed box singleton null_constructor
    box_ref bitmap tag shape packed run count_word freezes element_slots capacity refused created
  ].freeze

  # The built-in shapes are in every database; test_builtin_shapes holds
  # their rows, and a vector leaves them out.
  def self.builtin_shape?(model, row) = model.rows(:builtin_shape).map(&:name).include?(row.values.first)

  # Cases that use types another case declares. That case's file is loaded
  # before theirs, and its vector holds the rows of its datatypes.
  USES = {
    "nested_option" => %w[u32_option],
    "nested_tag" => %w[u32_option],
    "option_boxed" => %w[value_error],
    "presence" => %w[recursive_option],
    "option_flat" => %w[left_right data_retry],
    "bad_object_too_large" => %w[bitmap_words],
    "requests" => %w[arrays_vectors],
    "token_product" => %w[single_nullary]
  }.freeze

  # Well-formed cases: the rows of RESULTS and the scalar_only rows of the
  # types the case declares, as facts. A block states its head, and each
  # fact inside takes its first column from the head: the datatype under a
  # `repr` row, the constructor under an `expansion` row.
  VECTORS = {
    "u32_option" => <<~DL,
      repr(datatype: :u32_option, representation: :flat) {
        layout(tag: 1, width: 1, kinds: "s"). scalar_only(). slot(pos: 1, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :NONE, slots: "") {
        tag(datatype: :u32_option, value: 0, role: :tag). inactive(pos: 1, fill: :zero).
      }
      expansion(ctor: :SOME, slots: "s") { tag(datatype: :u32_option, value: 1, role: :tag). }
    DL
    "result_unit_send_error" => <<~DL,
      repr(datatype: :sendError, representation: :scalar) { layout(tag: 1, width: 0, kinds: ""). scalar_only(). }
      expansion(ctor: :Full, slots: "") { tag(datatype: :sendError, value: 0, role: :value). }
      expansion(ctor: :Closed, slots: "") { tag(datatype: :sendError, value: 1, role: :value). }
      expansion(ctor: :TooLarge, slots: "") { tag(datatype: :sendError, value: 2, role: :value). }
      repr(datatype: :send_result, representation: :flat) {
        layout(tag: 1, width: 1, kinds: "s"). scalar_only(). slot(pos: 1, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :Ok, slots: "") {
        tag(datatype: :send_result, value: 0, role: :tag). inactive(pos: 1, fill: :zero).
      }
      expansion(ctor: :Err, slots: "s") { tag(datatype: :send_result, value: 1, role: :tag). }
    DL
    "left_right" => <<~DL,
      repr(datatype: :either, representation: :flat) {
        layout(tag: 1, width: 2, kinds: "ss"). scalar_only().
        slot(pos: 1, kind: :scalar, nullable: 0). slot(pos: 2, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :Left, slots: "s") {
        tag(datatype: :either, value: 0, role: :tag). inactive(pos: 2, fill: :zero).
      }
      expansion(ctor: :Right, slots: "ss") { tag(datatype: :either, value: 1, role: :tag). }
    DL
    "data_retry" => <<~DL,
      repr(datatype: :packet, representation: :flat) {
        layout(tag: 1, width: 3, kinds: "nss").
        slot(pos: 1, kind: :reference, nullable: 1). slot(pos: 2, kind: :scalar, nullable: 0).
        slot(pos: 3, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :Data, slots: "rss") { tag(datatype: :packet, value: 0, role: :tag). }
      expansion(ctor: :Retry, slots: "rss") { tag(datatype: :packet, value: 1, role: :tag). }
    DL
    "empty_pair" => <<~DL,
      repr(datatype: :entry, representation: :boxed) { boxed(why: :wide). }
      expansion(ctor: :Empty, slots: "") { null_constructor(datatype: :entry). }
      expansion(ctor: :Pair, slots: "rsss") {
        tag(datatype: :entry, value: 1, role: :shape). wide(width: 4).
        shape(kind: :constructor). box(words: 4, bytes: 20). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
    DL
    "value_error" => <<~DL,
      repr(datatype: :outcome, representation: :boxed) { boxed(why: :mixed). mixed(pos: 1). }
      expansion(ctor: :Value, slots: "rss") {
        tag(datatype: :outcome, value: 0, role: :shape).
        shape(kind: :constructor). box(words: 3, bytes: 16). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
      expansion(ctor: :Error, slots: "s") {
        tag(datatype: :outcome, value: 1, role: :shape). shape(kind: :constructor). box(words: 1, bytes: 8). bitmap(index: 0, bits: 0).
      }
    DL
    "end_next" => <<~DL,
      repr(datatype: :c, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :End, slots: "") { null_constructor(datatype: :c). }
      expansion(ctor: :Next, slots: "n") {
        tag(datatype: :c, value: 1, role: :shape).
        shape(kind: :constructor). box(words: 1, bytes: 8). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
    DL
    "nested_option" => <<~DL,
      repr(datatype: :u32_option_option, representation: :flat) {
        layout(tag: 1, width: 2, kinds: "ss"). scalar_only().
        slot(pos: 1, kind: :scalar, nullable: 0). slot(pos: 2, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :NONE2, slots: "") {
        tag(datatype: :u32_option_option, value: 0, role: :tag). inactive(pos: 1, fill: :zero).
        inactive(pos: 2, fill: :zero).
      }
      expansion(ctor: :SOME2, slots: "ss") { tag(datatype: :u32_option_option, value: 1, role: :tag). }
    DL
    "bytes_option" => <<~DL,
      repr(datatype: :bytes_option, representation: :flat) {
        layout(tag: 1, width: 3, kinds: "nss").
        slot(pos: 1, kind: :reference, nullable: 1). slot(pos: 2, kind: :scalar, nullable: 0).
        slot(pos: 3, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :NONE, slots: "") {
        tag(datatype: :bytes_option, value: 0, role: :tag). inactive(pos: 1, fill: :null).
        inactive(pos: 2, fill: :zero). inactive(pos: 3, fill: :zero).
      }
      expansion(ctor: :SOME, slots: "rss") { tag(datatype: :bytes_option, value: 1, role: :tag). }
    DL
    "summary_record" => <<~DL,
      scalar_only(type: :summary_fields).
      repr(datatype: :summary, representation: :flat) {
        layout(tag: 0, width: 3, kinds: "sss"). scalar_only().
        slot(pos: 1, kind: :scalar, nullable: 0). slot(pos: 2, kind: :scalar, nullable: 0).
        slot(pos: 3, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :Summary, slots: "sss").
    DL
    "enum" => <<~DL,
      repr(datatype: :level, representation: :scalar) { layout(tag: 1, width: 0, kinds: ""). scalar_only(). }
      expansion(ctor: :Low, slots: "") { tag(datatype: :level, value: 0, role: :value). }
      expansion(ctor: :Mid, slots: "") { tag(datatype: :level, value: 1, role: :value). }
      expansion(ctor: :High, slots: "") { tag(datatype: :level, value: 2, role: :value). }
    DL
    "mutual_recursion" => <<~DL,
      repr(datatype: :a, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :Stop, slots: "") { null_constructor(datatype: :a). }
      expansion(ctor: :Go, slots: "sr") {
        tag(datatype: :a, value: 1, role: :shape).
        shape(kind: :constructor). box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      repr(datatype: :b, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :Back, slots: "n") {
        tag(datatype: :b, value: 0, role: :shape).
        shape(kind: :constructor). box(words: 1, bytes: 8). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
    DL
    "u64_payload" => <<~DL,
      repr(datatype: :stamp, representation: :flat) {
        layout(tag: 1, width: 2, kinds: "ss"). scalar_only().
        slot(pos: 1, kind: :scalar, nullable: 0). slot(pos: 2, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :Never, slots: "") {
        tag(datatype: :stamp, value: 0, role: :tag). inactive(pos: 1, fill: :zero).
        inactive(pos: 2, fill: :zero).
      }
      expansion(ctor: :At, slots: "ss") { tag(datatype: :stamp, value: 1, role: :tag). }
      scalar_only(type: :u64_pair).
      repr(datatype: :span, representation: :boxed) { boxed(why: :wide). }
      expansion(ctor: :Span, slots: "ssss") {
        tag(datatype: :span, value: 0, role: :shape). wide(width: 4).
        shape(kind: :constructor). box(words: 4, bytes: 20). bitmap(index: 0, bits: 0).
      }
    DL
    "span_point" => <<~DL,
      repr(datatype: :extent, representation: :boxed) { boxed(why: :wide). }
      expansion(ctor: :Span, slots: "ssss") {
        tag(datatype: :extent, value: 0, role: :shape). wide(width: 4).
        shape(kind: :constructor). box(words: 4, bytes: 20). bitmap(index: 0, bits: 0).
      }
      expansion(ctor: :Point, slots: "s") {
        tag(datatype: :extent, value: 1, role: :shape). shape(kind: :constructor). box(words: 1, bytes: 8). bitmap(index: 0, bits: 0).
      }
    DL
    "real_option" => <<~DL,
      repr(datatype: :real_option, representation: :flat) {
        layout(tag: 1, width: 2, kinds: "ss"). scalar_only().
        slot(pos: 1, kind: :scalar, nullable: 0). slot(pos: 2, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :NONE, slots: "") {
        tag(datatype: :real_option, value: 0, role: :tag). inactive(pos: 1, fill: :zero).
        inactive(pos: 2, fill: :zero).
      }
      expansion(ctor: :SOME, slots: "ss") { tag(datatype: :real_option, value: 1, role: :tag). }
      repr(datatype: :f32_option, representation: :flat) {
        layout(tag: 1, width: 1, kinds: "s"). scalar_only(). slot(pos: 1, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :NONE_f, slots: "") {
        tag(datatype: :f32_option, value: 0, role: :tag). inactive(pos: 1, fill: :zero).
      }
      expansion(ctor: :SOME_f, slots: "s") { tag(datatype: :f32_option, value: 1, role: :tag). }
    DL
    "float_payload" => <<~DL,
      scalar_only(type: :gain_offset).
      repr(datatype: :setting, representation: :flat) {
        layout(tag: 1, width: 3, kinds: "sss"). scalar_only().
        slot(pos: 1, kind: :scalar, nullable: 0). slot(pos: 2, kind: :scalar, nullable: 0).
        slot(pos: 3, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :Muted, slots: "") {
        tag(datatype: :setting, value: 0, role: :tag). inactive(pos: 1, fill: :zero).
        inactive(pos: 2, fill: :zero). inactive(pos: 3, fill: :zero).
      }
      expansion(ctor: :Level, slots: "sss") { tag(datatype: :setting, value: 1, role: :tag). }
      scalar_only(type: :real_pair).
      repr(datatype: :fix, representation: :boxed) { boxed(why: :wide). }
      expansion(ctor: :Fix, slots: "ssss") {
        tag(datatype: :fix, value: 0, role: :shape). wide(width: 4).
        shape(kind: :constructor). box(words: 4, bytes: 20). bitmap(index: 0, bits: 0).
      }
      expansion(ctor: :Lost, slots: "s") {
        tag(datatype: :fix, value: 1, role: :shape). shape(kind: :constructor). box(words: 1, bytes: 8). bitmap(index: 0, bits: 0).
      }
      repr(datatype: :mark, representation: :boxed) { boxed(why: :wide). }
      expansion(ctor: :Mark, slots: "sssrss") {
        tag(datatype: :mark, value: 0, role: :shape). wide(width: 6).
        shape(kind: :constructor). box(words: 6, bytes: 28). box_ref(word: 3). bitmap(index: 0, bits: 8).
      }
      expansion(ctor: :Unmarked, slots: "") { null_constructor(datatype: :mark). }
    DL
    "nested_tag" => <<~DL,
      repr(datatype: :reading, representation: :flat) {
        layout(tag: 1, width: 3, kinds: "sss"). scalar_only().
        slot(pos: 1, kind: :scalar, nullable: 0). slot(pos: 2, kind: :scalar, nullable: 0).
        slot(pos: 3, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :Idle, slots: "") {
        tag(datatype: :reading, value: 0, role: :tag). inactive(pos: 1, fill: :zero).
        inactive(pos: 2, fill: :zero). inactive(pos: 3, fill: :zero).
      }
      expansion(ctor: :Reading, slots: "sss") { tag(datatype: :reading, value: 1, role: :tag). }
      repr(datatype: :both, representation: :boxed) { boxed(why: :wide). }
      expansion(ctor: :Both, slots: "ssss") {
        tag(datatype: :both, value: 0, role: :shape). wide(width: 4).
        shape(kind: :constructor). box(words: 4, bytes: 20). bitmap(index: 0, bits: 0).
      }
    DL
    "option_boxed" => <<~DL,
      repr(datatype: :outcome_option, representation: :nullable) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :NONE, slots: "") {
        null_constructor(datatype: :outcome_option). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :SOME, slots: "r").
      repr(datatype: :outcome_option_option, representation: :flat) {
        layout(tag: 1, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :NONE2, slots: "") {
        tag(datatype: :outcome_option_option, value: 0, role: :tag). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :SOME2, slots: "n") { tag(datatype: :outcome_option_option, value: 1, role: :tag). }
    DL
    "option_flat" => <<~DL,
      repr(datatype: :either_option, representation: :flat) {
        layout(tag: 1, width: 3, kinds: "sss"). scalar_only().
        slot(pos: 1, kind: :scalar, nullable: 0). slot(pos: 2, kind: :scalar, nullable: 0).
        slot(pos: 3, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :NONE, slots: "") {
        tag(datatype: :either_option, value: 0, role: :tag). inactive(pos: 1, fill: :zero).
        inactive(pos: 2, fill: :zero). inactive(pos: 3, fill: :zero).
      }
      expansion(ctor: :SOME, slots: "sss") { tag(datatype: :either_option, value: 1, role: :tag). }
      repr(datatype: :packet_option, representation: :boxed) { boxed(why: :wide). }
      expansion(ctor: :NONE_p, slots: "") { null_constructor(datatype: :packet_option). }
      expansion(ctor: :SOME_p, slots: "snss") {
        tag(datatype: :packet_option, value: 1, role: :shape). wide(width: 4).
        shape(kind: :constructor). box(words: 4, bytes: 20). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
    DL
    "u32_list" => <<~DL,
      repr(datatype: :u32_list, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :nil, slots: "") { null_constructor(datatype: :u32_list). }
      expansion(ctor: :cons, slots: "sn") {
        tag(datatype: :u32_list, value: 1, role: :shape).
        shape(kind: :constructor). box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      repr(datatype: :u32_list_option, representation: :flat) {
        layout(tag: 1, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :NONE, slots: "") {
        tag(datatype: :u32_list_option, value: 0, role: :tag). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :SOME, slots: "n") { tag(datatype: :u32_list_option, value: 1, role: :tag). }
    DL
    "tree" => <<~DL,
      repr(datatype: :tree, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :Leaf, slots: "") { null_constructor(datatype: :tree). }
      expansion(ctor: :Node, slots: "nsn") {
        tag(datatype: :tree, value: 1, role: :shape).
        shape(kind: :constructor). box(words: 3, bytes: 16). box_ref(word: 0). box_ref(word: 2). bitmap(index: 0, bits: 5).
      }
    DL
    "lexeme" => <<~DL,
      repr(datatype: :lexeme, representation: :boxed) { boxed(why: :wide). }
      expansion(ctor: :Eof, slots: "") { null_constructor(datatype: :lexeme). }
      expansion(ctor: :Comma, slots: "") {
        tag(datatype: :lexeme, value: 1, role: :shape). singleton().
        shape(kind: :constructor). box(words: 0, bytes: 4).
      }
      expansion(ctor: :Word, slots: "rsss") {
        tag(datatype: :lexeme, value: 2, role: :shape). wide(width: 4).
        shape(kind: :constructor). box(words: 4, bytes: 20). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
    DL
    "presence" => <<~DL,
      repr(datatype: :presence, representation: :nullable) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :Absent, slots: "") {
        null_constructor(datatype: :presence). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :Present, slots: "r").
      repr(datatype: :mnode_maybe, representation: :nullable) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :MAbsent, slots: "") {
        null_constructor(datatype: :mnode_maybe). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :MPresent, slots: "r").
      repr(datatype: :mnode, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :MNode, slots: "sn") {
        tag(datatype: :mnode, value: 0, role: :shape).
        shape(kind: :constructor). box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      repr(datatype: :tnode, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :TNode, slots: "sn") {
        tag(datatype: :tnode, value: 0, role: :shape).
        shape(kind: :constructor). box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      repr(datatype: :tpresence, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :TAbsent, slots: "") { null_constructor(datatype: :tpresence). }
      expansion(ctor: :TPresent, slots: "r") {
        tag(datatype: :tpresence, value: 1, role: :shape).
        shape(kind: :constructor). box(words: 1, bytes: 8). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
    DL
    "tagged_wrapper" => <<~DL,
      repr(datatype: :item, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :Item, slots: "sr") {
        tag(datatype: :item, value: 0, role: :shape).
        shape(kind: :constructor). box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      repr(datatype: :item_tagged, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :Tagged, slots: "ns") {
        tag(datatype: :item_tagged, value: 0, role: :shape).
        shape(kind: :constructor). box(words: 2, bytes: 12). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
      repr(datatype: :item_option, representation: :nullable) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :NONE, slots: "") {
        null_constructor(datatype: :item_option). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :SOME, slots: "r").
    DL
    "wrapped_pair" => <<~DL,
      repr(datatype: :t, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :T, slots: "n") {
        tag(datatype: :t, value: 0, role: :shape).
        shape(kind: :constructor). box(words: 1, bytes: 8). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
      repr(datatype: :t_w, representation: :flat) {
        layout(tag: 0, width: 3, kinds: "rss"). slot(pos: 1, kind: :reference, nullable: 0).
        slot(pos: 2, kind: :scalar, nullable: 0). slot(pos: 3, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :W, slots: "rss").
      repr(datatype: :tw_option, representation: :boxed) { boxed(why: :wide). }
      expansion(ctor: :NONE, slots: "") { null_constructor(datatype: :tw_option). }
      expansion(ctor: :SOME, slots: "rsss") {
        tag(datatype: :tw_option, value: 1, role: :shape). wide(width: 4).
        shape(kind: :constructor). box(words: 4, bytes: 20). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
    DL
    "zero_slot_payload" => <<~DL,
      shape(id: :u32_array, kind: :array) { element_slots(slots: 1). run(slots: "s"). capacity(count: 65535). }
      shape(id: :u32_vector, kind: :vector) { element_slots(slots: 1). freezes(array: :u32_array). }
      repr(datatype: :z, representation: :flat) { layout(tag: 0, width: 0, kinds: ""). scalar_only(). }
      expansion(ctor: :Z, slots: "").
      repr(datatype: :held, representation: :nullable) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :Empty, slots: "") {
        null_constructor(datatype: :held). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :Present, slots: "r").
      repr(datatype: :held_r, representation: :nullable) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :PresentR, slots: "r").
      expansion(ctor: :EmptyR, slots: "") {
        null_constructor(datatype: :held_r). inactive(pos: 1, fill: :null).
      }
    DL
    "option_of_self" => <<~DL,
      repr(datatype: :s, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :A, slots: "") { null_constructor(datatype: :s). }
      expansion(ctor: :B, slots: "sn") {
        tag(datatype: :s, value: 1, role: :shape).
        shape(kind: :constructor). box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      repr(datatype: :s_option, representation: :flat) {
        layout(tag: 1, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :NONE, slots: "") {
        tag(datatype: :s_option, value: 0, role: :tag). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :SOME, slots: "n") { tag(datatype: :s_option, value: 1, role: :tag). }
    DL
    "recursive_option" => <<~DL,
      repr(datatype: :node, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :Node, slots: "sn") {
        tag(datatype: :node, value: 0, role: :shape).
        shape(kind: :constructor). box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      repr(datatype: :node_option, representation: :nullable) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :NONE, slots: "") {
        null_constructor(datatype: :node_option). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :SOME, slots: "r").
    DL
    "option_in_cycle" => <<~DL,
      repr(datatype: :queue_pair_option, representation: :flat) {
        layout(tag: 1, width: 2, kinds: "ns").
        slot(pos: 1, kind: :reference, nullable: 1). slot(pos: 2, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :NONE_q, slots: "") {
        tag(datatype: :queue_pair_option, value: 0, role: :tag). inactive(pos: 1, fill: :null).
        inactive(pos: 2, fill: :zero).
      }
      expansion(ctor: :SOME_q, slots: "rs") { tag(datatype: :queue_pair_option, value: 1, role: :tag). }
      repr(datatype: :queue, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :Queue, slots: "ssns") {
        tag(datatype: :queue, value: 0, role: :shape).
        shape(kind: :constructor). box(words: 4, bytes: 20). box_ref(word: 2). bitmap(index: 0, bits: 4).
      }
      repr(datatype: :chunk_pair_option, representation: :boxed) { boxed(why: :wide). }
      expansion(ctor: :NONE_c, slots: "") { null_constructor(datatype: :chunk_pair_option). }
      expansion(ctor: :SOME_c, slots: "rrss") {
        tag(datatype: :chunk_pair_option, value: 1, role: :shape). wide(width: 4).
        shape(kind: :constructor). box(words: 4, bytes: 20). box_ref(word: 0). box_ref(word: 1). bitmap(index: 0, bits: 3).
      }
      repr(datatype: :chunk, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :Chunk, slots: "n") {
        tag(datatype: :chunk, value: 0, role: :shape).
        shape(kind: :constructor). box(words: 1, bytes: 8). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
    DL
    "single_nullary" => <<~DL,
      repr(datatype: :token, representation: :flat) { layout(tag: 0, width: 0, kinds: ""). scalar_only(). }
      expansion(ctor: :Token, slots: "").
      repr(datatype: :token_option, representation: :scalar) { layout(tag: 1, width: 0, kinds: ""). scalar_only(). }
      expansion(ctor: :NONE, slots: "") { tag(datatype: :token_option, value: 0, role: :value). }
      expansion(ctor: :SOME, slots: "") { tag(datatype: :token_option, value: 1, role: :value). }
    DL
    "token_product" => <<~DL,
      scalar_only(type: :u8_token).
      shape(id: :u8_token_array, kind: :array) { element_slots(slots: 1). run(slots: "s"). capacity(count: 65535). }
    DL
    "reference_wrappers" => <<~DL,
      shape(id: :u32_ref, kind: :cell) { box(words: 1, bytes: 8). bitmap(index: 0, bits: 0). }
      repr(datatype: :ref_option, representation: :nullable) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :NONE, slots: "") {
        null_constructor(datatype: :ref_option). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :SOME, slots: "r").
      repr(datatype: :handle, representation: :flat) {
        layout(tag: 0, width: 1, kinds: "r"). slot(pos: 1, kind: :reference, nullable: 0).
      }
      expansion(ctor: :Handle, slots: "r").
      repr(datatype: :handle_option, representation: :nullable) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :NONE_h, slots: "") {
        null_constructor(datatype: :handle_option). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :SOME_h, slots: "r").
      repr(datatype: :link, representation: :nullable) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :Nil, slots: "") {
        null_constructor(datatype: :link). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :Box, slots: "r").
      repr(datatype: :cursor, representation: :flat) {
        layout(tag: 1, width: 2, kinds: "ns").
        slot(pos: 1, kind: :reference, nullable: 1). slot(pos: 2, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :Start, slots: "") {
        tag(datatype: :cursor, value: 0, role: :tag). inactive(pos: 1, fill: :null).
        inactive(pos: 2, fill: :zero).
      }
      expansion(ctor: :At, slots: "rs") { tag(datatype: :cursor, value: 1, role: :tag). }
      expansion(ctor: :Shared, slots: "r") {
        tag(datatype: :cursor, value: 2, role: :tag). inactive(pos: 2, fill: :zero).
      }
      repr(datatype: :shelf, representation: :flat) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :Shelf, slots: "n").
      repr(datatype: :shelf_option, representation: :flat) {
        layout(tag: 1, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :NONE_s, slots: "") {
        tag(datatype: :shelf_option, value: 0, role: :tag). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :SOME_s, slots: "n") { tag(datatype: :shelf_option, value: 1, role: :tag). }
    DL
    "linked" => <<~DL,
      repr(datatype: :node, representation: :boxed) { boxed(why: :linked). }
      expansion(ctor: :End, slots: "") { null_constructor(datatype: :node). }
      expansion(ctor: :Node, slots: "sr") { tag(datatype: :node, value: 1, role: :shape). }
      repr(datatype: :disk, representation: :boxed) { boxed(why: :linked). }
      expansion(ctor: :Disk, slots: "sr") { tag(datatype: :disk, value: 0, role: :shape). }
      repr(datatype: :disk_option, representation: :nullable) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :NONE, slots: "") {
        null_constructor(datatype: :disk_option). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :SOME, slots: "r").
      repr(datatype: :page, representation: :boxed) { boxed(why: :linked). }
      expansion(ctor: :Page, slots: "sr") { tag(datatype: :page, value: 0, role: :shape). }
      repr(datatype: :entry, representation: :flat) {
        layout(tag: 0, width: 1, kinds: "r"). slot(pos: 1, kind: :reference, nullable: 0).
      }
      expansion(ctor: :Entry, slots: "r").
      shape(id: :Disk, kind: :constructor) {
        box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      shape(id: :Node, kind: :constructor) {
        box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      shape(id: :Page, kind: :constructor) {
        box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      shape(id: :disk_option_ref, kind: :cell) {
        box(words: 1, bytes: 8). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
      shape(id: :entry_ref, kind: :cell) { box(words: 1, bytes: 8). box_ref(word: 0). bitmap(index: 0, bits: 1). }
      shape(id: :node_ref, kind: :cell) { box(words: 1, bytes: 8). box_ref(word: 0). bitmap(index: 0, bits: 1). }
      shape(id: :page_ref, kind: :cell) { box(words: 1, bytes: 8). box_ref(word: 0). bitmap(index: 0, bits: 1). }
      repr(datatype: :link, representation: :boxed) { boxed(why: :linked). }
      expansion(ctor: :Link, slots: "rs") {
        tag(datatype: :link, value: 0, role: :shape).
        shape(kind: :constructor). box(words: 2, bytes: 12). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
      repr(datatype: :hop, representation: :boxed) { boxed(why: :linked). }
      expansion(ctor: :Hop, slots: "sr") {
        tag(datatype: :hop, value: 0, role: :shape).
        shape(kind: :constructor). box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      repr(datatype: :stage, representation: :boxed) { boxed(why: :linked). }
      expansion(ctor: :Idle, slots: "") { null_constructor(datatype: :stage). }
      expansion(ctor: :Done, slots: "") {
        tag(datatype: :stage, value: 1, role: :shape). singleton().
        shape(kind: :constructor). box(words: 0, bytes: 4).
      }
      expansion(ctor: :Stage, slots: "sr") {
        tag(datatype: :stage, value: 2, role: :shape).
        shape(kind: :constructor). box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      shape(id: :link_ref, kind: :cell) { box(words: 1, bytes: 8). box_ref(word: 0). bitmap(index: 0, bits: 1). }
      shape(id: :stage_ref, kind: :cell) { box(words: 1, bytes: 8). box_ref(word: 0). bitmap(index: 0, bits: 1). }
    DL
    "linked_exempt" => <<~DL,
      repr(datatype: :item, representation: :boxed) { boxed(why: :linked). }
      expansion(ctor: :Item, slots: "sr") { tag(datatype: :item, value: 0, role: :shape). }
      repr(datatype: :item_pair_option, representation: :flat) {
        layout(tag: 1, width: 2, kinds: "ns"). slot(pos: 1, kind: :reference, nullable: 1).
        slot(pos: 2, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :NONE, slots: "") {
        tag(datatype: :item_pair_option, value: 0, role: :tag). inactive(pos: 1, fill: :null).
        inactive(pos: 2, fill: :zero).
      }
      expansion(ctor: :SOME, slots: "rs") { tag(datatype: :item_pair_option, value: 1, role: :tag). }
      repr(datatype: :u32_cell, representation: :boxed) { boxed(why: :linked). }
      expansion(ctor: :Cell, slots: "sr") { tag(datatype: :u32_cell, value: 0, role: :shape). }
      shape(id: :Cell, kind: :constructor) {
        box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      shape(id: :Item, kind: :constructor) {
        box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      shape(id: :item_pair_option_ref, kind: :cell) {
        box(words: 3, bytes: 16). box_ref(word: 1). bitmap(index: 0, bits: 2).
      }
      shape(id: :u32_cell_ref, kind: :cell) {
        box(words: 1, bytes: 8). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
    DL
    "unlinked" => <<~DL,
      repr(datatype: :chain, representation: :nullable) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :Stop, slots: "") { null_constructor(datatype: :chain). inactive(pos: 1, fill: :null). }
      expansion(ctor: :Next, slots: "r").
      repr(datatype: :step, representation: :flat) {
        layout(tag: 1, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :Halt, slots: "") {
        tag(datatype: :step, value: 0, role: :tag). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :Skip, slots: "") {
        tag(datatype: :step, value: 1, role: :tag). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :Jump, slots: "r") { tag(datatype: :step, value: 2, role: :tag). }
      repr(datatype: :grid, representation: :flat) {
        layout(tag: 1, width: 2, kinds: "sn"). slot(pos: 1, kind: :scalar, nullable: 0).
        slot(pos: 2, kind: :reference, nullable: 1).
      }
      expansion(ctor: :Blank, slots: "") {
        tag(datatype: :grid, value: 0, role: :tag). inactive(pos: 1, fill: :zero).
        inactive(pos: 2, fill: :null).
      }
      expansion(ctor: :Grid, slots: "sr") { tag(datatype: :grid, value: 1, role: :tag). }
      repr(datatype: :table, representation: :flat) {
        layout(tag: 0, width: 2, kinds: "sr"). slot(pos: 1, kind: :scalar, nullable: 0).
        slot(pos: 2, kind: :reference, nullable: 0).
      }
      expansion(ctor: :Table, slots: "sr").
      repr(datatype: :gauge, representation: :flat) {
        layout(tag: 1, width: 2, kinds: "sn"). slot(pos: 1, kind: :scalar, nullable: 0).
        slot(pos: 2, kind: :reference, nullable: 1).
      }
      expansion(ctor: :Off, slots: "") {
        tag(datatype: :gauge, value: 0, role: :tag). inactive(pos: 1, fill: :zero).
        inactive(pos: 2, fill: :null).
      }
      expansion(ctor: :Gauge, slots: "sr") { tag(datatype: :gauge, value: 1, role: :tag). }
      shape(id: :chain_ref, kind: :cell) { box(words: 1, bytes: 8). box_ref(word: 0). bitmap(index: 0, bits: 1). }
      shape(id: :grid_array, kind: :array) { element_slots(slots: 3). run(slots: "ssn"). capacity(count: 21845). }
      shape(id: :step_ref, kind: :cell) { box(words: 2, bytes: 12). box_ref(word: 1). bitmap(index: 0, bits: 2). }
      shape(id: :table_array, kind: :array) { element_slots(slots: 2). run(slots: "sr"). capacity(count: 32767). }
      shape(id: :table_array_ref, kind: :cell) {
        box(words: 1, bytes: 8). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
      repr(datatype: :i32_option, representation: :flat) {
        layout(tag: 1, width: 1, kinds: "s"). scalar_only(). slot(pos: 1, kind: :scalar, nullable: 0).
      }
      expansion(ctor: :NONE, slots: "") {
        tag(datatype: :i32_option, value: 0, role: :tag). inactive(pos: 1, fill: :zero).
      }
      expansion(ctor: :SOME, slots: "s") { tag(datatype: :i32_option, value: 1, role: :tag). }
      repr(datatype: :tree_entry, representation: :flat) {
        layout(tag: 0, width: 2, kinds: "nr"). slot(pos: 1, kind: :reference, nullable: 1).
        slot(pos: 2, kind: :reference, nullable: 0).
      }
      expansion(ctor: :Entry, slots: "nr").
      repr(datatype: :tree, representation: :boxed) { boxed(why: :recursive). }
      expansion(ctor: :Leaf, slots: "") { null_constructor(datatype: :tree). }
      expansion(ctor: :Tree, slots: "nr") {
        tag(datatype: :tree, value: 1, role: :shape).
        shape(kind: :constructor). box(words: 2, bytes: 12). box_ref(word: 0). box_ref(word: 1).
        bitmap(index: 0, bits: 3).
      }
      shape(id: :i32_option_ref, kind: :cell) { box(words: 2, bytes: 12). bitmap(index: 0, bits: 0). }
    DL
    "reference_cycle" => <<~DL,
      repr(datatype: :tree, representation: :nullable) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :Leaf, slots: "") {
        null_constructor(datatype: :tree). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :Node, slots: "r").
      repr(datatype: :stream, representation: :flat) {
        layout(tag: 0, width: 1, kinds: "r"). slot(pos: 1, kind: :reference, nullable: 0).
      }
      expansion(ctor: :Stream, slots: "r").
      shape(id: :tree_array, kind: :array) { element_slots(slots: 1). run(slots: "n"). capacity(count: 65535). }
      repr(datatype: :forest, representation: :nullable) {
        layout(tag: 0, width: 1, kinds: "n"). slot(pos: 1, kind: :reference, nullable: 1).
      }
      expansion(ctor: :Bare, slots: "") {
        null_constructor(datatype: :forest). inactive(pos: 1, fill: :null).
      }
      expansion(ctor: :Grove, slots: "r").
      shape(id: :forest_array, kind: :array) { element_slots(slots: 1). run(slots: "n"). capacity(count: 65535). }
      shape(id: :forest_vector, kind: :vector) { element_slots(slots: 1). freezes(array: :forest_array). }
    DL
    "bitmap_words" => <<~DL,
      scalar_only(type: :w8).
      scalar_only(type: :w32).
      repr(datatype: :big, representation: :boxed) { boxed(why: :wide). }
      expansion(ctor: :Big, slots: "rssssssssssssssssssssssssssssssssrsr") {
        tag(datatype: :big, value: 0, role: :shape). wide(width: 36).
        shape(kind: :constructor). box(words: 36, bytes: 148).
        box_ref(word: 0). box_ref(word: 33). box_ref(word: 35).
        bitmap(index: 0, bits: 1). bitmap(index: 1, bits: 10).
      }
      shape(id: :u32_ref, kind: :cell) { box(words: 1, bytes: 8). bitmap(index: 0, bits: 0). }
    DL
    "record_labels" => <<~DL,
      scalar_only(type: :mixed).
    DL
    "arrays_vectors" => <<~DL,
      scalar_only(type: :u8_record).
      scalar_only(type: :u8_unit).
      scalar_only(type: :u8_pair).
      shape(id: :u32_ref, kind: :cell) { box(words: 1, bytes: 8). bitmap(index: 0, bits: 0). }
      shape(id: :u8_array, kind: :array) { element_slots(slots: 1). packed(bytes: 1). count_word(word: 0). capacity(count: 262136). }
      shape(id: :u8_vector, kind: :vector) { element_slots(slots: 1). freezes(array: :u8_array). }
      shape(id: :char_array, kind: :array) { element_slots(slots: 1). packed(bytes: 1). count_word(word: 0). capacity(count: 262136). }
      shape(id: :u16_array, kind: :array) { element_slots(slots: 1). packed(bytes: 2). count_word(word: 0). capacity(count: 131068). }
      shape(id: :pair_array, kind: :array) { element_slots(slots: 4). run(slots: "srss"). capacity(count: 16383). }
      shape(id: :pair_vector, kind: :vector) { element_slots(slots: 4). freezes(array: :pair_array). }
      shape(id: :ref_array, kind: :array) { element_slots(slots: 1). run(slots: "r"). capacity(count: 65535). }
      shape(id: :ref_vector, kind: :vector) { element_slots(slots: 1). freezes(array: :ref_array). }
      shape(id: :real_array, kind: :array) { element_slots(slots: 2). run(slots: "ss"). capacity(count: 32767). }
      shape(id: :unit_array, kind: :array) { element_slots(slots: 0).
        run(slots: ""). count_word(word: 0). capacity(count: 2147483647).
      }
      shape(id: :unit_vector, kind: :vector) { element_slots(slots: 0). freezes(array: :unit_array). }
      shape(id: :u8_record_array, kind: :array) { element_slots(slots: 1). packed(bytes: 1). count_word(word: 0). capacity(count: 262136). }
      shape(id: :u8_unit_array, kind: :array) { element_slots(slots: 1). packed(bytes: 1). count_word(word: 0). capacity(count: 262136). }
      shape(id: :u8_pair_array, kind: :array) { element_slots(slots: 2). run(slots: "ss"). capacity(count: 32767). }
    DL
    "refs_closures" => <<~DL,
      shape(id: :u32_ref, kind: :cell) { box(words: 1, bytes: 8). bitmap(index: 0, bits: 0). }
      shape(id: :real_ref, kind: :cell) { box(words: 2, bytes: 12). bitmap(index: 0, bits: 0). }
      shape(id: :bytes_ref, kind: :cell) {
        box(words: 3, bytes: 16). box_ref(word: 0). bitmap(index: 0, bits: 1).
      }
      shape(id: :unit_ref, kind: :cell) { box(words: 0, bytes: 4). }
      shape(id: :even_value, kind: :closure) { box(words: 1, bytes: 8). bitmap(index: 0, bits: 0). }
      shape(id: :reader, kind: :closure) {
        box(words: 4, bytes: 20). box_ref(word: 0). box_ref(word: 3). bitmap(index: 0, bits: 9).
      }
      shape(id: :constant, kind: :closure) { box(words: 0, bytes: 4). }
    DL
    "requests" => <<~DL,
      created(request: :bytes_max, words: 65535, bytes: 262144).
      refused(request: :bytes_over, fault: :object_too_large).
      created(request: :bits_max, words: 65535, bytes: 262144).
      refused(request: :bits_over, fault: :object_too_large).
      created(request: :bits_nine, words: 2, bytes: 12).
      created(request: :u16_max, words: 65535, bytes: 262144).
      refused(request: :u16_over, fault: :object_too_large).
      created(request: :u8_five, words: 3, bytes: 16).
      created(request: :pair_max, words: 65532, bytes: 262132).
      refused(request: :pair_over, fault: :object_too_large).
      created(request: :unit_max, words: 1, bytes: 8).
      created(request: :u8_empty, words: 1, bytes: 8).
      refused(request: :negative, fault: :bounds).
    DL
  }.freeze

  # Malformed cases: the complete list of findings.
  MALFORMED = {
    "bad_undeclared_type" => [
      [:dangling, "arg(ctor: :Wrap, ord: 0, type: :missing).", [:type], :type]
    ],
    "bad_component_order" => [
      [:violation, :component_order, { o: :Gap, k: 2, m: 1 }],
      [:violation, :no_representation, { d: :gap }]
    ],
    "bad_constructor_order" => [
      [:violation, :constructor_order, { c: :First, d: :late, k: 1, m: 0 }],
      [:violation, :constructor_order, { c: :Second, d: :late, k: 2, m: 1 }],
      [:violation, :no_representation, { d: :late }]
    ],
    "bad_product_cycle" => [
      [:violation, :infinite_type, { p: :knot }]
    ],
    "bad_exempt_cycle" => [
      [:violation, :infinite_type, { p: :loop }],
      [:violation, :infinite_type, { p: :loop_pair }],
      [:violation, :unmarked_name_in_ref, { d: :loop }],
      [:violation, :no_representation, { d: :loop }]
    ],
    "bad_names_in_ref" => [
      [:dangling, "names_in_ref(id: :node).", [:id], :exempt]
    ],
    "bad_unmarked_cell" => [
      [:violation, :unmarked_name_in_ref, { d: :u32_cell }]
    ],
    "bad_name_clash" => [
      [:duplicate, :name, { id: :point }]
    ],
    "bad_closure_clash" => [
      [:duplicate, :name, { id: :SOME }],
      [:duplicate, :name, { id: :p }],
      [:violation, :shape_without_description, { x: :p, k: :closure }]
    ],
    "bad_no_constructors" => [
      [:missing, :constructor, { datatype: :void }]
    ],
    "bad_redeclared" => [
      [:duplicate, :type, { id: :u32 }]
    ],
    "bad_object_too_large" => [
      [:violation, :object_too_large, { x: :Huge, w: 384, b: 256 }]
    ],
    "bad_label_order" => [
      [:violation, :label_order, { p: :wrong, j: 1, k: 0 }],
      [:violation, :label_order, { p: :wrong, j: 3, k: 2 }],
      [:violation, :label_order, { p: :wrong, j: 4, k: 3 }]
    ],
    "bad_request_shape" => [
      [:dangling, "request(id: :three, shape: :u32_ref, count: 3).", [:shape], :described_by]
    ],
    "bad_vector_without_array" => [
      [:violation, :shape_without_description, { x: :u32_vector, k: :vector }]
    ]
  }.freeze

  # Deliberately wrong additions to the rules: [rules file, case, findings].
  # Each shows that the consistency constraints it names do fire. A datatype
  # with two representations also gets two roles for each constructor
  # number, which the keys of `tag` report.
  BROKEN = [
    ["broken_merge", "value_error", [
      [:duplicate, :tag, { ctor: :Error }],
      [:duplicate, :tag, { ctor: :Value }],
      [:duplicate, :tag, { datatype: :outcome, value: 0 }],
      [:duplicate, :tag, { datatype: :outcome, value: 1 }],
      [:violation, :two_representations, { d: :outcome, a: :boxed, b: :flat }],
      [:violation, :position_of_two_kinds,
       { d: :outcome, p: 1, k: :reference, c: :Error, t: "s", l: "s", j: :scalar }]
    ]],
    ["broken_width", "empty_pair", [
      [:duplicate, :tag, { ctor: :Pair }],
      [:duplicate, :tag, { datatype: :entry, value: 1 }],
      [:violation, :two_representations, { d: :entry, a: :boxed, b: :flat }],
      [:violation, :flat_too_wide, { d: :entry, w: 4, b: 3 }]
    ]],
    ["broken_tag", "bytes_option", [
      [:violation, :tag_missing, { d: :bytes_option, n: 2 }],
      [:violation, :null_in_nonnullable, { c: :NONE, p: 1, d: :bytes_option }]
    ]],
    ["broken_linked", "linked_exempt", [
      [:violation, :linked_in_slots, { d: :item, w: 2, b: 2 }],
      [:violation, :linked_in_slots, { d: :u32_cell, w: 2, b: 2 }]
    ]],
    ["broken_nullary", "result_unit_send_error", [
      [:violation, :nullary_disagrees, { c: :Ok, s: "", n: 0 }]
    ]],
    ["broken_null", "lexeme", [
      [:duplicate, :null_constructor, { datatype: :lexeme }]
    ]]
  ].freeze

  # Deliberately wrong edits of object.dl or of the rules, for what an
  # addition cannot show: a changed fact of object.dl, or a rule that
  # derives a different value. [file, text, replacement, case, findings];
  # the text occurs exactly once in its file.
  #
  # A closure described by an element description: the rules key a shape's
  # description on object.dl's `described`, so closures lose their payload
  # and nothing describes them.
  EDITED = [
    [OBJECT, "name: :closure, id: 2, described: :bitmap", "name: :closure, id: 2, described: :element",
     "refs_closures", [
       [:violation, :shape_without_description, { x: :constant, k: :closure }],
       [:violation, :shape_without_description, { x: :even_value, k: :closure }],
       [:violation, :shape_without_description, { x: :reader, k: :closure }]
     ]],
    # The capacity of a packed shape taken from all the words the size field
    # states, the count word forgotten: a request one element above the true
    # capacity is created one word beyond the field.
    [RULES, "not bit_count(shape: x), bound(id: :element_payload_bytes, n: m).",
     "not bit_count(shape: x), bound(id: :element_payload_words, n: w), bound(id: :word_bytes, n: z), m = w * z.",
     "requests", [
       [:violation, :created_beyond_size_field, { r: :bytes_over, w: 65536, m: 65535 }],
       [:violation, :created_beyond_size_field, { r: :u16_over, w: 65536, m: 65535 }]
     ]]
  ].freeze

  # A finding as plain data, so an expectation names no engine class.
  def self.plain(finding)
    case finding
    in Strata::Violation[label:, bindings:] then [:violation, label, bindings]
    in Strata::Dangling[row:, columns:, target:] then [:dangling, Strata.dump([row]).chomp, columns, target]
    in Strata::Missing[relation:, key:] then [:missing, relation, key]
    in Strata::Duplicate[relation:, key:] then [:duplicate, relation, key]
    else [:other, finding.to_s]
    end
  end

  # The case's file after the files of the cases it uses.
  def database(name, program = PROGRAM)
    program.database(files: [*USES[name], name].map { File.join(DIR, "cases", "#{_1}.dl") })
  end

  def findings(database) = database.check.findings.map { self.class.plain(_1) }

  # The vector is stated on top of the case as an edit from text, and the
  # derived rows are then removed again. Removing a row that is not stated
  # raises RowError, so the vector holds every derived row; and the
  # database left states as many rows as the case does, by the count of its
  # check, only if every row of the vector was derived.
  VECTORS.each_key do |name|
    define_method("test_vector_#{name}") do
      database = database(name)
      assert_equal [], findings(database)
      model = database.check!
      builtin = model.rows(:builtin).map(&:id)
      derived = RESULTS.flat_map { model.rows(_1).to_a }.reject { self.class.builtin_shape?(model, _1.to_h) }
      derived += model.rows(:scalar_only).reject { builtin.include?(_1.type) }
      names = [*USES[name], name]
      rest = database.with(text: VECTORS.values_at(*names), name: names).without(*derived)
      assert_equal database.check.stats.stated, rest.check.stats.stated,
                   "the vector has a row that is no derived result"
    end
  end

  MALFORMED.each do |name, expected|
    define_method("test_malformed_#{name}") do
      assert_equal expected, findings(database(name))
    end
  end

  BROKEN.each do |rules, name, expected|
    define_method("test_#{rules}_on_#{name}") do
      program = Strata.program(files: [OBJECT, RULES, File.join(DIR, "#{rules}.dl")])
      assert_equal expected, findings(database(name, program))
    end
  end

  EDITED.each_with_index do |(file, text, replacement, name, expected), i|
    define_method("test_edited_#{i}_#{File.basename(file, ".dl")}_on_#{name}") do
      sources = [OBJECT, RULES].to_h { [_1, File.read(_1)] }
      assert_equal 1, sources[file].scan(text).size, "the edited text occurs once"
      sources[file] = sources[file].sub(text, replacement)
      program = Strata.program(text: sources.values.join("\n"))
      assert_equal expected, findings(database(name, program))
    end
  end

  # No case file is left without an expectation, and none is expected twice.
  def test_every_case_has_one_expectation
    files = Dir[File.join(DIR, "cases", "*.dl")].map { File.basename(_1, ".dl") }.sort
    assert_equal files, (VECTORS.keys + MALFORMED.keys).sort
  end

  # Every constraint of the specification fires in some test above.
  def test_every_constraint_fires
    labels = File.read(RULES).scan(/^forbid ([a-z0-9_]+)/).flatten.map(&:to_sym).sort
    expected = MALFORMED.values + BROKEN.map(&:last) + EDITED.map(&:last)
    fired = expected.flatten(1).select { _1.first == :violation }.map { _1[1] }.uniq.sort
    assert_equal labels, fired
  end

  # The rows of the table of representations, in the table's order. A row is
  # [case, datatype, shape, null, rest]: `null` is the null constructor the
  # row names, or nil; for a flat datatype `rest` is the tag slot and the
  # payload kinds, for a boxed one the reasons it is boxed. The row `Shelf of
  # u32 vector option` is the `shelf` of reference_wrappers, whose payload is
  # a ref: both are one reference here.
  DESIGN_TABLE = [
    ["u32_option", :u32_option, :flat, nil, 1, "s"],
    ["real_option", :real_option, :flat, nil, 1, "ss"],
    ["result_unit_send_error", :send_result, :flat, nil, 1, "s"],
    ["left_right", :either, :flat, nil, 1, "ss"],
    ["data_retry", :packet, :flat, nil, 1, "nss"],
    ["empty_pair", :entry, :boxed, :Empty, :wide],
    ["lexeme", :lexeme, :boxed, :Eof, :wide],
    ["value_error", :outcome, :boxed, nil, :mixed],
    ["end_next", :c, :boxed, :End, :recursive],
    ["u32_list", :u32_list, :boxed, :nil, :recursive],
    ["tree", :tree, :boxed, :Leaf, :recursive],
    ["recursive_option", :node, :boxed, nil, :recursive],
    ["recursive_option", :node_option, :nullable, :NONE],
    ["presence", :presence, :nullable, :Absent],
    ["option_in_cycle", :queue, :boxed, nil, :recursive],
    ["option_in_cycle", :queue_pair_option, :flat, nil, 1, "ns"],
    ["wrapped_pair", :t, :boxed, nil, :recursive],
    ["wrapped_pair", :t_w, :flat, nil, 0, "rss"],
    ["wrapped_pair", :tw_option, :boxed, :NONE, :wide],
    ["reference_wrappers", :shelf, :flat, nil, 0, "n"],
    ["zero_slot_payload", :held, :nullable, :Empty],
    ["zero_slot_payload", :held_r, :nullable, :EmptyR],
    ["u32_list", :u32_list_option, :flat, nil, 1, "n"],
    ["linked", :node, :boxed, :End, :linked],
    ["linked_exempt", :item, :boxed, nil, :linked],
    ["linked_exempt", :item_pair_option, :flat, nil, 1, "ns"],
    ["unlinked", :tree_entry, :flat, nil, 0, "nr"],
    ["unlinked", :grid, :flat, nil, 1, "sn"],
    ["unlinked", :chain, :nullable, :Stop],
    ["nested_option", :u32_option_option, :flat, nil, 1, "ss"],
    ["span_point", :extent, :boxed, nil, :wide]
  ].freeze

  def test_design_table
    DESIGN_TABLE.each do |name, datatype, shape, null, *rest|
      model = database(name).check!
      assert_equal shape, model.fetch(:repr, datatype:).representation, name
      assert_equal [*null], model.rows(:null_constructor, datatype:).map(&:ctor), name
      case shape
      when :flat
        layout = model.fetch(:layout, datatype:)
        assert_equal rest, [layout.tag, layout.kinds], name
      when :boxed
        assert_equal rest, model.rows(:boxed, datatype:).map(&:why), name
      end
    end
  end

  # Table row "u32 option option", "Flat: tag, tag, scalar": the first
  # payload slot of `u32 option option` is the tag of the inner option.
  def test_nested_tag_is_a_payload_slot
    model = database("nested_option").check!
    assert_equal [1, "s"], model.fetch(:layout, datatype: :u32_option).then { [_1.tag, _1.kinds] }
    assert_equal "ss", model.fetch(:expansion, ctor: :SOME2).slots
  end

  # Table row "Span of u64 * u64 or Point of u32", "although every field
  # is a scalar": both field types are scalar-only and the datatype is not.
  def test_boxed_datatype_of_scalars
    model = database("span_point").check!
    scalar_only = model.rows(:scalar_only).map(&:type)
    assert_includes scalar_only, :u64
    assert_includes scalar_only, :u32
    refute_includes scalar_only, :extent
  end

  # Slots, "Floats are never boxed": f32 and real are scalar-only, while
  # `fix`, boxed by the width of two reals, is not.
  def test_floats_are_scalar
    model = database("float_payload").check!
    scalar_only = model.rows(:scalar_only).map(&:type)
    assert_includes scalar_only, :f32
    assert_includes scalar_only, :real
    refute_includes scalar_only, :fix
  end

  # Object layout, Records of a scope: the four built-in shapes, the same in
  # every program.
  def test_builtin_shapes
    model = database("u32_option").check!
    rows = RESULTS.flat_map { |name| model.rows(name).map { [name, _1.to_h] } }
                  .select { self.class.builtin_shape?(model, _1.last) }
    expected = [
      [:box, { shape: :loan_descriptor, words: 1, bytes: 8 }],
      [:box, { shape: :writer_record, words: 3, bytes: 16 }],
      [:bitmap, { shape: :loan_descriptor, index: 0, bits: 0 }],
      [:bitmap, { shape: :writer_record, index: 0, bits: 0 }],
      [:shape, { id: :byte_string, kind: :builtin }],
      [:shape, { id: :bit_string, kind: :builtin }],
      [:shape, { id: :loan_descriptor, kind: :builtin }],
      [:shape, { id: :writer_record, kind: :builtin }],
      [:packed, { shape: :byte_string, bytes: 1 }],
      [:packed, { shape: :bit_string, bytes: 1 }],
      [:count_word, { shape: :byte_string, word: 0 }],
      [:count_word, { shape: :bit_string, word: 0 }],
      [:capacity, { shape: :byte_string, count: 262_136 }],
      [:capacity, { shape: :bit_string, count: 2_097_088 }]
    ]
    assert_equal expected.sort_by(&:to_s), rows.sort_by(&:to_s)
  end
end
