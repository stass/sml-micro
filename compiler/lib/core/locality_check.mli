(** Locality_check: the locality rules checked on the rows Locality_facts
    builds from the validated core program, so the checker and the print
    read one set of facts.  A pure function from the rows to a list of
    findings; [verdict] builds the rows of a validated core program, checks
    them and, if nothing is found, gives the one token from which the SSA
    checker reads the captures its closures are held to.

    It derives what the locality specification derives: the origins of
    each function (its region blocks, its region parameter, each
    parameter, strict when marked [local], and its environment), the
    provenance of every value, and the summary of every function: the
    parameters and the environment it may retain, and the borrow set of
    each result position.  The summaries are the least fixpoint of the
    whole program, computed by a worklist over functions (see
    [evaluations]).  A call of code is read through its callee's summary;
    a call of a native function or through a function value is read
    through the marks of its type.

    It reports where a heap object holds a local value, a heap closure
    captures one, a region closure whose code retains its environment
    captures one, a local argument is passed at a retained
    parameter (an array element write included), a block's result borrows
    from the block, a local value is stored in a mutable field, and the
    code of a closure has a result that can borrow from what the type it
    is built at leaves out: an unmarked result position that borrows from
    a marked parameter, from the region parameter, or from the environment
    of a region closure that captures a value with any origin.  It also
    reports the tail-call build error: a direct call that closes a cycle of
    direct calls from inside a region block that the call leaves open.
    The code of a closure has the marks of its type on its parameters, so a
    retention of a marked parameter is reported in its body.  A
    finding binds what the specification's constraint of the same name
    binds.  It does not check that a region an allocation or a call names
    is the innermost one open: [Core_check] refuses a program where it is
    not, and the rows are printed only from a program it accepted.

    The rows must have the specification's integrity, which the print
    keeps by construction and the integrity run checks.  Rows that lack it
    in a way the checker meets (a value with no definition or two, a
    definition that depends on itself, a call with no one target, blocks
    that nest in a cycle) stop it through Internal_error. *)

(** One violation, with the value, the operation and the origin it
    names. *)
type finding =
  | Local_in_heap_object of { whole : string; part : string; origin : string }
  | Heap_closure_captures_local of { closure : string; value : string; origin : string }
  | Closure_retains_local_capture of {
      closure : string;
      value : string;
      code : string;
      origin : string;
    }  (** A region closure whose [code] retains its environment. *)
  | Local_argument_retained of { call : string; index : int; value : string; origin : string }
  | Local_in_mutable_field of { store : string; target : string; value : string; origin : string }
      (** The [store] that writes [value] into [target], which the
          specification's constraint does not bind: the site a diagnostic
          names. *)
  | Block_result_borrows_block of { block : string; value : string }
  | Fn_use_retains_local_param of { code : string; type_ : string; index : int }
      (** The [code] a client of an opaque signature calls through the
          contract [type_] retains its parameter at [index], which the
          contract marks. *)
  | Fn_use_result_borrows of { code : string; type_ : string; result : int }
      (** The [code] of a closure built at the function type [type_], or
          that a client of an opaque signature calls through the contract
          [type_], whose [result] position the type leaves unmarked, can
          borrow from a marked parameter, from the region parameter, or
          from the environment of a region closure that captures a value
          with an origin. *)
  | Region_never_left of { call : string; fn : string; block : string; callee : string }
      (** The direct [call] of [callee] is the last thing [block] does,
          [block] is the last thing [fn] does, directly or through blocks
          that are each last, and [callee] leads back to [fn] through
          direct calls: each turn of the cycle opens one more region and
          leaves none. *)

(** The specification's name of the constraint a finding violates. *)
val label : finding -> string

(** The names of every constraint [check] can report, in the order of
    the specification. *)
val labels : string list

(** [text finding]: its label and its bindings, named as the
    specification's constraint names its variables and in their order,
    symbols with their leading colon, as ["local_in_heap_object w: :v3,
    p: :v2, o: :r0"]. *)
val text : finding -> string

type result = {
  findings : finding list;  (** sorted by [text], each once *)
  evaluations : int;
      (** How often a function was evaluated: the provenance of the
          values its summary needs computed, each value at most once, and
          its summary derived.  Each function is evaluated once, in an
          order that puts first the code it calls and the code of the
          closures it builds, and again each time a summary it read grows.
          A summary only grows and is bounded, so the count is at most the
          number of functions plus, for each function, its summary's
          height (plain parameters, the environment, and one per result
          position for each parameter, the environment and the region)
          times the number of functions that read its summary.  With no
          cycle among the functions each calls or builds a closure of, it
          is the number of functions. *)
  visits : int;
      (** How often the provenance of a value was computed, over every
          evaluation and the pass that collects the findings, which reuses
          each function's last memo: at most once per value of a
          function for each of its evaluations, however many paths of
          operands lead to the value. *)
  components : int;
      (** How many functions the strongly connected components of the
          direct calls were computed over, for the tail-call rule
          ([Region_never_left]): none in a program without a region
          block, where no call can stand in one; otherwise each code
          function and each function it calls, once. *)
}

(** [check rows]: the findings of the program [rows] print. *)
val check : Locality_facts.Row.t list -> result

(** A core program the locality rules accepted.  Only [verdict] makes one,
    from the program it checked, so a stage that reads the program's
    closures from it reads those the rules held, not those of a program a
    later pass made. *)
type accepted

(** [verdict layout checked]: [checked] accepted, or the facts it was
    checked on and their findings.  Raises [Invalid_argument] where
    [Locality_facts.facts] does. *)
val verdict :
  Layout.t ->
  Core_check.t ->
  (accepted, Locality_facts.t * finding list) Stdlib.result

(** [program accepted]: the core program the rules accepted. *)
val program : accepted -> Core_check.t
