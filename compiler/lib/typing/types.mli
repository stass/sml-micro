(** Types: the types of SMLMicro values, and the operations inference
    performs on them (unification, generalization, instantiation).

    A type is a variable, a named type constructor applied to arguments, a
    function type, a tuple type or a record type.  Inference refines
    variables in place, so a type is only ever read through [view], which
    sees through every variable already solved.  Once Infer has finished a
    declaration at the top level ([close_declaration]), no operation here
    changes any type of it: every variable left in it is generic.

    Overloads.  An operator the compiler types, or an integer literal, gives
    its type a variable that carries the [use]: the variable stands for one
    type the use admits, and is never generalized.  Unification refuses to
    solve it with a type a use does not admit, or to join it with a variable
    whose uses no one type admits; when the top-level declaration closes, a
    variable still unsolved takes its default ([settle_pending]).

    Selections.  A field selector or a record pattern with [...] gives the
    record type it applies to a variable known only to have the fields named
    so far ([pending_record]): unification with a record or tuple type
    requires each of them there and unifies its type, and two such variables
    become one with the fields of both.  Neither it nor the variables in its
    fields is generalized; still pending when the top-level declaration
    closes, it is refused ([settle_pending]).

    A type abbreviation is no type of its own: elaboration replaces it by
    its definition ([apply]), so every type here is already expanded. *)

(** The integer types of SMLMicro: [I32] is [int]. *)
type integer = I8 | I16 | I32 | I64 | U8 | U16 | U32 | U64

(** How an integer type holds its values: its width in bits, and whether
    it is signed (two's complement) or unsigned.  The one statement of an
    integer type's values: its range, the count of its values and its bit
    patterns are derived from it. *)
type integer_form = { bits : int; signed : bool }

val integer_form : integer -> integer_form

(** The values of an integer type: the largest magnitude of a negative
    one and of a positive one, each read as an unsigned 64-bit number (as
    Ast's literal magnitudes are). *)
type range = { negative_limit : Int64.t; positive_limit : Int64.t }

val integer_range : integer -> range

(** [integer_name integer] is the type's name in source: [int] for [I32]. *)
val integer_name : integer -> string

(** The float types of SMLMicro: [F64] is [real].  The formats are
    Float_pattern's, which the decimal conversion and the evaluator's
    patterns name too. *)
type float_format = Float_pattern.format = F32 | F64

(** The type constructors the compiler knows before any declaration: the
    initial environment's (Initial). *)
type builtin =
  | Integer of integer
  | Float of float_format
  | Bool
  | Char
  | String
  | List
  | Option
  | Result
  | Ref
  | Array
  | Vector
  | Bytes  (** a run of whole bytes *)
  | Bits  (** a run of bits of any length *)
  | Pid  (** the address of a process, by the type of its messages *)
  | Mailbox  (** the mailbox of the process itself, by the type of its messages *)
  | Service  (** the name of a process class's one process, by the type of its messages *)
  | Reply_to
      (** the address of a reply target, by the type of its owner's messages *)
  | Device
      (** a device of the process itself, by the kind it is of: a value that a
          process is handed and nothing makes *)
  | Kind of string
      (** what stands for the kind of this name, with its structure's, as the
          argument of [Device] alone; it has no values *)


(** A datatype a program declares.  Each declaration makes a new one,
    different from every other, whatever its name, and it carries its
    constructors ([constructors]). *)
type datatype

(** A constructor as its datatype's declaration gives it. *)
type declared_constructor = { constructor_name : string; has_argument : bool }

(** A type an opaque signature leaves abstract ([declare_abstract]): a
    new type, equal only to itself, whose representation no operation of
    typing reads. *)
type abstract

(** A named type constructor. *)
type tycon = Builtin of builtin | Datatype of datatype | Abstract of abstract

type t

(** A type variable.  Two variables are the same exactly when
    [same_variable] says so. *)
type variable

(** A record label: an alphanumeric identifier, or a positive decimal
    number without leading zeros (Ast.label). *)
type label = string

(** One field of a record type. *)
type field = { label : label; field_ty : t }

type view =
  | Variable of variable
  | Constructed of { tycon : tycon; args : t list }
      (** [int], ['a list]: as many arguments as the constructor takes *)
  | Function of { domain : t; range : t }
  | Tuple of t list  (** none ([unit]), or two or more components *)
  | Record of field list
      (** one or more fields with distinct labels, in label order (numbers
          first, in numeric order, then identifiers); never the labels [1]
          to [n] for an [n] other than one, which make the tuple type of
          [n] components, as in SML *)

(** The view typing reads: an abstract type is [Constructed] with its own
    [Abstract] constructor, never its representation. *)
val view : t -> view

(** [open_seal t] is the representation of [t] where an abstract type seals it,
    which another, declared before, may seal in turn. *)
val open_seal : t -> t option

(** [t] as the program builds it: while [t] is an abstract type, its
    representation at its arguments.  It reads a representation with
    parameters as a tree, outside the typing budget, so only the stages
    after typing call it; typing reads [revealed_head]. *)
val reveal : t -> t

(** [view (reveal t)]: never an [Abstract] constructor. *)
val revealed_view : t -> view

(** The outermost constructor of [reveal t] without building it: its tag,
    its type constructor, and the count of its components or the labels
    of its fields are those of [revealed_view t], but its parts may name
    the parameters of a representation, so only the head may be read.
    Its time grows with the chain of abstract types, not with their
    representations. *)
val revealed_head : t -> view

val same_variable : variable -> variable -> bool

val same_tycon : tycon -> tycon -> bool

(** A total order on type constructors that agrees with [same_tycon]: the
    built-in ones first, then datatypes in the order they were declared. *)
val compare_tycon : tycon -> tycon -> int

(** The name of the kind of device that a type constructor stands for. *)
val kind_name : tycon -> string option

(** [tycon_name tycon] is the name of [tycon] in source: [int] for
    [Integer I32], a datatype's declared name.  An abstract type's is
    spelled at each call, at the cost of its length: ask for it where a
    message or a later stage needs the text. *)
val tycon_name : tycon -> string

(** [arity tycon] is the number of arguments [tycon] takes. *)
val arity : tycon -> int

(** [constructed tycon args] is [tycon] applied to [args], which must be
    [arity tycon] types. *)
val constructed : tycon -> t list -> t

(** A [local] mark on a parameter or result position of a function type,
    or its absence. *)
type mark = Local | Plain

(** The marks of one position of a function type: written, given by the
    components of a tuple or record position, or not yet determined. *)
type marks

(** [unmarked]: a position written without [local]. *)
val unmarked : marks

(** [written_marks mark]: [mark] on the whole of a position, every
    component of an aggregate included. *)
val written_marks : mark -> marks

(** [component_marks parts]: the marks of a tuple position, one per
    component in order. *)
val component_marks : marks list -> marks

(** [record_marks labeled]: the marks of a record position, given per
    label; they take the order [record] gives the fields. *)
val record_marks : (label * marks) list -> marks

(** What the marks of a position stand for once their declaration has
    closed: one mark on the whole position, or one entry per component of
    a tuple or record position, in label order. *)
type marks_view = Whole of mark | Per_component of marks list

(** [marks_view marks]: [marks] as [close_declaration] solved them, a
    mark that nothing determined being [Plain] by then.  Marks not yet
    solved are an internal error. *)
val marks_view : marks -> marks_view

(** [function_marks t]: the marks of the parameter and of the result of
    the function type [t]; [None] when [t] is no function type.  The stages
    after typing read marks only here, as [view] leaves them out. *)
val function_marks : t -> (marks * marks) option

(** [arrow ~domain ~range]: the function type with both positions
    unmarked, as one written without [local] is. *)
val arrow : domain:t -> range:t -> t

(** [marked_arrow ~domain:(ty, marks) ~range:(ty, marks)]: the function
    type with these marks on its parameter and result. *)
val marked_arrow : domain:t * marks -> range:t * marks -> t

(** [region]: the type of a region name.  A region has no value a program
    can build or hold, so it is a datatype with no constructors, one that
    [declare_datatype] never makes. *)
val region : t

(** [is_region t]: [t] is [region]. *)
val is_region : t -> bool

(** [writer]: the type of a writer, an output block a build appends to.
    Like a region it has no value a program can build: a datatype with no
    constructors, one that [declare_datatype] never makes. *)
val writer : t

(** [token]: the type of the name of a registration, which only the process that
    registered can use: a datatype with no constructors, one that
    [declare_datatype] never makes, so no message holds one. *)
val token : t

(** [reply_token]: the type of the name of a reply target, which is to its owner
    what [token] is. *)
val reply_token : t

(** [is_token t]: [t] is [token] or [reply_token]. *)
val is_token : t -> bool

(** [names_registration datatype]: [datatype] is that of one of the two, asked
    without the representation of a type that holds it. *)
val names_registration : datatype -> bool

(** [build_error_datatype]: [buildError], the failures of an append to a
    writer, [TooLarge] and [Full] in that order; [build_error] is its
    type. *)
val build_error_datatype : datatype

val build_error : t

(** [is_writer t]: [t] is [writer], also behind an abstract type. *)
val is_writer : t -> bool

(** [is_build_error t]: [t] is [buildError], likewise. *)
val is_build_error : t -> bool

(** Why a parse can never match an input or anything that extends it: a
    literal or pin its field does not equal, an invalid size or an end
    beyond [int], or a field off its byte boundary. *)
type parse_reason = Literal | Length | Alignment

(** [parse_reason_name reason]: the name of the constructor of
    [parse_failure_datatype] that stands for [reason]. *)
val parse_reason_name : parse_reason -> string

(** [parse_failure_datatype]: [failure] of the Basis structure [Parse],
    the reason of the [Bad] arm of [parse], one constructor for each
    [parse_reason] in declaration order; [parse_failure] is its type. *)
val parse_failure_datatype : datatype

val parse_failure : t

(** [send_error_datatype]: [sendError], why a message was not sent: [Full],
    [Closed] and [TooLarge] in that order; [send_error] is its type. *)
val send_error_datatype : datatype

val send_error : t

val is_send_error : t -> bool

(** [reply_error_datatype]: [replyError], why a request was not answered,
    [Closed] and [TooLarge] in that order; [reply_error] is its type. *)
val reply_error_datatype : datatype

val reply_error : t

val is_reply_error : t -> bool

(** [origin_datatype]: [origin], where a message came from.  It has one
    constructor for each [Isa.origin_kind], at the position that is the kind's
    number, so the words that a receive writes are a value of it as they
    stand; [origin] is its type. *)
val origin_datatype : datatype

val origin : t

(** Every kind of origin, in the order of the constructors. *)
val origin_kinds : Isa.origin_kind list

(** The argument of the constructor that stands for a kind of origin.  Its
    parts, in label order, are the words that a receive writes after the
    kind's number. *)
val origin_argument : Isa.origin_kind -> t

val is_origin : t -> bool

(** [is_parse_failure t]: [t] is [parse_failure], also behind an abstract
    type. *)
val is_parse_failure : t -> bool

(** [tuple components] is the tuple type of [components], which are none
    (the type [unit]) or two or more. *)
val tuple : t list -> t

(** [record fields] is the record type of [fields], whose labels must be
    distinct: the tuple type when they are [1] to [n] for an [n] other
    than one, as in SML. *)
val record : (label * t) list -> t

(** [tuple_position label] is the component of a tuple that [label]
    names, from 1, if it is a number. *)
val tuple_position : label -> int option

(** [field_position ty label] is the position of the field [label] of
    [ty], from 0 in label order, if [ty] is a record or tuple type that
    has it; it scans [ty]'s fields up to that one, for a caller that
    looks up one field. *)
val field_position : t -> label -> int option

(** [field_positions ty] is [field_position ty] for a caller that looks
    up many fields of one type: building it walks [ty]'s fields once, and
    each lookup takes time logarithmic in their count, so finding every
    field of a wide record is never quadratic in its width. *)
val field_positions : t -> label -> int option

(** [nullary_enum datatype] says whether every constructor of [datatype]
    takes no argument: SMLMicro's nullary enum, a property of the
    declaration, never of the representation. *)
val nullary_enum : datatype -> bool

(** [constructors datatype] is every constructor of [datatype], in
    declaration order. *)
val constructors : datatype -> declared_constructor list

(** [constructor_at datatype index] is the constructor of [datatype] at
    [index], from 0, if it has one; in constant time. *)
val constructor_at : datatype -> int -> declared_constructor option

(** [constructed_datatype tycon] is the datatype whose constructors build
    and match the values of [tycon] where typing sees them: a datatype
    itself, or the one an abstract type was declared to export. *)
val constructed_datatype : tycon -> datatype option

(** {1 Overloads} *)

(** What gave a type an overloaded variable. *)
type site =
  | Overloaded of Overload.t
      (** a use of an overloaded primitive: an operator's operation, [~]
          or [abs] *)
  | Integer_literal  (** [5], [~0x1F] *)
  | Word_literal  (** [0w5] *)
  | Float_literal  (** [1.5], [6.02E23] *)
  | Region_limit
      (** the limit of a [region] block, a count of bytes of any integer
          type *)
  | Bit_subject
      (** the subject of a bit pattern with no [bytes] field: [bytes] or
          [bits] *)

type use = { site : site; span : Span.t }

(** What asks for a record type by some of its fields. *)
type selector =
  | Field_selector of label  (** [#lab] *)
  | Flexible_pattern  (** a record pattern with [...] *)

type selection = { selector : selector; selection_span : Span.t }

(** What fixed a type within its top-level declaration, so that a later
    clash on it names that: an [=], or a selection whose pending record
    type it solved. *)
type fixer = Use of use | Selection of selection

(** A type scheme: [body] with each of [quantified] standing for any
    type.  A monomorphic scheme quantifies nothing. *)
type scheme = private { quantified : variable list; body : t }

val monomorphic : t -> scheme

(** {1 Inference} *)

(** The state of one inference: the supply of fresh variables, the current
    let-nesting level and the work bound.  Variables made at a deeper
    level than the current one are exactly those a generalization at the
    current level may quantify. *)
type cx

val start : unit -> cx

(** [fresh cx] is a new variable at the current level. *)
val fresh : cx -> t

(** [fresh_awaited cx] is a new variable at the current level that waits for the
    declaration that fixes it: [close_declaration] leaves it as it is.  A
    declaration that reads it while it is [undetermined] cannot be closed. *)
val fresh_awaited : cx -> t

(** [overloaded cx use] is a new variable at the current level that stands
    for one type [use] admits. *)
val overloaded : cx -> use -> t

(** [pending_record cx selection fields] is a new variable at the current
    level that stands for a record or tuple type with at least [fields],
    whose labels are distinct: the record type [selection] applies to. *)
val pending_record : cx -> selection -> (label * t) list -> t

(** [generic_scheme ~arity build] is the scheme that quantifies [arity]
    new variables over [build] applied to them: the scheme of a
    constructor or a Basis function, or the definition of a type name,
    whose parameters are the quantified variables. *)
val generic_scheme : arity:int -> (t list -> t) -> scheme

(** [quantified_types scheme] is each variable [scheme] quantifies, as a
    type, in order. *)
val quantified_types : scheme -> t list

(** [same_quantified scheme body] is the scheme that quantifies the
    variables of [scheme] over [body], which holds no other generic
    variable: the constructors of a datatype share its type name's
    parameters, made once. *)
val same_quantified : scheme -> t -> scheme

(** [declare_datatype cx ~name ~arity ~constructors] is a new datatype
    named [name] (for diagnostics), different from every other, of [arity]
    parameters, whose constructors are [constructors], in order. *)
val declare_datatype :
  cx ->
  name:string ->
  arity:int ->
  constructors:declared_constructor list ->
  datatype

(** [declare_abstract cx ~name ~admits_equality ~exports_constructors
    representation]: a new abstract type, taking as many parameters as
    [representation] quantifies.  It admits [=] exactly when
    [admits_equality]; its representation only [reveal] and
    [revealed_head] read.  With [exports_constructors], clients see the
    constructors of the datatype [representation] is at the new type
    ([constructed_datatype]). *)
val declare_abstract :
  cx ->
  name:Qualified_name.t ->
  admits_equality:bool ->
  exports_constructors:bool ->
  scheme ->
  tycon

(** Whether [=] and [<>] admit [t]: [unit], a nullary enum, a scalar other
    than a float, [string], [pid], or an abstract type that admits them;
    never a type variable. *)
val admits_equality : t -> bool

(** [with_inner_level cx f] runs [f] one let-nesting level deeper, for the
    definition of a binding that [close] then closes at the current
    level. *)
val with_inner_level : cx -> (unit -> 'a) -> 'a

(** The bounds on a walk of one type: its depth, which bounds the native
    stack, and the steps of all walks of one inference together, which
    bound its time where types grow exponentially. *)
type bound = Too_deep | Too_much_work

val max_depth : int

val max_steps : int

(** The answer of a walk that may meet a bound. *)
type 'a bounded = Within of 'a | Beyond of bound

(** [charge cx steps] spends [steps] of the inference's work bound on
    work typing does outside a walk of a type, such as bringing a
    structure's names into scope with [open]. *)
val charge : cx -> int -> unit bounded

(** [rigid cx name] is a new variable at the current level that an
    annotation names, ['name]: it stands for one type that nothing
    chooses.  No unification solves it, and it admits no overload and no
    selection; an unbound variable that meets it links to it, and
    generalization quantifies it as an unbound one.  Each is a step of
    the work bound, as a declaration makes one per listed name for each
    of its bindings. *)
val rigid : cx -> string -> t bounded

type unification =
  | Unified
  | Mismatch of { fixed_by : fixer option }
      (** two different constructors, or arities that differ, or a record
          or tuple type without a field a selection needs; where one of
          them is the type an overload of this declaration fixed (an [=]
          before another operator) or a selection's pending record type
          became, that overload or selection *)
  | Cyclic  (** a variable would have to contain itself (occurs check) *)
  | Not_admitted of { use : use; ty : t; equality : use option }
      (** an overloaded variable met [ty], which [use] does not admit;
          [equality] is an [=] whose operand type the variable also is,
          when [use] is not that [=] *)
  | No_common_type of { first : use; second : use }
      (** two overloaded variables met, and no type admits both uses *)

(** [unify cx ~expected ~found] makes the two types equal by solving
    variables in both.  After [Mismatch] or [Cyclic] the types are
    partly solved and inference stops. *)
val unify : cx -> at:Span.t -> expected:t -> found:t -> unification bounded

(** [open_marks cx own]: marks nothing has determined yet, for a position
    of type [own] in a function type inference builds.  Unification notes
    the marks they meet, and [close_declaration] solves them, those that
    met no mark where a type can hold a reference unmarked.  Marks open on
    a tuple or record are marks per component; on any other type, one
    mark for the whole position, at every type an instance gives it. *)
val open_marks : cx -> t -> marks

(** [unify_position cx ~at ~expected:(ty, marks) ~found:(ty, marks)]: two
    descriptions of one parameter or result made equal, the types as
    [unify] makes them, and the marks noted for [close_declaration] as
    [unify] notes those of two function types. *)
val unify_position :
  cx -> at:Span.t -> expected:t * marks -> found:t * marks -> unification bounded

(** Two different marks that met at a position of type [position], in the
    unification at [clash_span]; [variable_typed] when the mark is also
    that of a position whose own type is a type variable, one mark for the
    whole of it at every use; [fixed_at] the unification that met the
    mark first, when it is another one. *)
type mark_clash = private {
  clash_span : Span.t;
  position : t;
  expected_mark : mark;
  found_mark : mark;
  variable_typed : bool;
  fixed_at : Span.t option;
}

(** What [close] decided for one binding: the variables it quantified.
    Only [close] makes one, so a scheme quantifies only variables that
    generalization made generic. *)
type generalization

(** [close cx ~generalizable types] ends the inner level of a binding whose
    types are [types].  If [generalizable], every variable of the inner
    level in them becomes generic, except an overloaded one, which is
    never generalized and joins the current level; otherwise (the value
    restriction) none does, and they join the current level, where a later generalization at
    this level cannot quantify them either. *)
val close : cx -> generalizable:bool -> t list -> generalization bounded

(** The variables [generalization] quantified, in order of first
    appearance. *)
val generalized : generalization -> variable list

(** [scheme generalization t] is the scheme of a binder of type [t] whose
    binding [generalization] closed. *)
val scheme : generalization -> t -> scheme

(** [instantiate cx scheme] is [scheme]'s body with a fresh variable for
    each quantified one. *)
val instantiate : cx -> scheme -> t bounded

(** [apply cx definition args] is the type a type name defined as
    [definition] stands for when applied to [args], one for each variable
    [definition] quantifies: its body with each of them replaced by its
    argument. *)
val apply : cx -> scheme -> t list -> t bounded

(** [open_positions cx t ~arguments]: [t] with marks nothing has
    determined on the parameter and result positions of a function of
    [arguments] arguments, the arrows along its spine, so that unifying it
    fixes no mark of [t] there.  Every other part is [t]'s own.  An opened
    mark that nothing has met when the declaration closes takes [t]'s mark
    there, noted at [at]. *)
val open_positions : cx -> at:Span.t -> t -> arguments:int -> t

(** [with_spine_marks ~from t ~arguments]: [t] with the marks [from] has
    on the parameter and result positions of the arrows of a function of
    [arguments] arguments, [t] being an instance of [from] whose marks
    there differ. *)
val with_spine_marks : from:t -> t -> arguments:int -> t

(** [undetermined cx t] says whether [t] holds a variable that no
    generalization quantified: a type its declaration does not fix. *)
val undetermined : cx -> t -> bool bounded

(** [free_in cx variable types] says whether [variable], a type that is a
    variable, occurs in [types] while no generalization quantified it. *)
val free_in : cx -> t -> t list -> bool bounded

(** [printed_name name] is a name a program declared (a datatype, a
    constructor, a record label), an identifier the lexer admitted, as a
    diagnostic prints it: cut short with [...] when long. *)
val printed_name : string -> string
(** {1 Closing a top-level declaration} *)

type settling =
  | Settled
  | No_default of use
      (** an overloaded variable with no default: one whose only uses are
          [=], and the [=]; or one a bit pattern's subject uses, and that
          pattern *)
  | Record_unknown of selection
      (** a pending record type: a selection it names *)

(** [settle_pending cx] solves each overloaded variable made since the
    last [close_declaration] that is still unsolved with its default:
    [u32] where a word literal uses it, [real] where [/] does, [int]
    otherwise; or answers the first, in the order they were made, whose
    uses are all [=], that a bit pattern's subject uses, or that is a
    pending record type. *)
val settle_pending : cx -> settling

(** [close_declaration cx ~held] ends a top-level declaration, after its
    refusals: each variable made since the last call that no scheme
    quantifies and nothing solved, which no binder can reach any more,
    becomes [unit], and the [=] that fixed a type is
    forgotten, so a later declaration's mismatch does not name it.  Then
    the marks the declaration's unifications met are solved, with every
    type known, so the order of those unifications decides no verdict;
    a rigid variable stands for every type, so it becomes [unit] only
    after, and a mark at it is a mark at a variable:
    each open mark takes the mark it met, unmarked if none, except the
    marks the types [held] hold and every mark found equal to one of
    them: those wait, for a later declaration to meet them, until
    [release] lets them go.  The result is
    the first mark clash of the declaration at a position that can hold a
    reference: a variable or a type that can reach one, every datatype
    with an argument included; a clash at a position of data is no
    clash. *)
val close_declaration : cx -> held:t list -> mark_clash option bounded

(** [release cx types]: the marks [types] hold, and every mark found equal
    to one of them, stop waiting, and the next [close_declaration] solves
    them. *)
val release : cx -> t list -> unit bounded

(** [marks_closed cx t]: whether a mark of [t] was left open by inference
    and is solved, so an earlier declaration's close fixed it. *)
val marks_closed : cx -> t -> bool bounded

(** [describe types] writes each type in SML syntax, naming variables
    ['a], ['b], ... in order of first appearance across all of [types], so
    the names agree between them.  A type too large to read is cut short
    with [...]. *)
val describe : t list -> string list

(** [describe_marked mark t]: [t] as a position that [mark] marks, as
    [describe] would write it in a function type. *)
val describe_marked : mark -> t -> string

(** [describe_named named types] is [describe types], but writes each
    variable of [named] by the name beside it there (the names a
    declaration gives its parameters, written with their quote); each
    other variable takes the next name in order, from the count of
    [named], that no variable has taken. *)
val describe_named : (string * t) list -> t list -> string list
