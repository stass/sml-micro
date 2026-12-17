(** The typed tree: a program as typing leaves it (design 8, step 2), the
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
    bound by the [generalized] list of the declaration that quantified it
    (design 8, step 2).  Every overload is settled: an [Operation] node's
    type is the operation at one type, and a literal's type is the one
    integer type it has.  A variable no binder could reach any more when
    its top-level declaration closed, as the type of [z] in
    [(fn _ => 1) (fn z => z)], was fixed to [unit].  A use of a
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
    ([Primitive.t]) and a literal its value ([literal]).  So no stage
    after typing meets an undecided node, and none re-derives a decision
    from a node's type or converts a literal's spelling. *)

type 'desc node = { desc : 'desc; ty : Types.t; span : Span.t }

type 'literal pat_of = 'literal pat_desc_of node

and 'literal pat_desc_of =
  | Pat_wildcard
  | Pat_literal of 'literal
  | Pat_bind of Value_var.t
  | Pat_con of { con : Constructor.t; arg : 'literal pat_of option }
      (** [x :: xs] is [::] applied to the pair pattern [(x, xs)]. *)
  | Pat_tuple of 'literal pat_of list  (** none, or two or more *)
  | Pat_record of 'literal pat_of Ast.field list
      (** in source order: every field of the record type, or, for a
          pattern with [...], some of them, and the others match any
          value; the node's type is a record type, or a tuple type when
          the type's labels are [1] to [n] *)
  | Pat_list of 'literal pat_of list
  | Pat_as of { var : Value_var.t; pat : 'literal pat_of }

type ('operation, 'literal) exp_of = ('operation, 'literal) exp_desc_of node

and ('operation, 'literal) exp_desc_of =
  | Literal of 'literal
  | Var of Value_var.t
  | Con of Constructor.t
      (** as a value: a function when the constructor takes an argument *)
  | Operation of 'operation
      (** a primitive (design 8, "Primitives") as a function value at the
          node's type: an operator's operation is a function of a pair,
          [int * int -> bool] for [<] at [int]; [~] at [u8] is
          [u8 -> u8]; a named one has its one type, or for
          [boundsFault] an instance of it *)
  | Tuple of ('operation, 'literal) exp_of list
      (** none, or two or more *)
  | Select of { label : Ast.label; record : ('operation, 'literal) exp_of }
      (** [#lab record], at the type of the field; [record]'s type is a
          record or tuple type with the field.  A selector not applied is
          the [Fn] that selects from its parameter. *)
  | Record of ('operation, 'literal) exp_of Ast.field list
      (** in source order, the order of evaluation; the node's type is a
          tuple type where the labels are [1] to [n] *)
  | Sequence of ('operation, 'literal) exp_of list
      (** two or more; the value is the last's *)
  | List of ('operation, 'literal) exp_of list
  | Let of {
      decs : ('operation, 'literal) dec_of list;
      body : ('operation, 'literal) exp_of;
    }
  | Apply of {
      func : ('operation, 'literal) exp_of;
      arg : ('operation, 'literal) exp_of;
    }
  | Andalso of {
      left : ('operation, 'literal) exp_of;
      right : ('operation, 'literal) exp_of;
    }
  | Orelse of {
      left : ('operation, 'literal) exp_of;
      right : ('operation, 'literal) exp_of;
    }
  | If of {
      condition : ('operation, 'literal) exp_of;
      consequent : ('operation, 'literal) exp_of;
      alternative : ('operation, 'literal) exp_of;
    }
  | While of {
      condition : ('operation, 'literal) exp_of;
      body : ('operation, 'literal) exp_of;
    }
  | Case of {
      subject : ('operation, 'literal) exp_of;
      rules : ('operation, 'literal) rule_of list;
    }
  | Fn of ('operation, 'literal) rule_of list

and ('operation, 'literal) rule_of = {
  pat : 'literal pat_of;
  body : ('operation, 'literal) exp_of;
}

and ('operation, 'literal) dec_of = ('operation, 'literal) dec_desc_of Ast.node

and ('operation, 'literal) dec_desc_of =
  | Val of ('operation, 'literal) val_binding_of list
  | Fun of {
      functions : ('operation, 'literal) function_binding_of list;
      generalized : Types.variable list;
          (** quantified in the type of every function of the group *)
    }
      (** A recursive group: [fun ... and ...], and [val rec], whose
          [fn] rules are the clauses of one parameter each. *)
  | Datatype of datatype_declaration list
      (** the datatypes of one [datatype] declaration, mutually recursive *)
  | Local of {
      hidden : ('operation, 'literal) dec_of list;
      visible : ('operation, 'literal) dec_of list;
    }

and datatype_declaration = {
  datatype : Types.datatype;
  constructors : (Constructor.t * Types.scheme) list;
      (** every constructor, in declaration order (Constructor.index) *)
}

and ('operation, 'literal) val_binding_of = {
  pattern : 'literal pat_of;
  definition : ('operation, 'literal) exp_of;
  generalized : Types.variable list;
      (** quantified in the type of every variable of the pattern; none
          when the value restriction applies *)
}

and ('operation, 'literal) function_binding_of = {
  var : Value_var.t;
  function_ty : Types.t;
  clauses : ('operation, 'literal) clause_of Ast.node list;
}

and ('operation, 'literal) clause_of = {
  params : 'literal pat_of list;
  clause_body : ('operation, 'literal) exp_of;
}

(** {1 The decided tree} every stage after typing reads. *)

(** A literal's value at the node's type. *)
type literal =
  | Integer_value of { at : Types.integer; value : Exact.t }
      (** an integer or word literal, within the range of [at] *)
  | Float_value of Float_pattern.t
      (** a float literal rounded once into its format (design 4) *)
  | Char_value of Source_text.character
  | String_value of Source_text.t

type pat = literal pat_of

type pat_desc = literal pat_desc_of

type exp = (Primitive.t, literal) exp_of

type exp_desc = (Primitive.t, literal) exp_desc_of

type rule = (Primitive.t, literal) rule_of

type dec = (Primitive.t, literal) dec_of

type dec_desc = (Primitive.t, literal) dec_desc_of

type val_binding = (Primitive.t, literal) val_binding_of

type function_binding = (Primitive.t, literal) function_binding_of

type clause = (Primitive.t, literal) clause_of

(** Every top-level declaration (design 4) of the closed program, in the
    order build-time evaluation runs them (design 8, "Order"): the
    Basis's, then the program's, each in source order.  A structure
    leaves no node: typing resolved every name it declares to its binder,
    constructor or type, so its body's declarations stand where it stood,
    and a structure that names another, [structure L = List], adds none.
    A [local] is one top-level declaration, its hidden part run before its
    visible part; among the declarations of a program or a structure its
    parts may hold the bodies of structures it declares, with their own
    [local]s and [open]s. *)
type program = dec list
