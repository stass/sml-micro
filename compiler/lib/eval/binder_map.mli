(** Binder_map: maps keyed by a value binder's identity (Value_var), the
    evaluator's scopes (Value.env). *)

include Map.S with type key = Value_var.t
