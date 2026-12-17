(** Mono: monomorphization (design 8, "Monomorphization"), the first part
    of design 8 step 3.  It settles every instance of a typed program
    before lowering starts: the datatype instances, in dependency order,
    and the function instances reached from the roots, in the order of a
    work list.  Every type it meets is counted against design 5's bounds
    before it is spread into leaves, and the instances together are
    capped per app.

    The interface to lowering.  Lowering takes [functions] in order and
    lowers each instance's [binding] at that instance.  It asks [leaves]
    for the leaves of any type in the instance's body and [callee] for the
    instance a use of a known function calls, and declares [datatypes] as
    they are.  Both questions look the answer up in the settled
    instances and never make one: a question whose answer needs an
    instance monomorphization did not make, or a type it would refuse,
    stops as an internal error (Internal_error), never as a diagnostic
    about the program. *)

(** {1 Refusals} *)

(** What the core IR cannot hold yet; each joins with its feature. *)
type unsupported =
  | Function_type  (** a value of a function type: a function value *)
  | Float_type  (** [f32] or [real] *)
  | Object_type  (** a [string] or a [ref] *)
  | Polymorphic_value
      (** a [val] inside a function whose type a variable generalizes *)
  | Basis_function  (** a call of a Basis function an operator names *)

(** One step of an instantiation path: an instance, named as listings
    name it, and the use that reached it; a root has no use. *)
type step = { instance : string; reached_at : Span.t option }

type reason =
  | Too_many_leaves  (** more than [max_leaves] leaves in one type *)
  | Too_many_nodes  (** more than [max_nodes] nodes in one type *)
  | Too_many_instances of step list
      (** the instance past [max_instances], with the path from its root
          to it, root first *)
  | Unsupported of unsupported

(** A refusal at the construct [span] covers: the expression or pattern
    whose type it is, the use that would make an instance, or the
    declaration. *)
type error = { reason : reason; span : Span.t }

(** The leaves of one type: the slots of a frame (design 5). *)
val max_leaves : int

(** The nodes of one type (design 5). *)
val max_nodes : int

(** The instances of one app, datatype and function instances together
    (design 8, "Monomorphization"). *)
val max_instances : int

(** [describe_error error] is the refusal as one line, without its span;
    a long instantiation path is cut short in the middle. *)
val describe_error : error -> string

(** {1 Instances} *)

(** The settled instances of one program. *)
type t

(** A function instance: one function at one leaf sequence for each type
    variable of its group, inside one instance of the function it is
    nested in. *)
type instance

(** [program names typed] settles the instances of [typed], a program
    typing and the match check accepted, naming each function instance
    from [names], the supply lowering then makes the program's variables
    from; or the first refusal, in the order of the work list. *)
val program : Core_name.supply -> Typed_tree.program -> (t, error) result

(** Every datatype instance, each after the instances its payloads name
    (except through a cycle), with its constructors in declaration
    order. *)
val datatypes : t -> Core_ir.datatype_declaration list

(** Every function instance, in the order of the work list: the roots in
    declaration order, then each instance in the order of its first
    use. *)
val functions : t -> instance list

val func : instance -> Core_name.func

(** The source function this is an instance of. *)
val binding : instance -> Typed_tree.function_binding

(** The instance of the function this one is nested in, if any. *)
val enclosing : instance -> instance option

(** What a value name in a function's body refers to. *)
type binder = Known_function | Value

(** [classify t var]: whether [var] is a function of a [fun] group, which
    a use calls, or a value. *)
val classify : t -> Value_var.t -> binder

(** [leaves t instance span ty] is [ty], a type in the body of [instance]'s
    function, spread into leaves at [instance]; [span] is the construct
    whose type it is. *)
val leaves : t -> instance -> Span.t -> Types.t -> Core_type.leaf list

(** [callee t instance span var ty] is the instance that a use of the
    known function [var] at type [ty], at [span] in the body of
    [instance]'s function, calls. *)
val callee : t -> instance -> Span.t -> Value_var.t -> Types.t -> instance

(** [describe t] lists every datatype instance in declaration order, then
    every function instance in work-list order, one per line: the
    instance, what it is an instance of, and its leaves. *)
val describe : t -> string
