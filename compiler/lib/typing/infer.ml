(* Infer: the inference walk over the syntax tree, giving the typed tree.

   The walk is algorithm W over mutable variables (Types): each rule gives
   its construct fresh variables where the rule leaves a type open, and
   unifies where the rule says two types are one.  The first unification
   that fails stops the walk with a diagnostic naming the construct and
   the role the two types played ([unify]).

   Let polymorphism.  A [val] binding's definition and pattern, and a
   recursive group's functions, are typed one let-level deeper
   (Types.with_inner_level), then closed: generalized if the definition is
   non-expansive (the value restriction of SML '97, [nonexpansive]), kept
   monomorphic otherwise.  Inside a recursive group, each function is
   bound to its own monomorphic type, so recursion is monomorphic; the
   group is generalized only once all its functions are typed
   ([infer_group]).

   Overloads.  Operators take their fixed meanings (Infix.meaning).  Each use
   of an overloaded primitive (Overload: an operator's operation, [~], [abs]),
   and each integer or word literal, gives its type an overloaded variable
   (Types.overloaded) that carries the use ([overload_type], [literal_type]);
   unification refuses a type the use does not admit, and generalization skips
   the variable, so every overload stays open until its top-level declaration
   closes.

   Closing a top-level declaration ([close_top_dec]), in order: each
   overload still open takes its default, and an [=] whose operand type
   nothing fixed, or a selection whose record type nothing fixed, is
   refused (Types.settle_pending); the tree is decided (Decide): each
   primitive takes the type of its use, each integer literal must fit the
   type it got and each float literal must round to a finite value in its
   format, and each literal keeps its value; each binding the
   declaration makes visible must have a type its scheme quantifies
   wholly ([check_visible]), so a variable the value restriction left
   open is refused even where a later declaration would fix it; the
   rules on regions hold (Region_check), for the type arguments of each
   polymorphic use and for the decided tree; and
   every variable left, which no binder reaches, becomes [unit]
   (Types.close_declaration).  The typed tree then holds only variables
   some scheme quantifies.

   Types written in the source.  A type expression is elaborated into a
   type ([elaborate]): each type name applies its definition in the
   environment (Env.find_type, Types.apply), so an abbreviation is
   expanded where it is used and no type holds one.  A type declaration
   sees only the type names bound before it, and the [withtype] bindings
   of a [datatype] see its datatypes but not each other, as in SML; so no
   definition can name itself, and an abbreviation cannot be cyclic.  The
   datatypes of one declaration are declared (Types.declare_datatype)
   before any constructor's argument type is elaborated, so they may name
   each other and themselves.  A datatype may be declared inside [let] as
   at the top level: it is identified by its declaration, so a value of it
   may leave the scope of its name, and nothing checks for that.  An annotation
   unifies its type with what it annotates and leaves no node in the typed tree;
   a type variable in one is bound by a value declaration around it
   ([with_type_variables]).

   Records are closed: a record expression or pattern without [...] has
   exactly the fields it lists.  A field selector [#lab] and a record pattern
   with [...] give the record type they apply to a pending record variable
   with the fields they name (Types.pending_record), which the rest of the
   declaration must fix; a selector not applied is the function
   [fn r => #lab r] ([infer_selector]).  So every selection reaches the typed
   tree at a record or tuple type, and a pattern with [...] lists only some of
   its type's fields.

   Structures.  A structure means the environment
   its body made (Env), and a qualified name is looked up in the
   structure its qualifiers name ([qualifying]), each qualifier charged
   to the work bound; since every binder has
   its own identity, a qualified use resolves to the binder as a plain
   one does; so a structure leaves no node, and its body's declarations
   take its place in the typed tree.  [open] merges a structure into the
   scope, at the cost of its size, charged to the work bound
   ([open_structure]).  Each item of a program's or a structure's
   declaration sequence is a top-level declaration closed on its own
   ([infer_item]), except a structure declaration, whose body's items
   are.  A [local] among them is one item, which may declare structures
   in either part; what they declare closes with the [local]
   ([walk_item]), and the check of visible bindings descends into each of
   them that the visible part declares, names or opens ([check_visible]).
   A structure inside [let], or inside a [local] there, is refused.  The
   Basis's items come first, then the program's ([infer_program]).

   Signatures.  A signature is declared only at the top level and kept
   as written; it is checked once there ([declare_signatures]), and
   elaborated again at each ascription, transparent [:] or opaque [:>]
   ([seal]), since under [:>] each of its abstract types and specified
   datatypes is a new one there.  Its specifications, those an
   [include] brings and those of its [structure] specifications among
   them, are elaborated in two environments at once
   ([elaborate_specifications]): the client's, where under [:>] an
   abstract type or a specified datatype is a new Types abstract type,
   and the realized one, where it is the structure's own definition.
   Matching reads the realized forms: the value specified must be
   declared, with a scheme the specified one is an instance of, and the
   instance taken obeys the rules on regions ([match_value]); the type
   specified must be declared, a manifest one with the specified
   definition ([match_type]), an abstract one with as many parameters,
   an [eqtype] with a definition [=] admits; a specified datatype must
   be a datatype with exactly the constructors listed
   ([match_constructor]); a specified structure must be declared and
   match its signature ([seal]).  The ascribed structure binds only what
   the signature specifies, at the client's forms, so under [:>] no
   representation reaches a client; a constructor meeting a value
   specification is bound as a value no pattern names, and one a
   [datatype] specification lists as a constructor.
   The marks the matching's unifications met are solved when the
   declaration closes ([infer_item]), a specification's type variables
   as variables (Types.close_declaration).  The specification is the
   type expected of the binding it names, so a mark no written type
   fixes is the specification's.  Each item of a body closes on its own,
   as every top-level declaration does, except that the marks of a binder
   the signature names, and every mark found equal to one of them, wait
   for the matching ([hold_binders]); so a body is accepted exactly where
   it would be with each specification written as an annotation on its
   binder.  A [val]'s type then equals its specification, marks
   included; a clash a [val]'s own item makes is refused with the ways out
   a [val] has, one fixed before it with where ([close_marks]).  A [fun]
   meets its specification modulo the marks of its own parameter and
   result positions, which the locality check holds its summary to.

   Bounds: the walk recurses on the syntax tree, whose depth Parse bounds,
   and, elaborating a signature, through the signatures declared before
   it that an [include] or a [structure] specification names, each
   specification charged to the work bound; every walk of a type is
   bounded by Types, whose bounds become diagnostics here ([within]).

   Failure: the one exception [Failed], raised by [fail] at the first
   problem and caught in [program].  Entry point: [program]. *)

exception Failed of Type_error.t

(* The tree as Infer builds it, each primitive as its name refers to it
   and each literal as written: decided when its top-level declaration
   closes (Decide). *)
type pending_pat = (Ast.literal, Ast.label) Typed_tree.pat_of

type pending_exp =
  (Primitive.reference, Ast.literal, Ast.label) Typed_tree.exp_of

type pending_rule =
  (Primitive.reference, Ast.literal, Ast.label) Typed_tree.rule_of

type pending_dec =
  (Primitive.reference, Ast.literal, Ast.label) Typed_tree.dec_of

type pending_val_binding =
  (Primitive.reference, Ast.literal, Ast.label) Typed_tree.val_binding_of

type pending_function_binding =
  (Primitive.reference, Ast.literal, Ast.label) Typed_tree.function_binding_of

module Name_set = Set.Make (String)
module Names = Map.Make (String)
module Var_map = Map.Make (Value_var)

type service = { class_name : string; entry : Ast.long_name }

(* A process class with a service: the value that names it, the one type of its
   messages, and what has fixed that type.  An entry fixes it where the program
   first uses the service, and not where it is declared, since a later
   declaration can take the entry's name. *)
type class_messages = {
  service : service;
  service_var : Value_var.t;
  message : Types.t;
  mutable entry_messages : (Span.t * Types.t) option;
      (* those of what the entry's name last named, and where *)
  mutable fixed_at : Span.t option;
      (* the entry, or the first use where the entry is not before it; none
         while the program has not used the service *)
  mutable used_here : bool;  (* in the current top-level declaration *)
}

type cx = {
  types : Types.cx;
  vars : Value_var.supply;
  mutable kept : Value_var.t list;
      (* the binders of the current top-level declaration that are a whole
         [val] binding the value restriction kept monomorphic: the
         application it kept, which a [fun] would generalize *)
  mutable instances : (Span.t * Types.t list) list;
      (* the uses of polymorphic names in the current top-level
         declaration, each with the types it instantiates its type
         variables with, which Region_check reads when the declaration
         closes *)
  regions : Region_check.known;
  mutable declared : Env.t list;
      (* the structures whose bodies were walked since the last top-level
         declaration began, each the environment its body made
         ([infer_structure]), less those [check_visible] has visited.  It
         is read only when the declaration closes, so it then holds the
         structures a [local] declared, whose items close with it; a
         structure that is an item itself is added after its own items
         closed and dropped when the next declaration begins *)
  mutable fixed : Env.t;
      (* where an operator's Basis function is looked up: the
         environment the Basis leaves, and inside the Basis the one its
         declarations before the current item leave *)
  mutable type_variables : Types.t Names.t;
      (* the type variables the value declarations around the current
         point bind, each the rigid variable an annotation's ['name]
         stands for *)
  mutable signatures : signature Names.t;
      (* the signatures declared so far: signatures are declared only at
         the top level, in a name space of their own *)
  mutable fun_binders : int Var_map.t;
      (* the binders of [fun] declarations, each with the number of
         arguments it is declared with: a diagnostic tells them apart from
         a [val]'s, and a signature that specifies one is read as one
         contract for a call with that many *)
  mutable aliases : int Var_map.t;
      (* the binders of top-level [val]s whose definition is the bare name
         of a known function or a primitive, each with that function's
         number of arguments: write-back makes each use of one a use of
         that function or primitive itself *)
  mutable constants : int Var_map.t;
      (* the binders of top-level [val]s whose definition is an integer or
         word literal, each with its value, which a bit layout reads as a
         constant; a value beyond OCaml's [max_int] is held as [max_int],
         which on a 64-bit host lies outside SMLMicro's [int] too *)
  mutable matched_values : matched_value list;
      (* the value specifications that matching met since the marks were
         last solved, newest first, which [close_marks] reads *)
  mutable body : body;
      (* the structure body whose items are typed, or the program *)
  classes : class_messages list;  (* those with a service *)
}

(* A value specification matched with a binder of the structure: a mark
   clash noted at [at], the specification's span, sets the
   specification's mark against one the binding fixed.  [own_item]:
   the span of the binder's own item, when no earlier declaration's close
   fixed a mark of its type. *)
and matched_value = {
  at : Span.t;
  name : Qualified_name.t;
  by_val : bool;
  own_item : Span.t option;
}

(* The names of the values the signature ascribed to a structure body
   specifies, none for a body ascribed none and for the program, and the
   binder of each that the body's items have bound so far, whose marks
   wait for the matching ([hold_binders]). *)
and body = { specified : Name_set.t; mutable binders : held Names.t }

(* A binder held: its type, the span of the item that bound it, and
   whether a mark of its type was fixed when an earlier declaration
   closed, before the item. *)
and held = {
  held_var : Value_var.t;
  held_ty : Types.t;
  item : Span.t;
  closed_before : bool;
}

(* A signature as written: its specifications, elaborated in
   [written_in] at each ascription. *)
and signature = {
  written_in : Env.t;
  specifications : Ast.specification Ast.node list;
}

(* What a signature specifies, elaborated for one ascription: a value
   with the scheme a client sees it at and its [realized] scheme, each
   abstract type read as the structure's definition, which matching
   compares; a type with the definition a client sees and its realized
   one, which matching compares for a [manifest] specification; a
   datatype with its [meaning] to a client and its realized one, and the
   constructors matching looks for; or a structure with what its signature
   specifies.  Each keeps its span, and the names of the variables its
   scheme quantifies as written, in order, for the diagnostics of
   matching. *)
and specified =
  | Specified_value of {
      name : string;
      scheme : Types.scheme;
      realized : Types.scheme;
      variables : string list;
      span : Span.t;
    }
  | Specified_type of {
      name : string;
      definition : Types.scheme;
      realized : Types.scheme;
      manifest : bool;
      parameters : string list;
      span : Span.t;
    }
  | Specified_datatype of {
      name : string;
      meaning : Env.type_meaning;
      realized : Env.type_meaning;
      original : Ast.long_name option;
          (* the datatype a replication names; none for a specification that
             lists its constructors *)
      constructors : specified_constructor list;
      span : Span.t;
    }
  | Specified_structure of {
      name : string;
      specified : specified list;
      client_scope : Env.t;
      realized_scope : Env.t;
          (* the types and structures [specified] names, as a client sees
             them and as the structure defines them *)
      span : Span.t;
    }

and specified_constructor = {
  con : Constructor.t;
  realized_scheme : Types.scheme;
  datatype_parameters : string list;
  constructor_span : Span.t;
}

(* The variables one pattern, or the parameters of one clause, bind, and
   its bit patterns whose subject is still to be judged. *)
type pattern_scope = {
  mutable bound : bound_variable list; (* newest first *)
  mutable bound_names : Name_set.t;
  mutable bytes_layouts : bytes_layout list; (* newest first *)
}

and bound_variable = { name : string; var : Value_var.t; var_ty : Types.t }

(* A bit pattern with a [bytes] field, which needs a [bytes] subject: the
   pattern's type, which its subject's joins, and what the layout check
   reads to name a [bits] subject ([check_subjects]). *)
and bytes_layout = {
  subject : Types.t;
  segments : unit Ast.segment list;
  lookup : string -> Bit_layout_check.scope_name option;
  layout_span : Span.t;
}

(* A function of a recursive group, from a [fun] or a [val rec]. *)
type source_function = {
  function_name : string;
  function_span : Span.t;
  arity : int;
  source_clauses : source_clause Ast.node list;
  source_annotations : Annotation.t Ast.node list;
}

and source_clause = {
  source_params : Ast.pat list;
  source_result_ty : Ast.ty option;
  source_guard : Ast.exp option;
  source_body : Ast.exp;
}

(* What a type variable in a type expression may name: a parameter of the
   type declaration it is part of, or, in an annotation, one the value
   declarations around it bind. *)
type type_variables =
  | Parameters of Types.t Names.t
  | In_annotation of Types.t Names.t

(* A function of a group while its bodies are typed. *)
type group_member = {
  source : source_function;
  member_var : Value_var.t;
  param_tys : Types.t list;
  param_marks : Types.marks list;
  result_ty : Types.t;
  result_marks : Types.marks;
  member_ty : Types.t;
}

let fail span problem = raise (Failed { Type_error.span; problem })

let exp_node desc ty span : pending_exp = { desc; ty; span }

let pat_node desc ty span : pending_pat = { desc; ty; span }

let within span = function
  | Types.Within value -> value
  | Types.Beyond bound -> fail span (Beyond_bound bound)

(* [unify_or cx span role ~expected ~found ~mismatch] unifies the two
   types, and refuses a mismatch with the problem [mismatch fixed_by]
   gives: a construct whose diagnostic says more than which types differ
   passes its own. *)
let refuse_failed span role ~expected ~found ~mismatch = function
  | Types.Unified -> ()
  | Mismatch { fixed_by } -> fail span (mismatch fixed_by)
  | Cyclic -> fail span (Cyclic { role; expected; found })
  | Not_admitted { use; ty; equality } ->
      fail span (Not_admitted { use; ty; equality })
  | No_common_type { first; second } ->
      fail span (No_common_type { first; second })

let unify_or cx span role ~expected ~found ~mismatch =
  refuse_failed span role ~expected ~found ~mismatch
    (within span (Types.unify cx.types ~at:span ~expected ~found))

let unify cx span role ~expected ~found =
  unify_or cx span role ~expected ~found ~mismatch:(fun fixed_by ->
      Type_error.Mismatch { role; expected; found; fixed_by })

let instantiate cx span (scheme : Types.scheme) =
  let args = List.map (fun _ -> Types.fresh cx.types) scheme.quantified in
  if args <> [] then cx.instances <- (span, args) :: cx.instances;
  within span (Types.apply cx.types scheme args)

let fresh cx = Types.fresh cx.types

(* The function type of [params], each a type with its marks, to
   [result], a type with its marks; the function each parameter but the
   last gives has open marks as a result. *)
let rec curried cx params result =
  match params with
  | [] -> Internal_error.unlocated "a function of no parameters"
  | [ param ] -> Types.marked_arrow ~domain:param ~range:result
  | param :: rest ->
      let range = curried cx rest result in
      Types.marked_arrow ~domain:param
        ~range:(range, Types.open_marks cx.types range)

(* A function type inference builds, its marks open. *)
let open_arrow cx ~domain ~range =
  Types.marked_arrow
    ~domain:(domain, Types.open_marks cx.types domain)
    ~range:(range, Types.open_marks cx.types range)

(* Two descriptions of one parameter or result, each a type with its
   marks: a rule's or clause's pattern and its function's parameter, an
   annotation and what it annotates. *)
let unify_position cx span role ~expected ~found =
  refuse_failed span role ~expected:(fst expected) ~found:(fst found)
    ~mismatch:(fun fixed_by ->
      Type_error.Mismatch
        { role; expected = fst expected; found = fst found; fixed_by })
    (within span (Types.unify_position cx.types ~at:span ~expected ~found))

let function_parts span t =
  match Types.view t with
  | Function { domain; range } -> (domain, range)
  | Variable _ | Constructed _ | Tuple _ | Record _ ->
      Internal_error.at span "a constructor's type is no function type"

let last_type span (exps : pending_exp list) =
  match List.rev exps with
  | last :: _ -> last.ty
  | [] -> Internal_error.at span "an empty sequence"

let new_scope () =
  { bound = []; bound_names = Name_set.empty; bytes_layouts = [] }

let value_binding name var scheme =
  Env.Value_name { name; entry = Value { var; scheme } }

(* Fails at the span of the first name already seen. *)
let check_distinct problem (names : (string * Span.t) list) =
  ignore
    (List.fold_left
       (fun seen (name, span) ->
         if Name_set.mem name seen then fail span problem;
         Name_set.add name seen)
       Name_set.empty
       names)

(* The labels of a record expression, pattern or type, each at the span of
   its field's value. *)
let check_distinct_labels (fields : _ Ast.node Ast.field list) =
  check_distinct Duplicate_label
    (List.map
       (fun ({ label; value } : _ Ast.node Ast.field) -> (label, value.span))
       fields)

(* Type expressions *)

(* The structure a path names, which must be bound, at a step of the work
   bound for each name of the path: every qualified name is looked up
   through here. *)
let structure_at cx span env path =
  within span (Types.charge cx.types (List.length path));
  match Env.find_structure env path with
  | Some structure -> structure
  | None -> fail span Unbound_structure

(* [open A]: A's names, each merged into the scope at one step's cost,
   so a program that opens a large structure many times meets the work
   bound instead of exhausting memory. *)
let open_structure cx env (path : Ast.structure_path Ast.node) =
  let structure = structure_at cx path.span env path.desc in
  within path.span (Types.charge cx.types (Env.size structure));
  Env.Opened structure

(* The environment a qualified name is looked up in: the structure its
   qualifiers name, or, for a name without them, the scope itself. *)
let qualifying cx span env (long_name : Ast.long_name) =
  structure_at cx span env long_name.qualifiers

(* [long_name] as the source spells it. *)
let spelled (long_name : Ast.long_name) =
  String.concat "." (long_name.qualifiers @ [ long_name.name ])

let lookup_type cx span env (long_name : Ast.long_name) =
  match Env.find_type (qualifying cx span env long_name) long_name.name with
  | Some meaning -> meaning
  | None -> fail span Unbound_type_name

let type_variable span tyvars name =
  match tyvars with
  | In_annotation bound -> (
      match Names.find_opt name bound with
      | Some ty -> ty
      | None -> Internal_error.at span "a type variable no declaration binds")
  | Parameters parameters -> (
      match Names.find_opt name parameters with
      | Some ty -> ty
      | None -> fail span Unbound_type_variable)

(* Where a written type stands: [Unmarked], where [local] is refused, or
   [Position], at the parameter or result of a function type or a
   component of one, which carry marks; there a part without [local] has
   the marks [unwritten] makes for its type. *)
type place = Unmarked | Position of { unwritten : Types.t -> Types.marks }

(* The steps of the work bound that a label of a written record type costs
   besides its field's type: about the time of checking that it is
   distinct and of sorting it. *)
let label_steps = 4

(* The type a type expression stands for, with its marks: [local] on the
   whole, or on components of a tuple or record, each written mark
   determined; at an [Unmarked] place nothing reads them.  The recursion
   follows the syntax tree, whose depth Parse bounds.  This function
   alone gives a written type its meaning, and it charges the work bound
   a step for each before it looks at what the type is, since a
   signature's are elaborated at each use of it; applying a definition is a bounded walk
   of its body.  A record's labels are charged [label_steps] each
   besides. *)
let rec written cx env tyvars ~place (ty : Ast.ty) =
  let span = ty.span in
  within span (Types.charge cx.types 1);
  let elaborate ty = fst (written cx env tyvars ~place:Unmarked ty) in
  let without_local ty =
    match place with
    | Unmarked -> (ty, Types.unmarked)
    | Position { unwritten } -> (ty, unwritten ty)
  in
  match ty.desc with
  | Ty_local marked -> (
      match place with
      | Unmarked -> fail span Local_not_at_position
      | Position _ ->
          ( fst (written cx env tyvars ~place marked),
            Types.written_marks Local ))
  | Ty_var name -> without_local (type_variable span tyvars name)
  | Ty_con { args; con } ->
      let ({ definition; _ } : Env.type_meaning) =
        lookup_type cx span env con
      in
      let args = List.map elaborate args in
      let takes = List.length definition.quantified in
      let given = List.length args in
      if takes <> given then fail span (Type_arity { takes; given });
      without_local (within span (Types.apply cx.types definition args))
  | Ty_tuple tys ->
      let parts = List.map (written cx env tyvars ~place) tys in
      ( Types.tuple (List.map fst parts),
        Types.component_marks (List.map snd parts) )
  | Ty_record fields ->
      within span (Types.charge cx.types (label_steps * List.length fields));
      check_distinct_labels fields;
      let labeled =
        List.map
          (fun ({ label; value } : Ast.ty Ast.field) ->
            (label, written cx env tyvars ~place value))
          fields
      in
      ( Types.record (List.map (fun (label, (ty, _)) -> (label, ty)) labeled),
        Types.record_marks
          (List.map (fun (label, (_, marks)) -> (label, marks)) labeled) )
  | Ty_arrow { domain; range } ->
      (* A written arrow states its marks: a part without [local] has
         none. *)
      let stated = Position { unwritten = (fun _ -> Types.unmarked) } in
      let domain = written cx env tyvars ~place:stated domain in
      let range = written cx env tyvars ~place:stated range in
      without_local (Types.marked_arrow ~domain ~range)

(* The type [ty] stands for where no mark may be written. *)
let elaborate cx env tyvars ty = fst (written cx env tyvars ~place:Unmarked ty)

(* A type written on a parameter or a result, with its marks.  It states
   the value's type, not its marks: a part without [local] has open
   marks, so the function takes them from the type expected of it, as
   it does where no type is written. *)
let annotated_position cx env ty =
  written cx env (In_annotation cx.type_variables)
    ~place:(Position { unwritten = Types.open_marks cx.types })
    ty

(* An annotation: what it annotates has its type. *)
let annotate cx env span ty found =
  let annotated = elaborate cx env (In_annotation cx.type_variables) ty in
  unify cx span Annotation ~expected:annotated ~found

(* Type declarations *)

let type_names (bindings : Ast.type_binding Ast.node list) =
  List.map
    (fun (binding : Ast.type_binding Ast.node) ->
      (binding.desc.type_name, binding.span))
    bindings

(* The definition of a type name with [parameters]: [build] applied to
   one quantified variable for each and to the scope that names them. *)
let parameter_scope parameters variables =
  Parameters
    (List.fold_left2
       (fun scope parameter variable -> Names.add parameter variable scope)
       Names.empty parameters variables)

let type_definition span parameters build =
  check_distinct Duplicate_type_variable
    (List.map (fun parameter -> (parameter, span)) parameters);
  Types.generic_scheme ~arity:(List.length parameters) (fun variables ->
      build (parameter_scope parameters variables) variables)

(* [type params name = ty]: its definition is [ty], elaborated in [env],
   which does not hold [name] itself. *)
let abbreviation cx env (binding : Ast.type_binding Ast.node) =
  let { Ast.type_params; type_name; abbreviation } = binding.desc in
  let definition =
    type_definition binding.span type_params (fun tyvars _ ->
        elaborate cx env tyvars abbreviation)
  in
  Env.abbreviation type_name definition

(* The constructors of a [datatype] declaration are distinct, and each
   one already in scope may be declared again (Constructor.redeclarable):
   not [true], [false] or [nil], whose meaning [if], list patterns and
   literals rely on, as in SML. *)
let check_constructor_names env (datatypes : Ast.datatype_binding Ast.node list)
    =
  let constructors =
    List.concat_map
      (fun (datatype : Ast.datatype_binding Ast.node) ->
        datatype.desc.constructors)
      datatypes
  in
  List.iter
    (fun (constructor : Ast.constructor_binding Ast.node) ->
      match Env.find env constructor.desc.constructor_name with
      | Some (Constructor { con; _ }) ->
          if not (Constructor.redeclarable con) then
            fail constructor.span Initial_constructor_rebound
      | Some (Value _ | Constructor_value _ | Primitive _ | Build _) | None -> ())
    constructors;
  check_distinct Duplicate_constructor
    (List.map
       (fun (constructor : Ast.constructor_binding Ast.node) ->
         (constructor.desc.constructor_name, constructor.span))
       constructors)

(* A datatype of a declaration once declared: its type name's
   [definition] quantifies the parameters over [result], the datatype
   applied to them, and [parameters] names them for its constructors. *)
type declared_datatype = {
  binding : Ast.datatype_binding Ast.node;
  datatype : Types.datatype;
  definition : Types.scheme;
  parameters : type_variables;
}

let declared_constructor (constructor : Ast.constructor_binding Ast.node) =
  let { Ast.constructor_name; argument } = constructor.desc in
  { Types.constructor_name; has_argument = Option.is_some argument }

let declare_datatype cx (binding : Ast.datatype_binding Ast.node) =
  let { Ast.datatype_params; datatype_name; constructors } = binding.desc in
  let datatype =
    Types.declare_datatype cx.types ~name:datatype_name
      ~arity:(List.length datatype_params)
      ~constructors:(List.map declared_constructor constructors)
  in
  let definition =
    type_definition binding.span datatype_params (fun _ variables ->
        Types.constructed (Datatype datatype) variables)
  in
  let parameters =
    parameter_scope datatype_params (Types.quantified_types definition)
  in
  { binding; datatype; definition; parameters }

let type_name_of declared constructors =
  let name = declared.binding.desc.datatype_name in
  let meaning = { Env.definition = declared.definition; constructors } in
  Env.Type_name { name; meaning }

(* Each constructor's scheme quantifies the datatype's own parameters, made
   once: [C of ty] is [ty -> params t], a constructor without argument
   [params t]. *)
let datatype_constructors cx env declared : Typed_tree.datatype_declaration =
  let result = declared.definition.body in
  let constructor con (constructor : Ast.constructor_binding Ast.node) =
    let body =
      match constructor.desc.argument with
      | None -> result
      | Some argument ->
          let domain = elaborate cx env declared.parameters argument in
          Types.arrow ~domain ~range:result
    in
    (con, Types.same_quantified declared.definition body)
  in
  (* [declare_datatype] recorded the datatype's constructors from these
     same bindings, in order, so the two lists pair one to one. *)
  {
    datatype = declared.datatype;
    constructors =
      List.map2 constructor
        (Constructor.of_datatype declared.datatype)
        declared.binding.desc.constructors;
  }

(* Where [constructor], one of the constructors [typed] holds, is bound,
   and the parameters of its datatype beside their names: [typed] holds
   each datatype of [declared] with its constructors, made from its
   bindings in order (datatype_constructors), so the binding is the one
   beside that very constructor value. *)
let constructor_site declared typed (constructor : Constructor.t) =
  let site (declared, (typed : Typed_tree.datatype_declaration)) =
    let bound_here
        (((con : Constructor.t), _), (binding : Ast.constructor_binding Ast.node))
        =
      if con == constructor then Some (binding.span, declared.parameters)
      else None
    in
    List.find_map bound_here
      (List.combine typed.constructors declared.binding.desc.constructors)
  in
  match List.find_map site (List.combine declared typed) with
  | Some (span, Parameters names) -> (span, Names.bindings names)
  | Some (_, In_annotation _) | None ->
      Internal_error.unlocated "a constructor of no declared datatype"

(* The datatypes of a declaration are regular: else it is refused at the
   constructor whose argument holds the first use that grows a parameter on a
   chain back to it, or at the declaration when the check would pass the
   typing budget. *)
let check_regular cx span declared typed =
  match (within span (Regular.check cx.types typed)).growth with
  | None -> ()
  | Some { constructor; use; parameter } ->
      let span, parameters = constructor_site declared typed constructor in
      fail span (Not_regular { parameters; use; parameter })

(* [datatype ... withtype ...]: every datatype is declared before any
   constructor's argument is elaborated, so they may name each other; the
   [withtype] bindings see the datatypes, and the constructors see both.
   What is elaborated inside the declaration reads the definitions only,
   so there the names have no constructors yet. *)
let infer_datatype cx env span datatypes withtypes =
  check_distinct Duplicate_type_name
    (List.map
       (fun (datatype : Ast.datatype_binding Ast.node) ->
         (datatype.desc.datatype_name, datatype.span))
       datatypes
    @ type_names withtypes);
  check_constructor_names env datatypes;
  let declared = List.map (declare_datatype cx) datatypes in
  let datatype_env =
    Env.extend env 
      (List.map (fun datatype -> type_name_of datatype Env.empty) declared)
  in
  let abbreviations = List.map (abbreviation cx datatype_env) withtypes in
  let constructor_env = Env.extend datatype_env abbreviations in
  let typed = List.map (datatype_constructors cx constructor_env) declared in
  check_regular cx span declared typed;
  let constructors =
    List.map
      (fun ({ constructors; _ } : Typed_tree.datatype_declaration) ->
        Env.constructor_scope constructors)
      typed
  in
  ( { Ast.desc = Typed_tree.Datatype typed; span },
    List.map2 type_name_of declared constructors
    @ abbreviations
    @ List.concat_map Env.bindings constructors )

(* Whether [tycon] is a datatype with constructors, a declared one, one of
   the initial environment, or one a signature exports. *)
let has_constructors (tycon : Types.tycon) =
  match tycon with
  | Builtin builtin -> not (List.is_empty (Constructor.of_builtin builtin))
  | Datatype _ | Abstract _ -> (
      match Types.constructed_datatype tycon with
      | Some datatype -> not (List.is_empty (Types.constructors datatype))
      | None -> false)

(* Why a type name of [definition] brings no constructors. *)
let why_not_replicable (definition : Types.scheme) : Type_error.not_replicable =
  match Types.view definition.body with
  | Constructed { tycon; args = _ } when has_constructors tycon -> Abbreviation
  | Constructed { tycon = Abstract _; args = _ } -> Hidden_constructors
  | Constructed { tycon = Builtin _ | Datatype _; args = _ }
  | Variable _ | Function _ | Tuple _ | Record _ ->
      No_datatype

(* What the right side of a datatype replication means in [env]: a
   datatype with its constructors, one or more, taken as the name brings
   them and not looked up, since a later binding can hide one of them
   where the replication stands.  Opening them is charged, as [open] is. *)
let replicated cx env (original : Ast.long_name Ast.node) =
  let { Ast.desc = name; span } = original in
  let ({ definition; constructors } as meaning : Env.type_meaning) =
    lookup_type cx span env name
  in
  within span (Types.charge cx.types (Env.size constructors));
  if Env.size constructors = 0 then
    fail span
      (Not_replicable
         {
           name = spelled name;
           means = definition.body;
           reason = why_not_replicable definition;
         });
  meaning

(* [datatype t = datatype u] declares no datatype, so nothing after typing
   reads it. *)
let infer_replication cx env { Ast.replica; original } =
  let meaning = replicated cx env original in
  [ Env.Type_name { name = replica; meaning }; Env.Opened meaning.constructors ]

let monomorphic_bindings scope =
  List.rev_map
    (fun { name; var; var_ty } ->
      value_binding name var (Types.monomorphic var_ty))
    scope.bound

let generalized_bindings generalization scope =
  List.rev_map
    (fun { name; var; var_ty } ->
      value_binding name var (Types.scheme generalization var_ty))
    scope.bound

(* Literals *)

(* A number literal stands for any type its use admits (Types): an
   integer or word literal for an integer type, whose range it is checked
   against when its declaration closes, and a float literal for a float
   format, into which it must round to a finite value (Decide). *)
let number_literal cx span site =
  Types.overloaded cx.types { site; span }

let literal_type cx span (literal : Ast.literal) =
  match literal with
  | Int _ -> number_literal cx span Integer_literal
  | Word _ -> number_literal cx span Word_literal
  | Char _ -> Initial.char
  | String _ -> Initial.string
  | Real _ -> number_literal cx span Float_literal

let pattern_literal_type cx span (literal : Ast.literal) =
  match literal with
  | Real _ -> fail span Float_literal_pattern
  | Int _ | Char _ | String _ | Word _ -> literal_type cx span literal

(* Names and operators *)

let lookup cx span env (long_name : Ast.long_name) =
  Env.find (qualifying cx span env long_name) long_name.name

(* An overloaded primitive at an overloaded variable that carries this
   use.  An operation takes a pair of one operand type: arithmetic gives
   the operand type, [=] and ordering [bool]; [~] and [abs] take and give
   the operand type. *)
let overload_type cx span (overload : Overload.t) =
  let site : Types.site = Overloaded overload in
  let operand = Types.overloaded cx.types { site; span } in
  let pair = Types.tuple [ operand; operand ] in
  match overload with
  | Operator (Equality _ | Ordering _) ->
      Types.arrow ~domain:pair ~range:Initial.bool
  | Operator (Arithmetic _) -> Types.arrow ~domain:pair ~range:operand
  | Negate | Absolute -> Types.arrow ~domain:operand ~range:operand

(* The number of arguments of [var] if it is a known function: a [fun]'s
   binder, or a top-level alias of one or of a primitive.  A use of one
   names the function itself, so wherever the use is not a call with all
   its arguments, lowering builds the [fn] of each missing argument at the
   use's type, and the locality check holds that [fn] to the type by its
   summary.  So the use takes the marks of the type expected of it on the
   arrows of its arguments, the function's own marks where nothing fixes
   them (Types.open_positions), and a call inside keeps the function's own
   contract.  A [val] bound to a [fn] is one closure of one type and is no
   known function here. *)
let known_arguments cx var =
  match Var_map.find_opt var cx.fun_binders with
  | Some _ as arguments -> arguments
  | None -> Var_map.find_opt var cx.aliases

let is_service cx var = List.exists (fun class_ -> Value_var.equal class_.service_var var) cx.classes

(* Notes a use of [var] at [span], if it is a service: a name in an expression or
   the value that a signature specifies. *)
let note_service cx span var =
  match List.find_opt (fun class_ -> Value_var.equal class_.service_var var) cx.classes with
  | None -> ()
  | Some class_ ->
      class_.used_here <- true;
      if Option.is_none class_.fixed_at then begin
        class_.fixed_at <- Some (Option.fold ~none:span ~some:fst class_.entry_messages);
        Option.iter
          (fun (_, message) ->
            unify cx span Application_argument ~expected:class_.message ~found:message)
          class_.entry_messages
      end

(* A primitive's type at one use: an overload's, or an instance of a
   named one's scheme (Initial.primitive_scheme). *)
let primitive_type cx span : Primitive.reference -> Types.t = function
  | Overload_reference overload -> overload_type cx span overload
  | Named_reference named ->
      instantiate cx span (Initial.primitive_scheme named)
  | Service_reference _ -> Internal_error.at span "a service is named by its value"

(* The Basis's own binder of the function an operator names, never what
   the name means where the operator is written. *)
let basis_function cx span operator ~structure ~name =
  let declared =
    match Env.find_structure cx.fixed [ structure ] with
    | Some members -> Env.find members name
    | None -> None
  in
  match declared with
  | Some (Value { var; scheme }) ->
      exp_node (Var var) (instantiate cx span scheme) span
  | Some (Constructor _ | Constructor_value _ | Primitive _ | Build _) | None ->
      (* The Basis declares every operator's function, so only its own
         source, before that declaration, reaches this. *)
      Internal_error.at span
        (Printf.sprintf "`%s` where the Basis does not yet declare `%s.%s`"
           (Infix.spelling operator) structure name)

(* The operator as a value, with its fixed meaning. *)
let infer_operator cx span operator : pending_exp =
  match Infix.meaning operator with
  | Constructor ->
      let scheme = Initial.constructor_scheme Constructor.cons in
      exp_node (Con Constructor.cons) (instantiate cx span scheme) span
  | Operation operation ->
      let primitive : Primitive.reference =
        Overload_reference (Operator operation)
      in
      exp_node (Operation primitive) (primitive_type cx span primitive) span
  | Basis_function { structure; name } ->
      basis_function cx span operator ~structure ~name

(* Patterns *)

(* The one way a value name gets a binder: a pattern variable, an [as]
   alias, a function of a recursive group.  A constructor's name is never
   rebound, so a later pattern that names it still matches the
   constructor, as in SML. *)
let new_binder cx env span name =
  (match Env.find env name with
  | Some (Constructor _) -> fail span Constructor_rebound
  | Some (Value _ | Constructor_value _ | Primitive _ | Build _) | None -> ());
  Value_var.fresh cx.vars name span

let bind_variable cx env scope span name ty =
  if Name_set.mem name scope.bound_names then fail span Duplicate_binder;
  let var = new_binder cx env span name in
  scope.bound <- { name; var; var_ty = ty } :: scope.bound;
  scope.bound_names <- Name_set.add name scope.bound_names;
  var

(* Bit patterns.  The layout check judges a bit pattern as written, with
   the types and constants of the names in scope around it; typing then
   resolves every name the pattern reads and binds each binder at the type
   its field binds.  The subject's type is an overloaded variable that
   admits [bytes] and [bits]; a pattern with a [bytes] field needs
   [bytes], judged once its patterns have met the subject
   ([check_subjects]), so that a [bits] subject gets the layout check's
   own diagnostic. *)

(* The schedule of a layout the layout check accepts; a refused one fails
   at its first finding. *)
let accept_layout ~span = function
  | Ok schedule -> schedule
  | Error [] -> Internal_error.at span "a layout refused with no finding"
  | Error (({ span; _ } : Bit_layout_check.finding) :: _ as findings) ->
      fail span (Bit_layout findings)

let layout_type ty : Bit_layout_check.name_type =
  match Types.view ty with
  | Constructed { tycon = Builtin builtin; _ } -> (
      match builtin with
      | Integer integer -> Integer integer
      | Bytes -> Byte_string
      | Bits -> Bit_string
      | Float _ | Bool | Char | String | List | Option | Result | Ref | Array
      | Vector | Pid | Mailbox | Service | Reply_to | Device | Kind _ ->
          Other)
  | Constructed { tycon = Datatype _ | Abstract _; _ }
  | Variable _ | Function _ | Tuple _ | Record _ ->
      Other

(* A monomorphic value whose type inference has not fixed yet, which may
   still become an integer type. *)
let open_monomorphic (scheme : Types.scheme) =
  match (scheme.quantified, Types.view scheme.body) with
  | [], Variable _ -> true
  | [], (Constructed _ | Function _ | Tuple _ | Record _) | _ :: _, _ -> false

(* A value name in scope as the layout check reads it.  A type still open
   reads as [int]: a binder of that name is refused as one of an integer
   variable's would be, and a pin that reads it fixes the type
   ([fix_open]). *)
let layout_lookup cx env name : Bit_layout_check.scope_name option =
  match Env.find env name with
  | Some (Value { var; scheme }) ->
      Some
        {
          name_type =
            (if open_monomorphic scheme then Integer I32
             else layout_type scheme.body);
          constant = Var_map.find_opt var cx.constants;
        }
  | Some (Constructor _ | Constructor_value _ | Primitive _ | Build _) ->
      Some { name_type = Other; constant = None }
  | None -> None

(* The binder a name an accepted layout reads stands for: a binder of an
   earlier field ([earlier]), else a variable in scope. *)
let layout_var env earlier span name =
  match List.assoc_opt name earlier with
  | Some var -> var
  | None -> (
      match Env.find env name with
      | Some (Value { var; _ }) -> var
      | Some (Constructor _ | Constructor_value _ | Primitive _ | Build _) | None ->
          Internal_error.at span "an accepted layout reads no variable")

(* The type of a variable in scope that an accepted pin reads, if still
   open, fixed as the type its field binds.  A size in a pattern reads only
   earlier fields and constants, whose types are fixed. *)
let fix_open cx env span name expected =
  match Env.find env name with
  | Some (Value { scheme; _ }) ->
      if open_monomorphic scheme then
        unify cx span Bit_layout_name ~expected ~found:scheme.body
  | Some (Constructor _ | Constructor_value _ | Primitive _ | Build _) | None -> ()

(* A size of an accepted layout, whose literals fit [int]. *)
let bit_size env earlier (size : Ast.size) : Bit_pattern.size =
  Bit_size.map (layout_var env earlier size.span) (Bit_size.of_ast size)

(* The bound an accepted [max] gives: a literal or a constant. *)
let bit_max cx env (max : Ast.size) =
  match bit_size env [] max with
  | Literal value -> (
      match Exact.to_small_int value with
      | Some value -> value
      | None -> Internal_error.at max.span "an accepted max beyond int")
  | Name var -> (
      match Var_map.find_opt var cx.constants with
      | Some value -> value
      | None -> Internal_error.at max.span "an accepted max is no constant")
  | Operation _ ->
      Internal_error.at max.span "an accepted max is an expression"

let bit_format cx env earlier (format : Ast.format) : Bit_pattern.format =
  match format with
  | Integer_format { signed; width; endian } ->
      Bit_integer { signed; width; endian }
  | Run_format { run; size; max } ->
      Bit_run
        {
          run;
          size = Option.map (bit_size env earlier) size;
          max = Option.map (bit_max cx env) max;
        }

let has_bytes_field (segment : unit Ast.segment) =
  match segment.format.desc with
  | Run_format { run = Bytes_run; _ } -> true
  | Run_format { run = Bits_run | Pad_run; _ } | Integer_format _ -> false

(* Each bit pattern with a [bytes] field of [scope], once it has met its
   subject: a [bits] subject is the layout check's finding, and any other
   becomes [bytes]. *)
let check_subjects cx scope =
  List.iter
    (fun { subject; segments; lookup; layout_span } ->
      (match layout_type subject with
      | Bit_string ->
          let (_ : Bit_layout_check.schedule) =
            accept_layout ~span:layout_span
              (Bit_layout_check.check
                 (Pattern { subject = Some Subject_bits })
                 ~lookup ~span:layout_span segments)
          in
          Internal_error.at layout_span
            "a bytes field over a bits subject the layout check accepted"
      | Byte_string | Integer _ | Other -> ());
      unify cx layout_span Match_patterns ~expected:Initial.bytes
        ~found:subject)
    (List.rev scope.bytes_layouts);
  scope.bytes_layouts <- []

(* The bindings of a pattern's variables for the body it scopes over,
   once the pattern has met its subject. *)
let checked_bindings cx scope =
  check_subjects cx scope;
  monomorphic_bindings scope

(* A top-level [val] whose definition is an integer literal is a
   constant. *)
let note_constant cx (pattern : pending_pat) (definition : Ast.exp) =
  let rec literal (exp : Ast.exp) =
    match exp.desc with
    | Literal (Int { negative; magnitude }) -> Some (negative, magnitude)
    | Literal (Word magnitude) -> Some (false, magnitude)
    | Constraint { exp; _ } -> literal exp
    | Literal (Real _ | Char _ | String _)
    | Name _ | Operator _ | Selector _ | Tuple _ | Sequence _ | List _
    | Record _ | Let _ | Val_star _ | Apply _ | Infix _ | Andalso _
    | Orelse _ | If _ | While _ | Case _ | Fn _ | Region _ | At _ | Bits _
    | Parse _ ->
        None
  in
  match (pattern.desc, literal definition) with
  | Pat_bind var, Some (negative, magnitude) ->
      let value =
        if Int64.unsigned_compare magnitude (Int64.of_int max_int) > 0 then
          max_int
        else Int64.to_int magnitude
      in
      cx.constants <-
        Var_map.add var (if negative then -value else value) cx.constants
  | ( ( Pat_wildcard | Pat_literal _ | Pat_bind _ | Pat_con _ | Pat_tuple _
      | Pat_record _ | Pat_list _ | Pat_as _ | Pat_bits _ ),
      _ ) ->
      ()

(* The constructor a constructor pattern with an argument applies. *)
let applied_constructor cx span env long_name =
  match lookup cx span env long_name with
  | Some (Constructor { con; scheme }) ->
      if not con.has_argument then fail span Constructor_takes_no_argument;
      (con, scheme)
  | Some (Constructor_value _) ->
      fail span (Constructor_value_pattern long_name.name)
  | Some (Value _ | Primitive _ | Build _) | None -> fail span Not_a_constructor

(* The fields of a record pattern, each typed by [field], in source
   order. *)
let record_fields ~field fields =
  check_distinct_labels fields;
  List.map
    (fun ({ label; value } : Ast.pat Ast.field) ->
      { Typed_tree.label; value = field value })
    fields

let rec infer_pat cx env scope (pat : Ast.pat) : pending_pat =
  let span = pat.span in
  match pat.desc with
  | Pat_wildcard -> pat_node Pat_wildcard (fresh cx) span
  | Pat_bits segments -> infer_bit_pattern cx env scope span segments
  | Pat_literal literal ->
      pat_node (Pat_literal literal) (pattern_literal_type cx span literal) span
  | Pat_name long_name -> infer_pat_name cx env scope span long_name
  | Pat_con { con; arg } ->
      let con, scheme = applied_constructor cx span env con in
      infer_pat_con cx env scope span con scheme arg
  | Pat_op_con { operator; arg } ->
      infer_pat_op_con cx env scope span operator arg
  | Pat_cons { head; tail } ->
      let pair = { Ast.desc = Ast.Pat_tuple [ head; tail ]; span } in
      infer_cons_pattern cx env scope span pair
  | Pat_tuple pats ->
      let pats = List.map (infer_pat cx env scope) pats in
      pat_node
        (Pat_tuple pats)
        (Types.tuple (List.map (fun (p : pending_pat) -> p.ty) pats))
        span
  | Pat_list pats -> infer_pat_list cx env scope span pats
  | Pat_record { fields; flexible } ->
      infer_pat_record cx env scope span ~flexible fields
  | Pat_constraint { pat; ty } ->
      let pat = infer_pat cx env scope pat in
      annotate cx env pat.span ty pat.ty;
      pat
  | Pat_as { alias; pat } -> infer_pat_as cx env scope span alias pat

(* A parameter's pattern, with the marks it writes on the parameter: on
   the whole ([p : local ty]) or on the components of a tuple or record
   pattern that lists every field.  Any other pattern writes none, and a
   [local] inside it is refused as on any pattern. *)
and infer_param cx env scope (pat : Ast.pat) =
  let span = pat.span in
  match pat.desc with
  | Pat_constraint { pat = inner; ty } ->
      let (inner : pending_pat), inner_marks = infer_param cx env scope inner in
      let written, marks = annotated_position cx env ty in
      unify_position cx inner.span Annotation ~expected:(written, marks)
        ~found:(inner.ty, inner_marks);
      (inner, marks)
  | Pat_tuple pats ->
      let typed = List.map (infer_param cx env scope) pats in
      let pats = List.map fst typed in
      ( pat_node
          (Pat_tuple pats)
          (Types.tuple (List.map (fun (p : pending_pat) -> p.ty) pats))
          span,
        Types.component_marks (List.map snd typed) )
  | Pat_record { fields; flexible = false } ->
      let typed = record_fields ~field:(infer_param cx env scope) fields in
      let fields =
        List.map
          (fun ({ label; value = value, _ } : (_, pending_pat * _) Typed_tree.field) ->
            { Typed_tree.label; value })
          typed
      in
      ( record_pattern cx span ~flexible:false fields,
        Types.record_marks
          (List.map
             (fun ({ label; value = _, marks } : (_, _ * Types.marks) Typed_tree.field) ->
               (label, marks))
             typed) )
  | Pat_as { alias; pat = inner } ->
      let (inner : pending_pat), marks = infer_param cx env scope inner in
      let var = bind_variable cx env scope span alias inner.ty in
      (pat_node (Pat_as { var; pat = inner }) inner.ty span, marks)
  | Pat_wildcard | Pat_literal _ | Pat_name _ | Pat_con _ | Pat_op_con _
  | Pat_cons _ | Pat_list _ | Pat_record { flexible = true; _ } | Pat_bits _ ->
      let pat = infer_pat cx env scope pat in
      (pat, Types.open_marks cx.types pat.ty)

and infer_bit_pattern cx env scope span segments =
  let lookup = layout_lookup cx env in
  let schedule =
    accept_layout ~span
      (Bit_layout_check.check (Pattern { subject = None }) ~lookup ~span
         segments)
  in
  let field (earlier, fields) (segment : unit Ast.segment) =
    let format = bit_format cx env earlier segment.format.desc in
    let term_span = segment.term.span in
    let term : Bit_pattern.term =
      match segment.term.desc with
      | Term_name name -> (
          match Bit_layout_check.field_type segment with
          | Some ty ->
              Bit_bind { var = bind_variable cx env scope term_span name ty; ty }
          | None -> Internal_error.at term_span "a binder of a pad field")
      | Term_skip -> Bit_skip
      | Term_literal (Integer_term { negative; magnitude }) ->
          Bit_literal { negative; magnitude }
      | Term_literal (Word_term magnitude) ->
          Bit_literal { negative = false; magnitude }
      | Term_pin name ->
          Option.iter
            (fix_open cx env term_span name)
            (Bit_layout_check.field_type segment);
          Bit_pin (layout_var env [] term_span name)
      | Term_literal (Real_term _ | Char_term _)
      | Term_expression () | Term_string ->
          Internal_error.at term_span "an accepted pattern term is no term"
    in
    let earlier =
      match term with
      | Bit_bind { var; _ } -> (Value_var.name var, var) :: earlier
      | Bit_skip | Bit_literal _ | Bit_pin _ -> earlier
    in
    let field : Bit_pattern.field =
      { term; format; term_span; format_span = segment.format.span }
    in
    (earlier, field :: fields)
  in
  let _, fields = List.fold_left field ([], []) segments in
  let subject = Types.overloaded cx.types { site = Bit_subject; span } in
  if List.exists has_bytes_field segments then
    scope.bytes_layouts <-
      { subject; segments; lookup; layout_span = span } :: scope.bytes_layouts;
  pat_node (Pat_bits { fields = List.rev fields; schedule }) subject span

(* With [...], the record type has at least the fields listed. *)
and infer_pat_record cx env scope span ~flexible fields =
  record_pattern cx span ~flexible
    (record_fields ~field:(infer_pat cx env scope) fields)

and record_pattern cx span ~flexible fields =
  let labeled =
    List.map
      (fun ({ label; value } : (Ast.label, pending_pat) Typed_tree.field) ->
        (label, value.ty))
      fields
  in
  let record_ty =
    if flexible then
      Types.pending_record cx.types
        { selector = Flexible_pattern; selection_span = span }
        labeled
    else Types.record labeled
  in
  pat_node (Pat_record fields) record_ty span

(* A name in a pattern is a constant constructor if one is in scope, and
   otherwise binds a variable, as in SML. *)
and infer_pat_name cx env scope span long_name =
  match lookup cx span env long_name with
  | Some (Constructor { con; scheme }) ->
      if con.has_argument then fail span Constructor_needs_argument;
      pat_node (Pat_con { con; arg = None }) (instantiate cx span scheme) span
  | Some (Constructor_value _) ->
      fail span (Constructor_value_pattern long_name.name)
  | Some (Value _ | Primitive _ | Build _) | None ->
      if long_name.qualifiers <> [] then fail span Qualified_variable;
      let ty = fresh cx in
      let var = bind_variable cx env scope span long_name.name ty in
      pat_node (Pat_bind var) ty span

and infer_pat_con cx env scope span con scheme arg =
  let domain, range = function_parts span (instantiate cx span scheme) in
  let arg = infer_pat cx env scope arg in
  unify cx arg.span Constructor_argument ~expected:domain ~found:arg.ty;
  pat_node (Pat_con { con; arg = Some arg }) range span

and infer_pat_op_con cx env scope span operator arg =
  match Infix.meaning operator with
  | Constructor -> infer_cons_pattern cx env scope span arg
  | Operation _ | Basis_function _ ->
      fail span (Operator_not_constructor operator)

and infer_cons_pattern cx env scope span arg =
  let scheme = Initial.constructor_scheme Constructor.cons in
  infer_pat_con cx env scope span Constructor.cons scheme arg

and infer_pat_list cx env scope span pats =
  let element = fresh cx in
  let pats = List.map (infer_pat cx env scope) pats in
  List.iter
    (fun (p : pending_pat) ->
      unify cx p.span List_elements ~expected:element ~found:p.ty)
    pats;
  pat_node (Pat_list pats) (Initial.list element) span

and infer_pat_as cx env scope span alias pat =
  let pat = infer_pat cx env scope pat in
  let var = bind_variable cx env scope span alias pat.ty in
  pat_node (Pat_as { var; pat }) pat.ty span

(* Value restriction *)

(* Whether applying the constructor only builds a value: true of every
   datatype constructor, and false of [ref], which allocates a cell. *)
let builds_value (con : Constructor.t) =
  match con.owner with
  | Builtin (Bool | List | Option | Result) | Declared _ -> true
  | Builtin Ref -> false
  | Builtin
      ( Integer _ | Float _ | Char | String | Array | Vector | Bytes | Bits | Pid
      | Mailbox | Service | Reply_to | Device | Kind _ ) ->
      Internal_error.unlocated "a constructor of a type that has none"

let is_value_constructor (exp : pending_exp) =
  match exp.desc with
  | Con con -> builds_value con
  | Literal _ | Var _ | Operation _ | Tuple _ | Select _
  | Record _ | Sequence _ | List _ | Let _ | Apply _ | Andalso _ | Orelse _
  | If _ | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _ | Parse _ ->
      false

(* SML '97's non-expansive expressions (Definition, section 4.7), those
   whose evaluation allocates no cell and runs no code: a binding is
   generalized only if its definition is one.  A constraint leaves no
   node, except that a constrained application of anything but a
   constructor is wrapped in a [let] ([constrained]); that application
   was expansive already, so a constrained expression is non-expansive
   exactly when the expression it constrains is.
   [#lab e] is SML's application of a [fn], so it is expansive. *)
let rec nonexpansive (exp : pending_exp) =
  match exp.desc with
  | Literal _ | Var _ | Con _ | Operation _ | Fn _ -> true
  | Select _ -> false
  | Tuple exps | List exps -> List.for_all nonexpansive exps
  | Record fields ->
      List.for_all
        (fun ({ value; _ } : (Ast.label, pending_exp) Typed_tree.field) ->
          nonexpansive value)
        fields
  | Apply { func; arg } -> is_value_constructor func && nonexpansive arg
  | Sequence _ | Let _ | Andalso _ | Orelse _ | If _ | While _ | Case _
  | Region_block _ | At _ | Build _ | Parse _ ->
      false

let close cx span ~generalizable types =
  within span (Types.close cx.types ~generalizable types)

(* Annotation type variables (SML '97, 4.6): a value declaration binds
   each type variable listed after its [val] or [fun], and each one an
   annotation in it names unguarded (Unguarded) that no declaration around
   it binds.  A listed name is bound again even when a declaration around
   binds it, as SML/NJ has it, where the Definition refuses the list.  Each
   is a rigid variable made at the declaration's inner level, so its close
   quantifies it; [infer] types the declaration with them in scope.
   Returns them, by name and first span (a listed name no unguarded
   occurrence names has its list's span), beside what [infer] returns.
   Each binding of a [val ... and ...] makes its own, and each is a step
   of the work bound, so a long list over many bindings stops there. *)
let with_type_variables cx ~(listed : Span.t Names.t) (occurring : Unguarded.t)
    infer =
  let outer = cx.type_variables in
  let rigid name span = (name, span, within span (Types.rigid cx.types name)) in
  let implicit =
    List.filter_map
      (fun (name, span) ->
        if Names.mem name listed || Names.mem name outer then None
        else Some (rigid name span))
      occurring
  in
  (* Mapped in place, the list costs no search per name. *)
  let first_spans = Names.of_list occurring in
  let listed =
    Names.mapi
      (fun name list_span ->
        rigid name
          (Option.value (Names.find_opt name first_spans) ~default:list_span))
      listed
  in
  let inner = Names.map (fun (_, _, ty) -> ty) listed in
  cx.type_variables <-
    List.fold_left
      (fun scope (name, _, ty) -> Names.add name ty scope)
      (Names.union (fun _ listed _ -> Some listed) inner outer)
      implicit;
  let bound = implicit @ List.map snd (Names.bindings listed) in
  let result = infer () in
  cx.type_variables <- outer;
  (bound, result)

(* A declaration's close must quantify each type variable it binds that
   the types of the names it binds hold (SML '97, rule 15): one the value
   restriction kept, or that also stands for a type of the scope around,
   is refused at its first occurrence.

   Only the bound names' types count, so a type variable only under a
   wildcard is no error. *)
let check_type_variables cx bound types =
  List.iter
    (fun (name, span, ty) ->
      if within span (Types.free_in cx.types ty types) then
        fail span (Type_variable_not_generalized name))
    bound

(* The type variables listed after a [val] or [fun], each at the list's
   span; one listed twice is refused. *)
let distinct_listed span tyvars =
  List.fold_left
    (fun listed name ->
      if Names.mem name listed then fail span Duplicate_type_variable;
      Names.add name span listed)
    Names.empty tyvars

(* The type variables the clauses of a recursive group name unguarded. *)
let group_type_variables functions =
  Unguarded.union
    (List.concat_map
       (fun source ->
         List.concat_map
           (fun (clause : source_clause Ast.node) ->
             Unguarded.exp clause.desc.source_body
             :: Option.fold ~none:[] ~some:Unguarded.exp
                  clause.desc.source_guard
             :: Option.fold ~none:[] ~some:Unguarded.ty
                  clause.desc.source_result_ty
             :: List.map Unguarded.pat clause.desc.source_params)
           source.source_clauses)
       functions)

(* Recursive groups and [and]: the syntactic checks *)

let check_distinct_names span (bindings : Env.binding list) =
  check_distinct Duplicate_binder
    (List.concat_map
       (function
         | Env.Value_name { name; _ }
         | Type_name { name; _ }
         | Structure_name { name; _ } ->
             [ (name, span) ]
         | Opened _ -> [])
       bindings)

let check_distinct_functions functions =
  check_distinct Duplicate_binder
    (List.map (fun f -> (f.function_name, f.function_span)) functions)

(* One function of a [fun] whose effect annotations are [annotations]:
   every clause names it and takes as many parameters as the first. *)
let fun_function span annotations (clauses : Ast.clause Ast.node list) =
  match clauses with
  | [] -> Internal_error.at span "a function with no clause"
  | first :: _ ->
      let function_name = first.desc.fun_name in
      let arity = List.length first.desc.params in
      let source_clause (clause : Ast.clause Ast.node) =
        if not (String.equal clause.desc.fun_name function_name) then
          fail clause.span Clause_name_differs;
        if List.compare_length_with clause.desc.params arity <> 0 then
          fail clause.span Clause_arity_differs;
        {
          Ast.desc =
            {
              source_params = clause.desc.params;
              source_result_ty = clause.desc.result_ty;
              source_guard = clause.desc.clause_guard;
              source_body = clause.desc.clause_body;
            };
          span = clause.span;
        }
      in
      {
        function_name;
        function_span = first.span;
        arity;
        source_clauses = List.map source_clause clauses;
        source_annotations = annotations;
      }

(* One function of a [val rec]: a name bound to [fn] rules, each a clause
   of one parameter. *)
let val_rec_function ({ pattern; definition } : Ast.val_binding) =
  let function_name =
    match pattern.desc with
    | Pat_name { qualifiers = []; name } -> name
    | Pat_name { qualifiers = _ :: _; _ }
    | Pat_wildcard | Pat_literal _ | Pat_con _ | Pat_op_con _ | Pat_cons _
    | Pat_tuple _ | Pat_list _ | Pat_record _ | Pat_constraint _ | Pat_as _
    | Pat_bits _ ->
        fail pattern.span Val_rec_not_variable
  in
  let rules =
    match definition.desc with
    | Fn rules -> rules
    | At { exp = { desc = Fn _; _ }; _ } -> fail definition.span (Region Val_rec_at)
    | Literal _ | Name _ | Operator _ | Selector _ | Tuple _ | Sequence _
    | List _ | Record _ | Let _ | Val_star _ | Apply _ | Infix _
    | Constraint _ | Andalso _ | Orelse _ | If _ | While _ | Case _
    | Region _ | At _ | Bits _ | Parse _ ->
        fail definition.span Val_rec_not_fn
  in
  let source_clause ({ pat; guard; body } : Ast.rule) =
    {
      Ast.desc =
        {
          source_params = [ pat ];
          source_result_ty = None;
          source_guard = guard;
          source_body = body;
        };
      span = { pat.span with stop = body.span.stop };
    }
  in
  {
    function_name;
    function_span = pattern.span;
    arity = 1;
    source_clauses = List.map source_clause rules;
    source_annotations = [];
  }

(* Expressions and declarations *)

(* Declarations in order, each seeing those before it; the answer's
   bindings are all they add, in order. *)
let sequence infer_one env decs =
  let env = ref env in
  let added = ref [] in
  let typed =
    List.map
      (fun dec ->
        let typed, bindings = infer_one !env dec in
        env := Env.extend !env bindings;
        added := List.rev_append bindings !added;
        typed)
      decs
  in
  (typed, List.rev !added)

(* [local hidden in visible end], each part walked by [decs]: core
   declarations inside [let], structure-level ones at the top level
   ([walk_item]).  The visible part sees the hidden part's bindings; only
   its own leave the [local]. *)
let local_dec ~decs env span hidden visible :
    pending_dec * Env.binding list =
  let hidden, hidden_bindings = decs env hidden in
  let visible, visible_bindings =
    decs (Env.extend env hidden_bindings) visible
  in
  ({ desc = Local { hidden; visible }; span }, visible_bindings)

(* A name of SML's REAL that SMLMicro refuses in [Real], [F64] or [F32],
   with the structure as the program wrote it. *)
let refused_float_name (long_name : Ast.long_name) =
  let refused : Type_error.float_name option =
    match long_name.name with
    | "compare" -> Some Float_compare
    | "sign" -> Some Float_sign
    | "fromLarge" -> Some Float_from_large
    | _ -> None
  in
  match (List.rev long_name.qualifiers, refused) with
  | (("Real" | "F64" | "F32") as structure) :: _, Some name ->
      Some (Type_error.Unbound_float_name { structure; name })
  | _, _ -> None

(* Whether [exp] applies a constructor, [ref] included: an object built
   where it is written, which [at] can place, and a value that is never
   a function. *)
let is_construction (exp : pending_exp) =
  match exp.desc with
  | Apply { func = { desc = Con _; _ }; _ } -> true
  | Literal _ | Var _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
  | Sequence _ | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _
  | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _ | Parse _ ->
      false

(* [exp] under a type constraint, which leaves no node of its own but
   ends an application, as parentheses do not: [(f x : t) y] applies the
   value of [f x] to [y], where [(f x) y] is the one call [f x y].  So a
   constrained application is given the form [let in f x end], which no
   pass reads as part of an enclosing application.  A construction is
   never applied further, so it stays as written: non-expansive, and
   placeable by [at]. *)
let constrained span (exp : pending_exp) =
  match exp.desc with
  | Apply _ when not (is_construction exp) ->
      exp_node (Let { decs = []; body = exp }) exp.ty span
  | Literal _ | Var _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
  | Sequence _ | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _
  | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _ | Parse _ ->
      exp

(* [opened] reaches a bare name only, never a name inside [exp]
   (infer_name). *)
let rec infer_exp ?opened cx env (exp : Ast.exp) : pending_exp =
  let span = exp.span in
  match exp.desc with
  | Literal literal ->
      exp_node (Literal literal) (literal_type cx span literal) span
  | Name long_name -> infer_name ?opened cx env span long_name
  | Operator operator -> infer_operator cx span operator
  | Selector label -> infer_selector cx span label
  | Record fields -> infer_record cx env span fields
  | Constraint { exp; ty } ->
      let exp = infer_exp cx env exp in
      annotate cx env exp.span ty exp.ty;
      constrained span exp
  | Tuple exps ->
      let exps = List.map (infer_exp cx env) exps in
      exp_node
        (Tuple exps)
        (Types.tuple (List.map (fun (e : pending_exp) -> e.ty) exps))
        span
  | Sequence exps ->
      let exps = List.map (infer_exp cx env) exps in
      exp_node (Sequence exps) (last_type span exps) span
  | List exps -> infer_list cx env span exps
  | Let { decs; body } -> infer_let cx env span decs body
  | Val_star { pattern; definition; rest } ->
      infer_val_star cx env span pattern definition rest
  | Apply { func = { desc = Selector label; span = selector_span }; arg } ->
      infer_selection cx env span ~selector_span label arg
  | Apply { func = { desc = Name long_name; span = name_span } as func; arg }
    -> (
      match lookup cx name_span env long_name with
      | Some (Build destination) ->
          infer_build cx env span ~name:(spelled long_name) destination arg
      | Some (Value _ | Constructor _ | Constructor_value _ | Primitive _)
      | None ->
          infer_application cx env span func arg)
  | Apply { func; arg } -> infer_application cx env span func arg
  | Infix { operator; left; right } ->
      infer_infix cx env span operator left right
  | Andalso { left; right } ->
      let left, right =
        infer_boolean_operands cx env Andalso_operand left right
      in
      exp_node (Andalso { left; right }) Initial.bool span
  | Orelse { left; right } ->
      let left, right =
        infer_boolean_operands cx env Orelse_operand left right
      in
      exp_node (Orelse { left; right }) Initial.bool span
  | If { condition; consequent; alternative } ->
      infer_if cx env span condition consequent alternative
  | While { condition; body } -> infer_while cx env span condition body
  | Case { subject; rules } -> infer_case cx env span subject rules
  | Fn rules -> infer_fn cx env span rules
  | Region { region; limit; body } ->
      infer_region cx env span region limit body
  | At { exp; region } -> infer_at cx env span exp region
  | Bits _ -> fail span Stray_builder
  | Parse { subject; layout; used; on_done; need; on_need; reason; offset; on_bad }
    ->
      infer_parse cx env span subject layout ~on_done:(used, on_done)
        ~on_need:(need, on_need) ~on_bad:((reason, offset), on_bad)

(* The parse form.  The layout is a bit pattern over the subject, and its
   binders and [used] are one pattern's variables, in scope in the [Done]
   arm alone; each other arm binds its own names as a pattern does.  The
   counts are [int], the reason is the Basis's [Parse.failure] whatever the
   program binds to [Parse], and the three bodies have one type. *)
and infer_parse cx env span subject (layout : unit Ast.segment list Ast.node)
    ~on_done:(used, on_done) ~on_need:(need, on_need)
    ~on_bad:((reason, offset), on_bad) =
  let subject = infer_exp cx env subject in
  let result = fresh cx in
  let bind scope ((binder : Ast.arm_binder), ty) =
    Option.map
      (fun name -> bind_variable cx env scope binder.span name ty)
      binder.desc
  in
  let body scope (body : Ast.exp) =
    let body = infer_exp cx (Env.extend env (checked_bindings cx scope)) body in
    unify cx body.span Parse_arms ~expected:result ~found:body.ty;
    body
  in
  let done_scope = new_scope () in
  let layout = infer_bit_pattern cx env done_scope layout.span layout.desc in
  unify cx layout.span Match_patterns ~expected:subject.ty ~found:layout.ty;
  let used = bind done_scope (used, Initial.int) in
  let on_done = body done_scope on_done in
  let need_scope = new_scope () in
  let need = bind need_scope (need, Initial.int) in
  let on_need = body need_scope on_need in
  let bad_scope = new_scope () in
  let reason = bind bad_scope (reason, Types.parse_failure) in
  let offset = bind bad_scope (offset, Initial.int) in
  let on_bad = body bad_scope on_bad in
  exp_node
    (Parse
       { subject; layout; used; on_done; need; on_need; reason; offset; on_bad })
    result span

and infer_application cx env span func arg =
  let func = infer_exp cx env func in
  let arg = infer_exp cx env arg in
  infer_apply cx span func arg

(* A build: [name], as written, means [destination], and [arg] must be its
   builder shape, the region or writer first where the destination takes
   one.  The whole application is one node; no other shape, and no other
   use of the name, has a meaning. *)
and infer_build cx env span ~name destination (arg : Ast.exp) =
  let target expected place =
    let (place : pending_exp) = infer_exp cx env place in
    unify cx place.span Build_target ~expected ~found:place.ty;
    place
  in
  let misused () = fail span (Build_function_misused { name; destination }) in
  let builder_of (builder : Ast.exp) =
    match builder.desc with
    | Bits segments -> (builder.span, segments)
    | Literal _ | Name _ | Operator _ | Selector _ | Tuple _ | Sequence _
    | List _ | Record _ | Let _ | Val_star _ | Apply _ | Infix _
    | Constraint _ | Andalso _ | Orelse _ | If _ | While _ | Case _ | Fn _
    | Region _ | At _ | Parse _ ->
        misused ()
  in
  (* The place and the builder of a destination that takes a place. *)
  let placed make expected =
    match arg.desc with
    | Tuple [ place; builder ] ->
        let builder = builder_of builder in
        (make (target expected place), builder)
    | Tuple _ | Literal _ | Name _ | Operator _ | Selector _ | Sequence _
    | List _ | Record _ | Let _ | Val_star _ | Apply _ | Infix _
    | Constraint _ | Andalso _ | Orelse _ | If _ | While _ | Case _ | Fn _
    | Region _ | At _ | Bits _ | Parse _ ->
        misused ()
  in
  let typed, (builder_span, segments) =
    match destination with
    | Bytes_heap -> (Build_form.Bytes_heap, builder_of arg)
    | Bytes_in () -> placed (fun r -> Build_form.Bytes_in r) Types.region
    | Bits_in () -> placed (fun r -> Build_form.Bits_in r) Types.region
    | Writer () -> placed (fun w -> Build_form.Writer w) Types.writer
  in
  let segments =
    infer_builder cx env builder_span
      ~whole_bytes:(Build_form.whole_bytes destination)
      segments
  in
  let ty =
    match typed with
    | Bytes_in _ | Bytes_heap -> Initial.bytes
    | Bits_in _ -> Initial.bits
    | Writer _ -> Initial.result Initial.unit Types.build_error
  in
  exp_node (Build { destination = typed; segments }) ty span

(* The segments of a builder at [span], each term typed as the type its
   field binds in a pattern and each size name as [int] where inference
   has not fixed its type yet.  The layout check reads each name in scope
   at its type; it reads a name whose type is still open, and a build
   function's, at no type, so that typing the term or size here fixes the
   one and refuses the other with its own diagnostic. *)
and infer_builder cx env span ~whole_bytes segments =
  let lookup name =
    match Env.find env name with
    | Some (Value { scheme; _ }) when open_monomorphic scheme -> None
    | Some (Build _) -> None
    | Some (Value _ | Constructor _ | Constructor_value _ | Primitive _) | None
      ->
        layout_lookup cx env name
  in
  (* A build has every value before it starts and makes its checks in
     field order, so its schedule gives nothing but the static widths. *)
  let schedule =
    accept_layout ~span
      (Bit_layout_check.check (Builder { whole_bytes }) ~lookup ~span segments)
  in
  let rec fix_size (size : Ast.size) =
    match size.desc with
    | Size_literal _ -> ()
    | Size_name name -> (
        match Env.find env name with
        | Some (Value { scheme; _ }) when open_monomorphic scheme ->
            unify cx size.span Builder_term ~expected:Initial.int
              ~found:scheme.body
        | Some (Value _ | Constructor _ | Constructor_value _ | Primitive _) ->
            ()
        | Some (Build destination) ->
            fail size.span (Build_function_misused { name; destination })
        | None -> fail size.span Unbound_name)
    | Size_operation { left; right; _ } ->
        fix_size left;
        fix_size right
  in
  let segment index (segment : Ast.exp Ast.segment) : pending_exp Typed_tree.build_segment =
    let operand_span = segment.term.span in
    let operand (e : Ast.exp) =
      let (e : pending_exp) = infer_exp cx env e in
      (match Bit_layout_check.field_type segment with
      | Some expected -> unify cx e.span Builder_term ~expected ~found:e.ty
      | None -> Internal_error.at operand_span "an operand of a pad field");
      Typed_tree.Build_operand e
    in
    let operand =
      match segment.term.desc with
      | Term_name name ->
          operand { desc = Name { qualifiers = []; name }; span = operand_span }
      | Term_expression e -> operand e
      | Term_literal (Integer_term { negative; magnitude }) ->
          Build_literal { negative; magnitude }
      | Term_literal (Word_term magnitude) ->
          Build_literal { negative = false; magnitude }
      | Term_skip -> Build_zeros
      | Term_literal (Real_term _ | Char_term _) | Term_pin _ | Term_string ->
          Internal_error.at operand_span "an accepted builder term is no term"
    in
    (match segment.format.desc with
    | Run_format { size; _ } -> Option.iter fix_size size
    | Integer_format _ -> ());
    {
      operand;
      field_format = bit_format cx env [] segment.format.desc;
      static_width = Bit_layout_check.static_width schedule index;
      operand_span;
      field_format_span = segment.format.span;
    }
  in
  List.mapi segment segments

(* A known function or a primitive named here takes the marks expected of
   it on its spine, unless [opened] is false: the definition of a
   top-level alias, which keeps the declared marks so that a signature
   specifying the alias meets them by equality; each use of the alias
   opens them instead. *)
and infer_name ?(opened = true) cx env span long_name =
  let open_spine ty ~arguments =
    if opened then Types.open_positions cx.types ~at:span ty ~arguments else ty
  in
  match lookup cx span env long_name with
  | Some (Value { var; scheme }) ->
      note_service cx span var;
      let ty = instantiate cx span scheme in
      let ty =
        match known_arguments cx var with
        | Some arguments -> open_spine ty ~arguments
        | None -> ty
      in
      exp_node (Var var) ty span
  | Some (Constructor { con; scheme } | Constructor_value { con; scheme }) ->
      exp_node (Con con) (instantiate cx span scheme) span
  | Some (Primitive primitive) ->
      let ty = primitive_type cx span primitive in
      exp_node (Operation primitive) (open_spine ty ~arguments:1) span
  | Some (Build destination) ->
      fail span (Build_function_misused { name = spelled long_name; destination })
  (* The unsigned [fromLarge], [Vector.maxLen], [Time.now], and [compare],
     [sign] and [fromLarge] on floats are refused by leaving them unbound, with a
     diagnostic that names the replacement (tracker
     refused_basis_name_by_spelling). *)
  | None -> (
      match refused_float_name long_name with
      | Some problem -> fail span problem
      | None ->
          if
            (not (List.is_empty long_name.qualifiers))
            && String.equal long_name.name "fromLarge"
          then fail span Unbound_from_large
          else if
            String.equal long_name.name "maxLen"
            && List.equal String.equal long_name.qualifiers [ "Vector" ]
          then fail span Unbound_vector_max_len
          else if
            String.equal long_name.name "now"
            && List.equal String.equal long_name.qualifiers [ "Time" ]
          then fail span Unbound_time_now
          else fail span Unbound_name)

and infer_list cx env span exps =
  let element = fresh cx in
  let exps = List.map (infer_exp cx env) exps in
  List.iter
    (fun (e : pending_exp) ->
      unify cx e.span List_elements ~expected:element ~found:e.ty)
    exps;
  exp_node (List exps) (Initial.list element) span

and infer_record cx env span fields =
  check_distinct_labels fields;
  let fields =
    List.map
      (fun ({ label; value } : Ast.exp Ast.field) ->
        { Typed_tree.label; value = infer_exp cx env value })
      fields
  in
  let record_ty =
    Types.record
      (List.map
         (fun ({ label; value } : (Ast.label, pending_exp) Typed_tree.field) ->
           (label, value.ty))
         fields)
  in
  exp_node (Record fields) record_ty span

(* [#lab e]: the type of [e] is a record or tuple type with the field
   [lab], pending until the declaration fixes it. *)
and infer_selection cx env span ~selector_span label record =
  let record = infer_exp cx env record in
  let field_ty = fresh cx in
  let selected =
    Types.pending_record cx.types
      { selector = Field_selector label; selection_span = selector_span }
      [ (label, field_ty) ]
  in
  unify cx record.span Selected_record ~expected:selected ~found:record.ty;
  exp_node (Select { label; record }) field_ty span

(* [#lab] not applied: [fn record => #lab record], as SML defines it; the
   binder [record] is one no source name refers to. *)
and infer_selector cx span label =
  let field_ty = fresh cx in
  let record_ty =
    Types.pending_record cx.types
      { selector = Field_selector label; selection_span = span }
      [ (label, field_ty) ]
  in
  let var = Value_var.fresh cx.vars "record" span in
  let record = exp_node (Var var) record_ty span in
  let rule : pending_rule =
    {
      pat = pat_node (Pat_bind var) record_ty span;
      guard = None;
      body = exp_node (Select { label; record }) field_ty span;
    }
  in
  exp_node (Fn [ rule ]) (open_arrow cx ~domain:record_ty ~range:field_ty) span

and infer_let cx env span decs body =
  let decs, bindings = infer_decs cx env decs in
  let body = infer_exp cx (Env.extend env bindings) body in
  exp_node (Let { decs; body }) body.ty span

(* Where the value of [exp] is written: through the body of a [let] and
   the last expression of a sequence, so a refusal of what follows a
   [val*] points at the next [val*] or the body, not at a declaration
   between them. *)
and value_span (exp : pending_exp) =
  match exp.desc with
  | Let { body; _ } -> value_span body
  | Sequence parts -> (
      match List.rev parts with
      | last :: _ -> value_span last
      | [] -> exp.span)
  | Region_block { body; _ } -> value_span body
  | Literal _ | Var _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
  | List _ | Apply _ | Andalso _ | Orelse _ | If _ | While _ | Case _ | Fn _
  | At _ | Build _ | Parse _ ->
      exp.span

(* [val* p = e] and what it scopes over, [rest], checked as written, so each
   refusal names [val*]: [e] is a [(t, err) result], [p] a pattern of [t]
   whose variables are monomorphic, as a [case] rule's are, and [rest] a
   [(t', err) result], the same [err].  The tree is the [case] the declaration
   means (Typed_tree.written_case), with the initial [result]'s constructors
   whatever the program binds under their names, so no later stage meets a
   [val*]. *)
and infer_val_star cx env span pattern definition rest =
  let definition = infer_exp cx env definition in
  let ok = fresh cx in
  let error = fresh cx in
  unify_or cx definition.span Val_star_definition
    ~expected:(Initial.result ok error)
    ~found:definition.ty
    ~mismatch:(fun _ -> Val_star_not_result definition.ty);
  let scope = new_scope () in
  let pattern = infer_pat cx env scope pattern in
  unify cx pattern.span Val_star_pattern ~expected:ok ~found:pattern.ty;
  let rest = infer_exp cx (Env.extend env (checked_bindings cx scope)) rest in
  unify_or cx (value_span rest) Val_star_rest
    ~expected:(Initial.result (fresh cx) error)
    ~found:rest.ty
    ~mismatch:(fun _ ->
      match Types.view rest.ty with
      | Constructed { tycon; args = [ _; found ] }
        when Types.same_tycon tycon (Builtin Result) ->
          Val_star_error_types { passed = error; found }
      | Constructed _ | Variable _ | Function _ | Tuple _ | Record _ ->
          Val_star_rest_not_result rest.ty);
  let passed = Value_var.fresh cx.vars "error" span in
  let ok_rule : pending_rule =
    {
      pat =
        pat_node
          (Pat_con { con = Constructor.ok; arg = Some pattern })
          definition.ty
          pattern.span;
      guard = None;
      body = rest;
    }
  in
  let err_rule : pending_rule =
    {
      pat =
        pat_node
          (Pat_con
             {
               con = Constructor.err;
               arg = Some (pat_node (Pat_bind passed) error span);
             })
          definition.ty
          span;
      guard = None;
      body =
        exp_node
          (Apply
             {
               func =
                 exp_node
                   (Con Constructor.err)
                   (Types.arrow ~domain:error ~range:rest.ty)
                   span;
               arg = exp_node (Var passed) error span;
             })
          rest.ty
          span;
    }
  in
  exp_node
    (Case
       {
         subject = definition;
         rules = [ ok_rule; err_rule ];
         written = Val_star_declaration;
       })
    rest.ty
    span

(* Application: the function's type is [domain -> range], and the
   argument's type is [domain]. *)
and infer_apply cx span (func : pending_exp) (arg : pending_exp) =
  let domain = fresh cx in
  let range = fresh cx in
  unify cx func.span Applied_function
    ~expected:(open_arrow cx ~domain ~range)
    ~found:func.ty;
  unify cx arg.span Application_argument ~expected:domain ~found:arg.ty;
  exp_node (Apply { func; arg }) range span

(* [a op b] applies the operator to the pair [(a, b)]. *)
and infer_infix cx env span operator left right =
  let func = infer_operator cx span operator in
  let left = infer_exp cx env left in
  let right = infer_exp cx env right in
  let pair_ty = Types.tuple [ left.ty; right.ty ] in
  let pair = exp_node (Tuple [ left; right ]) pair_ty span in
  infer_apply cx span func pair

and infer_boolean_operands cx env (role : Type_error.role) left right =
  let left = infer_exp cx env left in
  unify cx left.span role ~expected:Initial.bool ~found:left.ty;
  let right = infer_exp cx env right in
  unify cx right.span role ~expected:Initial.bool ~found:right.ty;
  (left, right)

and infer_if cx env span condition consequent alternative =
  let condition = infer_exp cx env condition in
  unify cx condition.span If_condition
    ~expected:Initial.bool
    ~found:condition.ty;
  let consequent = infer_exp cx env consequent in
  let alternative = infer_exp cx env alternative in
  unify cx alternative.span If_branches
    ~expected:consequent.ty
    ~found:alternative.ty;
  exp_node (If { condition; consequent; alternative }) consequent.ty span

and infer_while cx env span condition body =
  let condition = infer_exp cx env condition in
  unify cx condition.span While_condition
    ~expected:Initial.bool
    ~found:condition.ty;
  let body = infer_exp cx env body in
  exp_node (While { condition; body }) Initial.unit span

(* A region block binds its name, of type [region], in its body, whose
   value is the block's.  Where the name may then stand is Region_check's,
   once the declaration's types are known. *)
and infer_region cx env span region limit body =
  let limit = infer_limit cx env limit in
  let var = Value_var.fresh cx.vars region span in
  let body_env =
    Env.extend env [ value_binding region var (Types.monomorphic Types.region) ]
  in
  let body = infer_exp cx body_env body in
  exp_node (Region_block { region = var; limit; body }) body.ty span

(* The limit of a region block: any expression of an integer type, typed
   where the block stands, before its region is in scope.  Lowering reads
   its value as a count of bytes. *)
and infer_limit cx env (limit : Ast.exp) =
  let typed = infer_exp cx env limit in
  unify cx limit.span Region_limit
    ~expected:(Types.overloaded cx.types { site = Region_limit; span = limit.span })
    ~found:typed.ty;
  typed

(* [e at r]: [e] builds an object where it is written, a constructor or
   [ref] applied, or a [fn]; anything else has no storage of its own to
   place.  Whether a constructor builds an object at all is decided on
   each monomorphic instance, by the stage that lays objects out. *)
and infer_at cx env span exp region =
  let placed = infer_exp cx env exp in
  (match placed.desc with
  | Fn _ -> ()
  | Apply _ when is_construction placed -> ()
  | Literal _ | Var _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
  | Sequence _ | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _
  | While _ | Case _ | Region_block _ | At _ | Build _ | Parse _ ->
      fail span (Region At_no_object));
  match Env.find env region with
  | Some (Value { var; scheme }) ->
      unify cx span At_region ~expected:Types.region
        ~found:(instantiate cx span scheme);
      exp_node (At { exp = placed; region = var }) placed.ty span
  | Some (Constructor _ | Constructor_value _ | Primitive _ | Build _) | None ->
      fail span (Region (At_not_region region))

and infer_case cx env span subject rules =
  let subject = infer_exp cx env subject in
  let result = fresh cx in
  let rules =
    infer_rules cx env ~param:subject.ty ~result
      ~pattern:(infer_pat cx env) rules
  in
  exp_node (Case { subject; rules; written = Case_expression }) result span

(* Each rule's pattern is a parameter, so the marks written on it are the
   function type's. *)
and infer_fn cx env span rules =
  let param = fresh cx in
  let result = fresh cx in
  let param_marks = Types.open_marks cx.types param in
  let parameter scope pat =
    let pat, marks = infer_param cx env scope pat in
    unify_position cx pat.span Match_patterns ~expected:(param, param_marks)
      ~found:(pat.ty, marks);
    pat
  in
  let rules = infer_rules cx env ~param ~result ~pattern:parameter rules in
  let fn_ty =
    Types.marked_arrow ~domain:(param, param_marks)
      ~range:(result, Types.open_marks cx.types result)
  in
  exp_node (Fn rules) fn_ty span

(* A match: every pattern has the type [param] and every body [result];
   a guard sees the variables of its pattern, as the body does.  [pattern]
   types a rule's pattern in its scope. *)
and infer_rules cx env ~param ~result ~pattern rules =
  List.map
    (fun ({ pat; guard; body } : Ast.rule) ->
      let scope = new_scope () in
      let pat = pattern scope pat in
      unify cx pat.span Match_patterns ~expected:param ~found:pat.ty;
      let body_env = Env.extend env (checked_bindings cx scope) in
      let guard = Option.map (infer_guard cx body_env) guard in
      let body = infer_exp cx body_env body in
      unify cx body.span Match_bodies ~expected:result ~found:body.ty;
      { Typed_tree.pat; guard; body })
    rules

(* A guard is a [bool]. *)
and infer_guard cx env guard =
  let guard = infer_exp cx env guard in
  unify cx guard.span Guard ~expected:Initial.bool ~found:guard.ty;
  guard

and infer_decs cx env decs =
  let typed, bindings = sequence (infer_dec cx) env decs in
  (List.concat typed, bindings)

(* A declaration's node, if anything after typing reads one: a [type] or
   an [open] leaves none, as a structure leaves none (infer_structures),
   because typing expanded or resolved every name it declares. *)
and infer_dec ?(item = false) cx env (dec : Ast.dec) :
    pending_dec list * Env.binding list =
  let span = dec.span in
  let node (typed, bindings) = ([ typed ], bindings) in
  match dec.desc with
  | Val { tyvars; recursive = false; bindings } ->
      node (infer_val ~item cx env span (distinct_listed span tyvars) bindings)
  | Val { tyvars; recursive = true; bindings } ->
      let functions = List.map val_rec_function bindings in
      node (infer_group cx env span (distinct_listed span tyvars) functions)
  | Fun { annotations; tyvars; functions } ->
      let functions = List.map (fun_function span annotations) functions in
      let typed, bindings =
        infer_group cx env span (distinct_listed span tyvars) functions
      in
      (match typed.desc with
      | Fun { functions; generalized = _ } ->
          List.iter
            (fun (binding : _ Typed_tree.function_binding_of) ->
              match binding.clauses with
              | clause :: _ ->
                  cx.fun_binders <-
                    Var_map.add binding.var
                      (List.length clause.desc.params)
                      cx.fun_binders
              | [] -> ())
            functions
      | Val _ | Datatype _ | Local _ ->
          Internal_error.at span "a fun declaration typed as no group");
      node (typed, bindings)
  | Type bindings ->
      check_distinct Duplicate_type_name (type_names bindings);
      ([], List.map (abbreviation cx env) bindings)
  | Datatype { datatypes; withtypes } ->
      node (infer_datatype cx env span datatypes withtypes)
  | Datatype_replication replication ->
      ([], infer_replication cx env replication)
  | Local { hidden; visible } ->
      node (local_dec ~decs:(infer_decs cx) env span hidden visible)
  | Open paths -> ([], List.map (open_structure cx env) paths)
  | Structure _ -> fail span Nested_structure
  | Signature _ ->
      Internal_error.at span "the grammar reads a signature below the top level"

(* [val p1 = e1 and p2 = e2]: each definition sees the environment before
   the declaration, and no name is bound twice across the bindings. *)
and infer_val ~item cx env span listed bindings =
  let results = List.map (infer_val_binding ~item cx env listed) bindings in
  let added = List.concat_map snd results in
  check_distinct_names span added;
  ({ desc = Val (List.map fst results); span }, added)

(* One binding of a [val]: SML's rule for [valbind], with the value
   restriction deciding whether the pattern's variables generalize.  At
   [item] level a definition that is a bare name keeps that name's
   declared marks (infer_name). *)
and infer_val_binding ~item cx env listed
    ({ pattern; definition } : Ast.val_binding) =
  let written_definition = definition in
  let scope = new_scope () in
  let occurring =
    Unguarded.union [ Unguarded.pat pattern; Unguarded.exp definition ]
  in
  (* Both at the inner level: the pattern's variables are the binding's
     own, generalizable with the definition's, and so are the type
     variables it binds. *)
  let bound, (pattern, definition) =
    Types.with_inner_level cx.types (fun () ->
        with_type_variables cx ~listed occurring (fun () ->
            let definition =
              infer_exp ~opened:(not item) cx env definition
            in
            let pattern = infer_pat cx env scope pattern in
            unify cx pattern.span Val_pattern
              ~expected:pattern.ty
              ~found:definition.ty;
            check_subjects cx scope;
            (pattern, definition)))
  in
  if item then note_constant cx pattern written_definition;
  let generalizable = nonexpansive definition in
  (match (generalizable, pattern.desc) with
  | false, Pat_bind var -> cx.kept <- var :: cx.kept
  | true, _
  | ( false,
      ( Pat_wildcard | Pat_literal _ | Pat_con _ | Pat_tuple _ | Pat_record _
      | Pat_list _ | Pat_as _ | Pat_bits _ ) ) ->
      ());
  let generalization =
    close cx definition.span ~generalizable [ pattern.ty ]
  in
  check_type_variables cx bound
    (List.map (fun { var_ty; _ } -> var_ty) scope.bound);
  let typed : pending_val_binding =
    { pattern; definition; generalized = Types.generalized generalization }
  in
  (typed, generalized_bindings generalization scope)

(* A recursive group: every function is bound, at its one monomorphic
   type, in the bodies of all of them; the group generalizes once all are
   typed. *)
and infer_group cx env span listed functions =
  check_distinct_functions functions;
  let bound, (members, typed) =
    Types.with_inner_level cx.types (fun () ->
        with_type_variables cx ~listed (group_type_variables functions)
          (fun () ->
            let members = List.map (group_member cx env) functions in
            let group_env =
              Env.extend env
                (List.map
                   (fun member ->
                     member_binding member (Types.monomorphic member.member_ty))
                   members)
            in
            (members, List.map (infer_function cx group_env) members)))
  in
  let member_tys = List.map (fun member -> member.member_ty) members in
  let generalization = close cx span ~generalizable:true member_tys in
  check_type_variables cx bound member_tys;
  let bindings =
    List.map
      (fun member ->
        member_binding member (Types.scheme generalization member.member_ty))
      members
  in
  ( {
      Ast.desc =
        Typed_tree.Fun
          {
            functions = typed;
            generalized = Types.generalized generalization;
          };
      span;
    },
    bindings )

and member_binding member scheme =
  value_binding member.source.function_name member.member_var scheme

and group_member cx env source =
  let param_tys = List.init source.arity (fun _ -> fresh cx) in
  let result_ty = fresh cx in
  let param_marks = List.map (Types.open_marks cx.types) param_tys in
  let result_marks = Types.open_marks cx.types result_ty in
  let member_var =
    new_binder cx env source.function_span source.function_name
  in
  {
    source;
    member_var;
    param_tys;
    param_marks;
    result_ty;
    result_marks;
    member_ty =
      curried cx (List.combine param_tys param_marks) (result_ty, result_marks);
  }

and infer_function cx env member : pending_function_binding =
  {
    var = member.member_var;
    function_ty = member.member_ty;
    clauses =
      List.map (infer_clause cx env member) member.source.source_clauses;
    annotations = member.source.source_annotations;
  }

(* A clause: its parameters bind distinct variables, each parameter has
   the function's type for its position, and the body its result type. *)
and infer_clause cx env member (clause : source_clause Ast.node) =
  let scope = new_scope () in
  if List.compare_lengths clause.desc.source_params member.param_tys <> 0 then
    Internal_error.at clause.span "a clause of the wrong arity";
  let params =
    List.map2
      (fun param (param_ty, param_marks) ->
        let param, marks = infer_param cx env scope param in
        unify_position cx param.span Clause_parameter
          ~expected:(param_ty, param_marks) ~found:(param.ty, marks);
        param)
      clause.desc.source_params
      (List.combine member.param_tys member.param_marks)
  in
  let body_env = Env.extend env (checked_bindings cx scope) in
  let clause_guard =
    Option.map (infer_guard cx body_env) clause.desc.source_guard
  in
  let body = infer_exp cx body_env clause.desc.source_body in
  Option.iter
    (fun result_ty ->
      let written, marks = annotated_position cx env result_ty in
      unify cx body.span Annotation ~expected:written ~found:body.ty;
      unify_position cx body.span Clause_result
        ~expected:(member.result_ty, member.result_marks)
        ~found:(written, marks))
    clause.desc.source_result_ty;
  unify cx body.span Clause_result ~expected:member.result_ty ~found:body.ty;
  {
    Ast.desc = { Typed_tree.params; clause_guard; clause_body = body };
    span = clause.span;
  }

(* Top-level declarations *)

let settle_pending cx =
  match Types.settle_pending cx.types with
  | Settled -> ()
  | No_default { site; span } -> (
      match site with
      | Bit_subject -> fail span Bit_subject_open
      | Overloaded _ | Integer_literal | Word_literal | Float_literal
      | Region_limit ->
          fail span Equality_open)
  | Record_unknown { selector; selection_span } ->
      fail selection_span (Record_unknown selector)

(* A binding the declaration makes visible: its type may hold no variable
   its scheme leaves free.  A structure the binding names or opens makes each of
   its own bindings visible.  A [local] may declare a structure, whose
   items then close with the [local], and name or open it in its visible
   part, so the check descends into each structure this declaration
   declared (cx.declared, by identity: an alias or [open] gives the very
   environment the body made).  A structure an earlier declaration
   declared was checked when its items closed and is passed over.  Its
   answer does not depend on the path that reached it, so each structure
   is descended into once and then dropped from cx.declared: aliases
   reaching one structure many times cost one visit.  The work bound is
   charged the length of each search of cx.declared and the size of each
   structure descended into, as [open] is charged.  A hidden binder of a
   [local] needs no check: a free variable in it reaches a visible
   binding or no binder at all.  [declaration_span] is for a bound met in
   the descent. *)
let rec check_visible cx declaration_span (binding : Env.binding) =
  match binding with
  | Value_name { entry = Value { var; _ }; _ } when is_service cx var -> ()
  | Value_name { entry = Value { var; scheme }; _ } ->
      let span = Value_var.span var in
      if within span (Types.undetermined cx.types scheme.body) then
        fail
          span
          (Undetermined_binding
             {
               ty = scheme.body;
               kept_application = List.exists (Value_var.equal var) cx.kept;
             })
  | Structure_name { structure; name = _ } | Opened structure ->
      let charge steps =
        within declaration_span (Types.charge cx.types steps)
      in
      charge (List.length cx.declared);
      if List.memq structure cx.declared then begin
        cx.declared <- List.filter (fun s -> s != structure) cx.declared;
        charge (Env.size structure);
        List.iter (check_visible cx declaration_span) (Env.bindings structure)
      end
  | Value_name
      { entry = Constructor _ | Constructor_value _ | Primitive _ | Build _; _ }
  | Type_name _ ->
      ()

(* The marks the unifications since the last close met, solved, those
   [held] holds left open for a later close: the first clash is refused.
   Matching unifies a specification's type, expected, with its binder's,
   and comes after every unification the structure's items made, so a
   clash noted at a specification sets the specification's mark against
   one the binding fixed.  When every binder matched at the clash's
   specification was bound by [val], the diagnostic names the ways out a
   [val] has if the binder's own item fixed the mark, else where the mark
   was fixed; a clash over a binder of [fun], which can be only inside
   the type a position holds, gets the plain diagnostic. *)
let close_marks cx span ~held =
  let matched = cx.matched_values in
  cx.matched_values <- [];
  match within span (Types.close_declaration cx.types ~held) with
  | None -> ()
  | Some
      {
        clash_span;
        position;
        expected_mark;
        found_mark;
        variable_typed;
        fixed_at;
      } ->
      let at_clash =
        List.filter (fun matched -> Span.equal matched.at clash_span) matched
      in
      let fixed_by_own_item = function
        | Some item -> Option.fold ~none:true ~some:(Span.contains item) fixed_at
        | None -> false
      in
      let problem : Type_error.problem =
        match at_clash with
        | { name; own_item; _ } :: _
          when (not variable_typed)
               && List.for_all (fun matched -> matched.by_val) at_clash ->
            let name = Qualified_name.spelled name in
            let specified_mark = expected_mark and binding_mark = found_mark in
            if fixed_by_own_item own_item then
              Val_marks_not_matching
                { name; position; specified_mark; binding_mark }
            else
              Val_marks_fixed_before
                { name; position; specified_mark; binding_mark; fixed_at }
        | _ ->
            Marks_differ { position; expected_mark; found_mark; variable_typed }
      in
      fail clash_span problem

(* The binders among an item's [bindings] that the body's signature
   names, held: their marks wait for the matching, as the specification
   is the type expected of the binding it names.  A binding of a name the
   body holds lets the earlier binder's marks go, since that binder meets
   no specification. *)
let hold_binders cx span bindings =
  let body = cx.body in
  let let_go = ref [] in
  let shadow name =
    match Names.find_opt name body.binders with
    | Some earlier ->
        let_go := earlier.held_ty :: !let_go;
        body.binders <- Names.remove name body.binders
    | None -> ()
  in
  let hold name var ty =
    let closed_before = within span (Types.marks_closed cx.types ty) in
    body.binders <-
      Names.add name
        { held_var = var; held_ty = ty; item = span; closed_before }
        body.binders;
    (name, var, ty)
  in
  let candidates =
    List.filter_map
      (fun (binding : Env.binding) ->
        match binding with
        | Value_name { name; entry } -> (
            shadow name;
            match entry with
            | Value { var; scheme } when Name_set.mem name body.specified ->
                Some (hold name var scheme.body)
            | Value _ | Constructor _ | Constructor_value _ | Primitive _
            | Build _ ->
                None)
        | Opened structure ->
            Names.iter
              (fun name _ ->
                if Option.is_some (Env.find structure name) then shadow name)
              body.binders;
            None
        | Structure_name _ | Type_name _ -> None)
      bindings
  in
  (* A later binding of the same item, in a [local]'s visible part, can
     shadow a binder held before it: only the binders still current wait. *)
  let held =
    List.filter_map
      (fun (name, var, ty) ->
        match Names.find_opt name body.binders with
        | Some binder when Value_var.equal binder.held_var var -> Some ty
        | Some _ | None -> None)
      candidates
  in
  within span (Types.release cx.types !let_go);
  held

(* Signatures.  A signature is elaborated at each ascription ([seal]),
   since under [:>] each of its abstract types is a new one there, and
   once where it is declared, so a signature no structure ascribes is
   checked too ([declare_signatures]).  Its specifications are elaborated
   in order, each type and structure specification visible to those after
   it, in two environments at once ([elaborate_specifications]): the
   client's, where an abstract type is the new type
   Types.declare_abstract makes under [:>] and the structure's own
   definition under [:], and the realized one, where it is always the
   structure's own definition.  A [datatype] specification is read the
   same way: the structure's own datatype when realized, and for the
   client that datatype under [:] and a new type under [:>], as SML's
   opaque ascription makes it, whose constructors are the datatype's and
   which admits [=] as the datatype does.  [include] adds the specifications
   of a signature as elaborated where that signature is declared, and a
   [structure] specification holds those of its signature, met by the
   structure that the ascribed one declares under its name.  Matching
   reads the realized forms, as the Definition's signature matching does
   for the specifications read here: each specified value is declared,
   and its specified type is an instance of the scheme it is declared
   with; each specified type is declared, a manifest one with the
   specified definition, an abstract one with as many parameters, and an
   [eqtype] with a definition [=] admits; each specified datatype is a
   datatype the structure declares, or one that an already sealed
   structure exports, with exactly the constructors listed, each at the
   type specified, and one a replication specifies is the very datatype
   the replication names; each specified structure is declared and matches
   its signature.  The ascribed structure binds only what the signature
   specifies, at the client's forms, so a client sees exactly the
   signature: through [:>], an abstract type or a datatype specified by its
   constructors is equal only to itself in every unification, while a
   replication's keeps the identity it names.  It binds each value to the
   structure's own binder, each constructor that meets a value specification as a
   value no pattern names (Env.Constructor_value), and each constructor
   of a specified datatype as the constructor it is: a use of any of them
   is a use of the structure's own at an instance of the specified
   scheme, and ascription leaves no node in the typed tree. *)

(* How the types a signature specifies get their definitions where it is
   elaborated: each gets the definition a client sees and the realized
   one, an abstract type from [of_abstract], a datatype from
   [of_datatype], which gives also the constructor each of [constructors]
   specifies and reads [env], the realized environment the specification
   stands in.  [inside] is the realizer of the types that the [structure]
   specification of a name holds. *)
type realizer = {
  of_abstract :
    name:string ->
    parameters:string list ->
    admits_equality:bool ->
    Span.t ->
    Types.scheme * Types.scheme;
  of_datatype :
    env:Env.t ->
    name:string ->
    parameters:string list ->
    constructors:Ast.constructor_binding Ast.node list ->
    Span.t ->
    Types.scheme * Types.scheme * Constructor.t list;
  inside : Span.t -> string -> realizer;
}

(* The type or structure name a specification binds, as a client sees it
   or, with [realized], as the structure defines it; a value binds none. *)
let specified_binding ~realized = function
  | Specified_value _ -> None
  | Specified_type { name; definition; realized = realized_definition; _ } ->
      let definition = if realized then realized_definition else definition in
      Some (Env.abbreviation name definition)
  | Specified_datatype { name; meaning; realized = realized_meaning; _ } ->
      let meaning = if realized then realized_meaning else meaning in
      Some (Env.Type_name { name; meaning })
  | Specified_structure { name; client_scope; realized_scope; _ } ->
      let structure = if realized then realized_scope else client_scope in
      Some (Env.Structure_name { name; structure })

(* [client] and [realized], each with the names [specified] binds. *)
let bind_specified (client, realized) specified =
  let bind env ~realized =
    Env.extend env (List.filter_map (specified_binding ~realized) specified)
  in
  (bind client ~realized:false, bind realized ~realized:true)

(* The name spaces of a signature, in each of which a name is specified
   once. *)
type name_space = Value_space | Type_space | Structure_space

(* The names [specified] gives its signature, each in its name space, at
   [at] when given (an [include]'s span), else at its own span. *)
let specified_names ?at specified =
  let place span = Option.value at ~default:span in
  List.concat_map
    (function
      | Specified_value { name; span; _ } -> [ (Value_space, name, place span) ]
      | Specified_type { name; span; _ } -> [ (Type_space, name, place span) ]
      | Specified_datatype { name; span; constructors; _ } ->
          (Type_space, name, place span)
          :: List.map
               (fun { con; constructor_span; _ } ->
                 (Value_space, con.name, place constructor_span))
               constructors
      | Specified_structure { name; span; _ } ->
          [ (Structure_space, name, place span) ])
    specified

let check_specified_once names =
  List.iter
    (fun space ->
      check_distinct Duplicate_specification
        (List.filter_map
           (fun (name_space, name, span) ->
             if name_space = space then Some (name, span) else None)
           names))
    [ Value_space; Type_space; Structure_space ]

(* The steps of the work bound that one specified name costs.  Elaborating
   it, in both environments, takes the time and memory of about this many
   steps of a type's walk. *)
let specification_steps = 16

let charge_specified cx span ~names =
  within span (Types.charge cx.types (names * specification_steps))

(* How many names a specification itself declares, constructors and type
   parameters among them.  Those it does not write are charged where they
   are found: a value's type variables, the constructors and parameters of
   a replicated datatype, and the names an [include] brings; the
   specifications in a signature count for themselves. *)
let names_written (spec : Ast.specification Ast.node) =
  match spec.desc with
  | Val_spec _ | Datatype_replication_spec _ | Structure_spec _
  | Include_spec _ ->
      1
  | Type_spec types ->
      List.fold_left
        (fun names (t : Ast.type_specification Ast.node) ->
          names + 1 + List.length t.desc.spec_params)
        0 types
  | Datatype_spec datatypes ->
      List.fold_left
        (fun names (datatype : Ast.datatype_binding Ast.node) ->
          let { Ast.datatype_params; constructors; _ } = datatype.desc in
          names + 1
          + List.length datatype_params
          + List.length constructors)
        0 datatypes

(* A type written in a specification, with its type [variables], in
   [env]. *)
let specified_scheme cx env span variables ty =
  type_definition span variables (fun tyvars _ -> elaborate cx env tyvars ty)

let specify_value cx (client, realized) span name ty =
  let variables = List.map fst (Unguarded.ty ty) in
  charge_specified cx span ~names:(List.length variables);
  Specified_value
    {
      name;
      scheme = specified_scheme cx client span variables ty;
      realized = specified_scheme cx realized span variables ty;
      variables;
      span;
    }

let specify_type cx (client, realized) ~realize
    (t : Ast.type_specification Ast.node) =
  let { Ast.spec_params; spec_name; spec_definition } = t.desc in
  let definition, realized_definition, manifest =
    match spec_definition with
    | Manifest ty ->
        ( specified_scheme cx client t.span spec_params ty,
          specified_scheme cx realized t.span spec_params ty,
          true )
    | Abstract { admits_equality } ->
        let definition, realized =
          realize.of_abstract ~name:spec_name ~parameters:spec_params
            ~admits_equality t.span
        in
        (definition, realized, false)
  in
  Specified_type
    {
      name = spec_name;
      definition;
      realized = realized_definition;
      manifest;
      parameters = spec_params;
      span = t.span;
    }

(* A [datatype] specification group: each datatype has the definitions
   [realize] gives, bound before any constructor's argument is
   elaborated, so they may name each other; each constructor's scheme
   quantifies its datatype's parameters, as a declared constructor's
   does, and its result is the datatype as each environment sees it. *)
let specify_datatypes cx (client, realized) ~realize
    (datatypes : Ast.datatype_binding Ast.node list) =
  let realized_datatypes =
    List.map
      (fun (datatype : Ast.datatype_binding Ast.node) ->
        let { Ast.datatype_params; datatype_name; constructors } =
          datatype.desc
        in
        ( datatype,
          realize.of_datatype ~env:realized ~name:datatype_name
            ~parameters:datatype_params ~constructors datatype.span ))
      datatypes
  in
  let bind env pick =
    Env.extend env
      (List.map
         (fun ((datatype : Ast.datatype_binding Ast.node), definitions) ->
           Env.abbreviation datatype.desc.datatype_name (pick definitions))
         realized_datatypes)
  in
  let client = bind client (fun (definition, _, _) -> definition)
  and realized = bind realized (fun (_, realized, _) -> realized) in
  let specify
      ( (datatype : Ast.datatype_binding Ast.node),
        (definition, realized_definition, cons) ) =
    let { Ast.datatype_params; datatype_name; constructors } = datatype.desc in
    let schemes_in env definition =
      List.map2
        (fun con (c : Ast.constructor_binding Ast.node) ->
          let scheme =
            type_definition c.span datatype_params (fun tyvars variables ->
                let result =
                  within c.span (Types.apply cx.types definition variables)
                in
                match c.desc.argument with
                | None -> result
                | Some argument ->
                    Types.arrow
                      ~domain:(elaborate cx env tyvars argument)
                      ~range:result)
          in
          (con, scheme))
        cons constructors
    in
    let client_schemes = schemes_in client definition in
    let realized_schemes = schemes_in realized realized_definition in
    let meaning definition schemes : Env.type_meaning =
      { definition; constructors = Env.constructor_scope schemes }
    in
    Specified_datatype
      {
        name = datatype_name;
        meaning = meaning definition client_schemes;
        realized = meaning realized_definition realized_schemes;
        original = None;
        constructors =
          List.map2
            (fun (con, realized_scheme)
                 (c : Ast.constructor_binding Ast.node) ->
              {
                con;
                realized_scheme;
                datatype_parameters = datatype_params;
                constructor_span = c.span;
              })
            realized_schemes constructors;
        span = datatype.span;
      }
  in
  List.map specify realized_datatypes

(* Names for the parameters of a replication's datatype, which writes
   none: no diagnostic shows them, so all have one. *)
let unwritten_parameters (definition : Types.scheme) =
  List.map (fun _ -> "a") definition.quantified

(* A replication specifies the datatype it names in each environment, with
   that name's constructors. *)
let specify_replication cx (client, realized) span { Ast.replica; original } =
  let meaning = replicated cx client original in
  let realized = replicated cx realized original in
  charge_specified cx span
    ~names:
      (Env.size realized.constructors
      + List.length realized.definition.quantified);
  let datatype_parameters = unwritten_parameters realized.definition in
  Specified_datatype
    {
      name = replica;
      meaning;
      realized;
      original = Some original.desc;
      constructors =
        List.map
          (fun (con, realized_scheme) ->
            {
              con;
              realized_scheme;
              datatype_parameters;
              constructor_span = span;
            })
          (Env.constructors realized.constructors);
      span;
    }

(* The specifications a signature expression holds, with the
   environments they are elaborated in: written in place, [envs]; named,
   the one where that signature was declared, for both. *)
let signature_specifications cx envs
    (signature : Ast.signature_expression Ast.node) =
  match signature.desc with
  | Sig specifications -> (envs, specifications)
  | Signature_name name -> (
      match Names.find_opt name cx.signatures with
      | Some { written_in; specifications } ->
          ((written_in, written_in), specifications)
      | None -> fail signature.span Unbound_signature)

(* The specifications [specs] of one signature, elaborated in [envs], the
   client's environment and the realized one, each with the type and
   structure specifications before it; the bindings of one [type] group
   do not see each other, as in a [type] declaration, and those of one
   [datatype] group do.  A name is specified once in each name space, as in
   SML, one an [include] brings at the [include].  Each specification is
   charged for the names it writes before it is elaborated, so a chain of
   signatures that each hold the one before more than once meets the work
   bound.  The answer is the specifications, in order, and the types and
   structures they alone name, in each environment. *)
let rec elaborate_specifications cx envs ~realize
    (specs : Ast.specification Ast.node list) =
  let specify (envs, scopes, specified, names)
      (spec : Ast.specification Ast.node) =
    charge_specified cx spec.span ~names:(names_written spec);
    let added, at =
      match spec.desc with
      | Val_spec { value_name; value_ty } ->
          ([ specify_value cx envs spec.span value_name value_ty ], None)
      | Type_spec types ->
          (List.map (specify_type cx envs ~realize) types, None)
      | Datatype_spec datatypes ->
          (specify_datatypes cx envs ~realize datatypes, None)
      | Datatype_replication_spec replication ->
          ([ specify_replication cx envs spec.span replication ], None)
      | Structure_spec { spec_structure; spec_signature } ->
          let inner_envs, inner =
            signature_specifications cx envs spec_signature
          in
          let specified, (client_scope, realized_scope) =
            elaborate_specifications cx inner_envs
              ~realize:(realize.inside spec.span spec_structure)
              inner
          in
          ( [ Specified_structure
                {
                  name = spec_structure;
                  specified;
                  client_scope;
                  realized_scope;
                  span = spec.span;
                } ],
            None )
      | Include_spec included ->
          let inner_envs, inner = signature_specifications cx envs included in
          let specified, _ =
            elaborate_specifications cx inner_envs ~realize inner
          in
          (* The names are bound and checked again in this signature. *)
          charge_specified cx spec.span
            ~names:(List.length (specified_names specified));
          (specified, Some spec.span)
    in
    ( bind_specified envs added,
      bind_specified scopes added,
      List.rev_append added specified,
      List.rev_append (specified_names ?at added) names )
  in
  let _, scopes, specified, names =
    List.fold_left specify (envs, (Env.empty, Env.empty), [], []) specs
  in
  check_specified_once (List.rev names);
  (List.rev specified, scopes)

(* The names of the values the signature of [ascription] specifies,
   those an [include] brings included, none for no signature; an unbound
   signature name is refused when the body is matched, after its items.
   Each signature read is charged one step of the work bound: a chain of
   them is refused where it is declared, before it is read here. *)
let specified_values cx ascription =
  let rec values names (signature : Ast.signature_expression Ast.node) =
    within signature.span (Types.charge cx.types 1);
    let specifications =
      match signature.desc with
      | Sig specifications -> specifications
      | Signature_name name -> (
          match Names.find_opt name cx.signatures with
          | Some { specifications; _ } -> specifications
          | None -> [])
    in
    List.fold_left
      (fun names (specification : Ast.specification Ast.node) ->
        match specification.desc with
        | Val_spec { value_name; value_ty = _ } -> Name_set.add value_name names
        | Include_spec included -> values names included
        | Type_spec _ | Datatype_spec _ | Datatype_replication_spec _
        | Structure_spec _ ->
            names)
      names specifications
  in
  match ascription with
  | None -> Name_set.empty
  | Some (_, signature) -> values Name_set.empty signature

(* The types of a signature checked where it is declared, the same for
   both environments: each abstract type a new one, whose representation
   is never read, and each datatype a new one with the constructors
   specified.  What this elaboration makes is only checked, then dropped. *)
let unrealized cx =
  let rec realize =
    {
      of_abstract =
        (fun ~name ~parameters ~admits_equality _span ->
          let arity = List.length parameters in
          let unread = Types.generic_scheme ~arity (fun _ -> Types.tuple []) in
          let tycon =
            Types.declare_abstract cx.types
              ~name:Qualified_name.(inside root name)
              ~admits_equality ~exports_constructors:false unread
          in
          let definition =
            Types.generic_scheme ~arity (Types.constructed tycon)
          in
          (definition, definition));
      of_datatype =
        (fun ~env:_ ~name ~parameters ~constructors _span ->
          let arity = List.length parameters in
          let datatype =
            Types.declare_datatype cx.types ~name ~arity
              ~constructors:(List.map declared_constructor constructors)
          in
          let definition =
            Types.generic_scheme ~arity (Types.constructed (Datatype datatype))
          in
          (definition, definition, Constructor.of_datatype datatype));
      inside = (fun _span _name -> realize);
    }
  in
  realize

(* [signature A = ... and B = ...]: each body is elaborated before any of
   the names is bound, so the bindings do not see each other. *)
let declare_signatures cx env (bindings : Ast.signature_binding Ast.node list)
    =
  check_distinct Duplicate_signature_name
    (List.map
       (fun (binding : Ast.signature_binding Ast.node) ->
         (binding.desc.signature_name, binding.span))
       bindings);
  let declared =
    List.map
      (fun (binding : Ast.signature_binding Ast.node) ->
        let ((written_in, _) as envs), specifications =
          signature_specifications cx (env, env) binding.desc.signature_body
        in
        ignore
          (elaborate_specifications cx envs ~realize:(unrealized cx)
             specifications);
        (binding.desc.signature_name, { written_in; specifications }))
      bindings
  in
  List.iter
    (fun (name, signature) ->
      cx.signatures <- Names.add name signature cx.signatures)
    declared

(* One rigid variable for each variable a specification's scheme
   quantifies, named as written: no unification solves one, so the
   scheme applied to them is its type at every instance at once. *)
let rigid_parameters cx span names =
  List.map (fun name -> within span (Types.rigid cx.types name)) names

(* A value the structure declares with [declared] meets its
   specification [scheme] when the specified type, its variables rigid,
   unifies with an instance of [declared]: the specification is an
   instance of the declared scheme.  A variable of the declared type that
   no generalization quantified, which a [local] around the structure
   leaves open until it closes, may take a type the specification fixes,
   as SML's do, but never one of the specification's own variables: a
   value of one type cannot be every type.  The instance is one more use
   of the binder, under the rules on instantiating a type variable.  The
   marks of the two types meet in the unification, solved when the
   declaration closes; the rigid variables are not generalized, and
   Types.close_declaration solves the marks at a rigid variable as at a
   variable.  For a function declared with [arguments] arguments, the
   marks of its parameter and result positions meet none: there the
   specification is a contract its summary is checked against. *)
let match_value cx span name ~(declared : Types.scheme) ?arguments
    ~(shown : Types.t) (scheme : Types.scheme) variables =
  let specified_ty = shown and declared_ty = declared.body in
  let rigid = rigid_parameters cx span variables in
  let specified = within span (Types.apply cx.types scheme rigid) in
  let instance = List.map (fun _ -> Types.fresh cx.types) declared.quantified in
  let found = within span (Types.apply cx.types declared instance) in
  let found =
    match arguments with
    | None -> found
    | Some arguments -> Types.open_positions cx.types ~at:span found ~arguments
  in
  unify_or cx span Annotation ~expected:specified ~found ~mismatch:(fun _ ->
      Value_not_matching
        {
          name = Qualified_name.spelled name;
          specified = specified_ty;
          declared = declared_ty;
        });
  if
    List.exists
      (fun variable ->
        within span (Types.free_in cx.types variable [ declared.body ]))
      rigid
  then
    fail span
      (Value_not_generalized
         {
           name = Qualified_name.spelled name;
           specified = specified_ty;
           declared = declared_ty;
         });
  match Region_check.instance cx.types span instance with
  | Ok () -> ()
  | Error error -> raise (Failed error)

(* A type the structure declares with [declared] meets its specified
   [definition] when both take as many parameters and are one type at the
   same rigid parameters. *)
let match_arity span name ~(declared : Types.scheme) parameters =
  let specified = List.length parameters in
  let arity = List.length declared.quantified in
  if specified <> arity then
    fail span
      (Type_arity_not_matching
         { name = Qualified_name.spelled name; specified; declared = arity })

(* Two schemes of as many parameters are one type at the same rigid
   parameters; else [mismatch ()] is refused. *)
let match_schemes cx span ~(declared : Types.scheme) (specified : Types.scheme)
    parameters ~mismatch =
  let parameters = rigid_parameters cx span parameters in
  let expected = within span (Types.apply cx.types specified parameters) in
  let found = within span (Types.apply cx.types declared parameters) in
  unify_or cx span Annotation ~expected ~found ~mismatch:(fun _ -> mismatch ())

let match_type cx span name ~(declared : Types.scheme)
    (definition : Types.scheme) parameters =
  match_arity span name ~declared parameters;
  match_schemes cx span ~declared definition parameters
    ~mismatch:
      (fun () ->
        Type_not_matching
          {
            name = Qualified_name.spelled name;
            specified = definition.body;
            declared = declared.body;
          })

(* The datatype a type definition names, when it is one: by the
   datatype's own name, or by the type a signature gave it where it
   exported the datatype through [:>]. *)
let datatype_of (definition : Types.scheme) =
  match Types.view definition.body with
  | Constructed { tycon; args = _ } -> Types.constructed_datatype tycon
  | Variable _ | Function _ | Tuple _ | Record _ -> None

(* Whether [declared] is of another type than the [specified] one, which
   a diagnostic would print as [original], the specified one's name. *)
let namesake ~original (specified : Types.scheme) (declared : Types.scheme) =
  match (Types.view specified.body, Types.view declared.body) with
  | ( Constructed { tycon = specified; args = _ },
      Constructed { tycon = declared; args = _ } ) ->
      String.equal (Types.tycon_name declared) original
      && not (Types.same_tycon specified declared)
  | (Constructed _ | Variable _ | Function _ | Tuple _ | Record _), _ -> false

(* Whether a replication written in [env] that names [tycon] by its own
   name reaches it, with its constructors: no other type has taken the
   name there. *)
let replicable_by_name env tycon =
  match Env.find_type env (Types.tycon_name tycon) with
  | None -> false
  | Some { definition; constructors } -> (
      Env.size constructors > 0
      &&
      match Types.view definition.body with
      | Constructed { tycon = named; args = _ } -> Types.same_tycon named tycon
      | Variable _ | Function _ | Tuple _ | Record _ -> false)

(* The constructor of [datatype] that each of [constructors], a [datatype]
   specification's, names; every constructor of [datatype] is listed.
   [shown] names the datatype in a diagnostic. *)
let listed_constructors span ~shown datatype
    (constructors : Ast.constructor_binding Ast.node list) =
  let by_name =
    Names.of_list
      (List.map
         (fun (con : Constructor.t) -> (con.name, con))
         (Constructor.of_datatype datatype))
  in
  let listed (c : Ast.constructor_binding Ast.node) =
    let constructor = c.desc.constructor_name in
    match Names.find_opt constructor by_name with
    | Some con -> con
    | None ->
        fail c.span
          (Missing_constructor
             { datatype = Qualified_name.spelled shown; constructor })
  in
  let cons = List.map listed constructors in
  let unlisted =
    List.fold_left
      (fun unlisted (con : Constructor.t) -> Names.remove con.name unlisted)
      by_name cons
  in
  (match Names.min_binding_opt unlisted with
  | Some (constructor, _) ->
      fail span
        (Unspecified_constructor
           { datatype = Qualified_name.spelled shown; constructor })
  | None -> ());
  cons

(* A constructor of a specified datatype, met in [inner], the structure
   that declares the datatype: its name is that constructor there, of the
   type specified.  [shown] names the datatype in a diagnostic.  A
   constructor among those the structure's type name [brought] is there
   until a later declaration takes its name; an abbreviation of the
   datatype brought none, so there the name may have been another's all
   along. *)
let match_constructor cx inner ~shown ~brought
    { con; realized_scheme; datatype_parameters; constructor_span } =
  let refused problem = fail constructor_span problem in
  let datatype () = Qualified_name.spelled shown and constructor = con.name in
  match Env.find inner constructor with
  | Some (Constructor { con = found; scheme = declared })
    when Constructor.equal found con ->
      match_schemes cx constructor_span ~declared realized_scheme
        datatype_parameters
        ~mismatch:(fun () ->
          Constructor_not_matching
            {
              name = constructor;
              specified = realized_scheme.body;
              declared = declared.body;
            })
  | Some (Value _ | Constructor _ | Constructor_value _ | Primitive _ | Build _)
  | None
    when Option.is_some (Env.find brought constructor) ->
      refused (Hidden_constructor { datatype = datatype (); constructor })
  | Some (Constructor_value { con = found; _ }) when Constructor.equal found con
    ->
      refused (Missing_constructor { datatype = datatype (); constructor })
  | Some (Value _ | Constructor _ | Constructor_value _ | Primitive _ | Build _)
    ->
      refused (Other_constructor { datatype = datatype (); constructor })
  | None ->
      refused (Missing_constructor { datatype = datatype (); constructor })

(* [structure S : SIG = ...] or [structure S :> SIG = ...]: [structure]
   matches [signature], which is elaborated in the environment it was
   written in (for a signature named, the one at its declaration; written
   inline, [env], the one before the structure's declaration), and the
   result binds exactly what the signature specifies.  Under [ascription]
   [Opaque], each abstract type is a new one for clients; under
   [Transparent], the structure's own definition.  A specification inside
   a [structure] specification is met by the structure of that name inside
   the one its signature is matched with, which each step below holds as
   [inner]; diagnostics name it by its [path] from [structure]. *)
let seal cx env ~ascription ~structure_name ~structure_span ~held signature
    structure =
  let envs, specifications =
    signature_specifications cx (env, env) signature
  in
  let structure_inside ~path inner span name =
    match Env.find_structure inner [ name ] with
    | Some structure -> structure
    | None ->
        fail span
          (Missing_structure
             (Qualified_name.spelled (Qualified_name.inside path name)))
  in
  let declared_type ~path inner span name =
    match Env.find_type inner name with
    | Some declared -> declared
    | None ->
        fail span
          (Missing_type
             (Qualified_name.spelled (Qualified_name.inside path name)))
  in
  (* The definition a client sees of a type the structure declares with
     [declared]: through [:], [declared] itself; through [:>], a new
     abstract type, named [client_name] as a client names it, so two
     ascriptions of one signature are told apart in a diagnostic. *)
  let client_view ~client_name ~admits_equality ~exports_constructors
      (declared : Types.scheme) =
    match (ascription : Ast.ascription) with
    | Transparent -> declared
    | Opaque ->
        let tycon =
          Types.declare_abstract cx.types
            ~name:client_name ~admits_equality ~exports_constructors declared
        in
        Types.generic_scheme
          ~arity:(List.length declared.quantified)
          (Types.constructed tycon)
  in
  (* An abstract type: met by a type the structure declares with as many
     parameters, which an [eqtype] needs [=] to admit; its
     representation, like a type variable's instance, obeys the rules on
     regions. *)
  let abstract ~path ~client_path inner ~name ~parameters ~admits_equality span
      =
    let declared = (declared_type ~path inner span name).definition in
    let client_name = Qualified_name.inside client_path name in
    let shown = Qualified_name.inside path name in
    match_arity span shown ~declared parameters;
    let rigid = rigid_parameters cx span parameters in
    let representation = within span (Types.apply cx.types declared rigid) in
    if admits_equality && not (Types.admits_equality representation) then
      fail span
        (Equality_type_not_admitted
           { name = Qualified_name.spelled shown; declared = declared.body });
    (match Region_check.instance cx.types span [ representation ] with
    | Ok () -> ()
    | Error error -> raise (Failed error));
    ( client_view ~client_name ~admits_equality ~exports_constructors:false
        declared,
      declared )
  in
  (* A datatype: met by a datatype the structure declares, or one that an
     already sealed structure exports, which the client sees as an
     abstract type is seen.  That the parameters are the datatype's own,
     in their order, follows from its constructors' types
     ([match_constructor]). *)
  let datatype ~path ~client_path inner ~env ~name ~parameters ~constructors
      span =
    let { Env.definition = declared; constructors = brought } =
      declared_type ~path inner span name
    in
    let client_name = Qualified_name.inside client_path name in
    let shown = Qualified_name.inside path name in
    match_arity span shown ~declared parameters;
    let cons =
      match datatype_of declared with
      | Some datatype
        when Types.arity (Datatype datatype) = List.length parameters ->
          listed_constructors span ~shown datatype constructors
      | Some _ | None ->
          fail span
            (match Types.view declared.body with
            | Constructed { tycon; args = _ } when Env.size brought > 0 ->
                let built_in = Types.tycon_name tycon in
                let hidden = not (replicable_by_name env tycon) in
                Built_in_datatype
                  {
                    name = Qualified_name.spelled shown;
                    own_name = name;
                    built_in;
                    hidden;
                  }
            | Constructed _ | Variable _ | Function _ | Tuple _ | Record _ ->
                Not_a_datatype
                  {
                    name = Qualified_name.spelled shown;
                    declared = declared.body;
                  })
    in
    let rigid = rigid_parameters cx span parameters in
    let representation = within span (Types.apply cx.types declared rigid) in
    let admits_equality = Types.admits_equality representation in
    ( client_view ~client_name ~admits_equality ~exports_constructors:true
        declared,
      declared,
      cons )
  in
  let rec realizer ~path ~client_path inner =
    {
      of_abstract = abstract ~path ~client_path inner;
      of_datatype = datatype ~path ~client_path inner;
      inside =
        (fun span name ->
          realizer
            ~path:(Qualified_name.inside path name)
            ~client_path:(Qualified_name.inside client_path name)
            (structure_inside ~path inner span name));
    }
  in
  let rec matched ~path inner = function
    | Specified_value { name; scheme; realized; variables; span } -> (
        let shown = Qualified_name.inside path name in
        let matching ?arguments declared =
          match_value cx span shown ~declared ?arguments ~shown:scheme.body
            realized variables
        in
        match Env.find inner name with
        | None -> fail span (Missing_value (Qualified_name.spelled shown))
        | Some (Primitive _) ->
            Internal_error.at span "a signature specifies a primitive"
        | Some (Build destination) ->
            fail span (Build_function_misused { name; destination })
        | Some (Value { var; scheme = declared }) ->
            note_service cx span var;
            let declared_arguments = Var_map.find_opt var cx.fun_binders in
            let by_val = Option.is_none declared_arguments in
            (* A name another signature already exports is its client's
               view, a value of the type that specification gives: its
               contract is that specification, met by type equality. *)
            let by_summary =
              if Value_var.specified var then None else declared_arguments
            in
            (* A binder no item held is one of a body inside a top-level
               [local], whose items close with the [local], one of a
               structure inside the body, or one an earlier declaration
               bound. *)
            let held_binder =
              if Qualified_name.is_root path then Names.find_opt name held
              else None
            in
            let own_item =
              match held_binder with
              | Some binder when Value_var.equal binder.held_var var ->
                  if binder.closed_before then None else Some binder.item
              | Some _ | None ->
                  if within span (Types.marks_closed cx.types declared.body)
                  then None
                  else Some structure_span
            in
            cx.matched_values <-
              { at = span; name = shown; by_val; own_item }
              :: cx.matched_values;
            (* A [fun] meets its specification's marks by its summary,
               which the locality check compares with the contract each
               client's call names, so its own marks meet none here; a
               [val]'s type equals its specification, marks included. *)
            (match by_summary with
            | None -> matching declared
            | Some arguments -> matching ~arguments declared);
            let var =
              if by_val then var
              else Value_var.as_specified var ~specification:scheme.body
            in
            [ Env.Value_name { name; entry = Value { var; scheme } } ]
        | Some
            ( Constructor { con; scheme = declared }
            | Constructor_value { con; scheme = declared } ) ->
            matching declared;
            [ Env.Value_name { name; entry = Constructor_value { con; scheme } } ])
    | Specified_type { name; definition; realized; manifest; parameters; span }
      ->
        if manifest then
          match_type cx span
            (Qualified_name.inside path name)
            ~declared:(declared_type ~path inner span name).definition
            realized parameters;
        [ Env.abbreviation name definition ]
    | Specified_datatype
        { name; meaning; realized; original; constructors; span } ->
        let shown = Qualified_name.inside path name in
        let { Env.definition = declared; constructors = brought } =
          declared_type ~path inner span name
        in
        Option.iter
          (fun original ->
            let parameters = unwritten_parameters realized.definition in
            match_arity span shown ~declared parameters;
            match_schemes cx span ~declared realized.definition parameters
              ~mismatch:(fun () ->
                let original = spelled original in
                Not_the_datatype
                  {
                    name = Qualified_name.spelled shown;
                    own_name = name;
                    declared = declared.body;
                    original;
                    namesake = namesake ~original realized.definition declared;
                  }))
          original;
        List.iter
          (match_constructor cx inner ~shown ~brought)
          constructors;
        [ Env.Type_name { name; meaning }; Env.Opened meaning.constructors ]
    | Specified_structure { name; specified; span; _ } ->
        let inner = structure_inside ~path inner span name in
        let path = Qualified_name.inside path name in
        [ Env.Structure_name
            {
              name;
              structure =
                Env.extend Env.empty
                  (List.concat_map (matched ~path inner) specified);
            } ]
  in
  let specified, _ =
    elaborate_specifications cx envs
      ~realize:
        (realizer ~path:Qualified_name.root
           ~client_path:Qualified_name.(inside root structure_name)
           structure)
      specifications
  in
  Env.extend Env.empty
    (List.concat_map (matched ~path:Qualified_name.root structure) specified)

(* A declaration that names a service leaves the type of its messages fixed,
   so nothing that a declaration has closed with changes after it. *)
let check_services_known cx =
  List.iter
    (fun class_ ->
      if class_.used_here then begin
        class_.used_here <- false;
        match class_.fixed_at with
        | Some span when within span (Types.undetermined cx.types class_.message) ->
            let { class_name; entry } = class_.service in
            fail span (Service_type_open { class_name; entry })
        | Some _ | None -> ()
      end)
    cx.classes

(* A top-level declaration: [walk ()], then the steps that wait for its
   end, in the order the header gives. *)
let decide (typed : pending_dec) =
  match Decide.dec typed with
  | Ok decided -> decided
  | Error error -> raise (Failed error)

let close_top_dec cx span walk =
  cx.kept <- [];
  cx.declared <- [];
  let typed, bindings = walk () in
  settle_pending cx;
  check_services_known cx;
  let decided = List.map decide typed in
  let region_checked = function
    | Ok () -> ()
    | Error error -> raise (Failed error)
  in
  List.iter
    (fun (span, args) ->
      region_checked (Region_check.instance cx.types span args))
    (List.rev cx.instances);
  cx.instances <- [];
  List.iter
    (fun d -> region_checked (Region_check.dec cx.types cx.regions d))
    decided;
  List.iter (check_visible cx span) bindings;
  close_marks cx span ~held:(hold_binders cx span bindings);
  (decided, bindings)

(* A declaration sequence, each declaration walked by [item] in the
   environment the ones before it leave. *)
let item_sequence ~item cx env decs =
  let typed, bindings = sequence (item cx) env decs in
  (List.concat typed, bindings)

(* A structure means what its body bound, its items walked by [item], or
   the structure it names.  The environment a body made is the one place
   a structure comes into being, so it is added to cx.declared here.  A
   body holds the binders its signature names while its items are typed;
   once matched, it lets their marks go, to be solved with the
   declaration that holds the structure. *)
let infer_structure ~item cx env (binding : Ast.structure_binding Ast.node) =
  let name = binding.desc.structure_name in
  let outer = cx.body in
  let body, structure, held =
    match binding.desc.structure_body with
    | Struct decs ->
        cx.body <-
          { specified = specified_values cx binding.desc.ascription;
            binders = Names.empty };
        let body, bindings = item_sequence ~item cx env decs in
        let held = cx.body.binders in
        cx.body <- outer;
        let structure = Env.extend Env.empty bindings in
        cx.declared <- structure :: cx.declared;
        (body, structure, held)
    | Alias path -> ([], structure_at cx binding.span env path, Names.empty)
  in
  let structure =
    match binding.desc.ascription with
    | None -> structure
    | Some (ascription, signature) ->
        seal cx env ~ascription ~structure_name:name
          ~structure_span:binding.span ~held signature structure
  in
  within binding.span
    (Types.release cx.types
       (Names.fold (fun _ binder types -> binder.held_ty :: types) held []));
  (body, Env.Structure_name { name; structure })

(* [structure A = ... and B = ...].  A structure leaves no node: its
   body's items take its place in the typed tree, so the tree lists every
   top-level declaration in evaluation order. *)
let infer_structures ~item cx env bindings =
  check_distinct
    Duplicate_structure_name
    (List.map
       (fun (binding : Ast.structure_binding Ast.node) ->
         (binding.desc.structure_name, binding.span))
       bindings);
  let structures =
    List.map (infer_structure ~item cx env) bindings
  in
  (List.concat_map fst structures, List.map snd structures)

(* Each binder of a top-level [val] whose definition is the bare name of a
   known function or a primitive, as an alias of it (known_arguments).  A
   name an opaque signature exports is left out: write-back makes a use of
   its alias one of the function's own binder, which keeps no contract. *)
let note_aliases cx (typed : pending_dec) =
  match typed.desc with
  | Val bindings ->
      List.iter
        (fun (binding : pending_val_binding) ->
          let arguments =
            match binding.definition.desc with
            | Var var ->
                if Value_var.specified var then None else known_arguments cx var
            | Operation _ -> Some 1
            | Literal _ | Con _ | Tuple _ | Select _ | Record _ | Sequence _
            | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _ | While _
            | Case _ | Fn _ | Region_block _ | At _ | Build _ | Parse _ ->
                None
          in
          match binding.pattern.desc with
          | Pat_bind alias ->
              Option.iter
                (fun arguments ->
                  cx.aliases <- Var_map.add alias arguments cx.aliases)
                arguments
          | Pat_wildcard | Pat_literal _ | Pat_con _ | Pat_tuple _
          | Pat_record _ | Pat_list _ | Pat_as _ | Pat_bits _ ->
              ())
        bindings
  | Fun _ | Datatype _ | Local _ -> ()

(* A declaration at structure level inside a top-level [local], walked
   without closing: it closes with that [local], so the visible part can fix
   what a structure in the hidden part leaves open.  Such a [local],
   unlike one inside [let] (infer_dec), may declare a structure in either
   part. *)
let rec walk_item cx env (dec : Ast.dec) =
  match dec.desc with
  | Structure bindings -> infer_structures ~item:walk_item cx env bindings
  | Local { hidden; visible } ->
      let local, bindings =
        local_dec
          ~decs:(item_sequence ~item:walk_item cx)
          env
          dec.span
          hidden
          visible
      in
      ([ local ], bindings)
  | Val _ ->
      let typed, bindings = infer_dec ~item:true cx env dec in
      List.iter (note_aliases cx) typed;
      (typed, bindings)
  | Fun _ | Type _ | Datatype _ | Datatype_replication _ | Open _
  | Signature _ ->
      infer_dec cx env dec

(* An item of the declaration sequence of a program or of a structure: a
   structure declaration, each of whose body's items is one, or a
   top-level declaration, closed on its own.  A top-level [local] is one
   item, whatever structures it declares.  The marks that matching a
   structure with its signature met are solved once the declaration's
   structures are matched, as any declaration's are when it closes, with
   the marks of the binders their bodies held. *)
let rec infer_item cx env (dec : Ast.dec) =
  match dec.desc with
  | Structure bindings ->
      let structures = infer_structures ~item:infer_item cx env bindings in
      close_marks cx dec.span ~held:[];
      structures
  | Signature bindings ->
      close_top_dec cx dec.span (fun () ->
          declare_signatures cx env bindings;
          ([], []))
  | Val _ | Fun _ | Type _ | Datatype _ | Datatype_replication _ | Local _
  | Open _ ->
      close_top_dec cx dec.span (fun () -> walk_item cx env dec)

type closed = {
  typed : Typed_tree.program;
  basis : Typed_tree.program;
  environment : Env.t;
  basis_environment : Env.t;
  binders : Value_var.supply;
}

(* The structure [Primitive] is the Basis's alone: what the Basis binds
   for the program holds no named primitive, in any structure, so a
   Basis line that opens or renames [Primitive] stops the compiler. *)
let rec refuse_primitive_export (binding : Env.binding) =
  match binding with
  | Value_name { entry = Primitive (Service_reference { class_name }); name } ->
      Internal_error.unlocated
        (Printf.sprintf "the Basis exports the service of %s as %s" class_name name)
  | Value_name { entry = Primitive (Named_reference named); name } ->
      Internal_error.unlocated
        (Printf.sprintf "the Basis exports the primitive %s as %s"
           (Primitive.name named) name)
  | Value_name
      {
        entry =
          Value _ | Constructor _ | Constructor_value _
          | Primitive (Overload_reference _)
          | Build _;
        _;
      }
  | Type_name _ ->
      ()
  | Structure_name { structure; name = _ } | Opened structure ->
      List.iter refuse_primitive_export (Env.bindings structure)

let services_structure = "Services"

let refuse_messages class_ (found : Process_entry.t) fixed_at =
  let { class_name; entry } = class_.service in
  fail (Value_var.span found.var)
    (Entry_messages { class_name; entry; found = found.ty; expected = class_.message; fixed_at })

(* The type of the messages of a class is that of the mailbox which the function
   that its entry's name names in [environment], left by an item of the program,
   takes. *)
let settle_messages cx environment class_ =
  match Process_entry.declared environment class_.service.entry with
  | None | Some { form = Unit_function | Other_type; _ } -> class_.entry_messages <- None
  | Some ({ var; form = Process { message; devices = _ }; _ } as entry) -> (
      let span = Value_var.span var in
      class_.entry_messages <- Some (span, message);
      match class_.fixed_at with
      | None -> ()
      | Some fixed_at -> (
          match
            within span (Types.unify cx.types ~at:span ~expected:class_.message ~found:message)
          with
          | Unified -> ()
          | Mismatch _ | Cyclic | Not_admitted _ | No_common_type _ ->
              refuse_messages class_ entry fixed_at))

(* A service that the program uses is of a class whose entry takes a mailbox.
   An entry that is polymorphic, or names a service itself, is refused with
   every class's (Process_entry.find). *)
let check_mailbox cx environment class_ =
  match (class_.fixed_at, Process_entry.declared environment class_.service.entry) with
  | None, _ | Some _, (None | Some { form = Process _; _ }) -> ()
  | Some _, Some { var; _ } when is_service cx var -> ()
  | Some fixed_at, Some ({ form = Unit_function | Other_type; _ } as entry) ->
      refuse_messages class_ entry fixed_at

(* An item of the program itself, which alone can declare an entry. *)
let infer_program_item cx env (dec : Ast.dec) =
  let typed, bindings = infer_item cx env dec in
  let bound = Env.extend Env.empty bindings in
  if Option.is_some (Env.find_structure bound [ services_structure ]) then
    fail dec.span Services_declared;
  if cx.classes <> [] then
    List.iter (settle_messages cx (Env.extend env bindings)) cx.classes;
  (typed, bindings)

(* The structure of the services: none where no class has one. *)
let services_bindings = function
  | [] -> []
  | _ :: _ as classes ->
      let value class_ =
        value_binding class_.service.class_name class_.service_var
          (Types.monomorphic (Initial.service class_.message))
      in
      [ Env.Structure_name
          { name = services_structure;
            structure = Env.extend Env.empty (List.map value classes) } ]

(* The definitions of the services that the program uses, each of a type that
   its use has left fixed. *)
let service_definitions classes =
  let definition class_ =
    let span = Value_var.span class_.service_var in
    let ty = Initial.service class_.message in
    let { class_name; entry = _ } = class_.service in
    let binding : pending_val_binding =
      { pattern = pat_node (Pat_bind class_.service_var) ty span;
        definition = exp_node (Operation (Service_reference { class_name })) ty span;
        generalized = [] }
    in
    decide { Ast.desc = Typed_tree.Val [ binding ]; span }
  in
  List.map definition (List.filter (fun class_ -> Option.is_some class_.fixed_at) classes)

(* A service is declared by the manifest and not at a place of the program. *)
let service_span =
  let start : Span.position = { line = 1; column = 1 } in
  { Span.file = Source_text.path "the manifest"; start; stop = start }

(* The structures of [kinds], made in [env], and what they bind.  They alone see
   the primitives of their operations. *)
let made_structures cx env kinds =
  let with_primitives = Env.extend env [ Initial.kinds_primitives kinds ] in
  cx.fixed <- with_primitives;
  let items, bindings =
    List.split
      (List.map
         (fun kind -> infer_item cx with_primitives (Kind_structure.declaration kind))
         kinds)
  in
  let bindings = List.concat bindings in
  List.iter refuse_primitive_export bindings;
  (List.concat items, bindings)

(* The structures of the kinds that are the Basis's own, the Basis's items,
   the structures of the other kinds of device, then the program's items in the
   environment that the Basis and those leave: one sequence, the order of
   build-time evaluation.  The Basis alone sees the structure [Primitive]
   (Initial.basis_environment) and those of its own kinds: the program's
   environment is the initial one and what the Basis bound, never the
   environment the Basis was elaborated in.  An operator inside the Basis looks
   its function up among the Basis items before it, and in the program among all
   of them. *)
let infer_program ~basis ~kinds ~services program =
  let types = Types.start () in
  let vars = Value_var.supply () in
  let cx =
    {
      types;
      vars;
      kept = [];
      instances = [];
      regions = Region_check.known ();
      declared = [];
      fixed = Initial.environment;
      type_variables = Names.empty;
      signatures = Names.empty;
      fun_binders = Var_map.empty;
      aliases = Var_map.empty;
      constants = Var_map.empty;
      matched_values = [];
      body = { specified = Name_set.empty; binders = Names.empty };
      classes =
        List.map
          (fun service ->
            { service;
              service_var = Value_var.fresh vars service.class_name service_span;
              message = Types.fresh_awaited types;
              entry_messages = None;
              fixed_at = None;
              used_here = false })
          services;
    }
  in
  let own_kinds, kinds =
    List.partition (fun ({ basis; _ } : Device_kind.structure) -> basis) kinds
  in
  let own, own_bindings = made_structures cx Initial.basis_environment own_kinds in
  let basis, basis_bindings =
    sequence
      (fun env item ->
        cx.fixed <- env;
        infer_item cx env item)
      (Env.extend Initial.basis_environment own_bindings)
      basis
  in
  List.iter refuse_primitive_export basis_bindings;
  let basis = List.concat basis in
  Body_only_check.check basis basis_bindings;
  let after_basis = Env.extend Initial.environment basis_bindings in
  let made, kinds_bindings = made_structures cx after_basis kinds in
  let before_program = Env.extend after_basis kinds_bindings in
  cx.fixed <- before_program;
  let program, bindings =
    item_sequence ~item:infer_program_item cx
      (Env.extend before_program (services_bindings cx.classes))
      program
  in
  let environment = Env.extend before_program bindings in
  List.iter (check_mailbox cx environment) cx.classes;
  {
    typed = own @ basis @ made @ service_definitions cx.classes @ program;
    basis;
    environment;
    basis_environment = after_basis;
    binders = cx.vars;
  }

let app ~basis ~kinds ~services program =
  match infer_program ~basis ~kinds ~services program with
  | typed -> Ok typed
  | exception Failed error -> Error error

let program ~basis program = app ~basis ~kinds:[] ~services:[] program
