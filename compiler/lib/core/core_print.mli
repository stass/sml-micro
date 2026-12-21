(** Core_print: the core IR as text, for listings and tests.  The text is not an
    interface: nothing reads it back.  It prints any program, a refused one too,
    so a failure of Core_check can be shown with the program that broke it.

    The form, one line for each declaration, binding, rule and result:
    {v
    datatype shape.0 =
      | Circle of u32
      | Square of u32, u32
    fun area.1 (s.2 : shape.0) : (u32) =
      let a.3 : u32 = match (s.2)
        | Circle (r.4) =>
          let x.5 : u32 = mul@u32 r.4 r.4
          in (x.5)
        | Square (w.6, h.7) =>
          let y.8 : u32 = mul@u32 w.6 h.7
          in (y.8)
      in (a.3)
    v}
    After match compilation the same match is a decision: its tree, a
    case that jumps on one line, then its join points, numbered as the
    jumps name them, a payload leaf the tree does not read written [_]:
    {v
      let a.3 : u32 = decide
        switch s.2
          | Circle (field.9) => jump 0 (field.9)
          | Square (field.10, field.11) => jump 1 (field.10, field.11)
        join 0 (r.4 : u32) =
          ...
        join 1 (w.6 : u32, h.7 : u32) =
          ...
    v}
    A name is its source name and its number; an integer constant carries
    its type ([5:u32]), a character is written as in SML ([#"a"]). *)

val program : Core_ir.program -> string

(** The texts a later IR's printer (Ssa_print) writes the core IR's
    parts in, so a listing spells a constant, an operand or a computation
    one way.  [names datatypes] names the constructors of [datatypes]. *)
type names

val names : Core_ir.datatype_declaration list -> names
val operand : names -> Core_ir.operand -> string

(** A region's limit: the count a stated one gives, or [computed] and the
    operand that holds it. *)
val limit : names -> Core_ir.limit -> string
val constant : names -> Core_ir.constant -> string
val constructor : names -> Core_ir.constructor -> string

(** [fault_name fault] is the fault as SMLMicro spells it, [DivideByZero]
    for spec/isa's [divide_by_zero]. *)
val fault_name : Core_ir.fault -> string

(** [typed_var var] is [var] with its type, as [x.3 : u32]. *)
val typed_var : Core_name.var -> string

(** [computation names computation] is a computation as a binding's line
    writes it after [=]; a match or a decision is its keyword alone. *)
val computation : names -> Core_ir.computation -> string
