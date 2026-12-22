(** Core_name: the identities of the core IR's variables, functions and
    regions.  A variable is one leaf: it carries its leaf type, so a use
    cannot read it at another type than its definition gave it.  All three
    carry their source name, a lexed identifier kept for listings and the
    checker's messages, and the span of their binder.

    A variable or function is the value [var] or [func] made: its number
    orders and names it, but two made by different supplies can share a
    number, so Core_check requires a use to be the very value its
    definition holds ([same_var], [same_func], [same_region]), and refuses a second
    definition with a number already defined as a definition twice: the
    values of one program come from one supply. *)

type var

type func

type region

(** Where a region is bound: a region block, with the name the program
    gives it; the region parameter of a function, the region its caller
    passes, whose written name lowering does not keep; or the region a while loop
    runs in, the one open around the loop, passed to the function lowering
    makes of it. *)
type region_binder = Block of string | Parameter | Loop

(** A source of variables, functions and regions whose identities differ
    from each other, numbered in the order they are made. *)
type supply

(** What making a region or a region operand takes: only lowering holds
    it.  No function but [program_names] makes one, and only the driver
    calls that, which a build check holds; a supply of its own would give a
    pass an authority that works on the program's regions too, so it is the
    making of a supply that the check holds, not the handing on of one. *)
type authority

(** [program_names ()] is the program's one supply of names, with the
    authority that comes with it. *)
val program_names : unit -> supply * authority

(** [var supply name leaf span] is a new variable of type [leaf] for the
    source name [name], bound at [span]. *)
val var : supply -> string -> Core_type.leaf -> Span.t -> var

(** [func supply name span] is a new function for the source name [name],
    declared at [span]. *)
val func : supply -> string -> Span.t -> func

(** [region authority supply binder span] is a new region bound by
    [binder] at [span]: the region block, the function or the while loop. *)
val region : authority -> supply -> region_binder -> Span.t -> region

(** [region_copy supply region] is a new region bound as [region] is,
    for the copy of the block that binds it.  Core_ir's copy of a region
    block is its one caller, which a build check holds: it renames what the
    copy places in [region] or passes to the new region, binder for
    binder, and a new region no operand names holds nothing. *)
val region_copy : supply -> region -> region

(** [wrapper supply name span ~wraps] is a new function as [func] makes
    one, marked as the value wrapper of [wraps]: the last [fn] that lowering
    makes of the known function [wraps] used as a value, which passes its
    closure's captures and its argument on to [wraps] in a direct tail
    call. *)
val wrapper : supply -> string -> Span.t -> wraps:func -> func

(** The function a value wrapper wraps; [None] for any other function. *)
val wrapped : func -> func option

(** [loop supply span] is a new function for the [while] loop at [span],
    which the program writes in another function ([is_loop]). *)
val loop : supply -> Span.t -> func

val is_loop : func -> bool

(** [func_copy supply func ~given] is a new function named and declared as
    [func] is, for a copy of it.  [given] says the copy is given to a call
    of its own ([given_to_call]), as [func] itself may have been; otherwise
    it is built where the copy of the function it stands in is. *)
val func_copy : supply -> func -> given:bool -> func

(** [given_to_call func]: [func] is a copy made for one call (Inlining),
    which a program without copies makes. *)
val given_to_call : func -> bool

val var_type : var -> Core_type.leaf

val var_span : var -> Span.t

(** The source name, as the program writes it. *)
val var_name : var -> string

(** [same_var a b]: [a] and [b] are one variable, made by one call of
    [var]. *)
val same_var : var -> var -> bool

(** Orders variables by number. *)
val compare_var : var -> var -> int

val func_span : func -> Span.t

(** The source name, as the program writes it. *)
val func_name : func -> string

(** [same_func a b]: [a] and [b] are one function, made by one call of
    [func]. *)
val same_func : func -> func -> bool

(** Orders functions by number. *)
val compare_func : func -> func -> int

(** The name in listings: the source name and the number, as [x.3]. *)
val var_text : var -> string

val func_text : func -> string


val region_span : region -> Span.t

(** What binds a region. *)
val region_binder : region -> region_binder

(** [region_described binder ~place] names a region for a reader by
    where it is bound, never by a name the program did not write: the
    region of the block, the region passed to the function, or the region
    open around the while, at [place], the binder's location. *)
val region_described : region_binder -> place:string -> string

(** [same_region a b]: [a] and [b] are one region, made by one call of
    [region]. *)
val same_region : region -> region -> bool

(** Orders regions by number. *)
val compare_region : region -> region -> int

(** The name in listings: the block's name, or [r] for a region no block
    names, and the number, as [r.4]. *)
val region_text : region -> string
