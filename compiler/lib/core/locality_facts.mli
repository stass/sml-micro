(** Locality_facts: the validated core program printed as the facts of
    the locality rules' fact schema, one row for each definition and each
    operand, for the locality rules' specification to check.

    The print is one pass over the program, function by function, each
    block read through Core_tree's list of nested blocks and each
    computation matched with every constructor named, so a new form of
    computation does not compile until it is printed.  Every leaf of a
    borrowing type (Core_type.borrows) is a value; a leaf of a data type
    is in no row.  Positions, environment slots and result positions are
    numbered from 1 over all the leaves, data leaves included, so the
    rows of a function may have gaps.

    Symbols are numbered in the order the print first names them, by kind:
    [f<k>] a function, [v<k>] a value, [r<k>] a region, which is also the
    block that opens it, [c<k>] a call, [s<k>] a store and [t<k>] a
    function type, one for each distinct set of type rows.  A native
    function is the operation's name and its type, as [sub_t2].  So the
    print of one program is the same text on every run, whatever numbers
    its names carry.

    What each form prints:
    - a call, a call with an environment and a call through a value: a
      [call] with its target ([direct], or [indirect] through the callee's
      value), its operands and the [call_result] of each defined value;
    - a call with a contract: a [direct] call of what a client of the
      opaque signature calls, [ascribed] with the callee as its code at the
      type the call's operands, defined leaves and contract give, one such
      function for each code and type, named as [f3_t2];
    - a [Fn]: a [closure] at the closure's function type with a [capture]
      for each slot; [region_alloc] when placed, [standalone] on the heap
      when it captures nothing, [heap_alloc] otherwise;
    - a constructor: by where Layout places its value, an object
      ([heap_alloc] or [region_alloc] with a [part] for each field), an
      image singleton ([standalone]), or words in slots (a [flow] from each
      field, [standalone] when every field is data);
    - [New_ref]: an allocation and a [store] of each contents leaf; a
      write of a ref: a [store];
    - the operations on refs, arrays and vectors that are no store (a read
      of a ref, a new array, a new array of zeros, a freeze, a read and a
      write of an element, a length): a direct call of the native
      function of the primitive the operation stands for, named after the
      primitive and its type, at the marks typing states on the
      primitive's type, a region component having no operand;
    - a match: a [flow] from its subject to each variable a pattern binds,
      and from each rule's result to the leaf the match defines there;
    - a region block: a [block] and a [block_result] for each result
      position, its body read inside it;
    - a constant of a borrowing type: a value of its own where it is used,
      [standalone], with its [closure] row where it is a closure object;
    - a fault and an operation on scalars: [standalone] for any borrowing
      leaf they define;
    - a scoped call: a direct call of the native function of its operation, as
      for the other primitives, and the type of its callback [scoped]. *)

(** One row of the schema, its columns in the schema's order and named as
    the schema names them, each symbol without its leading colon.  The
    type is private: only this module builds rows, so the print and every
    reader of the rows (Locality_check) read one set of facts. *)
module Row : sig
  type t = private
    | Fn of string
    | Native of { fn : string; type_ : string }
    | Ascribed of { fn : string; code : string; type_ : string }
    | Fntype of string
    | Type_param of { type_ : string; index : int; mark : Core_type.mark }
    | Type_result of { type_ : string; index : int; mark : Core_type.mark }
    | Type_region of string
    | Scoped of string
    | Type_param_function of { type_ : string; index : int; of_ : string }
    | Type_result_function of { type_ : string; index : int; of_ : string }
    | Value of { id : string; fn : string }
    | Function of { value : string; type_ : string }
    | Region_param of { fn : string; id : string }
    | Block of { id : string; fn : string }
    | Within of { site : string; block : string }
    | Tail of string
    | Param of { fn : string; index : int; value : string; mark : Core_type.mark }
    | Env of { fn : string; index : int; value : string }
    | Heap_alloc of string
    | Region_alloc of { value : string; region : string }
    | Standalone of string
    | Flow of { from : string; to_ : string }
    | Call_result of { call : string; index : int; value : string }
    | Block_result of { block : string; index : int; value : string; out : string }
    | Part of { whole : string; part : string }
    | Store of { id : string; fn : string; target : string; value : string }
    | Closure of { value : string; code : string; type_ : string }
    | Capture of { closure : string; index : int; value : string }
    | Call of { id : string; fn : string }
    | Direct of { call : string; callee : string }
    | Indirect of { call : string; target : string }
    | Call_arg of { call : string; index : int; value : string }
    | Call_env of { call : string; value : string }
    | Call_region of { call : string; region : string }
    | Known_code of { value : string; code : string }
    | Return of { fn : string; index : int; value : string }
end

(** What a symbol of the rows stands for in the program, recorded by the
    walk that names it when it names it: a variable ([v<k>] of a variable),
    a function ([f<k>]), a region ([r<k>], a region block's or a region
    parameter's), or the span of
    the binding a site belongs to: a call ([c<k>]), a store ([s<k>]) or a
    borrowing constant, a value of its own at each use ([v<k>]).  A
    function type ([t<k>]) stands for no place in the program, and a
    native function or what a client of an opaque signature calls is
    named after its type, so neither has a source. *)
module Source : sig
  type t =
    | Var of Core_name.var
    | Func of Core_name.func
    | Region of Core_name.region
    | Site of Span.t
end

(** The facts of one program: its rows and the source of each of their
    symbols that has one, the two made by one walk, and whether a value of a
    leaf type holds a writer, itself or in a constructor's payload, which a
    diagnostic says of the value it names. *)
type t = {
  rows : Row.t list;
  source : string -> Source.t option;
  holds_writer : Core_type.leaf -> bool;
}

(** [facts layout checked]: the facts of the validated program [checked],
    whose datatype instances [layout] lays out, the rows in the order of
    the schema's text form: every function type, then every native
    function and every function a client of an opaque signature calls,
    then each function of the program in order with its rows.  Raises
    [Invalid_argument] on a decision, which the core program, before match
    compilation, holds none of. *)
val facts : Layout.t -> Core_check.t -> t

(** [rows layout checked] is [(facts layout checked).rows]. *)
val rows : Layout.t -> Core_check.t -> Row.t list

(** [text rows]: the rows in the schema's text form, one row per line. *)
val text : Row.t list -> string

(** [print layout checked] is [text (rows layout checked)]. *)
val print : Layout.t -> Core_check.t -> string
