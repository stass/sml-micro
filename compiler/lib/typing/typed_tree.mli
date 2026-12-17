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
    [@], [^], [o], [before] and [:=] are a [Var] of the Basis's own binder of their function,
    whatever its name means where the operator stands.  An infix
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

type 'desc node = { desc : 'desc; ty : Types.t; span : Span.t }

type pat = pat_desc node

and pat_desc =
  | Pat_wildcard
  | Pat_literal of Ast.literal
  | Pat_bind of Value_var.t
  | Pat_con of { con : Constructor.t; arg : pat option }
      (** [x :: xs] is [::] applied to the pair pattern [(x, xs)]. *)
  | Pat_tuple of pat list  (** none, or two or more *)
  | Pat_record of pat Ast.field list
      (** in source order: every field of the record type, or, for a
          pattern with [...], some of them, and the others match any
          value; the node's type is a record type, or a tuple type when
          the type's labels are [1] to [n] *)
  | Pat_list of pat list
  | Pat_as of { var : Value_var.t; pat : pat }

type exp = exp_desc node

and exp_desc =
  | Literal of Ast.literal
  | Var of Value_var.t
  | Con of Constructor.t
      (** as a value: a function when the constructor takes an argument *)
  | Operation of Primitive.t
      (** a primitive (design 8, "Primitives") as a function value at the
          node's type: an operator's operation is a function of a pair,
          [int * int -> bool] for [<] at [int]; [~] at [u8] is
          [u8 -> u8]; a named one has its one type, or for
          [boundsFault] an instance of it *)
  | Tuple of exp list  (** none, or two or more *)
  | Select of { label : Ast.label; record : exp }
      (** [#lab record], at the type of the field; [record]'s type is a
          record or tuple type with the field.  A selector not applied is
          the [Fn] that selects from its parameter. *)
  | Record of exp Ast.field list
      (** in source order, the order of evaluation; the node's type is a
          tuple type where the labels are [1] to [n] *)
  | Sequence of exp list  (** two or more; the value is the last's *)
  | List of exp list
  | Let of { decs : dec list; body : exp }
  | Apply of { func : exp; arg : exp }
  | Andalso of { left : exp; right : exp }
  | Orelse of { left : exp; right : exp }
  | If of { condition : exp; consequent : exp; alternative : exp }
  | While of { condition : exp; body : exp }
  | Case of { subject : exp; rules : rule list }
  | Fn of rule list

and rule = { pat : pat; body : exp }

and dec = dec_desc Ast.node

and dec_desc =
  | Val of val_binding list
  | Fun of {
      annotations : Annotation.t Ast.node list;
      functions : function_binding list;
      generalized : Types.variable list;
          (** quantified in the type of every function of the group *)
    }
      (** A recursive group: [fun ... and ...], and [val rec], whose
          [fn] rules are the clauses of one parameter each. *)
  | Datatype of datatype_declaration list
      (** the datatypes of one [datatype] declaration, mutually recursive *)
  | Abbreviation
      (** a [type] declaration: elaboration expanded each use of its
          names, so nothing after typing reads it *)
  | Local of { hidden : dec list; visible : dec list }
  | Open
      (** [open A]: typing resolved each name it brought into scope, so
          nothing after typing reads it *)

and datatype_declaration = {
  datatype : Types.datatype;
  constructors : (Constructor.t * Types.scheme) list;
      (** every constructor, in declaration order (Constructor.index) *)
}

and val_binding = {
  pattern : pat;
  definition : exp;
  generalized : Types.variable list;
      (** quantified in the type of every variable of the pattern; none
          when the value restriction applies *)
}

and function_binding = {
  var : Value_var.t;
  function_ty : Types.t;
  clauses : clause Ast.node list;
}

and clause = { params : pat list; clause_body : exp }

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
