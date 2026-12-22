(** The syntax tree of SMLMicro source, as Parse builds it.

    It is the SML core of SMLMicro without exceptions: types, patterns,
    expressions and declarations.  Every construct that stands for a piece
    of source is a [node] with its span.  The tree keeps the source's
    structure and resolves nothing: a name is not yet a variable or a
    constructor, and a label is not yet checked against a type.  It drops
    only what does not change meaning: parentheses, comments, the spelling
    of a literal, and record-field punning ([{x}] is [{x = x}]).

    Shapes the grammar never builds: a tuple of one element, a sequence of
    fewer than two expressions, a function with no clause, a clause with no
    parameter, a name that spells an infix identifier ([long_name]). *)

type 'desc node = { desc : 'desc; span : Span.t }

(** A possibly qualified identifier: [List.map] is qualifiers [["List"]]
    and name ["map"].  No name spells an infix identifier: an infix
    identifier always denotes its fixed operator, so [op +] is
    the node [Operator], and the lexer refuses a qualified name that ends
    in one ([Int.+]).  Typing therefore can neither look an operator up
    nor bind one. *)
type long_name = { qualifiers : string list; name : string }

(** A record label: an alphanumeric identifier, or a positive decimal
    number without leading zeros ([#2]). *)
type label = string

type literal =
  | Int of { negative : bool; magnitude : Int64.t }
      (** [~0x1F] is negative with magnitude 31.  The magnitude is unsigned:
          the lexer accepts at most [2^64 - 1], the largest value of any
          integer type; typing checks the range of the literal's type. *)
  | Word of Int64.t  (** [0w5], [0wx1F]; unsigned, as [Int]. *)
  | Real of string
      (** The literal as written, such as ["6.02E~23"]: SMLMicro rounds it
          once into the format its type selects, which typing knows. *)
  | Char of Source_text.character
      (** [#"a"]: one 8-bit character, ordinal 0 to 255; the lexer accepts only
          a literal that is one byte. *)
  | String of Source_text.t  (** The text after escapes: valid UTF-8. *)

(** One field of a record type, pattern or expression, in source order. *)
type 'value field = { label : label; value : 'value }

type ty = ty_desc node

and ty_desc =
  | Ty_var of string  (** ['a] is ["a"] *)
  | Ty_con of { args : ty list; con : long_name }
      (** [(int, bool) t]; the reserved word [region] is the name
          ["region"], which only the initial environment binds *)
  | Ty_tuple of ty list  (** two or more *)
  | Ty_record of ty field list
  | Ty_arrow of { domain : ty; range : ty }
  | Ty_local of ty  (** [local ty]: a [local] mark on [ty] *)

(** Bit syntax: a binary is a list of segments [term:format] between [<<]
    and [>>], and the same segments make a bit pattern and a builder.  The
    grammar reads every term in both forms and every size the formats
    allow; which pairings and names a form accepts is the layout check's
    (Bit_layout_check). *)

type size_operator = Size_add | Size_sub | Size_mul | Size_div | Size_mod

(** A size: names, integer literals, parentheses and the checked
    operators [+], [-], [*], [div] and [mod], with no call. *)
type size = size_desc node

and size_desc =
  | Size_literal of { negative : bool; magnitude : Int64.t }
  | Size_name of string
  | Size_operation of { operator : size_operator; left : size; right : size }

type endian = Big_endian | Little_endian

(** The formats that take a size: [bytes], [bits] and [pad]. *)
type run = Bytes_run | Bits_run | Pad_run

type format =
  | Integer_format of { signed : bool; width : int; endian : endian }
      (** [u16le] is unsigned, 16 bits wide, little endian.  The width is
          as written, which the layout check bounds. *)
  | Run_format of { run : run; size : size option; max : size option }
      (** [bytes(n max 512)]; [bytes] and [bits] with no size are unsized,
          and [pad] always has one.  A [max] stands only beside a size. *)

(** A literal written as a term.  The grammar reads every literal but a
    string as one; the layout check decides which a field takes. *)
type term_literal =
  | Integer_term of { negative : bool; magnitude : Int64.t }
      (** [5], [~3], [0x1F] *)
  | Word_term of Int64.t  (** [0wx7E] *)
  | Real_term of string  (** [1.5], as written *)
  | Char_term of Source_text.character  (** [#"a"] *)

type 'expression term =
  | Term_name of string  (** a binder in a pattern, a variable in a builder *)
  | Term_skip  (** [_] *)
  | Term_literal of term_literal
  | Term_pin of string  (** [^name] *)
  | Term_expression of 'expression  (** [(e)] *)
  | Term_string  (** a byte-string literal, which is no term *)

(** A pattern holds no expression, so in a bit pattern a parenthesized
    term keeps only its place, for the layout check to refuse it. *)
type 'expression segment = {
  term : 'expression term node;
  format : format node;
}

type pat = pat_desc node

and pat_desc =
  | Pat_wildcard
  | Pat_literal of literal
  | Pat_name of long_name  (** a variable or a constant constructor *)
  | Pat_con of { con : long_name; arg : pat }  (** [SOME x] *)
  | Pat_op_con of { operator : Infix.t; arg : pat }
      (** [op :: (h, t)]: an operator written with [op], applied as a
          constructor.  [::] is the only operator that is one; typing
          refuses any other, as it refuses [f x] for a [f] that is no
          constructor. *)
  | Pat_cons of { head : pat; tail : pat }  (** [x :: xs] *)
  | Pat_tuple of pat list  (** [()] is the empty tuple *)
  | Pat_list of pat list
  | Pat_record of { fields : pat field list; flexible : bool }
      (** [flexible]: the pattern ends with [...] *)
  | Pat_constraint of { pat : pat; ty : ty }
  | Pat_as of { alias : string; pat : pat }
      (** [x as p]; [x : t as p] is this under a [Pat_constraint]. *)
  | Pat_bits of unit segment list  (** [<<x:u8, rest:bytes>>] *)

type type_binding = {
  type_params : string list;
  type_name : string;
  abbreviation : ty;
}

type constructor_binding = { constructor_name : string; argument : ty option }

type datatype_binding = {
  datatype_params : string list;
  datatype_name : string;
  constructors : constructor_binding node list;
}

type exp = exp_desc node

and exp_desc =
  | Literal of literal
  | Name of long_name
  | Operator of Infix.t
      (** [op +]: the operator as a value, with the meaning SMLMicro fixes
          for it (Infix.meaning) *)
  | Selector of label  (** [#lab] *)
  | Tuple of exp list  (** [()] is the empty tuple *)
  | Sequence of exp list  (** [(e1; e2)], two or more *)
  | List of exp list
  | Record of exp field list
  | Let of { decs : dec list; body : exp }
      (** A body [e1; e2] is a [Sequence]. *)
  | Val_star of { pattern : pat; definition : exp; rest : exp }
      (** [val* pattern = definition] among the declarations of a [let], with
          [rest] what it scopes over: the declarations after it and the
          [let]'s body, as a [Let], or the body alone when no declaration
          follows.  So [let D1 val* p = e D2 in b end] is [Let D1] around
          [Val_star p e (Let D2 b)]; the grammar has no other place for one,
          so no [Val_star] stands outside a [let]. *)
  | Apply of { func : exp; arg : exp }
  | Infix of { operator : Infix.t; left : exp; right : exp }
  | Constraint of { exp : exp; ty : ty }
  | Andalso of { left : exp; right : exp }
  | Orelse of { left : exp; right : exp }
  | If of { condition : exp; consequent : exp; alternative : exp }
  | While of { condition : exp; body : exp }
  | Case of { subject : exp; rules : rule list }
  | Fn of rule list
  | Region of { region : string; limit : exp; body : exp }
      (** [region r limit n in body end]: [r] names the region in [body].
          The grammar reads any expression as [n], so that typing refuses
          all but an integer literal and a value's name with one
          diagnostic, which proposes a top-level [val]. *)
  | At of { exp : exp; region : string }
      (** [e at r]: the object [e] builds is placed in the region [r];
          [at] binds as [:] does, so [x :: xs at r] places the cell *)
  | Bits of exp segment list  (** a builder, [<<(n + 1):u8, p:bytes>>] *)
  | Parse of {
      subject : exp;
      layout : unit segment list node;
      used : arm_binder;
      on_done : exp;
      need : arm_binder;
      on_need : exp;
      reason : arm_binder;
      offset : arm_binder;
      on_bad : exp;
    }
      (** [parse subject with <<layout>> of Done used => on_done
          | Need need => on_need | Bad (reason, offset) => on_bad]: the
          three arms, each written exactly once and in any order, the tree
          holding each in its own fields.  The binders of
          [layout] are in scope in [on_done] only. *)

(** A binder of an arm of [parse]: [Some name], or [None] for [_]. *)
and arm_binder = string option node

and rule = {
  pat : pat;
  guard : exp option;
      (** [p if e => body]: [e], which sees the variables of [p], is
          evaluated once [p] has matched, and the rule matches only where
          it is true *)
  body : exp;
}

and dec = dec_desc node

and dec_desc =
  | Val of {
      tyvars : string list;
      recursive : bool;  (** [val rec] *)
      bindings : val_binding list;
    }
  | Fun of {
      annotations : Annotation.t node list;
          (** As written before [fun], in order; each marks every function
              of the declaration. *)
      tyvars : string list;
      functions : clause node list list;
    }
      (** Each function is its clauses, one or more.  SML requires every
          clause of a function to name it and to take as many parameters
          as the others; the parser keeps each clause's own name and
          parameters, and typing checks them. *)
  | Type of type_binding node list
  | Datatype of {
      datatypes : datatype_binding node list;
      withtypes : type_binding node list;
    }
  | Datatype_replication of datatype_replication
  | Local of { hidden : dec list; visible : dec list }
  | Structure of structure_binding node list
      (** [structure A = ... and B = ...]: each body sees the environment
          before the declaration *)
  | Open of structure_path node list  (** [open A B.C], one or more *)
  | Signature of signature_binding node list
      (** [signature S = ... and T = ...]: the grammar reads one only at
          the top level of a program *)

(** A structure name, possibly qualified: [A.B] is [["A"; "B"]], never
    empty. *)
and structure_path = string list

and structure_binding = {
  structure_name : string;
  ascription : (ascription * signature_expression node) option;
      (** [structure S : SIG = ...] or [structure S :> SIG = ...] *)
  structure_body : structure_expression;
}

(** How a signature is ascribed: [:] keeps the structure's own definition
    of each type the signature leaves abstract, [:>] makes it a new
    type. *)
and ascription = Transparent | Opaque

and structure_expression =
  | Struct of dec list  (** [struct ... end] *)
  | Alias of structure_path
      (** [structure L = List]: another name for a structure *)

and signature_binding = {
  signature_name : string;
  signature_body : signature_expression node;
}

and signature_expression =
  | Sig of specification node list  (** [sig ... end] *)
  | Signature_name of string  (** a signature declared before *)

and specification =
  | Val_spec of { value_name : string; value_ty : ty }
      (** [val x : t]; [val x : t and y : u] is two *)
  | Type_spec of type_specification node list
      (** [type t and 'a u = ty]: one group, as a [type] declaration;
          [eqtype t and 'a u]: one group of abstract types that admit [=] *)
  | Datatype_spec of datatype_binding node list
      (** [datatype t = A | B of ty and u = ...]: one group, whose
          datatypes may name each other *)
  | Datatype_replication_spec of datatype_replication
  | Structure_spec of {
      spec_structure : string;
      spec_signature : signature_expression node;
    }
      (** [structure A : SIG]; [structure A : S and B : T] is two *)
  | Include_spec of signature_expression node
      (** [include SIG]; [include S T] is two *)

(** [datatype t = datatype A.u]: [replica] is a further name of the
    datatype [original] names, with its constructors. *)
and datatype_replication = { replica : string; original : long_name node }

and type_specification = {
  spec_params : string list;
  spec_name : string;
  spec_definition : specified_type;
}

and specified_type =
  | Manifest of ty  (** [type t = ty] *)
  | Abstract of { admits_equality : bool }
      (** [type t]; [eqtype t] when [admits_equality] *)

and val_binding = { pattern : pat; definition : exp }

and clause = {
  fun_name : string;
  params : pat list;  (** atomic patterns, one or more *)
  result_ty : ty option;
  clause_guard : exp option;
      (** [fun f p if e = body]: a guard, as a rule's [guard] is *)
  clause_body : exp;
}

(** The declarations of one source text, in order. *)
type program = dec list
