(** The typed tree: a program as typing leaves it, the
    input of the reference evaluator and of lowering.

    It keeps the source's structure and span for every node, and resolves
    what the syntax tree left open.  Every expression and pattern carries
    its type.  Every name is resolved: a value name to the binder it
    refers to ([Var], with the binder's identity), a constructor name to
    its constructor.  Every operator has its fixed meaning: [::] is the
    constructor [Constructor.cons], [=] and the other operations are
    [Operation] at the type the node carries, as are the initial names
    [~] and [abs] and the Basis's names of the structure [Primitive];
    [@], [^], [o], [before] and [:=] are a [Var] of the Basis's own
    binder of their function, whatever its name means where the operator
    stands.  An infix
    application [a op b] is the application of the operator to the pair
    [(a, b)], as in SML.  An annotation leaves no node: the type it gave is
    the type of the node it
    annotated.  No type holds an abbreviation (Types).

    Types.  After typing, every type variable in the tree is generic,
    bound by the [generalized] list of the declaration that quantified it.
    Every overload is settled: an [Operation] node's type is the operation at
    one type, and a literal's type is the one integer type it has.  A variable
    no binder could reach any more when its top-level declaration closed, as the
    type of [z] in [(fn _ => 1) (fn z => z)], was fixed to [unit].  A use of a
    polymorphic binder carries the instance of its type at that use; a
    use inside its own recursive group carries the group's own type
    variables, as recursion is monomorphic. *)


(** Decisions.  What typing can decide only once a top-level declaration
    has closed, when every overloaded variable in it is fixed, is a
    parameter of the tree: Infer builds the tree with each primitive as
    its name refers to it ([Primitive.reference]) and each literal as
    written ([Ast.literal]), and the declaration's close (Infer, Decide)
    decides each and gives the tree every later stage reads, the instance
    [exp] below, where an [Operation] is the primitive at its type
    ([Primitive.t]), a literal its value ([literal]) and a field's label
    its position in its record type ([position]).  So no stage after
    typing meets an undecided node, and none re-derives a decision from a
    node's type, converts a literal's spelling or looks a field up by its
    label.

    The three decisions are three type parameters, ['operation],
    ['literal] and ['label], rather than a functor over a module of the
    decided types: the two instances are the only ones, Infer and Decide
    are the only code that names the undecided one, and a parameter keeps
    every constructor at one path ([Typed_tree.Select]) for both. *)

type 'desc node = { desc : 'desc; ty : Types.t; span : Span.t }

(** One field of a record expression or pattern, or a selection's field:
    its label as written ([Ast.label]) until its declaration closes, then
    its position. *)
type ('label, 'value) field = { label : 'label; value : 'value }

(** A bit pattern's field as typing leaves it, once the layout check has
    accepted it: every name resolved to its binder, a size's literal an
    [int] value and a [max] the value of its constant. *)
type bit_size = Value_var.t Bit_size.t
(** A size's names are, in a pattern, binders of earlier fields and
    constants; in a build, variables in scope. *)

type bit_format =
  | Bit_integer of { signed : bool; width : int; endian : Ast.endian }
  | Bit_run of { run : Ast.run; size : bit_size option; max : int option }
      (** [size] is [None] for an unsized last field *)

type bit_term =
  | Bit_bind of { var : Value_var.t; ty : Types.t }
      (** [ty] is the type the field binds: an integer type, [bytes] or
          [bits] *)
  | Bit_skip
  | Bit_literal of { negative : bool; magnitude : Int64.t }
      (** an integer or word literal, which the field must equal *)
  | Bit_pin of Value_var.t
      (** a variable or constant of the type the field binds *)

type bit_field = {
  term : bit_term;
  format : bit_format;
  term_span : Span.t;
  format_span : Span.t;
}

(** A bit pattern: its fields in field order, and the schedule of their
    checks the layout check gave, which every reader of the pattern
    follows. *)
type bit_pattern = {
  fields : bit_field list;
  schedule : Bit_layout_check.schedule;
}

(** A builder's term as typing leaves it, once the layout check has
    accepted the builder. *)
type 'exp build_term =
  | Build_operand of 'exp
      (** a variable or a parenthesized expression, of the type the same
          field binds in a pattern *)
  | Build_literal of { negative : bool; magnitude : Int64.t }
      (** an integer or word literal, which fits its field *)
  | Build_zeros  (** [_], the term of a [pad] field, which writes zeros *)

(** A segment of a build.  A size names variables in scope; its literals
    are [int] values and a [max] the value of its constant. *)
type 'exp build_segment = {
  operand : 'exp build_term;
  field_format : bit_format;
  operand_span : Span.t;
  field_format_span : Span.t;
}

type ('literal, 'label) pat_of = ('literal, 'label) pat_desc_of node

and ('literal, 'label) pat_desc_of =
  | Pat_wildcard
  | Pat_literal of 'literal
  | Pat_bind of Value_var.t
  | Pat_con of { con : Constructor.t; arg : ('literal, 'label) pat_of option }
      (** [x :: xs] is [::] applied to the pair pattern [(x, xs)]. *)
  | Pat_tuple of ('literal, 'label) pat_of list  (** none, or two or more *)
  | Pat_record of ('label, ('literal, 'label) pat_of) field list
      (** in source order: every field of the record type, or, for a
          pattern with [...], some of them, and the others match any
          value; the node's type is a record type, or a tuple type when
          the type's labels are [1] to [n] *)
  | Pat_list of ('literal, 'label) pat_of list
  | Pat_as of { var : Value_var.t; pat : ('literal, 'label) pat_of }
  | Pat_bits of bit_pattern
      (** the node's type is [bytes] or [bits], the subject's *)

type ('operation, 'literal, 'label) exp_of =
  ('operation, 'literal, 'label) exp_desc_of node

and ('operation, 'literal, 'label) exp_desc_of =
  | Literal of 'literal
  | Var of Value_var.t
  | Con of Constructor.t
      (** as a value: a function when the constructor takes an argument *)
  | Operation of 'operation
      (** a primitive as a function value at the node's type: an operator's
          operation is a function of a pair, [int * int -> bool] for [<] at
          [int]; [~] at [u8] is [u8 -> u8]; a named one has its one type, or
          for [boundsFault] or [unreachableFault] an instance of it *)
  | Tuple of ('operation, 'literal, 'label) exp_of list
      (** none, or two or more *)
  | Select of {
      label : 'label;
      record : ('operation, 'literal, 'label) exp_of;
    }
      (** [#lab record], at the type of the field; [record]'s type is a
          record or tuple type with the field.  A selector not applied is
          the [Fn] that selects from its parameter. *)
  | Record of ('label, ('operation, 'literal, 'label) exp_of) field list
      (** every field of the node's type, in source order, which is the
          order of evaluation (SML evaluates fields left to right as
          written); each field's label places its value.  The node's type
          is a record type, or a tuple type when the labels are [1] to
          [n]. *)
  | Sequence of ('operation, 'literal, 'label) exp_of list
      (** two or more; the value is the last's *)
  | List of ('operation, 'literal, 'label) exp_of list
  | Let of {
      decs : ('operation, 'literal, 'label) dec_of list;
      body : ('operation, 'literal, 'label) exp_of;
    }
      (** [decs] may be empty: a type constraint on an application that
          is not a constructor's leaves this form, so that it ends the
          application, and [(f x : t) y] applies the value of [f x].
          No pass may replace such a [let] by its body. *)
  | Apply of {
      func : ('operation, 'literal, 'label) exp_of;
      arg : ('operation, 'literal, 'label) exp_of;
    }
  | Andalso of {
      left : ('operation, 'literal, 'label) exp_of;
      right : ('operation, 'literal, 'label) exp_of;
    }
  | Orelse of {
      left : ('operation, 'literal, 'label) exp_of;
      right : ('operation, 'literal, 'label) exp_of;
    }
  | If of {
      condition : ('operation, 'literal, 'label) exp_of;
      consequent : ('operation, 'literal, 'label) exp_of;
      alternative : ('operation, 'literal, 'label) exp_of;
    }
  | While of {
      condition : ('operation, 'literal, 'label) exp_of;
      body : ('operation, 'literal, 'label) exp_of;
    }
  | Case of {
      subject : ('operation, 'literal, 'label) exp_of;
      rules : ('operation, 'literal, 'label) rule_of list;
      written : written_case;
    }
  | Fn of ('operation, 'literal, 'label) rule_of list
  | Region_block of {
      region : Value_var.t;  (** of type [Types.region] *)
      limit : ('operation, 'literal, 'label) exp_of;
          (** of an integer type, evaluated each time the block is
              entered, before the region opens, where [region] is not in
              scope *)
      body : ('operation, 'literal, 'label) exp_of;
    }  (** [region r limit n in body end] *)
  | At of {
      exp : ('operation, 'literal, 'label) exp_of;
          (** a constructor applied, [ref] applied, or a [fn] *)
      region : Value_var.t;
    }
      (** [e at r]: the object [exp] builds, placed in [region]; its type
          is [exp]'s *)
  | Build of {
      destination :
        ('operation, 'literal, 'label) exp_of Build_form.destination;
          (** with the region or writer, which is evaluated first *)
      segments : ('operation, 'literal, 'label) exp_of build_segment list;
          (** in source order, each term before its size *)
    }
      (** a build function applied to its builder: the node's type is
          [bytes] in a region or on the heap, [bits] in a region, and
          [(unit, buildError) result] into a writer *)
  | Parse of {
      subject : ('operation, 'literal, 'label) exp_of;
          (** of type [bytes] or [bits] *)
      layout : ('literal, 'label) pat_of;
          (** a [Pat_bits] of [subject]'s type *)
      used : Value_var.t option;  (** of type [int]; [None] for [_] *)
      on_done : ('operation, 'literal, 'label) exp_of;
          (** where [used] and the binders of [layout] are in scope *)
      need : Value_var.t option;  (** of type [int] *)
      on_need : ('operation, 'literal, 'label) exp_of;
      reason : Value_var.t option;  (** of type [Types.parse_failure] *)
      offset : Value_var.t option;  (** of type [int] *)
      on_bad : ('operation, 'literal, 'label) exp_of;
    }
      (** [parse subject with <<layout>> of Done used => on_done | Need need
          => on_need | Bad (reason, offset) => on_bad]: the node's type is
          the bodies' one type *)

(** What the source wrote for a [Case]: Match_check names it in its
    diagnostics, and no other stage reads it. *)
and written_case =
  | Case_expression  (** a [case] *)
  | Val_star_declaration
      (** [val* p = e] in a [let], which typing gives as the [case] it means:
          [e] the subject, then the rules [Ok p => rest] and [Err x => Err x],
          where [rest] is what the [val*] scopes over, [x] a binder no source
          names, and [Ok] and [Err] the constructors of the initial [result]
          *)

and ('operation, 'literal, 'label) rule_of = {
  pat : ('literal, 'label) pat_of;
  guard : ('operation, 'literal, 'label) exp_of option;
      (** a [bool], which sees the variables of [pat]: the rule matches
          where [pat] does and the guard is then true *)
  body : ('operation, 'literal, 'label) exp_of;
}

and ('operation, 'literal, 'label) dec_of =
  ('operation, 'literal, 'label) dec_desc_of Ast.node

and ('operation, 'literal, 'label) dec_desc_of =
  | Val of ('operation, 'literal, 'label) val_binding_of list
  | Fun of {
      functions : ('operation, 'literal, 'label) function_binding_of list;
      generalized : Types.variable list;
          (** quantified in the type of every function of the group *)
    }
      (** A recursive group: [fun ... and ...], and [val rec], whose
          [fn] rules are the clauses of one parameter each. *)
  | Datatype of datatype_declaration list
      (** the datatypes of one [datatype] declaration, mutually recursive *)
  | Local of {
      hidden : ('operation, 'literal, 'label) dec_of list;
      visible : ('operation, 'literal, 'label) dec_of list;
    }

and datatype_declaration = {
  datatype : Types.datatype;
  constructors : (Constructor.t * Types.scheme) list;
      (** every constructor, in declaration order (Constructor.index) *)
}

and ('operation, 'literal, 'label) val_binding_of = {
  pattern : ('literal, 'label) pat_of;
  definition : ('operation, 'literal, 'label) exp_of;
  generalized : Types.variable list;
      (** quantified in the type of every variable of the pattern; none
          when the value restriction applies *)
}

and ('operation, 'literal, 'label) function_binding_of = {
  var : Value_var.t;
  function_ty : Types.t;
  clauses : ('operation, 'literal, 'label) clause_of Ast.node list;
  annotations : Annotation.t Ast.node list;
      (** the effect annotations written before the [fun] that declares
          it, each at its place, which every function of the group
          carries; none for a function a [val rec] declares or one
          Write_back makes from a [val] *)
}

and ('operation, 'literal, 'label) clause_of = {
  params : ('literal, 'label) pat_of list;
  clause_guard : ('operation, 'literal, 'label) exp_of option;
      (** a guard, as a rule's [guard] is *)
  clause_body : ('operation, 'literal, 'label) exp_of;
}

(** {1 The decided tree} every stage after typing reads. *)

(** A literal's value at the node's type. *)
type literal =
  | Integer_value of { at : Types.integer; value : Exact.t }
      (** an integer or word literal, within the range of [at] *)
  | Float_value of Float_pattern.t
      (** a float literal rounded once into its format *)
  | Char_value of Source_text.character
  | String_value of Source_text.t

(** A field's position: the index, from 0, of its label among the labels
    of its record type in Types' label order, which for a tuple type is
    the component's index.  Values and the leaves of a record lie in this
    order, so a field is found by its position, never by its label. *)
type position = int

type pat =(literal, position) pat_of

type pat_desc = (literal, position) pat_desc_of

type exp = (Primitive.t, literal, position) exp_of

type exp_desc = (Primitive.t, literal, position) exp_desc_of

type rule = (Primitive.t, literal, position) rule_of

type dec = (Primitive.t, literal, position) dec_of

type dec_desc = (Primitive.t, literal, position) dec_desc_of

type val_binding = (Primitive.t, literal, position) val_binding_of

type function_binding = (Primitive.t, literal, position) function_binding_of

type clause = (Primitive.t, literal, position) clause_of

(** Every top-level declaration of the closed program, in the order build-time
    evaluation runs them: the Basis's, then the program's, each in source
    order.  A structure leaves no node: typing resolved every name it declares
    to its binder, constructor or type, so its body's declarations stand where
    it stood, and a structure that names another, [structure L = List], adds
    none.  A [local] is one top-level declaration, its hidden part run before
    its visible part; among the declarations of a program or a structure its
    parts may hold the bodies of structures it declares, with their own
    [local]s and [open]s. *)
type program = dec list
