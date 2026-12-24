(** Layout: the words of every leaf type of a program.  Its normative
    form is [spec/layout].
    Computed once, right after monomorphization, from the program's
    datatype instances in the order Mono declares them: lowering counts the
    12-word limits of a call in these words and slot assignment takes them as
    they are.  The core IR itself names no slot.

    It also answers the shape of every object: the constructors of boxed
    datatypes, refs, arrays and vectors, each with how its payload is read, and
    refuses a datatype whose object would exceed the limit of a shape with a
    reference bitmap.  The layout dump of compiler/test/layout_facts prints
    these answers as [spec/layout]'s facts and compares them with what the
    specification derives. *)

(** One 32-bit word of a value: a scalar, a reference that is never null,
    or a reference that may be null ([spec/layout]'s letters [s], [r] and
    [n]). *)
type word = Scalar | Reference | Nullable_reference

(** How a datatype instance is represented. *)
type representation =
  | Enumeration
      (** two or more constructors, all nullary: one scalar word holding
          the constructor's number *)
  | Nullable of { null : int }
      (** two constructors, one nullary and one whose payload is one
          non-nullable reference, in either order: that reference,
          nullable, null for the nullary constructor, numbered [null] *)
  | Flat of { tagged : bool; payload : word list }
      (** a tag word holding the constructor's number when [tagged] (two
          or more constructors), then the payload words of the widest
          constructor, at most three, every reference among them nullable
          when [tagged]; without a tag, exactly the one constructor's
          payload words, none for a nullary one *)
  | Boxed of { null : int option; constructor_count : int }
      (** one reference to an object for each value of a constructor with a
          payload: reaching itself and not exempt, reaching itself through a
          [ref] with a payload of two words or more, a payload wider than three
          words, or a position that is a scalar under one constructor and a
          reference under another.  [null] numbers its first nullary
          constructor, if it has one, which is null, so the reference is
          nullable exactly when [null] is given; every further nullary
          constructor is an image singleton.  [constructor_count] is how many
          it has. *)

(** The layouts of one program's datatype instances. *)
type t

(** The payload words a shape with a reference bitmap holds at most
    ([spec/layout]'s bound [object_payload_words]). *)
val max_object_payload_words : int

(** A constructor of a boxed datatype whose object would need [words]
    payload words, more than [max_object_payload_words]. *)
type too_large = {
  datatype : Core_type.datatype;
  constructor : string;
  words : int;
}

(** [program declarations] lays out every instance of [declarations], a
    program's datatype instances in any order, in time linear in the
    instances and their payloads, or gives the first boxed constructor, in
    the order of [declarations], whose object exceeds the limit: a type whose
    boxed representation would exceed 256 payload words is rejected at compile
    time.  A payload naming an instance with no
    declaration stops as an internal error. *)
val program : Core_ir.datatype_declaration list -> (t, too_large) result

(** The declarations [program] was given, in the order given, with the flat
    refs of [t] as their contents. *)
val declarations : t -> Core_ir.datatype_declaration list

(** [with_flat_ref t constructor field] is [t] with the contents of the ref at
    payload leaf [field] of [constructor], which has an object, in the place
    of the ref: the leaf has the type of the contents, and the shape of the
    constructor is one a program can store into, so it states no tag.  Every
    datatype keeps its representation.  None where the object would exceed
    the limit of a shape with a reference bitmap. *)
val with_flat_ref : t -> Core_ir.constructor -> int -> t option

(** [representation t datatype]: an instance not among the program's
    declarations stops as an internal error. *)
val representation : t -> Core_type.datatype -> representation

(** [null_constructor t datatype] is the number of the datatype's null
    constructor: the nullary
    constructor of a [Nullable] one, the first nullary constructor of a
    [Boxed] one, and none for any other.  A datatype of one constructor
    has none of its own, even when its payload is a nullable reference. *)
val null_constructor : t -> Core_type.datatype -> int option

(** [words t leaf] is the words of a value of [leaf], in order: one
    scalar for [bool], [char] and an integer type up to 32 bits, two for a
    64-bit integer (low word first), and a datatype's by its
    representation, a flat one's tag first. *)
val words : t -> Core_type.leaf -> word list

(** [expansion t datatype number] is the words of the payload of
    constructor [number] (from zero, in declaration order) of [datatype],
    in order: step 2's expansion, whatever the datatype's representation.
    A payload without words is nullary. *)
val expansion : t -> Core_type.datatype -> int -> word list

(** [count t leaves] is the number of words of a sequence of leaves. *)
val count : t -> Core_type.leaf list -> int

(** Where step 7 stores a constructor's number: in the tag word of a
    tagged flat datatype, as the value of an enumeration, or in the shape
    of a boxed datatype's constructor other than its null one. *)
type number_role = Tag | Value | Shape

(** [number_role t datatype number] is where constructor [number] stores
    its number, none where it is stored nowhere (a datatype of one
    constructor, a nullable reference, a boxed datatype's null). *)
val number_role : t -> Core_type.datatype -> int -> number_role option

(** Where a value of a constructor lies, the one answer every stage
    asks: its words in the value's slots (every constructor of a datatype
    not [Boxed], and a [Boxed] one's null); a reference to an object built
    from its payload; or a reference to its image singleton, the one
    object of a header alone that stands for every value of a constructor
    of a [Boxed] datatype other than its null whose payload has no word,
    however the program builds it.  A payload of leaves without words
    ([unit], a datatype of one nullary constructor) counts as none. *)
type placement = In_slots | Object_built | Image_singleton

(** [placement t datatype number] is where a value of constructor
    [number] of [datatype] lies. *)
val placement : t -> Core_type.datatype -> int -> placement

(** What a shape describes: a constructor of a [Boxed] datatype other than
    its null constructor, by number; a ref, array or vector type; or the
    closures of one closure code (Core_check.role). *)
type subject =
  | Constructor of Core_type.datatype * int
  | Object of Core_type.leaf
  | Closure of Core_name.func

(** The width of a packed element ("Object layout"): an 8-bit integer or a
    [char] takes one byte, a 16-bit integer two. *)
type packed_width = One_byte | Two_bytes

(** [packed_bytes width] is the bytes of one packed element. *)
val packed_bytes : packed_width -> int

(** An element description ("Object layout"): elements packed this wide
    after a count word, or a run of each element's words, with a count word
    only when an element has none. *)
type element = Packed of packed_width | Run of word list

(** [element t leaves] is the description of an element of [leaves]. *)
val element : t -> Core_type.leaf list -> element

(** How the payload of a shape's objects is read, one case for each of
    [spec/layout/object.dl]'s descriptions: a reference bitmap of these
    payload words (a constructor, a ref holding one value of its contents);
    an element description (an array); or a vector's, which names by its
    shape ID the array type of its element and takes that array's
    description ("Vectors"), holding none of its own. *)
type description =
  | Bitmap of word list
  | Element of element
  | Named_array of { array : int }

type shape = { subject : subject; kind : Image.shape_kind; description : description }

(** An object of a reference bitmap that would need [words] payload words,
    more than [max_object_payload_words]: the cell of a ref type, at a
    position where the program names the ref type or an object type
    holding it; or the closure of closure code, at the code's position
    (its [fn], or the function used as a value), which names it. *)
type oversized = Ref_cell of Core_type.leaf | Closure_captures

type too_large_object = { oversized : oversized; words : int; span : Span.t }

(** [describe_too_large_object too_large] is the refusal as one line,
    without its span: it names the ref type; a closure is named by the
    span alone. *)
val describe_too_large_object : too_large_object -> string

(** The shapes of one program, numbered: the one map between a shape's
    subject and its shape ID, which the shape section
    and every instruction naming a shape read. *)
type shapes

(** [shapes t ~messages checked] is every shape of the program [checked],
    whose message descriptors name the vector types [messages], each with the
    place of its use, and whose datatype
    instances [t] lays out: the constructors of boxed datatypes in the
    order of [declarations], each other than its null constructor, then
    each ref, array and vector type the program names (every leaf
    [Leaf_uses] visits), then those of [messages], every object type inside one, and the array type
    of each vector's element, each once, in the order first reached, a
    type before the types inside it; then each closure code's closure, in
    the order of the program's functions, its payload the words of the
    code's captured parameters in order.  The shapes take the IDs after the
    built-in shapes ([Image.builtin_shapes]) in that order.  A ref cell
    or a closure that exceeds the limit of a shape with a reference bitmap
    gives the first such, ref cells first. *)
val shapes :
  t -> messages:(Core_type.leaf * Span.t) list -> Core_check.t -> (shapes, too_large_object) result

(** [shape_list shapes] is the shapes in the order of their IDs, the first
    of ID [Image.builtin_shapes]. *)
val shape_list : shapes -> shape list

(** [shape_id shapes subject] is the shape ID of [subject]; a subject the
    program has no shape for stops as an internal error. *)
val shape_id : shapes -> subject -> int

(** [shape_of_id shapes id] is the shape of ID [id]; an ID outside the
    program's shapes stops as an internal error. *)
val shape_of_id : shapes -> int -> shape

(** [bitmap words] is the reference bitmap of a payload, bitmap word 0
    first: bit i mod 32 of word i div 32 set where payload word i holds a
    reference; one bitmap word for each 32 payload words or part of them. *)
val bitmap : word list -> int list

(** [object_bytes words] is the bytes of an object of these payload words,
    its header included. *)
val object_bytes : word list -> int

(** [count_word element]: payload word 0 of an object of this description
    is its count word (Structural words): a packed object, or an array
    whose elements occupy no slot. *)
val count_word : element -> bool

(** [element_slots description] is the slots of one element that an
    element instruction moves, the run's
    words or one for a packed element, for an array and for a vector
    through the array it names; none for a bitmap shape. *)
val element_slots : shapes -> description -> int option

(** [capacity description] is the largest count an array's element payload
    holds (Limits): bytes over the packed width, words over the run's, the
    largest count for elements of no slot; none for a bitmap shape and a
    vector, which takes its array's. *)
val capacity : description -> int option
