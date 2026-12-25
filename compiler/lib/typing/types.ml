(* Types: the representation of types and the operations of inference on
   them.

   Model.  A variable is a mutable cell: unbound (with the let-nesting
   level at which it was made), linked to the type that solves it, or
   generic (quantified by a scheme).  [resolve] follows links, and every
   reader goes through it, so a solved variable is indistinguishable from
   its solution.  Generalization is by levels: [with_inner_level] makes the
   variables of a binding's definition one level deeper than the binding;
   unifying a variable with a type moves every variable of that type up to
   the variable's level (it now escapes as far as the variable does); so
   when the definition is done, the variables still deeper than the
   current level are exactly those nothing outside the binding mentions,
   and [close] may quantify them.  A binding the value restriction keeps
   monomorphic moves its deeper variables to the current level instead,
   so a later generalization at this level does not quantify them.

   Bounds.  Every walk of a type goes through [visit], which counts its
   depth against [max_depth] (the walks recurse on the native stack) and
   one step of the inference's budget against [max_steps] (a type can be
   exponentially larger than the program that spells it, as when each of
   n declarations pairs the previous value with itself).  A walk past
   either raises [Stopped], which each public operation turns into its
   answer; so does a failed unification.

   Datatypes and records.  A datatype is identified by the stamp its
   declaration drew, so two declarations of one name make two types and a
   recursive datatype refers to itself by stamp, never by expansion.  A
   record type keeps its fields in label order, so two record types are
   equal exactly when their field lists unify pairwise; labels [1] to [n]
   make a tuple type instead ([record]), so a type has one form.

   Overloads.  An overloaded variable carries its uses, at most one per
   demand (what the use asks of the type: [demand]), so a variable many
   operators share stays small.  Each demand admits some families of
   types ([admitted]); binding the variable to a type checks that every
   use admits the type's family ([bind_to_type]), and joining two
   overloaded variables checks that some family admits the uses of both
   ([join_uses]).  [generalize] does not quantify an overloaded
   variable but moves it to the current level, as it escapes.  Every
   variable [fresh] or [overloaded] makes is logged in [cx.made] until
   the top-level declaration closes, where [settle_pending] solves the
   overloaded ones still open and [close_declaration] fixes the rest to
   [unit].

   Selections.  A field selector or a record pattern with [...] gives its
   record type a pending record variable ([pending_record]), known to have
   the fields named so far.  Binding it to a record or tuple type requires
   each field there and unifies the field types ([require]); two pending
   variables become one with the fields of both ([bind_pending]).  The
   variables in its fields are part of the occurs check and the level
   adjustment, and [generalize] quantifies neither it nor them
   ([hold_pending]).  [settle_pending] refuses one still pending when the
   top-level declaration closes.

   Marks.  A function type carries [marks] for its parameter and for its
   result, beside their types and never inside them, so a value's own
   type has none and only a function type can differ from another by its
   marks.  The marks of a position are one mark for all of it, one per
   component of a tuple or record position, or an undetermined mark
   variable; a mark over an aggregate stands for each of its components,
   so two marks are compared component by component ([unify_marks]) and
   [local (bytes * bytes)] equals [local bytes * local bytes].  Unifying
   two function types unifies their types and notes their marks as an
   equation at the type of their position ([unify_marks]).
   [close_declaration] solves the declaration's equations once every type
   is known ([solve_marks]), so a mark variable shared by the uses of a
   polymorphic function at different types is judged by all of them,
   whatever their order; it reports the first clash whose position can
   hold a reference ([borrows]) and makes every mark nothing determined
   unmarked, so a mark is generalized never and determined by nothing
   later; the exception is a mark held by a binder that a later
   specification names ([close_declaration] ~held), which waits, with every mark
   found equal to it, until [release] lets it go.

   Naming what fixed a type.  A variable whose uses include an [=], or a
   pending record variable, once bound to a type that is no variable, keeps
   that [=] or selection on its link ([fixed_by]), and [compress] keeps it on
   every link of the chain; so when a later unification clashes on that type,
   the mismatch names it (a helper used at two types).  [close_declaration]
   forgets these, as each declaration's [=] and selections are settled.

   Entry points: [view] for readers; [start], [fresh], [overloaded],
   [pending_record], [declare_datatype], [unify], [close], [instantiate],
   [apply], [undetermined], [settle_pending], [close_declaration] for Infer;
   [describe] for diagnostics. *)

type integer = I8 | I16 | I32 | I64 | U8 | U16 | U32 | U64

type float_format = Float_pattern.format = F32 | F64

type builtin =
  | Integer of integer
  | Float of float_format
  | Bool
  | Char
  | String
  | List
  | Option
  | Result
  | Ref
  | Array
  | Vector
  | Bytes
  | Bits
  | Pid
  | Mailbox
  | Service
  | Reply_to
  | Device
  | Kind of string

type declared_constructor = { constructor_name : string; has_argument : bool }

(* [stamp] is the identity: the declarations of one inference number their
   datatypes in order, so two are the same exactly when their stamps are. *)
type datatype = {
  stamp : int;
  name : string;
  datatype_arity : int;
  constructors : declared_constructor array;  (* never written *)
  enum : bool;
}

type label = string

type site =
  | Overloaded of Overload.t
  | Integer_literal
  | Word_literal
  | Float_literal
  | Region_limit
  | Bit_subject

type use = { site : site; span : Span.t }

type selector = Field_selector of label | Flexible_pattern

type selection = { selector : selector; selection_span : Span.t }

type fixer = Use of use | Selection of selection

type mark = Local | Plain

(* [Components]: one entry per component of a tuple or record position,
   in label order.  [Undetermined]: a mark variable. *)
type marks =
  | Uniform of mark
  | Components of marks list
  | Undetermined of mark_variable

(* The marks inference left open on a position whose type is [own] in the
   function type they were made for; an instance of that function type
   holds the same variable at an instance of [own].  While marks are
   solved, every variable an equation meets has passed [current_marks],
   so a representative is never [Solved].  [waits] on a representative:
   its mark is left to a later close ([close_declaration]). *)
and mark_variable = {
  own : t;
  mutable mark_state : mark_state;
  mutable waits : bool;
}

(* [Open]: nothing has met the variable.  [Met]: while its declaration's
   marks are solved, the representative of the variables found to be one
   mark, with the first mark they met at a position that can hold a
   reference.  [Solved]: the marks it stands for. *)
and mark_state = Open | Met of sighting | Solved of marks

(* A mark met at a position of type [seen_at] that can hold a reference,
   in the unification at [seen_span], on that unification's expected side
   if [seen_expected]. *)
and sighting = {
  seen : mark;
  seen_at : t;
  seen_span : Span.t;
  seen_expected : bool;
}

and tycon = Builtin of builtin | Datatype of datatype | Abstract of abstract

(* A type an opaque signature leaves abstract.  [abstract_stamp] is its
   identity, drawn from the datatypes' numbering, so it is equal only to
   itself and every comparison of types keeps it apart from its
   representation.  [representation] is the structure's definition of the
   type, which only [reveal] and [revealed_head] read.  [exports] is the
   datatype whose constructors its signature exports with it, if any. *)
and abstract = {
  abstract_stamp : int;
  abstract_name : Qualified_name.t;
  admits_equality : bool;
  representation : scheme;
  exports : datatype option;
}

and scheme = { quantified : variable list; body : t }

and t =
  | Var of variable
  | Con of { tycon : tycon; args : t list }
  | Arrow of { domain : t; range : t; domain_marks : marks; range_marks : marks }
  | Product of t list
  | Fields of field list

and field = { label : label; field_ty : t }

and variable = { mutable state : state }

(* [uses]: the overloads an unbound variable stands for, none for an
   ordinary one.  [Pending_record]: a record or tuple type known only to
   have [fields] (in label order), named by [selection] (one of the
   selectors or patterns that asked for those fields); its level bounds
   those of the variables in [fields].  [Rigid]: a type variable an
   annotation names, [name] without its quote, which stands for one type
   nothing chooses: no unification solves it, and an unbound variable
   that meets it links to it. *)
and state =
  | Unbound of { level : int; uses : use list }
  | Rigid of { level : int; name : string }
  | Pending_record of {
      level : int;
      fields : field list;
      selection : selection;
    }
  | Link of { target : t; fixed_by : fixer option }
  | Generic

type view =
  | Variable of variable
  | Constructed of { tycon : tycon; args : t list }
  | Function of { domain : t; range : t }
  | Tuple of t list
  | Record of field list

type generalization = variable list

(* Two different marks met at a position of type [position], in the
   unification at [clash_span]; [variable_typed] when the mark is also
   that of a position whose own type is a type variable. *)
type mark_clash = {
  clash_span : Span.t;
  position : t;
  expected_mark : mark;
  found_mark : mark;
  variable_typed : bool;
  fixed_at : Span.t option;
}

(* The marks of one position, of type [equation_at], that the unification
   at [equation_span] made equal: solved when the declaration closes. *)
type mark_equation = {
  equation_span : Span.t;
  equation_at : t;
  expected_marks : marks;
  found_marks : marks;
}

type cx = {
  mutable level : int;
  mutable steps_left : int;
  mutable next_stamp : int;
  mutable made : variable list;
      (* every variable made since the top-level declaration began, newest
         first *)
  mutable made_marks : mark_variable list;
      (* every mark variable made since the top-level declaration began *)
  mutable mark_equations : mark_equation list;
      (* the marks unification met since the top-level declaration began,
         newest first *)
  mutable mark_defaults : mark_equation list;
      (* the spine positions [open_positions] opened since the top-level
         declaration began, newest first, each with its own marks as the
         expected side: the marks the opened ones take if nothing met them *)
  mutable unifying_at : Span.t option;
      (* the span of the unification under way, once one has begun *)
}

type bound = Too_deep | Too_much_work

type 'a bounded = Within of 'a | Beyond of bound

type unification =
  | Unified
  | Mismatch of { fixed_by : fixer option }
  | Cyclic
  | Not_admitted of { use : use; ty : t; equality : use option }
  | No_common_type of { first : use; second : use }

type stop =
  | Bound of bound
  | Clash
  | Cycle
  | Fixed_clash of fixer  (* a clash on a type a use or selection fixed *)
  | Refused of { use : use; ty : t; equality : use option }
  | Disjoint of { first : use; second : use }

exception Stopped of stop

(* Twice the syntax tree's nesting bound: deeper than the types programs
   write, and far from the native stack's limit. *)
let max_depth = 2 * Parse.max_nesting

(* Far above what the walks of ordinary programs take. *)
let max_steps = 20_000_000

(* Representation *)

let integer_rank = function
  | I8 -> 0
  | I16 -> 1
  | I32 -> 2
  | I64 -> 3
  | U8 -> 4
  | U16 -> 5
  | U32 -> 6
  | U64 -> 7

type integer_form = { bits : int; signed : bool }

let integer_form = function
  | I8 -> { bits = 8; signed = true }
  | I16 -> { bits = 16; signed = true }
  | I32 -> { bits = 32; signed = true }
  | I64 -> { bits = 64; signed = true }
  | U8 -> { bits = 8; signed = false }
  | U16 -> { bits = 16; signed = false }
  | U32 -> { bits = 32; signed = false }
  | U64 -> { bits = 64; signed = false }

type range = { negative_limit : Int64.t; positive_limit : Int64.t }

(* A signed type of [bits] holds -2^(bits-1) to 2^(bits-1)-1, an unsigned
   one 0 to 2^bits-1; at 64 bits the limits wrap as unsigned values. *)
let integer_range integer =
  let { bits; signed } = integer_form integer in
  if signed then
    let negative_limit = Int64.shift_left 1L (bits - 1) in
    { negative_limit; positive_limit = Int64.pred negative_limit }
  else
    { negative_limit = 0L;
      positive_limit = Int64.shift_right_logical (-1L) (64 - bits) }

let float_rank = function F32 -> 0 | F64 -> 1

let builtin_rank = function
  | Integer integer -> integer_rank integer
  | Float format -> 8 + float_rank format
  | Bool -> 10
  | Char -> 11
  | String -> 12
  | List -> 13
  | Option -> 14
  | Result -> 15
  | Ref -> 16
  | Array -> 17
  | Vector -> 18
  | Bytes -> 19
  | Bits -> 20
  | Pid -> 21
  | Mailbox -> 22
  | Service -> 23
  | Reply_to -> 24
  | Device -> 25
  | Kind _ -> 26

let kind_name = function
  | Builtin (Kind name) -> Some name
  | Builtin
      ( Integer _ | Float _ | Bool | Char | String | List | Option | Result | Ref | Array
      | Vector | Bytes | Bits | Pid | Mailbox | Service | Reply_to | Device )
  | Datatype _ | Abstract _ ->
      None

(* A builtin by its rank, and a kind of device by its name too; a datatype or an
   abstract type by its stamp, which the two draw from one numbering. *)
let tycon_key = function
  | Builtin builtin -> (0, builtin_rank builtin)
  | Datatype datatype -> (1, datatype.stamp)
  | Abstract abstract -> (1, abstract.abstract_stamp)

let compare_tycon a b =
  let a_kind, a_rank = tycon_key a and b_kind, b_rank = tycon_key b in
  match Int.compare a_kind b_kind with
  | 0 when a_rank = b_rank ->
      Option.compare String.compare (kind_name a) (kind_name b)
  | 0 -> Int.compare a_rank b_rank
  | order -> order

let same_tycon a b = compare_tycon a b = 0

let arity = function
  | Builtin (Integer _ | Float _ | Bool | Char | String | Bytes | Bits | Kind _) -> 0
  | Builtin (List | Option | Ref | Array | Vector | Pid | Mailbox | Service | Reply_to | Device) -> 1
  | Builtin Result -> 2
  | Datatype datatype -> datatype.datatype_arity
  | Abstract abstract -> List.length abstract.representation.quantified

let integer_name = function
  | I8 -> "i8"
  | I16 -> "i16"
  | I32 -> "int"
  | I64 -> "i64"
  | U8 -> "u8"
  | U16 -> "u16"
  | U32 -> "u32"
  | U64 -> "u64"

let tycon_name = function
  | Builtin (Integer integer) -> integer_name integer
  | Builtin (Float F32) -> "f32"
  | Builtin (Float F64) -> "real"
  | Builtin Bool -> "bool"
  | Builtin Char -> "char"
  | Builtin String -> "string"
  | Builtin List -> "list"
  | Builtin Option -> "option"
  | Builtin Result -> "result"
  | Builtin Ref -> "ref"
  | Builtin Array -> "array"
  | Builtin Vector -> "vector"
  | Builtin Bytes -> "bytes"
  | Builtin Bits -> "bits"
  | Builtin Pid -> "pid"
  | Builtin Mailbox -> "mailbox"
  | Builtin Service -> "service"
  | Builtin Reply_to -> "replyTo"
  | Builtin Device -> "device"
  | Builtin (Kind name) -> name
  | Datatype datatype -> datatype.name
  | Abstract abstract -> Qualified_name.spelled abstract.abstract_name

let constructed_datatype = function
  | Datatype datatype -> Some datatype
  | Abstract { exports; _ } -> exports
  | Builtin _ -> None

let nullary_enum datatype = datatype.enum

let constructors datatype = Array.to_list datatype.constructors

let constructor_at datatype index =
  if index >= 0 && index < Array.length datatype.constructors then
    Some datatype.constructors.(index)
  else None

let constructed tycon args =
  if List.compare_length_with args (arity tycon) <> 0 then
    Internal_error.unlocated "type constructor applied to the wrong arity";
  Con { tycon; args }

let unmarked = Uniform Plain

let written_marks mark = Uniform mark

let component_marks parts = Components parts

let marked_arrow ~domain:(domain, domain_marks) ~range:(range, range_marks) =
  Arrow { domain; range; domain_marks; range_marks }

let arrow ~domain ~range =
  marked_arrow ~domain:(domain, unmarked) ~range:(range, unmarked)

let tuple components =
  if List.compare_length_with components 1 = 0 then
    Internal_error.unlocated "tuple type of one component";
  Product components

(* A numeric label is a decimal without leading zeros (Ast.label), so
   among numbers the shorter is the smaller. *)
let is_numeric label =
  String.length label > 0
  && (not (Char.equal label.[0] '0'))
  && String.for_all (function '0' .. '9' -> true | _ -> false) label

let tuple_position label =
  if is_numeric label then int_of_string_opt label else None

(* Label order: numbers first, in numeric order, then identifiers. *)
let compare_labels a b =
  match (is_numeric a, is_numeric b) with
  | true, true ->
      let by_length = Int.compare (String.length a) (String.length b) in
      if by_length <> 0 then by_length else String.compare a b
  | true, false -> -1
  | false, true -> 1
  | false, false -> String.compare a b

(* Whether sorted [fields] are labeled 1 to their count. *)
let tuple_shaped fields =
  List.for_all2
    (fun field position -> String.equal field.label (Int.to_string position))
    fields
    (List.init (List.length fields) (fun index -> index + 1))

(* In the label order [record] gives the fields. *)
let record_marks labeled =
  Components
    (List.map snd
       (List.sort (fun (a, _) (b, _) -> compare_labels a b) labeled))

let record labeled =
  let fields =
    List.sort
      (fun a b -> compare_labels a.label b.label)
      (List.map (fun (label, field_ty) -> { label; field_ty }) labeled)
  in
  let rec check_distinct = function
    | a :: (b :: _ as rest) ->
        if String.equal a.label b.label then
          Internal_error.unlocated "record type with a label twice";
        check_distinct rest
    | [] | [ _ ] -> ()
  in
  check_distinct fields;
  if List.compare_length_with fields 1 <> 0 && tuple_shaped fields then
    Product (List.map (fun field -> field.field_ty) fields)
  else Fields fields

let monomorphic body = { quantified = []; body }

let same_variable a b = a == b

(* The end of a chain of links.  Tail-recursive, as is [compress], so a
   long chain takes no native stack. *)
let rec final_of t =
  match t with
  | Var { state = Link { target; _ }; _ } -> final_of target
  | Var { state = Unbound _ | Rigid _ | Pending_record _ | Generic; _ }
  | Con _ | Arrow _ | Product _ | Fields _ ->
      t

(* The [=] noted on the chain from [t]: only the last link can hold one,
   as only a link to a type that is no variable gets one ([bind_to_type])
   and [compress] copies it to the links before. *)
let rec chain_equality t =
  match t with
  | Var { state = Link { target = Var { state = Link _; _ } as target; _ }; _ }
    ->
      chain_equality target
  | Var { state = Link { fixed_by; _ }; _ } -> fixed_by
  | Var { state = Unbound _ | Rigid _ | Pending_record _ | Generic; _ }
  | Con _ | Arrow _ | Product _ | Fields _ ->
      None

(* Points every link of the chain from [t] at [final], so the next resolve
   takes one step. *)
let rec compress t final fixed_by =
  match t with
  | Var ({ state = Link { target; _ }; _ } as variable) ->
      variable.state <- Link { target = final; fixed_by };
      compress target final fixed_by
  | Var { state = Unbound _ | Rigid _ | Pending_record _ | Generic; _ }
  | Con _ | Arrow _ | Product _ | Fields _ ->
      ()

(* [t] with its chain followed, and the [=] noted on the chain. *)
let resolve_noted t =
  let final = final_of t in
  let equality = chain_equality t in
  compress t final equality;
  (final, equality)

let resolve t = fst (resolve_noted t)

let view t =
  match resolve t with
  | Var variable -> Variable variable
  | Con { tycon; args } -> Constructed { tycon; args }
  | Arrow { domain; range; _ } -> Function { domain; range }
  | Product components -> Tuple components
  | Fields fields -> Record fields

(* [t] with each quantified variable of [replacement_of] replaced, [t]
   itself where it holds none, so every such part stays shared.  The walk
   follows [t], a representation, never the replacements.  It is not
   budgeted and reads [t] as a tree, so only the stages after typing call
   it (through [reveal]); typing reads an abstract type's representation
   through [revealed_head] or the budgeted [apply]. *)
let rec substitute replacement_of t =
  let each = List.map (substitute replacement_of) in
  match resolve t with
  | Var variable -> (
      match List.assq_opt variable replacement_of with
      | Some replacement -> replacement
      | None -> t)
  | Con { tycon; args } ->
      let substituted = each args in
      if List.equal ( == ) substituted args then t
      else Con { tycon; args = substituted }
  | Arrow ({ domain; range; _ } as arrow) ->
      let domain_substituted = substitute replacement_of domain in
      let range_substituted = substitute replacement_of range in
      if domain_substituted == domain && range_substituted == range then t
      else
        Arrow
          { arrow with domain = domain_substituted; range = range_substituted }
  | Product components ->
      let substituted = each components in
      if List.equal ( == ) substituted components then t
      else Product substituted
  | Fields fields ->
      let substituted =
        List.map
          (fun field ->
            { field with field_ty = substitute replacement_of field.field_ty })
          fields
      in
      if List.equal (fun a b -> a.field_ty == b.field_ty) substituted fields
      then t
      else Fields substituted

(* An abstract type is declared after its representation, so the chain
   of representations [reveal] follows ends.  A representation without
   parameters is its body itself, which no walk needs to read. *)
let open_seal t =
  match resolve t with
  | Con
      { tycon = Abstract { representation = { quantified = []; body }; _ }; _ }
    ->
      Some body
  | Con { tycon = Abstract { representation; _ }; args } ->
      Some
        (substitute
           (List.combine representation.quantified args)
           representation.body)
  | Var _ | Con { tycon = Builtin _ | Datatype _; _ } | Arrow _ | Product _
  | Fields _ ->
      None

let rec reveal t =
  match open_seal t with
  | Some representation -> reveal representation
  | None -> t

let revealed_view t = view (reveal t)

(* The chain [reveal] follows, without substituting: [head env t] reads
   [t] where [env] gives each parameter of the representations entered so
   far its argument, with the [env] that argument is read in.  Each step
   enters a representation declared before its abstract type or returns
   to an argument written outside it, so the walk ends, in time growing
   with the chain of declarations. *)
type argument_in = { parameter : variable; argument : t; env : argument_in list }

let revealed_head t =
  let rec head env t =
    match resolve t with
    | Var variable -> (
        match List.find_opt (fun given -> given.parameter == variable) env with
        | Some given -> head given.env given.argument
        | None -> view t)
    | Con
        { tycon = Abstract { representation = { quantified; body }; _ }; args }
      ->
        head
          (List.map2
             (fun parameter argument -> { parameter; argument; env })
             quantified args)
          body
    | Con { tycon = Builtin _ | Datatype _; _ } | Arrow _ | Product _
    | Fields _ ->
        view t
  in
  head [] t

(* Inference state *)

let start () =
  {
    level = 0;
    steps_left = max_steps;
    next_stamp = 0;
    made = [];
    made_marks = [];
    mark_equations = [];
    mark_defaults = [];
    unifying_at = None;
  }

let open_marks cx own =
  let variable = { own; mark_state = Open; waits = false } in
  cx.made_marks <- variable :: cx.made_marks;
  Undetermined variable

let new_variable state = { state }

(* Its stamp is below every stamp [declare_datatype] gives, so it is
   distinct from every declared datatype. *)
let region_datatype =
  {
    stamp = -1;
    name = "region";
    datatype_arity = 0;
    constructors = [||];
    enum = false;
  }

let region = Con { tycon = Datatype region_datatype; args = [] }

(* A writer, like a region, has no value a program can build; the
   operation that acquires a block gives one to its callback. *)
let writer_datatype =
  {
    stamp = -2;
    name = "writer";
    datatype_arity = 0;
    constructors = [||];
    enum = false;
  }

let writer = Con { tycon = Datatype writer_datatype; args = [] }

(* A token names a registration of the process that has it.  An abstract type
   over a number would do for a program, but a message could hold one. *)
let token_datatype =
  {
    stamp = -6;
    name = "token";
    datatype_arity = 0;
    constructors = [||];
    enum = false;
  }

let token = Con { tycon = Datatype token_datatype; args = [] }

(* The token of a reply target has a type of its own, so no timer is named where
   a wait closes a target.  Its name has the structure's, since a diagnostic can
   show the two types side by side. *)
let reply_token_datatype =
  {
    stamp = -8;
    name = "Reply.token";
    datatype_arity = 0;
    constructors = [||];
    enum = false;
  }

let reply_token = Con { tycon = Datatype reply_token_datatype; args = [] }

let names_registration { stamp; _ } =
  stamp = token_datatype.stamp || stamp = reply_token_datatype.stamp

(* The two failures of an append to a writer: the value never fits the
   block, or it does not fit the room left. *)
let build_error_datatype =
  {
    stamp = -3;
    name = "buildError";
    datatype_arity = 0;
    constructors =
      [|
        { constructor_name = "TooLarge"; has_argument = false };
        { constructor_name = "Full"; has_argument = false };
      |];
    enum = true;
  }

let build_error = Con { tycon = Datatype build_error_datatype; args = [] }

(* Why a parse can never match an input or anything that extends it: a
   literal or a pin its field does not equal, an invalid size or an end
   beyond [int], or a field off its byte boundary.  The reason of the
   [Bad] arm of [parse], whatever a program binds to [Parse]. *)
type parse_reason = Literal | Length | Alignment

let parse_reason_name = function
  | Literal -> "Literal"
  | Length -> "Length"
  | Alignment -> "Alignment"

let parse_failure_datatype =
  {
    stamp = -4;
    name = "failure";
    datatype_arity = 0;
    constructors =
      Array.map
        (fun reason ->
          {
            constructor_name = parse_reason_name reason;
            has_argument = false;
          })
        [| Literal; Length; Alignment |];
    enum = true;
  }

let parse_failure =
  Con { tycon = Datatype parse_failure_datatype; args = [] }

(* Why a message was not sent. *)
let send_error_datatype =
  {
    stamp = -5;
    name = "sendError";
    datatype_arity = 0;
    constructors =
      [|
        { constructor_name = "Full"; has_argument = false };
        { constructor_name = "Closed"; has_argument = false };
        { constructor_name = "TooLarge"; has_argument = false };
      |];
    enum = true;
  }

let send_error = Con { tycon = Datatype send_error_datatype; args = [] }

(* Why a request was not answered.  The answer has its room, so it is never
   refused as [Full]. *)
let reply_error_datatype =
  {
    stamp = -9;
    name = "replyError";
    datatype_arity = 0;
    constructors =
      [|
        { constructor_name = "Closed"; has_argument = false };
        { constructor_name = "TooLarge"; has_argument = false };
      |];
    enum = true;
  }

let reply_error = Con { tycon = Datatype reply_error_datatype; args = [] }

(* The kinds of origin by their numbers, which leave no gap. *)
let origin_kinds =
  List.init Isa.origin_kind_count (fun number ->
      match Isa.origin_kind_of_number number with
      | Some kind -> kind
      | None -> Internal_error.unlocated "a number below their count that no kind of origin has")

(* Where a message came from.  A message that another process sent names the app
   and not the process, which is all that the engine vouches for. *)
let origin_datatype =
  {
    stamp = -7;
    name = "origin";
    datatype_arity = 0;
    constructors =
      Array.of_list
        (List.map
           (fun (kind : Isa.origin_kind) ->
             let constructor_name =
               match kind with
               | Origin_kind_peer -> "Peer"
               | Origin_kind_timer -> "Timer"
               | Origin_kind_reply -> "Reply"
               | Origin_kind_device -> "Device"
             in
             { constructor_name; has_argument = true })
           origin_kinds);
    enum = false;
  }

let origin = Con { tycon = Datatype origin_datatype; args = [] }

let origin_argument : Isa.origin_kind -> t =
  let integer integer = Con { tycon = Builtin (Integer integer); args = [] } in
  function
  | Origin_kind_peer -> record [ ("app", integer U16) ]
  | Origin_kind_timer -> record [ ("missed", integer I32); ("token", token) ]
  | Origin_kind_reply -> record [ ("token", reply_token) ]
  | Origin_kind_device -> record [ ("token", token) ]

(* [t] is the datatype [datatype], one the compiler makes. *)
let is_made datatype t =
  match resolve t with
  | Con { tycon = Datatype { stamp; _ }; args = _ } -> stamp = datatype.stamp
  | Con { tycon = Builtin _ | Abstract _; _ }
  | Var _ | Arrow _ | Product _ | Fields _ ->
      false

let is_region = is_made region_datatype
let is_token t =
  let t = reveal t in
  is_made token_datatype t || is_made reply_token_datatype t

let is_writer t = is_made writer_datatype (reveal t)

let is_build_error t = is_made build_error_datatype (reveal t)

let is_send_error t = is_made send_error_datatype (reveal t)

let is_reply_error t = is_made reply_error_datatype (reveal t)

let is_origin t = is_made origin_datatype (reveal t)

let is_parse_failure t = is_made parse_failure_datatype (reveal t)

module Label_map = Map.Make (String)

(* The position of the [label] field of [components], a tuple's. *)
let component_position components label =
  Option.bind (tuple_position label) (fun component ->
      if component <= List.length components then Some (component - 1)
      else None)

let field_position ty label =
  match view ty with
  | Record fields ->
      List.find_index (fun field -> String.equal field.label label) fields
  | Tuple components -> component_position components label
  | Variable _ | Constructed _ | Function _ -> None

let field_positions ty =
  match view ty with
  | Record fields ->
      let _, positions =
        List.fold_left
          (fun (index, positions) field ->
            (index + 1, Label_map.add field.label index positions))
          (0, Label_map.empty) fields
      in
      fun label -> Label_map.find_opt label positions
  | Tuple components -> component_position components
  | Variable _ | Constructed _ | Function _ -> fun _ -> None

let logged cx state =
  let variable = new_variable state in
  cx.made <- variable :: cx.made;
  Var variable

let fresh cx = logged cx (Unbound { level = cx.level; uses = [] })

(* Not among the variables made since the last close. *)
let fresh_awaited cx = Var (new_variable (Unbound { level = cx.level; uses = [] }))

let overloaded cx use = logged cx (Unbound { level = cx.level; uses = [ use ] })

let pending_record cx selection labeled =
  let fields =
    List.map (fun (label, field_ty) -> { label; field_ty }) labeled
    |> List.stable_sort (fun a b -> compare_labels a.label b.label)
  in
  let variable =
    new_variable (Pending_record { level = cx.level; fields; selection })
  in
  cx.made <- variable :: cx.made;
  Var variable

let generic_scheme ~arity build =
  let quantified = List.init arity (fun _ -> new_variable Generic) in
  let variables = List.map (fun variable -> Var variable) quantified in
  { quantified; body = build variables }

let quantified_types scheme =
  List.map (fun variable -> Var variable) scheme.quantified

let same_quantified scheme body = { quantified = scheme.quantified; body }

(* SMLMicro's nullary enum: one or more constructors, none with an
   argument. *)
let declare_datatype cx ~name ~arity ~constructors =
  let stamp = cx.next_stamp in
  cx.next_stamp <- stamp + 1;
  let takes_argument constructor = constructor.has_argument in
  let enum =
    List.compare_length_with constructors 1 >= 0
    && not (List.exists takes_argument constructors)
  in
  {
    stamp;
    name;
    datatype_arity = arity;
    constructors = Array.of_list constructors;
    enum;
  }

let declare_abstract cx ~name ~admits_equality ~exports_constructors
    representation =
  let stamp = cx.next_stamp in
  cx.next_stamp <- stamp + 1;
  Abstract
    {
      abstract_stamp = stamp;
      abstract_name = name;
      admits_equality;
      representation;
      exports =
        (match resolve representation.body with
        | Con { tycon; args = _ } when exports_constructors ->
            constructed_datatype tycon
        | Con _ | Var _ | Arrow _ | Product _ | Fields _ -> None);
    }

(* The inference that raised past this point is abandoned with its
   context, so the level needs no restoring on that path. *)
let with_inner_level cx f =
  cx.level <- cx.level + 1;
  let result = f () in
  cx.level <- cx.level - 1;
  result

let visit cx depth =
  if depth > max_depth then raise (Stopped (Bound Too_deep));
  if cx.steps_left = 0 then raise (Stopped (Bound Too_much_work));
  cx.steps_left <- cx.steps_left - 1

(* [walk] for an operation whose only stop is a bound. *)
let bounded walk =
  match walk () with
  | result -> Within result
  | exception Stopped (Bound bound) -> Beyond bound
  | exception
      Stopped (Clash | Cycle | Fixed_clash _ | Refused _ | Disjoint _) ->
      Internal_error.unlocated "unification stop outside unify"

let spend cx steps =
  if steps > cx.steps_left then raise (Stopped (Bound Too_much_work));
  cx.steps_left <- cx.steps_left - steps

let charge cx steps = bounded (fun () -> spend cx steps)

(* A step of the budget each: a declaration makes one per type variable
   listed after it for each of its bindings, a count no type walk sees. *)
let rigid cx name =
  bounded (fun () ->
      spend cx 1;
      logged cx (Rigid { level = cx.level; name }))

(* Overloads *)

(* The families of types an overload may stand for: [Equality_only]
   is [unit], [bool], every nullary enum, [pid] and an abstract type that
   admits [=]; [Textual] is [string]; [Binary] is [bytes] and [bits]. *)
type family =
  | Signed
  | Unsigned
  | Floating
  | Character
  | Equality_only
  | Textual
  | Binary

let all_families =
  [ Signed; Unsigned; Floating; Character; Equality_only; Textual; Binary ]

let family_rank = function
  | Signed -> 0
  | Unsigned -> 1
  | Floating -> 2
  | Character -> 3
  | Equality_only -> 4
  | Textual -> 5
  | Binary -> 6

let same_family a b = Int.equal (family_rank a) (family_rank b)

(* What a use asks of its type. *)
type demand =
  | Arithmetic  (* [+ - *], [~] *)
  | Absolute_value  (* [abs] *)
  | Float_division  (* [/] *)
  | Any_integer  (* [div mod], a region's limit *)
  | Ordering
  | Equality
  | Integer_constant  (* an integer literal *)
  | Word_constant  (* a word literal *)
  | Float_constant  (* a float literal *)
  | Bit_string_subject  (* the subject of a bit pattern *)

let operation_demand : Infix.operation -> demand = function
  | Arithmetic (Add | Subtract | Multiply) -> Arithmetic
  | Arithmetic Float_divide -> Float_division
  | Arithmetic (Floor_divide | Floor_modulo) -> Any_integer
  | Ordering _ -> Ordering
  | Equality _ -> Equality

let overload_demand : Overload.t -> demand = function
  | Operator operation -> operation_demand operation
  | Negate -> Arithmetic
  | Absolute -> Absolute_value

let demand use =
  match use.site with
  | Overloaded overload -> overload_demand overload
  | Integer_literal -> Integer_constant
  | Word_literal -> Word_constant
  | Float_literal -> Float_constant
  | Region_limit -> Any_integer
  | Bit_subject -> Bit_string_subject

(* Arithmetic over the integer and float types, [/] over the
   floats, [div] and [mod] over the integers, ordering also over [char] and
   [string], [=] over [unit], nullary enums, [string], [pid] and the
   scalars other than floats; a region's limit and an integer literal over
   the integer types, a word literal over the unsigned ones, a float
   literal over the floats; [~] as arithmetic, [abs] over the signed integer types and the floats only; a bit
   pattern's subject over [bytes] and [bits]. *)
let admitted = function
  | Arithmetic -> [ Signed; Unsigned; Floating ]
  | Absolute_value -> [ Signed; Floating ]
  | Float_division -> [ Floating ]
  | Any_integer | Integer_constant -> [ Signed; Unsigned ]
  | Ordering -> [ Signed; Unsigned; Floating; Character; Textual ]
  | Equality -> [ Signed; Unsigned; Character; Equality_only; Textual ]
  | Word_constant -> [ Unsigned ]
  | Float_constant -> [ Floating ]
  | Bit_string_subject -> [ Binary ]

let demand_rank = function
  | Arithmetic -> 0
  | Float_division -> 1
  | Any_integer -> 2
  | Ordering -> 3
  | Equality -> 4
  | Integer_constant -> 5
  | Word_constant -> 6
  | Absolute_value -> 7
  | Float_constant -> 8
  | Bit_string_subject -> 9

let demands wanted use =
  Int.equal (demand_rank (demand use)) (demand_rank wanted)

let same_demand a b = demands (demand a) b

let is_equality use = demands Equality use

let admits use family = List.exists (same_family family) (admitted (demand use))

let admit_all uses family = List.for_all (fun use -> admits use family) uses

let builtin_family = function
  | Integer (I8 | I16 | I32 | I64) -> Some Signed
  | Integer (U8 | U16 | U32 | U64) -> Some Unsigned
  | Float _ -> Some Floating
  | Char -> Some Character
  | Bool | Pid -> Some Equality_only
  | String -> Some Textual
  | Bytes | Bits -> Some Binary
  | List | Option | Result | Ref | Array | Vector | Mailbox | Service | Reply_to
  | Device | Kind _ -> None

(* The family of a type that is no variable, if any overload admits it. *)
let family_of t =
  match t with
  | Con { tycon = Builtin builtin; _ } -> builtin_family builtin
  | Con { tycon = Datatype datatype; _ } ->
      if datatype.enum || names_registration datatype then Some Equality_only else None
  | Con { tycon = Abstract abstract; _ } ->
      if abstract.admits_equality then Some Equality_only else None
  | Product [] -> Some Equality_only
  | Product (_ :: _) | Arrow _ | Fields _ -> None
  | Var _ -> Internal_error.unlocated "the family of a variable"

let admits_equality t =
  match resolve t with
  | Var _ -> false
  | (Con _ | Arrow _ | Product _ | Fields _) as resolved -> (
      match family_of resolved with
      | Some family -> List.exists (same_family family) (admitted Equality)
      | None -> false)

(* [uses] with each of [more] whose demand none of them has. *)
let merge_uses uses more =
  List.fold_left
    (fun kept use ->
      if List.exists (same_demand use) kept then kept else kept @ [ use ])
    uses
    more

let is_literal use =
  match use.site with
  | Integer_literal | Word_literal | Float_literal -> true
  | Overloaded _ | Region_limit | Bit_subject -> false

(* Two uses no one family admits, one of [first] and one of [second].
   Among the sets [admitted] lists, any whose every two meet have a
   family in common, so a set of uses no family admits has such a pair;
   the search fails only on a broken invariant. *)
let disjoint_pair first second =
  let pairs =
    List.concat_map (fun a -> List.map (fun b -> (a, b)) second) first
  in
  let common (a, b) = List.exists (admit_all [ a; b ]) all_families in
  match List.find_opt (fun pair -> not (common pair)) pairs with
  | Some (first, second) ->
      if is_literal first then Disjoint { first = second; second = first }
      else Disjoint { first; second }
  | None -> Internal_error.unlocated "uses without a disjoint pair"

let equality_besides use uses =
  List.find_opt (fun other -> is_equality other && other != use) uses

(* Unification *)

(* Moves [other], a variable of the type [variable] is being solved with,
   to [variable]'s level, or stops if it is [variable] itself. *)
let adjust_level ~variable ~level other =
  if other == variable then raise (Stopped Cycle);
  match other.state with
  | Unbound { level = other_level; uses } ->
      if other_level > level then other.state <- Unbound { level; uses }
  | Rigid { level = other_level; name } ->
      if other_level > level then other.state <- Rigid { level; name }
  | Pending_record pending ->
      if pending.level > level then
        other.state <- Pending_record { pending with level }
  | Generic -> Internal_error.unlocated "unifying with a generic variable"
  | Link _ -> Internal_error.unlocated "unresolved link"

let pending_fields variable =
  match variable.state with
  | Pending_record { fields; _ } -> fields
  | Unbound _ | Rigid _ | Link _ | Generic -> []

(* The marks [marks] stand for: a solved variable's solution, followed to
   its end, and each variable passed points at that end, so a chain is
   walked once. *)
let rec solved_marks marks =
  match marks with
  | Undetermined ({ mark_state = Solved solution; _ } as variable) ->
      let solved = solved_marks solution in
      variable.mark_state <- Solved solved;
      solved
  | Undetermined { mark_state = Open | Met _; _ } | Uniform _ | Components _
    ->
      marks

type marks_view = Whole of mark | Per_component of marks list

let marks_view marks =
  match solved_marks marks with
  | Uniform mark -> Whole mark
  | Components parts -> Per_component parts
  | Undetermined _ ->
      Internal_error.unlocated "marks read before their declaration closed"

let function_marks t =
  match resolve t with
  | Arrow { domain_marks; range_marks; _ } -> Some (domain_marks, range_marks)
  | Var _ | Con _ | Product _ | Fields _ -> None

(* Whether [marks] mark some component [local]. *)
let rec has_local marks =
  match solved_marks marks with
  | Uniform Local -> true
  | Uniform Plain | Undetermined _ -> false
  | Components parts -> List.exists has_local parts

(* The marks of one position, whose type is [position] (already unified),
   made equal: noted for [close_declaration], which solves them once every
   type of the declaration is known.  The marks of one function type met
   with themselves need nothing. *)
let unify_marks cx position expected_marks found_marks =
  if expected_marks != found_marks then
    match cx.unifying_at with
    | Some equation_span ->
        cx.mark_equations <-
          { equation_span; equation_at = position; expected_marks; found_marks }
          :: cx.mark_equations
    | None -> Internal_error.unlocated "marks met outside a unification"

(* The occurs check, with the level adjustment of the model above; the
   fields of a pending record type are part of it. *)
let rec occurs_adjust cx depth ~variable ~level t =
  visit cx depth;
  match resolve t with
  | Var other ->
      adjust_level ~variable ~level other;
      List.iter
        (fun field ->
          occurs_adjust cx (depth + 1) ~variable ~level field.field_ty)
        (pending_fields other)
  | Con { args = parts; _ } | Product parts ->
      List.iter (occurs_adjust cx (depth + 1) ~variable ~level) parts
  | Fields fields ->
      List.iter
        (fun field ->
          occurs_adjust cx (depth + 1) ~variable ~level field.field_ty)
        fields
  | Arrow { domain; range; _ } ->
      occurs_adjust cx (depth + 1) ~variable ~level domain;
      occurs_adjust cx (depth + 1) ~variable ~level range

let either first second =
  match first with Some _ -> first | None -> second

(* A mismatch where a literal refuses: the literal is a constant of a
   number type, so the clash is the one the reader expects; an operator
   the variable also carries, an [=] first, is noted. *)
let literal_clash uses =
  let operator = List.find_opt (fun use -> not (is_literal use)) uses in
  match either (List.find_opt is_equality uses) operator with
  | Some use -> Fixed_clash (Use use)
  | None -> Clash

(* Why unification stops where [refused], some of [uses], do not admit
   [t]: a plain mismatch where a literal is among them, else the first
   operator is named. *)
let refusal uses t refused =
  match (List.exists is_literal refused, refused) with
  | true, _ | false, [] -> literal_clash uses
  | false, use :: _ ->
      Refused { use; ty = t; equality = equality_besides use uses }

(* Stops the unification if any of [uses] does not admit [t], a type that
   is no variable. *)
let check_admitted uses t =
  let refused =
    match family_of t with
    | None -> uses
    | Some family -> List.filter (fun use -> not (admits use family)) uses
  in
  match refused with
  | [] -> ()
  | _ :: _ -> raise (Stopped (refusal uses t refused))

(* [other], the variable [t], takes on [uses] too: an unbound one, which
   some family must admit together with its own; a rigid one admits none,
   as it stands for a type the overload does not choose. *)
let join_uses other t uses =
  match other.state with
  | Unbound { level; uses = own } ->
      if not (List.exists (admit_all (own @ uses)) all_families) then
        raise (Stopped (disjoint_pair own uses));
      other.state <- Unbound { level; uses = merge_uses own uses }
  | Rigid _ -> (
      match uses with
      | [] -> ()
      | _ :: _ -> raise (Stopped (refusal uses t uses)))
  | Pending_record _ ->
      (* No overload admits a record type. *)
      if not (List.is_empty uses) then raise (Stopped Clash)
  | Generic -> Internal_error.unlocated "joining uses with a generic variable"
  | Link _ -> Internal_error.unlocated "unresolved link"

(* [t] is [other]'s own node, so every chain ends at one node and
   [unify_at] knows a variable met by itself. *)
let bind_to_variable variable uses other t =
  join_uses other t uses;
  variable.state <- Link { target = t; fixed_by = None }

let bind_to_type variable uses t =
  check_admitted uses t;
  let equality = List.find_opt is_equality uses in
  variable.state <-
    Link { target = t; fixed_by = Option.map (fun use -> Use use) equality }

(* The type of the field [label] of [t], a resolved type that is no
   variable, if it has one: a record's field, or a tuple's component for a
   numeric label.  Each field passed is a step of the budget. *)
let field_of cx t label =
  let rec nth parts n =
    visit cx 0;
    match parts with
    | [] -> None
    | part :: rest -> if n = 1 then Some part else nth rest (n - 1)
  in
  let rec named = function
    | [] -> None
    | field :: rest ->
        visit cx 0;
        if String.equal field.label label then Some field.field_ty
        else named rest
  in
  match t with
  | Fields fields -> named fields
  | Product components -> Option.bind (tuple_position label) (nth components)
  | Con _ | Arrow _ -> None
  | Var _ -> Internal_error.unlocated "the field of a variable"

(* Each field passed is a step of the budget, in both helpers. *)
let field_named cx label fields =
  List.find_opt
    (fun field ->
      visit cx 0;
      String.equal field.label label)
    fields

let rec insert_field cx field = function
  | [] -> [ field ]
  | first :: rest as fields ->
      visit cx 0;
      if compare_labels field.label first.label < 0 then field :: fields
      else first :: insert_field cx field rest

(* [t] is resolved. *)
let rec bind cx depth variable t =
  match variable.state with
  | Unbound { level; uses } -> (
      occurs_adjust cx depth ~variable ~level t;
      match t with
      | Var other -> bind_to_variable variable uses other t
      | Con _ | Arrow _ | Product _ | Fields _ -> bind_to_type variable uses t)
  | Rigid _ -> bind_rigid cx depth variable t
  | Pending_record { level; fields; selection } ->
      bind_pending cx depth variable ~level ~fields ~selection t
  | Generic -> Internal_error.unlocated "unifying a generic variable"
  | Link _ -> Internal_error.unlocated "unresolved link"

(* A rigid variable met [t]: itself (a link to it is a node of its own),
   or an unbound variable, which takes it on by linking to it; nothing
   else. *)
and bind_rigid cx depth variable t =
  match t with
  | Var other when other == variable -> ()
  | Var ({ state = Unbound _; _ } as other) -> bind cx depth other (Var variable)
  | Var { state = Rigid _ | Pending_record _; _ }
  | Con _ | Arrow _ | Product _ | Fields _ ->
      raise (Stopped Clash)
  | Var { state = Link _ | Generic; _ } ->
      Internal_error.unlocated "binding to an unresolved or generic variable"

(* A pending record type met [t]: an unbound variable takes it on; two
   pending ones become one, the other, with the fields of both (the
   occurs check lowers the other's level to this one's if it is deeper);
   a record or tuple type
   solves it, if it has every field named so far, checked before it is
   solved so that a clash shows the pending type (two pending ones are
   merged first).  The solution notes the selection, so a later clash on
   it names that selector. *)
and bind_pending cx depth variable ~level ~fields ~selection t =
  match t with
  | Var ({ state = Unbound _; _ } as other) ->
      bind cx depth other (Var variable)
  | Var { state = Rigid _; _ } -> raise (Stopped Clash)
  | Var { state = Pending_record _; _ } ->
      occurs_adjust cx depth ~variable ~level t;
      variable.state <- Link { target = t; fixed_by = None };
      List.iter (require cx depth t) fields
  | Var { state = Link _ | Generic; _ } ->
      Internal_error.unlocated "binding to an unresolved or generic variable"
  | Fields _ | Product _ ->
      occurs_adjust cx depth ~variable ~level t;
      List.iter (require cx depth t) fields;
      variable.state <-
        Link { target = t; fixed_by = Some (Selection selection) }
  | Con _ | Arrow _ -> raise (Stopped Clash)

(* [record_ty] must have [field]: its type is unified with the field's, or
   a pending record type gains it. *)
and require cx depth record_ty field =
  visit cx depth;
  match resolve record_ty with
  | Var ({ state = Pending_record pending; _ } as variable) -> (
      match field_named cx field.label pending.fields with
      | Some own -> unify_at cx depth own.field_ty field.field_ty
      | None ->
          occurs_adjust cx depth ~variable ~level:pending.level field.field_ty;
          variable.state <-
            Pending_record
              { pending with fields = insert_field cx field pending.fields })
  | Var { state = Unbound _ | Rigid _ | Link _ | Generic; _ } ->
      Internal_error.unlocated "a field required of a variable"
  | (Con _ | Arrow _ | Product _ | Fields _) as resolved -> (
      match field_of cx resolved field.label with
      | Some ty -> unify_at cx depth ty field.field_ty
      | None -> raise (Stopped Clash))


(* Where either side passed a link an [=] noted, a clash right here is on
   the type that [=] fixed. *)
and unify_at cx depth expected found =
  visit cx depth;
  let expected, expected_equality = resolve_noted expected in
  let found, found_equality = resolve_noted found in
  if expected != found then
    match either expected_equality found_equality with
    | None -> unify_resolved cx (depth + 1) expected found
    | Some fixer -> unify_noted cx (depth + 1) fixer expected found

and note_solved fixer t =
  match t with
  | Var ({ state = Link { target; fixed_by = None }; _ } as variable) ->
      variable.state <- Link { target; fixed_by = Some fixer }
  | Var { state = Link { fixed_by = Some _; _ } | Unbound _ | Rigid _; _ }
  | Var { state = Pending_record _ | Generic; _ }
  | Con _ | Arrow _ | Product _ | Fields _ ->
      ()

(* A variable on either side that this unification solved now stands for
   the type the [fixer] fixed, so it keeps the note too. *)
and unify_noted cx depth fixer expected found =
  match unify_resolved cx depth expected found with
  | () ->
      note_solved fixer expected;
      note_solved fixer found
  | exception Stopped Clash -> raise (Stopped (Fixed_clash fixer))
  | exception Stopped (Refused { use; ty; equality = None }) -> (
      let equality =
        match fixer with Use equality -> Some equality | Selection _ -> None
      in
      raise (Stopped (Refused { use; ty; equality })))

and unify_resolved cx depth expected found =
  match (expected, found) with
  | Var variable, (Var _ | Con _ | Arrow _ | Product _ | Fields _) ->
      bind cx depth variable found
  | (Con _ | Arrow _ | Product _ | Fields _), Var variable ->
      bind cx depth variable expected
  | Con e, Con f ->
      if not (same_tycon e.tycon f.tycon) then raise (Stopped Clash);
      unify_parts cx depth e.args f.args
  | Arrow e, Arrow f ->
      unify_at cx depth e.domain f.domain;
      unify_at cx depth e.range f.range;
      unify_marks cx e.domain e.domain_marks f.domain_marks;
      unify_marks cx e.range e.range_marks f.range_marks
  | Product e, Product f -> unify_parts cx depth e f
  | Fields e, Fields f -> unify_fields cx depth e f
  | Con _, (Arrow _ | Product _ | Fields _)
  | Arrow _, (Con _ | Product _ | Fields _)
  | Product _, (Con _ | Arrow _ | Fields _)
  | Fields _, (Con _ | Arrow _ | Product _) ->
      raise (Stopped Clash)

and unify_parts cx depth expected found =
  if List.compare_lengths expected found <> 0 then raise (Stopped Clash);
  List.iter2 (unify_at cx depth) expected found

(* Records are closed: equal only with the same labels, each field's type
   equal.  Both lists are in label order. *)
and unify_fields cx depth expected found =
  if List.compare_lengths expected found <> 0 then raise (Stopped Clash);
  List.iter2
    (fun e f ->
      if not (String.equal e.label f.label) then raise (Stopped Clash);
      unify_at cx depth e.field_ty f.field_ty)
    expected
    found

(* The answer of a unification [walk]. *)
let unification walk =
  match walk () with
  | () -> Within Unified
  | exception Stopped Clash -> Within (Mismatch { fixed_by = None })
  | exception Stopped (Fixed_clash fixer) ->
      Within (Mismatch { fixed_by = Some fixer })
  | exception Stopped Cycle -> Within Cyclic
  | exception Stopped (Refused { use; ty; equality }) ->
      Within (Not_admitted { use; ty; equality })
  | exception Stopped (Disjoint { first; second }) ->
      Within (No_common_type { first; second })
  | exception Stopped (Bound bound) -> Beyond bound

let unify cx ~at ~expected ~found =
  cx.unifying_at <- Some at;
  unification (fun () -> unify_at cx 0 expected found)

(* The types first, so that the marks meet a position of one shape. *)
let unify_position cx ~at ~expected:(expected, expected_marks)
    ~found:(found, found_marks) =
  cx.unifying_at <- Some at;
  unification (fun () ->
      unify_at cx 0 expected found;
      unify_marks cx expected expected_marks found_marks)

(* Generalization *)

(* Applies [on_variable] to each variable of [t], once per occurrence,
   those in the fields of a pending record type after the variable that
   holds them. *)
let rec iter_variables cx depth on_variable t =
  visit cx depth;
  match resolve t with
  | Var variable ->
      on_variable variable;
      List.iter
        (fun field -> iter_variables cx (depth + 1) on_variable field.field_ty)
        (pending_fields variable)
  | Con { args = parts; _ } | Product parts ->
      List.iter (iter_variables cx (depth + 1) on_variable) parts
  | Fields fields ->
      List.iter
        (fun field -> iter_variables cx (depth + 1) on_variable field.field_ty)
        fields
  | Arrow { domain; range; _ } ->
      iter_variables cx (depth + 1) on_variable domain;
      iter_variables cx (depth + 1) on_variable range

(* Moves a variable of the inner level to the current one. *)
let lower cx variable =
  match variable.state with
  | Unbound { level; uses } ->
      if level > cx.level then
        variable.state <- Unbound { level = cx.level; uses }
  | Rigid { level; name } ->
      if level > cx.level then variable.state <- Rigid { level = cx.level; name }
  | Pending_record pending ->
      if pending.level > cx.level then
        variable.state <- Pending_record { pending with level = cx.level }
  | Generic | Link _ -> ()

(* A pending record type is never generalized, nor any variable in its
   fields, so these join the current level first, before any
   of them can be quantified where it also occurs outside the fields. *)
let hold_pending cx types =
  let hold variable =
    match variable.state with
    | Pending_record { fields; _ } ->
        lower cx variable;
        List.iter
          (fun field -> iter_variables cx 1 (lower cx) field.field_ty)
          fields
    | Unbound _ | Rigid _ | Generic | Link _ -> ()
  in
  List.iter (iter_variables cx 0 hold) types

(* Each variable of the inner level becomes generic, except an overloaded
   one (never generalized), which joins the current level as a
   variable the value restriction keeps does: it escapes the binding, so
   no later generalization at this level may quantify it, nor a variable
   that a later solution of it holds. *)
let generalize cx types =
  hold_pending cx types;
  let generalized = ref [] in
  let quantify variable =
    match variable.state with
    | Unbound { level; uses = [] } | Rigid { level; _ } ->
        if level > cx.level then begin
          variable.state <- Generic;
          generalized := variable :: !generalized
        end
    | Unbound { level; uses = _ :: _ as uses } ->
        if level > cx.level then
          variable.state <- Unbound { level = cx.level; uses }
    | Pending_record _ | Generic | Link _ -> ()
  in
  List.iter (iter_variables cx 0 quantify) types;
  List.rev !generalized

let keep_monomorphic cx types =
  List.iter (iter_variables cx 0 (lower cx)) types;
  []

let generalized generalization = generalization

let scheme quantified body = { quantified; body }

let close cx ~generalizable types =
  bounded (fun () ->
      if generalizable then generalize cx types else keep_monomorphic cx types)

(* Instantiation *)

(* A copy is [t] itself where [t] holds no quantified variable, so every
   such part stays shared and instantiation allocates only along the
   paths to those variables. *)
let rec copy cx depth fresh_of t =
  visit cx depth;
  match resolve t with
  | Var variable -> copy_variable cx depth fresh_of variable t
  | Con { tycon; args } ->
      let copies = List.map (copy cx (depth + 1) fresh_of) args in
      if List.equal ( == ) copies args then t
      else Con { tycon; args = copies }
  | Arrow ({ domain; range; _ } as arrow) ->
      let domain_copy = copy cx (depth + 1) fresh_of domain in
      let range_copy = copy cx (depth + 1) fresh_of range in
      if domain_copy == domain && range_copy == range then t
      else Arrow { arrow with domain = domain_copy; range = range_copy }
  | Product components ->
      let copies = List.map (copy cx (depth + 1) fresh_of) components in
      if List.equal ( == ) copies components then t
      else Product copies
  | Fields fields ->
      let copies =
        List.map
          (fun field ->
            let field_ty = copy cx (depth + 1) fresh_of field.field_ty in
            { field with field_ty })
          fields
      in
      if List.equal (fun a b -> a.field_ty == b.field_ty) copies fields then t
      else Fields copies

(* The replacement of [variable], which [t] resolves to, if the scheme
   quantifies it, else [t]; each comparison is a step of the budget, as a
   scheme may quantify many. *)
and copy_variable cx depth fresh_of variable t =
  let rec find = function
    | [] -> t
    | (quantified, replacement) :: rest ->
        visit cx depth;
        if quantified == variable then replacement else find rest
  in
  find fresh_of

let instantiate cx scheme =
  match scheme.quantified with
  | [] -> Within scheme.body
  | _ :: _ ->
      let fresh_of =
        List.map (fun variable -> (variable, fresh cx)) scheme.quantified
      in
      bounded (fun () -> copy cx 0 fresh_of scheme.body)

(* The copy shares the arguments themselves and every part of the body
   that holds no parameter.  A body that reaches a parameter along shared
   paths is copied as a full tree, so memory grows with the steps the
   copy takes; the step budget bounds both. *)
let apply cx definition args =
  if List.compare_lengths definition.quantified args <> 0 then
    Internal_error.unlocated "type name applied to the wrong arity";
  match definition.quantified with
  | [] -> Within definition.body
  | _ :: _ ->
      let replacement_of = List.combine definition.quantified args in
      bounded (fun () -> copy cx 0 replacement_of definition.body)

(* Only the marks of the [arguments] arrows along the spine change, so a
   function type a position holds keeps its marks, compared by equality.
   Each opened position keeps [t]'s marks there as its default.  The spine
   ends early where a client sees fewer arrows than the function takes,
   its result being an abstract type a curried [fun] realizes. *)
let open_positions cx ~at t ~arguments =
  let opened own marks =
    let opened = open_marks cx own in
    cx.mark_defaults <-
      {
        equation_span = at;
        equation_at = own;
        expected_marks = marks;
        found_marks = opened;
      }
      :: cx.mark_defaults;
    opened
  in
  let rec spine t count =
    if count = 0 then t
    else
      match resolve t with
      | Arrow { domain; range; domain_marks; range_marks } ->
          let domain_marks = opened domain domain_marks in
          let range_marks = opened range range_marks in
          let range = spine range (count - 1) in
          Arrow { domain; range; domain_marks; range_marks }
      | Var _ | Con _ | Product _ | Fields _ -> t
  in
  spine t arguments

(* [from] and [t] are one type up to the marks of the spine, so where
   either shows no further arrow (an abstract result) both end there. *)
let with_spine_marks ~from t ~arguments =
  let rec spine from t count =
    if count = 0 then t
    else
      match (resolve from, resolve t) with
      | ( Arrow { domain_marks; range_marks; range = from_range; _ },
          Arrow { domain; range; _ } ) ->
          let range = spine from_range range (count - 1) in
          Arrow { domain; range; domain_marks; range_marks }
      | (Var _ | Con _ | Product _ | Fields _ | Arrow _), _ -> t
  in
  spine from t arguments

let undetermined cx t =
  let unbound variable =
    match variable.state with
    | Unbound _ | Rigid _ | Pending_record _ -> true
    | Generic | Link _ -> false
  in
  bounded (fun () ->
      let found = ref false in
      let note variable = found := !found || unbound variable in
      iter_variables cx 0 note t;
      !found)

let free_in cx t types =
  match resolve t with
  | Var variable ->
      bounded (fun () ->
          let found = ref false in
          let note other = found := !found || other == variable in
          List.iter (iter_variables cx 0 note) types;
          !found
          &&
          match variable.state with
          | Generic -> false
          | Unbound _ | Rigid _ | Pending_record _ | Link _ -> true)
  | Con _ | Arrow _ | Product _ | Fields _ ->
      Internal_error.unlocated "a free variable asked of a type"

(* Closing a top-level declaration *)

type settling = Settled | No_default of use | Record_unknown of selection

let unit_type = Product []

(* A word literal's default is [word], a float literal's and
   [/]'s [real], every other overload's [int]. *)
let default_builtin uses =
  if List.exists (demands Word_constant) uses then Integer U32
  else if
    List.exists
      (fun use -> demands Float_division use || demands Float_constant use)
      uses
  then Float F64
  else Integer I32

let default_variable variable uses =
  let default = Con { tycon = Builtin (default_builtin uses); args = [] } in
  let admitted =
    Option.fold ~none:false ~some:(admit_all uses) (family_of default)
  in
  if not admitted then Internal_error.unlocated "a default its uses refuse";
  variable.state <- Link { target = default; fixed_by = None }

(* [=] brings no default of its own, nor does a selection, nor a bit
   pattern's subject, which only an annotation or a use decides. *)
let without_default uses =
  List.for_all is_equality uses
  || List.exists (demands Bit_string_subject) uses

let settle_variable variable =
  match variable.state with
  | Unbound { uses = first :: _ as uses; _ } ->
      if without_default uses then
        No_default
          (Option.value ~default:first
             (List.find_opt (demands Bit_string_subject) uses))
      else begin
        default_variable variable uses;
        Settled
      end
  | Pending_record { selection; _ } -> Record_unknown selection
  | Unbound { uses = []; _ } | Rigid _ | Link _ | Generic -> Settled

let settle_pending cx =
  let rec settle = function
    | [] -> Settled
    | variable :: rest -> (
        match settle_variable variable with
        | Settled -> settle rest
        | (No_default _ | Record_unknown _) as refusal -> refusal)
  in
  settle (List.rev cx.made)

let close_variable variable =
  match variable.state with
  | Unbound { uses = []; _ } | Rigid _ ->
      variable.state <- Link { target = unit_type; fixed_by = None }
  | Unbound { uses = _ :: _; _ } ->
      Internal_error.unlocated "an overload open when its declaration closes"
  | Pending_record _ ->
      Internal_error.unlocated "a record type open when its declaration closes"
  | Link { target; fixed_by = Some _ } ->
      variable.state <- Link { target; fixed_by = None }
  | Link { fixed_by = None; _ } | Generic -> ()

(* Whether a value of [t] can hold a reference.  A variable stands for
   any type, so it can; so can an abstract type, whose representation
   typing never reads, and every datatype that is no enumeration,
   [region] and [writer] included, which is more than a datatype whose
   arguments are all data needs. *)
let rec borrows cx depth t =
  visit cx depth;
  match resolve t with
  | Var _ | Arrow _ | Con { tycon = Abstract _; _ } -> true
  | Con
      { tycon =
          Builtin (Integer _ | Float _ | Bool | Char | Pid | Mailbox | Service | Reply_to
            | Device | Kind _);
        _ } ->
      false
  | Con { tycon = Builtin (String | List | Ref | Array | Vector | Bytes | Bits); _ }
    ->
      true
  | Con { tycon = Builtin (Option | Result); _ } -> true
  | Con { tycon = Datatype datatype; _ } -> not datatype.enum
  | Product parts -> List.exists (borrows cx (depth + 1)) parts
  | Fields fields ->
      List.exists (fun field -> borrows cx (depth + 1) field.field_ty) fields

(* Solving marks.  A mark variable is one value at every position it is
   met at: its own type, or an instance of it in a use of a polymorphic
   function, whose marks are not generalized.  A variable whose own type
   is a tuple or record stands for one variable per component; any other
   is one mark for the whole of its position.  Which of the two it is
   depends on its own type alone, never on the order in which equations
   meet it ([current_marks]).

   Each equation is walked along its position's final type ([meet]):
   where a side has marks per component, the two compare component by
   component; elsewhere the variables of both sides become one mark and
   each mark written there is a sighting of it ([meet_whole]), but only
   where the type can hold a reference, as a mark on data has no effect.
   One mark sighted both [local] and unmarked is a clash; the first clash
   in the order of the equations is the one reported, and whether there
   is one does not depend on that order.  Each equation is walked once
   and each variable joined at most once, so solving costs the size of
   the positions met. *)

(* The components of a tuple or record type, in label order. *)
let components t =
  match resolve t with
  | Product parts -> Some parts
  | Fields fields -> Some (List.map (fun field -> field.field_ty) fields)
  | Var _ | Con _ | Arrow _ -> None

(* [marks] solved as far as they are, an open variable whose own type is
   a tuple or record replaced, for good, by one open variable per
   component. *)
let current_marks cx marks =
  match solved_marks marks with
  | Undetermined ({ own; mark_state = Open; waits = _ } as variable) -> (
      match components own with
      | Some parts ->
          let part own =
            let marks = open_marks cx own in
            (match marks with
            | Undetermined made -> made.waits <- variable.waits
            | Uniform _ | Components _ -> ());
            marks
          in
          let split = Components (List.map part parts) in
          variable.mark_state <- Solved split;
          split
      | None -> Undetermined variable)
  | (Undetermined { mark_state = Met _ | Solved _; _ } | Uniform _ | Components _)
    as solved ->
      solved

(* Whether [t] is a type variable. *)
let is_variable t =
  match resolve t with
  | Var _ -> true
  | Con _ | Arrow _ | Product _ | Fields _ -> false

(* Whether the mark [variable] was made for a position whose own type is a
   type variable. *)
let variable_typed variable = is_variable variable.own

(* Notes the clash between [first], the first sighting of a mark, and
   [later], another sighting of it, if they differ and no clash is noted
   yet.  The marks keep the sides of [later]'s unification.
   [through_variable] says that the mark is also the mark of a position
   whose own type is a type variable; the clash is then reported as that
   position's only when [later] is at a type an instance gave it. *)
let compare_sightings ?(through_variable = false) clash first later =
  let differ =
    match (first.seen, later.seen) with
    | Local, Plain | Plain, Local -> true
    | Local, Local | Plain, Plain -> false
  in
  if differ && Option.is_none !clash then begin
    let expected_mark, found_mark =
      if later.seen_expected then (later.seen, first.seen)
      else (first.seen, later.seen)
    in
    clash :=
      Some
        {
          clash_span = later.seen_span;
          position = later.seen_at;
          expected_mark;
          found_mark;
          variable_typed = through_variable && not (is_variable later.seen_at);
          fixed_at =
            (if Span.equal first.seen_span later.seen_span then None
             else Some first.seen_span);
        }
  end

(* [sighting] of the mark whose representative is [root]. *)
let sight ?through_variable clash root sighting =
  match root.mark_state with
  | Open -> root.mark_state <- Met sighting
  | Met first -> compare_sightings ?through_variable clash first sighting
  | Solved _ -> Internal_error.unlocated "a sighting of a solved mark"

(* Makes [variable]'s mark the one [root] represents, its sighting one
   of that mark. *)
let join clash root variable =
  match solved_marks (Undetermined variable) with
  | Undetermined variable when variable != root ->
      (match variable.mark_state with
      | Met sighting ->
          let through_variable =
            variable_typed root || variable_typed variable
          in
          sight ~through_variable clash root sighting
      | Open | Solved _ -> ());
      if variable.waits then root.waits <- true;
      variable.mark_state <- Solved (Undetermined root)
  | Undetermined _ | Uniform _ | Components _ -> ()

(* What one side of an equation puts at the whole of a position: each
   mark written there and each variable, a side with marks per component
   giving those of every component. *)
type atom = Written of mark | Unwritten of mark_variable

let rec atoms cx depth marks found =
  visit cx depth;
  match current_marks cx marks with
  | Uniform mark -> Written mark :: found
  | Undetermined variable -> Unwritten variable :: found
  | Components parts ->
      List.fold_left (fun found part -> atoms cx (depth + 1) part found) found
        parts

(* The atoms [both] of the two sides of [equation], met at the whole of a
   position of type [position]: every variable becomes one mark, and every
   mark written is a sighting of it, or of each other where no variable is
   there. *)
let meet_atoms clash equation position both =
  let sightings =
    List.filter_map
      (function
        | seen_expected, Written seen ->
            Some
              {
                seen;
                seen_at = position;
                seen_span = equation.equation_span;
                seen_expected;
              }
        | _, Unwritten _ -> None)
      both
  in
  let variables =
    List.filter_map
      (function _, Unwritten variable -> Some variable | _, Written _ -> None)
      both
  in
  match (variables, sightings) with
  | root :: others, _ ->
      List.iter (join clash root) others;
      let through_variable = List.exists variable_typed variables in
      List.iter (sight ~through_variable clash root) sightings
  | [], first :: later -> List.iter (compare_sightings clash first) later
  | [], [] -> ()

(* [expected] and [found] met at the whole of a position of type
   [position] in [equation], if it can hold a reference.  A [default]
   equation meets only where no variable of [found] has met a mark: its
   expected side is the mark [found] takes when nothing else fixes it. *)
let meet_whole ~default cx clash equation depth position expected found =
  if borrows cx depth position then begin
    let side seen_expected marks =
      List.rev_map
        (fun atom -> (seen_expected, atom))
        (atoms cx depth marks [])
    in
    let found_side = side false found in
    let met = function
      | _, Unwritten { mark_state = Met _; _ } -> true
      | _, Unwritten { mark_state = Open | Solved _; _ } | _, Written _ -> false
    in
    if not (default && List.exists met found_side) then
      meet_atoms clash equation position (side true expected @ found_side)
  end

(* [expected] and [found], the two sides of [equation], at a part of its
   position of type [position]: compared component by component where
   either has marks per component of a tuple or record, else at the
   whole.  Marks per component of another count than the type's are met
   at the whole too, so no shape stops solving. *)
let rec meet ~default cx clash equation depth position expected found =
  visit cx depth;
  let expected = current_marks cx expected and found = current_marks cx found in
  let per_component = function
    | Components _ -> true
    | Uniform _ | Undetermined _ -> false
  in
  let spread parts = function
    | Components given ->
        if List.compare_lengths given parts = 0 then Some given else None
    | (Uniform _ | Undetermined _) as whole ->
        Some (List.map (fun _ -> whole) parts)
  in
  match components position with
  | Some parts when per_component expected || per_component found -> (
      match (spread parts expected, spread parts found) with
      | Some expected, Some found ->
          let rec each parts expected found =
            match (parts, expected, found) with
            | part :: parts, e :: expected, f :: found ->
                meet ~default cx clash equation (depth + 1) part e f;
                each parts expected found
            | _, _, _ -> ()
          in
          each parts expected found
      | None, _ | _, None ->
          meet_whole ~default cx clash equation depth position expected found)
  | Some _ | None ->
      meet_whole ~default cx clash equation depth position expected found

(* [each_marks cx f t] applies [f] to the marks of every function type in
   [t], its parameter's and its result's. *)
let rec each_marks cx depth f t =
  visit cx depth;
  match resolve t with
  | Var _ -> ()
  | Con { args = parts; _ } | Product parts ->
      List.iter (each_marks cx (depth + 1) f) parts
  | Fields fields ->
      List.iter (fun field -> each_marks cx (depth + 1) f field.field_ty) fields
  | Arrow { domain; range; domain_marks; range_marks } ->
      f domain_marks;
      f range_marks;
      each_marks cx (depth + 1) f domain;
      each_marks cx (depth + 1) f range

(* [f] applied to the representative of each mark variable in [marks]
   that is not solved. *)
let rec each_open f marks =
  match solved_marks marks with
  | Undetermined variable -> f variable
  | Components parts -> List.iter (each_open f) parts
  | Uniform _ -> ()

(* Every equation of the declaration, oldest first; then the marks of
   [held] wait; then each default [open_positions] noted, where nothing met
   the opened marks, except one whose marks wait, kept for the close that
   solves them, after what that declaration meets; then each other mark
   variable takes the mark sighted, unmarked if none was.  A waiting
   representative leaves [made_marks], and [release] puts it back. *)
let solve_marks cx ~held =
  let clash = ref None in
  let meet_each ~default equations =
    List.iter
      (fun equation ->
        meet ~default cx clash equation 0 equation.equation_at
          equation.expected_marks equation.found_marks)
      (List.rev equations)
  in
  meet_each ~default:false cx.mark_equations;
  List.iter
    (each_marks cx 0 (each_open (fun variable -> variable.waits <- true)))
    held;
  let waits equation =
    let found = ref false in
    each_open
      (fun variable -> if variable.waits then found := true)
      equation.found_marks;
    !found
  in
  let waiting, ready = List.partition waits cx.mark_defaults in
  meet_each ~default:true ready;
  List.iter
    (fun variable ->
      match variable.mark_state with
      | (Open | Met _) when variable.waits -> ()
      | Open -> variable.mark_state <- Solved unmarked
      | Met { seen; _ } -> variable.mark_state <- Solved (Uniform seen)
      | Solved _ -> ())
    cx.made_marks;
  cx.made_marks <- [];
  cx.mark_equations <- [];
  cx.mark_defaults <- waiting;
  !clash

(* The types first, so that a variable nothing solved is [unit] when the
   marks are solved, and a mark at it decides nothing.  A rigid variable
   no generalization quantified is the exception: it stands for every
   type, not for none, so the marks are solved while it is a variable,
   which can hold a reference, and it becomes [unit] only after.  So no
   clash at a type an annotation or a specification names is lost,
   whether or not anything generalized its variables.  After a clash the
   declaration is refused, and the rigid variables stay as they are, so
   the diagnostic names them as written. *)
let close_declaration cx ~held =
  bounded (fun () ->
      let rigid, others =
        List.partition
          (fun variable ->
            match variable.state with
            | Rigid _ -> true
            | Unbound _ | Pending_record _ | Link _ | Generic -> false)
          cx.made
      in
      List.iter close_variable others;
      let clash = solve_marks cx ~held in
      if Option.is_none clash then List.iter close_variable rigid;
      cx.made <- [];
      clash)

let release cx types =
  bounded (fun () ->
      List.iter
        (each_marks cx 0
           (each_open (fun variable ->
                if variable.waits then begin
                  variable.waits <- false;
                  cx.made_marks <- variable :: cx.made_marks
                end)))
        types)

(* Whether a mark variable of [marks] is solved: a variable a split made is
   not, a variable [solve_marks] solved is. *)
let rec solved_variable marks =
  match marks with
  | Undetermined _ -> (
      match solved_marks marks with
      | Undetermined _ -> false
      | Uniform _ -> true
      | Components parts -> List.exists solved_variable parts)
  | Components parts -> List.exists solved_variable parts
  | Uniform _ -> false

let marks_closed cx t =
  bounded (fun () ->
      let found = ref false in
      each_marks cx 0
        (fun marks -> if solved_variable marks then found := true)
        t;
      !found)

(* Printing *)

(* A diagnostic shows the shape of a type, not all of it. *)
let max_printed_depth = 8

let max_printed_nodes = 60

(* Precedences: an arrow's domain, a tuple's component and a type
   constructor's argument are printed in parentheses below these. *)
let arrow_precedence = 0

let tuple_precedence = 1

let constructed_precedence = 2

type printer = {
  buffer : Buffer.t;
  mutable names : (variable * string) list;
  mutable nodes_left : int;
}

let variable_name index =
  if index < 26 then Printf.sprintf "'%c" (Char.chr (Char.code 'a' + index))
  else Printf.sprintf "'t%d" index

(* A name a program declared (a datatype, a constructor, a record label,
   a type variable): an identifier the lexer admitted, printable ASCII only
   (letters, digits, [_] and ['], or symbol characters), cut at
   [max_printed_name] characters so a diagnostic stays short. *)
let max_printed_name = 32

let printed_name name =
  if String.length name <= max_printed_name then name
  else String.sub name 0 max_printed_name ^ "..."

let name_of printer variable =
  match List.assq_opt variable printer.names with
  | Some name -> name
  | None ->
      (* A rigid variable's own name, unless another variable has it; else
         the first name in order that no variable has: one [describe_named]
         gave may take any. *)
      let taken name =
        List.exists (fun (_, other) -> String.equal name other) printer.names
      in
      let rec unused index =
        let name = variable_name index in
        if taken name then unused (index + 1) else name
      in
      let own =
        match variable.state with
        | Rigid { name; _ } -> Some ("'" ^ printed_name name)
        | Unbound _ | Pending_record _ | Link _ | Generic -> None
      in
      let name =
        match own with
        | Some name when not (taken name) -> name
        | Some _ | None -> unused (List.length printer.names)
      in
      printer.names <- (variable, name) :: printer.names;
      name

(* An overloaded variable reads as the type it defaults to, as a programmer
   expects of a literal; one with no default, as a variable. *)
let print_variable printer variable =
  let name =
    match variable.state with
    | Unbound { uses = _ :: _ as uses; _ } ->
        if without_default uses then name_of printer variable
        else tycon_name (Builtin (default_builtin uses))
    | Unbound { uses = []; _ } | Rigid _ | Pending_record _ | Link _ | Generic
      ->
        name_of printer variable
  in
  Buffer.add_string printer.buffer name

let add_name printer name = Buffer.add_string printer.buffer (printed_name name)

(* The name of the kind that [args] stand for, those of the type of devices. *)
let kind_of_devices tycon args =
  match List.map resolve args with
  | [ Con { tycon = kind; _ } ] when same_tycon tycon (Builtin Device) -> kind_name kind
  | [] | [ (Con _ | Var _ | Arrow _ | Product _ | Fields _) ] | _ :: _ :: _ -> None

let rec print printer depth precedence t =
  printer.nodes_left <- printer.nodes_left - 1;
  if depth > max_printed_depth || printer.nodes_left < 0 then
    Buffer.add_string printer.buffer "..."
  else print_resolved printer depth precedence (resolve t)

and print_resolved printer depth precedence = function
  | Var variable -> (
      (* A pending record type reads as the fields known so far. *)
      match variable.state with
      | Pending_record { fields; _ } ->
          Buffer.add_char printer.buffer '{';
          print_fields printer depth ~first:true fields;
          Buffer.add_string printer.buffer
            (if List.is_empty fields then "...}" else ", ...}")
      | Unbound _ | Rigid _ | Link _ | Generic -> print_variable printer variable)
  | Con { tycon; args } -> print_constructed printer depth tycon args
  | Product [] -> Buffer.add_string printer.buffer "unit"
  | Product components ->
      parenthesized printer (precedence > tuple_precedence) (fun () ->
          print_separated printer depth " * " components)
  | Arrow { domain; range; domain_marks; range_marks } ->
      parenthesized printer (precedence > arrow_precedence) (fun () ->
          print_position printer (depth + 1) tuple_precedence domain_marks
            domain;
          Buffer.add_string printer.buffer " -> ";
          print_position printer (depth + 1) arrow_precedence range_marks range)
  | Fields fields ->
      Buffer.add_char printer.buffer '{';
      print_fields printer depth ~first:true fields;
      Buffer.add_char printer.buffer '}'

(* A parameter or result with its marks: [local] before a marked type,
   which binds as a type constructor does, and a tuple or record whose
   components differ in their marks written component by component.
   Marks with no [local] in them are not written. *)
and print_position printer depth precedence marks t =
  if not (has_local marks) then print printer depth precedence t
  else
    match (solved_marks marks, resolve t) with
    | Uniform Local, _ ->
        Buffer.add_string printer.buffer "local ";
        print printer depth constructed_precedence t
    | Components parts, Product components ->
        parenthesized printer (precedence > tuple_precedence) (fun () ->
            print_marked_components printer depth parts components)
    | Components parts, Fields fields ->
        Buffer.add_char printer.buffer '{';
        print_marked_fields printer depth parts fields;
        Buffer.add_char printer.buffer '}'
    | Components _, (Var _ | Con _ | Arrow _) ->
        Internal_error.unlocated "marks of components at a type that has none"
    | (Uniform Plain | Undetermined _), _ -> print printer depth precedence t

and print_marked_components printer depth parts components =
  List.iteri
    (fun index (part, component) ->
      if index > 0 then Buffer.add_string printer.buffer " * ";
      print_position printer (depth + 1) constructed_precedence part component)
    (List.combine parts components)

and print_marked_fields printer depth parts fields =
  List.iteri
    (fun index (part, field) ->
      if index > 0 then Buffer.add_string printer.buffer ", ";
      add_name printer field.label;
      Buffer.add_string printer.buffer " : ";
      print_position printer (depth + 1) arrow_precedence part field.field_ty)
    (List.combine parts fields)

(* Fields up to the node budget, then one [...] for the rest. *)
and print_fields printer depth ~first = function
  | [] -> ()
  | field :: rest ->
      if not first then Buffer.add_string printer.buffer ", ";
      if printer.nodes_left <= 0 then Buffer.add_string printer.buffer "..."
      else begin
        add_name printer field.label;
        Buffer.add_string printer.buffer " : ";
        print printer (depth + 1) arrow_precedence field.field_ty;
        print_fields printer depth ~first:false rest
      end

and print_constructed printer depth tycon args =
  match kind_of_devices tycon args with
  | Some name -> add_name printer name
  | None -> print_applied printer depth tycon args

and print_applied printer depth tycon args =
  (match args with
  | [] -> ()
  | [ arg ] ->
      print printer (depth + 1) constructed_precedence arg;
      Buffer.add_char printer.buffer ' '
  | _ :: _ :: _ ->
      Buffer.add_char printer.buffer '(';
      print_separated_at printer depth arrow_precedence ", " args;
      Buffer.add_string printer.buffer ") ");
  add_name printer (tycon_name tycon)

and print_separated printer depth separator components =
  print_separated_at printer depth constructed_precedence separator components

(* Components up to the node budget, then one [...] for the rest. *)
and print_separated_at printer depth precedence separator components =
  let rec from ~first = function
    | [] -> ()
    | component :: rest ->
        if not first then Buffer.add_string printer.buffer separator;
        if printer.nodes_left <= 0 then Buffer.add_string printer.buffer "..."
        else begin
          print printer (depth + 1) precedence component;
          from ~first:false rest
        end
  in
  from ~first:true components

and parenthesized printer needed print_inside =
  if needed then Buffer.add_char printer.buffer '(';
  print_inside ();
  if needed then Buffer.add_char printer.buffer ')'

let describe_named named types =
  let name_variable names (name, t) =
    match resolve t with
    | Var variable -> (variable, name) :: names
    | Con _ | Arrow _ | Product _ | Fields _ ->
        Internal_error.unlocated "a name given to a type that is no variable"
  in
  let printer =
    {
      buffer = Buffer.create 64;
      names = List.fold_left name_variable [] named;
      nodes_left = max_printed_nodes;
    }
  in
  List.map
    (fun t ->
      Buffer.clear printer.buffer;
      printer.nodes_left <- max_printed_nodes;
      print printer 0 arrow_precedence t;
      Buffer.contents printer.buffer)
    types

let describe types = describe_named [] types

let describe_marked mark t =
  let printer =
    { buffer = Buffer.create 64; names = []; nodes_left = max_printed_nodes }
  in
  print_position printer 0 arrow_precedence (Uniform mark) t;
  Buffer.contents printer.buffer
