(** The types of Lexer's answers, declared once for lexer.mli and
    lexer.mll. *)

(** A construct of Standard ML that SMLMicro leaves out (design 4,
    "Differences from Standard ML '97"); its diagnostic names what to
    write instead. *)
type refused =
  | Exception_declaration  (** [exception] *)
  | Raise  (** [raise] *)
  | Handle  (** [handle] *)
  | Abstype  (** [abstype] *)
  | Fixity_declarations  (** [infix], [infixr], [nonfix] *)
  | Functors  (** [functor], [sharing] *)
  | Equality_types  (** [eqtype], and type variables such as [''a] *)
  | Vector_literals  (** [#[e1, ..., en]] *)

(** A construct of SMLMicro that this compiler does not read. *)
type unsupported =
  | Signatures  (** [signature], [sig], [include], [where], [:>] *)
  | Bit_syntax  (** [<<] and [>>] *)

type problem =
  | Unexpected_character  (** a byte that starts no token here *)
  | Unterminated_comment
  | Unterminated_string  (** no closing quote on the line *)
  | Invalid_escape  (** a backslash sequence SML does not define *)
  | Text_not_utf_8  (** the escapes of a literal spell invalid UTF-8 *)
  | Control_in_literal  (** a raw control character in a literal *)
  | Not_one_character  (** a character literal holds not exactly one *)
  | Multibyte_character
      (** a character literal holds one character outside ASCII, written
          as itself or as escapes, which UTF-8 spells in more than one
          byte *)
  | Annotation_name of Annotation.t
      (** the reserved word of an annotation used as an identifier *)
  | Integer_too_large  (** a magnitude above [2^64 - 1] *)
  | Qualified_operator of Infix.t
      (** a qualified identifier whose last part is an infix identifier,
          such as [Int.+]: refused in 0.1 (design 4, "What each operator
          means") *)
  | Refused of refused
  | Unsupported of unsupported

type outcome = Token of Parser.token | Problem of problem

