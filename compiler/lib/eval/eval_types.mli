(** The types of Eval's answers, declared once for eval.mli and eval.ml. *)

(** What the evaluator does not run yet. *)
type unsupported =
  | Float  (** a float literal or operation (plan M4.11) *)
  | Basis_function of { structure : string; name : string }
      (** applying a function of the Basis, which does not exist yet *)
  | Function_in_data
      (** a function value placed in a tuple, record, list or constructor *)

(** Why evaluation stopped. *)
type stop =
  | Fault of Integer_arithmetic.fault  (** a language fault (design 4) *)
  | Unsupported of unsupported
  | Too_deep  (** more evaluations open at once than Eval.max_depth *)

type stopped = {
  stop : stop;
  at : Span.t;  (** the expression that stopped *)
  declaration : Span.t;  (** the top-level declaration being evaluated *)
}

(** A binder of the program's top level and its value. *)
type binding = { var : Value_var.t; value : Value.t }

type outcome = {
  bindings : binding list;
      (** in order, every binder that the top-level declarations before
          the stop make visible; the hidden part of a [local] is evaluated
          and not listed *)
  stopped : stopped option;  (** the first stop, if any *)
}
