(** The types of Match_check's answers, declared once for match_check.mli
    and match_check.ml. *)

(** What a non-exhaustive match is, which its diagnostic names. *)
type construct =
  | Rules  (** the rules of a [case] or [fn] *)
  | Clauses  (** the clauses of one function of a [fun] or [val rec] *)
  | Val_pattern  (** the pattern of a [val] binding *)
  | Val_star_pattern
      (** the rules of the [case] a [val*] means
          (Typed_tree.Val_star_declaration): its [Err] rule matches every
          [Err], so only its pattern can leave a value unmatched *)

(** The bounds on the check: how deep its search goes, the steps of all
    the checks of one program together, and the refusals it reports. *)
type bound = Too_deep | Too_much_work | Too_many_refusals

type problem =
  | Not_exhaustive of { construct : construct; example : string; tested : bool }
      (** [example] is a value nothing in the match matches, written as a
          pattern in SML syntax (for [Clauses], the parameters as a clause
          head writes them): printable ASCII, made of declared names
          cut short (Types.printed_name), escaped literals (Source_text),
          [_] and punctuation, itself cut short with [...].  A bit string
          in it is written by its length, as [<<_:bytes(2)>>]: one of that
          length on which every test of a bit pattern fails (Bit_test),
          the content of a literal or a pin, or a size read from the
          subject.  [tested]: some pattern admits the length of such a
          bit string, and fails on it only by a test, so a last rule or
          clause that makes no test is what covers it. *)
  | Redundant_rule
      (** a rule of a [case] or [fn] that matches no value the rules
          before it do not *)
  | Redundant_clause
      (** a clause of a function that matches no arguments the clauses
          before it do not *)
  | Beyond_bound of bound

type error = { span : Span.t; problem : problem }
