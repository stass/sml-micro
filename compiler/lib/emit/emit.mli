(** Emission (design 8, "SSA and slots", "Emission"; design 9): the code of
    each function of a checked slot assignment, in the form the writer of
    the code section and the function table takes (Code_sections).

    It decides nothing about slots: every placement's moves become [MOV]s
    and constant loads ([LI], and the load of the high half for a word of
    2^16 or more), every step of the one selection (Select) an
    instruction, a constructor case's edge a [MOV] for each payload word
    its target's parameters read, and every terminator a branch, [CALL],
    [TAILCALL] or [RET], each made and encoded by the generated encoder
    (Instruction).  A function's ID is its place in the program. *)

(** Why a function of the source program cannot be emitted. *)
type reason =
  | Fault_not_compiled
      (** a language fault (a terminator [Fault]): spec/isa has no
          instruction yet that ends a process with a named language fault
          (design 9, "A named language fault") *)
  | Branch_out_of_reach
      (** a branch would reach farther than its trailing unit's delta
          holds, and section 9 has no longer form *)
  | Code_too_large  (** the function's code is longer than a code section *)
  | Too_many_functions
      (** the program has more functions than a function table holds:
          the first past the bound is refused *)

(** [span] is the fault's block for [Fault_not_compiled], else the
    function's declaration. *)
type refusal = { func : Core_name.func; span : Span.t; reason : reason }

(** [program layout checked] is the code and the last slot of every
    function of [checked], in its order, or the first function, in that
    order, that cannot be emitted.  A selection that slot assignment
    refused (Select.Not_compiled) or an instruction it never builds stops
    as an internal error. *)
val program :
  Layout.t -> Slots_check.t -> (Code_sections.func list, refusal) result

(** [describe refusal] is the diagnostic, naming the function and the
    place. *)
val describe : refusal -> string
