(** The types of Eval's answers, declared once for eval.mli and eval.ml. *)

(** What build-time evaluation refuses. *)
type unsupported =
  | State_at_build_time of string
      (** an operation that creates, reads or updates state, which build-time
          evaluation may not run, as SMLMicro's diagnostic names it: "creating
          an array" *)
  | Regions
      (** a region block, which build-time evaluation does not run: a
          region exists only while the program runs *)
  | Builds  (** a build, which the evaluator does not run *)
  | Parse_forms  (** a parse form, which the evaluator does not run *)

(** A language fault of SMLMicro: spec/isa's list, the type a compiled
    program's fault has (Core_ir.fault), so the two compare without a
    mapping.  The evaluator raises [Overflow], [Divide_by_zero] and
    [Bounds]. *)
type fault = Isa.fault

(** Where a value was stored: mutable storage, or a vector. *)
type storage = Ref_contents | Array_slot | Vector_element

(** Why evaluation stopped. *)
type stop =
  | Fault of fault  (** a language fault *)
  | Unsupported of unsupported
  | Too_deep  (** more evaluations open at once than Eval.max_depth *)
  | Region_ended of Value_var.t
      (** a block's result that reaches the block's own region, which
          ends as the block is left.  The binder is the region's name in
          that block *)
  | Region_stored of { region : Value_var.t; into : storage }
      (** a value that reaches a region stored into a ref, an array slot
          or a vector element, which hold only values of the heap and the
          image; the region is still open.  [region] is the binder of the
          youngest region the value reaches *)
  | Step_bound of int
      (** more steps than the build-time step bound, the figure given *)

type stopped = {
  stop : stop;
  at : Span.t;  (** the expression that stopped *)
  declaration : Span.t;
      (** the top-level declaration being evaluated; for a stop in the
          entry (Eval.program), the entry binder's position *)
}

(** A binder of the program's top level and its value. *)
type binding = { var : Value_var.t; value : Value.t }

type outcome = {
  bindings : binding list;
      (** by binder number (Value_var.compare: the order elaboration met
          them, declaration by declaration), every binder that the
          top-level declarations
          before the stop bind, the hidden part of a [local] included:
          code that uses a hidden value needs it as code that uses a
          visible one does.  Which binder a name means at the top level
          is the environment's answer (Env), not this list's *)
  stopped : stopped option;  (** the first stop, if any *)
  steps : int;
      (** the steps the evaluation of the top-level declarations took, up
          to the stop *)
  entry : (Value.t, stopped) result option;
      (** what the entry function applied to [()] at run time gave, when
          one was named and the declarations did not stop *)
}
