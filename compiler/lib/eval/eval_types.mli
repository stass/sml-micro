(** The types of Eval's answers, declared once for eval.mli and eval.ml. *)

(** What the evaluator does not run yet. *)
type unsupported =
  | Function_in_data
      (** a function value placed in a tuple, record, list or constructor *)
  | Primitive_at_build_time of Primitive.t
      (** a primitive build-time evaluation may not run (design 8, "What
          may run") *)

(** A language fault of design 4: spec/isa's list, the type a compiled
    program's fault has (Core_ir.fault), so the two compare without a
    mapping.  The evaluator raises [Overflow], [Divide_by_zero] and
    [Bounds]. *)
type fault = Isa.fault

(** Why evaluation stopped. *)
type stop =
  | Fault of fault  (** a language fault (design 4) *)
  | Unsupported of unsupported
  | Too_deep  (** more evaluations open at once than Eval.max_depth *)
  | Step_bound of int
      (** more steps than the build-time step bound, the figure given
          (design 8, "The build-time step bound") *)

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
  steps : int;  (** the steps the evaluation took, up to the stop *)
}
