(** Mono: monomorphization, the first part of the lowering stage.  It settles
    every instance of a typed program reached from the app's entries before
    lowering starts: the datatype instances, in dependency order, the function
    instances, in the order of a work list, and the value instances of the
    polymorphic local values the walks use.  Code no entry reaches, in the
    Basis or the program, is neither walked nor refused.  Every type it meets
    is counted against the leaf and node bounds of one type before it is
    spread into leaves, and the instances together are capped per app.

    The interface to lowering.  Lowering takes [functions] in order and
    lowers each instance's [binding] at that instance, building each
    polymorphic local [val] once for each of its [value_instances].  It
    asks [leaves] for the leaves of any type at a [place], [callee] for
    the instance a use of a known function calls and [value_used] for the
    value instance a use of a polymorphic local value reads, and declares
    [datatypes] as they are.  The questions look the answer up in the
    settled instances and never make one: a question whose answer needs
    an instance monomorphization did not make, or a type it would refuse,
    stops as an internal error (Internal_error), never as a diagnostic
    about the program. *)

(** {1 Refusals} *)

(** Why an entry is refused.  An entry is the function its name names in
    the environment the program leaves, the lookup a process class's
    entry gets: a top-level [fun] whose group quantifies no
    variable, of type [unit * t mailbox -> unit], which a process class's is,
    or [unit -> t] (tracker [interim_unit_entry]). *)
type entry_refusal =
  | Entry_unbound  (** the name is bound to no value *)
  | Entry_not_function
      (** a constructor, or a value no top-level [fun] declares *)
  | Entry_polymorphic
      (** its type has a free type beside its messages and its result *)
  | Entry_other_type  (** its type is neither *)

(** The entry as written, its qualifiers joined by dots, and why it is
    refused. *)
type entry_error = { entry_name : string; refusal : entry_refusal }

(** What the core IR cannot hold yet; each joins with its feature. *)
type unsupported =
  | Captured_polymorphic_value
      (** a use of a polymorphic local value inside a nested function, the
          body of a [fn] or a [while] loop its [val] does not stand in *)

(** One step of an instantiation path: an instance, named as listings
    name it, and the use that reached it; an entry has no use. *)
type step = { instance : string; reached_at : Span.t option }

type reason =
  | Too_many_leaves  (** more than [max_leaves] leaves in one type *)
  | Too_many_nodes  (** more than [max_nodes] nodes in one type *)
  | Too_many_constants
      (** the uses of top-level values, at the types they are used at,
          hold more than [max_constant_nodes] constant nodes *)
  | Too_many_instances of {
      datatypes : int;
      functions : int;
      values : int;  (** the instances of each kind made, [max_instances]
                         in all *)
      most : (string * int) list;
          (** the declarations with the most instances, at most three,
              each named with where it is declared, most first *)
    }
  | Object_too_large of { constructor : string; words : int }
      (** a constructor of a boxed datatype instance whose object needs
          [words] payload words, more than [Layout.max_object_payload_words];
          refused at the datatype's declaration, its path the instance alone *)
  | Build_too_long of { bits : int }
      (** a build whose fields' constant widths make a value of [bits] bits,
          more than [Core_ir.string_bits_max] *)
  | Unsupported of unsupported

(** A refusal at the construct [span] covers: the expression or pattern
    whose type it is, the use that would make an instance, or the
    declaration.  [path] runs from an entry to the instance whose walk
    met it, or for [Too_many_instances] to the first instance past the
    cap, entry first; a refusal in the Basis's source names the use in
    the program that reached it. *)
type walk_error = { reason : reason; span : Span.t; path : step list }

(** A refusal of [program]: an entry, refused before any walk, or a
    refusal a walk met. *)
type error = Entry of entry_error | Walk of walk_error

(** [build_refusal span destination segments]: why the build at [span] is
    refused, and where, if it is: it makes a value whose length is static
    and above what a string holds. *)
val build_refusal :
  Span.t ->
  'exp Build_form.destination ->
  'exp Typed_tree.build_segment list ->
  (reason * Span.t) option

(** The most leaves one type may have: one per slot of a frame. *)
val max_leaves : int

(** The most nodes one type may have; it bounds types with few leaves. *)
val max_nodes : int

(** The instances of one app, datatype, function and value instances
    together. *)
val max_instances : int

(** [describe_error error] is the refusal as one line: the entry it names,
    or the reason with its path, without its span; a long path is cut
    short in the middle. *)
val describe_error : error -> string

(** {1 Instances} *)

(** The settled instances of one program. *)
type t

(** A function instance: one function at one leaf sequence for each type
    variable of its group, and at one type for each that a message reaches
    (Message_variables), inside one instance of the function or the
    polymorphic local [val] it is nested in. *)
type instance

(** A value instance: a polymorphic local [val] at one leaf sequence for
    each variable it generalizes, and at one type for each that a message
    reaches, inside one instance of the function or
    the polymorphic local [val] it is nested in. *)
type value_instance

(** [program names written entries] settles the instances of the tree
    [written] holds, the evaluator's values written back into it
    (Write_back), reached from the functions [entries] name in the
    environment the same program leaves, in order, naming each function
    instance from [names], the supply lowering then makes the program's
    variables from.  Or the first refusal: the first entry refused, in
    the order given, before any walk; else the first refusal in the order
    of the work list.  An entry is looked up only in the program it
    settles, so no entry can name a binder of another elaboration. *)
val program :
  Core_name.supply -> Write_back.t -> Ast.long_name list -> (t, error) result

(** {1 Functions as code}

    The program with functions as code is the same program settled again, its
    instances keyed by code as well: a call that names a function and writes,
    for a parameter that takes code (Code_parameter), a [fn] or a known
    function named with fewer arguments than it takes can give that code, and
    calls the instance made for it.  A call by which a function passes such
    parameters on to itself calls the instance it stands in.  Every other
    call, and every call of the program as written, gives values. *)

(** The two bounds on what that adds: the most calls that give one function
    code at one leaf sequence for its type variables, and the most leaves
    one code captures. *)
type figures = { versions : int; leaves : int }

(** Whether a build has the program with functions as code beside the
    program as written, within the bounds it names, or, as its off switch,
    the program as written alone. *)
type switch = Give_code of figures | Keep_closures

val chosen_figures : figures

(** A value of one leaf or more that a code holds, bound at [held_at]:
    [held_name] is what a diagnostic calls it, the variable it was captured as
    or the argument it is, and [held_as] the name of the variables that stand
    for it.  Several values of one code can have
    one name, and one variable: they are known by their place in [holds]. *)
type held_value = private {
  held_name : string;
  held_as : string;
  held_at : Span.t;
  held_leaves : Core_type.leaf list;
}

(** A function given as code, in the instance it is written in, by the
    expression at [given_at]: a [fn]; or a known function named with fewer
    arguments than it takes, whose code takes the first missing one and gives
    what the function applied to it does.  [captured] is the variables of
    enclosing functions it uses, in the order they were bound.  [holds] is the
    values a call of the code passes after its argument: for each captured
    variable, in that order, its own value, if it has a leaf, or, where it
    itself holds code, every value that code holds; then each argument given
    to a named function, if it has a leaf. *)
type given_code = private {
  code_number : int;  (** distinct for distinct codes, in the order given *)
  code_func : Core_name.func;
  given_at : Span.t;
  captured : Value_var.t list;
  holds : held_value list;
}

(** What an instance's parameter that takes code is given: [given_code], or
    none for a value.  [leaf] is the parameter's place among the leaves of
    the function's declared parameters. *)
type given = {
  parameter : Code_parameter.t;
  leaf : int;
  given_code : given_code option;
}

(** [given instance]: one for each of its function's parameters that takes
    code, in order; none for an instance of the program as written. *)
val given : instance -> given list

(** [with_code names figures ~expanded written]: the program of [written],
    the program as written that [program] settled, with functions as code,
    named from [names], a supply of its own.  [expanded] tells the functions
    whose calls are expanded in place, which take a value.  Or a refusal,
    which the program as written need not share: this one has more
    instances. *)
val with_code :
  Core_name.supply ->
  figures ->
  expanded:(Value_var.t -> bool) ->
  t ->
  (t, error) result

(** What declined a function: the [versions] of [figures]; its [leaves], with
    the leaves the function holds; or that the call stands in the callee, so
    that code would make an instance for each level of its recursion. *)
type cause = Versions | Leaves of int | Written_in_callee

(** A [fn] or a named function, by its span, that a call of [callee] writes
    for a parameter that takes code, and that is given as a value. *)
type declined = { callee : Value_var.t; given_at : Span.t; cause : cause }

(** The functions declined, in the order the calls were decided. *)
val declined : t -> declined list

(** The name of the code of a [fn] that the program binds to no name, given as
    code or built as a closure: a word of the language, so no function of a
    program has it. *)
val literal_name : string

(** [argument_name index name]: what a diagnostic calls the argument [index],
    counted from 0, given to the function [name] that is used as a value or as
    code with it. *)
val argument_name : int -> string -> string

(** Whether some call of [t] gives code.  Where none does, [t] has the
    instances of the program as written. *)
val gives_code : t -> bool

(** What each code in the text of the functions captures, as the program as
    written has it, for that program and for the one made of it. *)
val captures : t -> Captures.t

(** The supply the function instances were named from, which
    lowering makes the program's variables from. *)
val supply : t -> Core_name.supply

(** The evaluator's values of the top-level binders of the program
    [program] settled, from the same [Write_back.t]: the constants
    lowering reads. *)
val values : t -> Eval.binding list

(** Every datatype instance, each after the instances its payloads name
    (except through a cycle), with its constructors in declaration
    order. *)
val datatypes : t -> Core_ir.datatype_declaration list

(** The layout of [datatypes], computed once as the instances
    are settled. *)
val layout : t -> Layout.t

(** Every function instance, in the order of the work list: the entries
    in the order given, then each instance in the order of its first
    use. *)
val functions : t -> instance list

(** The instances of the entries, in the order given. *)
val entries : t -> instance list

(** The devices that the process of each entry is handed, in the order of the
    entries given: the label and the kind of each, in the order of the words
    that they are handed in. *)
val needs : t -> Process_entry.device list list

val func : instance -> Core_name.func

(** The source function this is an instance of. *)
val binding : instance -> Typed_tree.function_binding

(** The number of arguments a [fun] takes, which a call applies it to.
    Lowering calls it with that many and applies the value the call
    answers to the rest; an application to fewer is a use of it as a
    value, the [fn] of each missing argument. *)
val arity : Typed_tree.function_binding -> int

(** What a value name in a function's body refers to (Captures). *)
type binder = Captures.binder =
  | Known_function
  | Polymorphic_value
  | Value

val classify : t -> Value_var.t -> binder

(** Where a type in a body is spread: in a function instance's body, or
    in a value instance's definition and pattern.  It is the one input to
    every question below about a type or a use in that body: it settles
    what each type variable in scope stands for, including those of the
    value instances and function instances it is nested in. *)
type place

(** An instance of any kind, as what reached another. *)
type node

val function_place : instance -> place

val value_place : value_instance -> place

(** [code_at t place span]: the code of the function that the expression at
    [span] gives at [place], where the call it is written in gives it as
    code: a function, or the name of a parameter that holds one and is passed
    on. *)
val code_at : t -> place -> Span.t -> given_code option

(** [code_in place var]: the code that [var], in scope at [place], holds
    there, if its function is given code for it. *)
val code_in : place -> Value_var.t -> given_code option

(** [leaves t place span ty] is [ty], a type at [place], spread into
    leaves; [span] is the construct whose type it is.  [region] spreads
    into none, and a function type passes a region where its argument is
    [region] or a tuple with a [region] component.  A [bytes] or [bits]
    value is the three leaves of [Core_ir.view_leaves]. *)
val leaves : t -> place -> Span.t -> Types.t -> Core_type.leaf list

(** [leaves_within t place span ty] is [leaves t place span ty], or [None]
    where [ty] is past the bounds of one type.  A payload's type with its
    datatype's arguments written out ([constructors]) can be, though the
    program is settled: a settled payload counts an argument by its leaves,
    and a tuple of units has none. *)
val leaves_within :
  t -> place -> Span.t -> Types.t -> Core_type.leaf list option

(** [constructors t span tycon args] is the constructors of the datatype
    [tycon], a declared one, [list], [option] or [result], in declaration
    order: each one's name, with the type of its payload, if it takes one,
    in a value of [tycon] applied to [args]. *)
val constructors :
  t -> Span.t -> Types.tycon -> Types.t list -> (string * Types.t option) list

(** [constructor_schemes t span tycon] is the type of each constructor of the
    datatype [tycon], as [constructors] orders them, with the parameters of
    [tycon] quantified in the order it takes its arguments: a function from
    the payload where the constructor takes one. *)
val constructor_schemes : t -> Span.t -> Types.tycon -> Types.scheme list

(** [signature t place span ty ~arguments]: the positions of a function
    of [arguments] arguments, one or more, whose type is [ty] at [place]:
    the leaves of each argument in turn with the marks its arrow gives its
    parameter, then the leaves of what the last arrow gives with the marks
    of its result.  Every arrow of a curried function thus marks its own
    argument.  It passes a region where one of those arguments holds one. *)
val signature :
  t -> place -> Span.t -> Types.t -> arguments:int -> Core_type.function_type

(** [datatype_text t datatype]: the datatype instance [datatype] as
    diagnostics name it, its declaration's name with the leaves of its
    type arguments. *)
val datatype_text : t -> Core_type.datatype -> string

(** A function value that a top-level value holds, at the type of its
    position, closed: the use of the known function it is, with the
    instance [callee] that use calls, or of the constructor or primitive
    it is; [at] is the place whose type variables [use]'s type names, so
    lowering builds the code of its closure at [at], wherever the
    top-level value is used.  One constant closure stands for each
    instance of that code. *)
type function_constant =
  | Calls of { callee : instance; use : Typed_tree.exp; at : place }
  | Applies of { applied : Value.t; use : Typed_tree.exp; at : place }

(** An atom of a top-level value (Value: a tuple or a record is its
    fields) at the type of its position:
    - [Data]: it holds no function value, so its leaves alone decide its
      constant;
    - [Function]: a function value; [None] where it keeps values of the
      code that made it (Write_back.function_use), which no constant can
      hold;
    - [Construction], [Elements]: a constructed value with a payload, or
      a vector, that holds function values: its payload's atoms or each
      element's.  [number] names the one object it is: one for each type,
      split among type variables as the type has it, the value is written
      at. *)
type constant =
  | Data of Value.t
  | Function of function_constant option
  | Construction of {
      con : Constructor.t;
      number : int;
      payload : constant list;
    }
  | Elements of { number : int; elements : constant list list }

(** The constant nodes the uses of top-level values may make, all uses of
    the program together, a value's counted once at each type it is
    written at and each reference to it once more. *)
val max_constant_nodes : int

(** [constant t place span ty value] is the top-level value [value], used
    at [ty] at [place], as its atoms, as the walk of that use met it.
    Raises [Internal_error.Stop] for a use no walk met. *)
val constant :
  t -> place -> Span.t -> Types.t -> Value.t -> constant list

(** What a message type was met at: a message operation, one that registers a
    delivery of the message to the process itself, one that sets the watch of a
    device of the kind [kind], [None] where the program leaves that open and so
    has no such device, or the mailbox that the entry at the position [entry] of
    those [program] was given takes. *)
type met =
  | Operation
  | Registration
  | Watch of { kind : string option }
  | Mailbox of { entry : int }

(** A message operation in the code the entries reach: the use at [operation],
    applied or as a value, met at [sent_at], sends a message of the type
    [sent].  An operation has one for each type its instances send.  The
    mailbox of an entry has one at the entry's name. *)
type message = private {
  operation : Span.t;
  sent : Closed_type.t;
  sent_at : place;
  sent_from : node;
  met : met;
}

(** The message operations, in the order the work list met them. *)
val messages : t -> message list

(** The path from an entry to the instance that met the operation. *)
val path_to_message : message -> step list

(** [with_path text path] is the diagnostic [text] followed by [path], as the
    refusals here name theirs. *)
val with_path : string -> step list -> string

(** [closed_at t place span ty]: [ty], a type at [place] that reaches a
    message, as a type without variables. *)
val closed_at : t -> place -> Span.t -> Types.t -> Closed_type.t

(** [callee t place span var ty applied] is the instance that a use of the
    known function [var] at type [ty], at [span] at [place], calls, where it
    is applied to [applied], in order: its first arguments, or fewer or none
    where it is used as a value. *)
val callee :
  t ->
  place ->
  Span.t ->
  Value_var.t ->
  Types.t ->
  Typed_tree.exp list ->
  instance

(** [value_instances t place binding] is every value instance of the
    polymorphic [val] [binding] declared at [place], in the order made:
    none if no use reads it. *)
val value_instances :
  t -> place -> Typed_tree.val_binding -> value_instance list

(** [value_used t place span var ty] is the value instance a use of the
    polymorphic local value [var] at type [ty], at [place], reads. *)
val value_used :
  t -> place -> Span.t -> Value_var.t -> Types.t -> value_instance

(** A value instance's number: distinct for distinct value instances of
    one program. *)
val value_number : value_instance -> int

(** [describe t] lists every datatype instance in declaration order, then
    every function instance in work-list order, then every function
    declined, then every value instance in the order made, one per line:
    the instance, what it is an instance of, its leaves and the code it is
    given; for a function declined, the callee and the cause. *)
val describe : t -> string
