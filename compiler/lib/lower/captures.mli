(** Captures: what the code inside a function takes from around it.

    A nested function, the code of a [fn] and a [while] loop are each code
    of their own, which takes every value of the enclosing functions it uses,
    itself or through the nested functions it calls.  Which values those are
    is read from the program's text alone, so it is one answer for every
    instance of a declaration.  Monomorphization reads it to say what a [fn]
    given as code holds, and lowering to say what each code takes. *)

(** What a value name in a function's body refers to. *)
type binder =
  | Known_function  (** a function of a [fun] group, which a use calls *)
  | Polymorphic_value
      (** a variable of a [val] inside a function whose type generalizes
          variables: a use reads one of its value instances *)
  | Value  (** any other value *)

(** The captures of the text of some functions. *)
type t

(** [of_functions classify functions]: the captures of every function of
    [functions] and of the ones nested in them, [classify] telling what each
    name refers to.  Monomorphization has refused each build and each parse
    form it reached; one in the text of [functions] stops with
    [Internal_error.Stop]. *)
val of_functions :
  (Value_var.t -> binder) -> Typed_tree.function_binding list -> t

(** [of_function t var]: the captures of the function [var], none for a
    top-level one, in the order they were bound. *)
val of_function : t -> Value_var.t -> Value_var.t list

(** [of_fn t rules]: the captures of the code of [fn rules], in the order they
    were bound. *)
val of_fn : t -> Typed_tree.rule list -> Value_var.t list

(** [of_loop t ~condition ~body]: the captures of a [while] loop, in the order
    they were bound. *)
val of_loop :
  t -> condition:Typed_tree.exp -> body:Typed_tree.exp -> Value_var.t list

(** [binder_type t var]: the type of [var] where it is bound, for a value
    bound in the text [t] read; any other value is a top-level one. *)
val binder_type : t -> Value_var.t -> Types.t option

(** [known_fn t var]: [var] is bound by [val] directly to a [fn], placed or
    not, so an application of it is a call of a known function. *)
val known_fn : t -> Value_var.t -> bool

(** [is_fn exp]: [exp] is a [fn], placed or not. *)
val is_fn : Typed_tree.exp -> bool

module Var_set :
  Set.S with type elt = Value_var.t and type t = Set.Make(Value_var).t

(** [named t exps]: the values that [exps] name. *)
val named : t -> Typed_tree.exp list -> Var_set.t
