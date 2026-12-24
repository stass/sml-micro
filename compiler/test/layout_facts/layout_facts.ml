(* Layout_facts: the layouts and shapes of a program written as
   spec/layout's facts.

   Data flow.  [naming] gives each datatype instance its symbol from its
   position in Layout.declarations, each object type its symbol from its
   position among the shapes, and each element of two or more leaves a
   product symbol, and each closure shape [c<i>]; every row is then read
   from Layout's answers (an instance's representation, each
   constructor's expansion, number role and singleton, each shape's
   description and what follows from it) and written in the
   specification's letters: [s] a scalar word, [r] a reference never
   null, [n] a nullable one.  Nothing here decides a
   layout or a shape.  A closure's captures are read from its code's
   captured parameters in the program, the specification's input, not
   from the shape Layout gives it; which parameters are captured comes
   from Core_check.split_by_capture, the one rule Layout reads too, so
   the rows check the words Layout gives those parameters, not that
   choice. *)

module Datatype_map = Map.Make (struct
  type t = Core_type.datatype

  let compare = Core_type.compare_datatype
end)

module Leaf_map = Map.Make (struct
  type t = Core_type.leaf

  let compare = Core_type.compare
end)

module Leaves_map = Map.Make (struct
  type t = Core_type.leaf list

  let compare = List.compare Core_type.compare
end)

let letter : Layout.word -> char = function
  | Scalar -> 's'
  | Reference -> 'r'
  | Nullable_reference -> 'n'

let letters words = String.of_seq (Seq.map letter (List.to_seq words))

let constructor_name name number = Printf.sprintf "%s_%d" name number

(* The symbols of a program: [d<i>] for the instance at position i of
   Layout.declarations, [o<i>] for the object type of the i-th object
   shape, and [p<i>] for the i-th element of two or more leaves, a
   product, in the order of the shapes. *)
type naming = {
  datatypes : string Datatype_map.t;
  objects : string Leaf_map.t;
  products : string Leaves_map.t;
  product_order : Core_type.leaf list list;
  closures : (Core_name.func * string) list;
}

let objects_of shapes =
  List.filter_map
    (fun (shape : Layout.shape) ->
      match shape.subject with
      | Object leaf -> Some leaf
      | Constructor _ | Closure _ -> None)
    shapes

let elements : Core_type.leaf -> Core_type.leaf list = function
  | Ref leaves | Array leaves | Vector leaves -> leaves
  | Integer _ | Float _ | Bool | Char | Datatype _ | Owner | Writer | Function _ -> []

let naming layout shapes =
  let datatypes =
    List.mapi
      (fun index (declaration : Core_ir.datatype_declaration) ->
        (declaration.declared, Printf.sprintf "d%d" index))
      (Layout.declarations layout)
    |> List.to_seq |> Datatype_map.of_seq
  in
  let objects =
    List.mapi (fun index leaf -> (leaf, Printf.sprintf "o%d" index)) (objects_of shapes)
    |> List.to_seq |> Leaf_map.of_seq
  in
  let products, order =
    List.fold_left
      (fun (products, order) leaf ->
        match elements leaf with
        | (_ :: _ :: _ as leaves) when not (Leaves_map.mem leaves products) ->
            ( Leaves_map.add leaves
                (Printf.sprintf "p%d" (Leaves_map.cardinal products))
                products,
              leaves :: order )
        | _ -> (products, order))
      (Leaves_map.empty, []) (objects_of shapes)
  in
  let closures =
    List.mapi (fun index code -> (code, Printf.sprintf "c%d" index))
      (List.filter_map
         (fun (shape : Layout.shape) ->
           match shape.subject with
           | Closure code -> Some code
           | Constructor _ | Object _ -> None)
         shapes)
  in
  { datatypes; objects; products; product_order = List.rev order; closures }

(* Every function type is one reference slot whatever its argument and
   result, so one symbol stands for them all. *)
let function_type = "fn"

(* A view's owner is one reference slot to an object of a built-in shape,
   which leads nowhere, as a function type's does. *)
let owner_type = "owner"

let leaf_name naming (leaf : Core_type.leaf) =
  match leaf with
  | Datatype datatype -> Datatype_map.find datatype naming.datatypes
  | Integer _ | Float _ | Bool | Char | Writer -> Core_type.text leaf
  | Function _ -> function_type
  | Owner -> owner_type
  | Ref _ | Array _ | Vector _ -> Leaf_map.find leaf naming.objects

(* An element as the specification states it: no leaf is [unit], one leaf
   is its type, more are a product. *)
let element_name naming = function
  | [] -> "unit"
  | [ leaf ] -> leaf_name naming leaf
  | leaves -> Leaves_map.find leaves naming.products

let closure_name naming code =
  snd
    (List.find
       (fun (named, _) -> Core_name.compare_func named code = 0)
       naming.closures)

(* The leaves of the captured parameters of closure code [code], in order:
   the captures of its closures. *)
let captured checked code =
  let program = Core_check.program checked in
  match
    List.find_opt
      (fun (func : Core_ir.func) -> Core_name.compare_func func.name code = 0)
      program.functions
  with
  | None ->
      failwith
        ("no function " ^ Core_name.func_text code ^ " for a closure shape")
  | Some func -> (
      match Core_check.split_by_capture func func.parameters with
      | Some (_, captures) -> List.map Core_name.var_type (List.concat captures)
      | None ->
          failwith
            ("closure code " ^ Core_name.func_text code
           ^ " has fewer parameters than its captures' leaves"))

let shape_name naming (shape : Layout.shape) =
  match shape.subject with
  | Constructor (datatype, number) ->
      constructor_name (Datatype_map.find datatype naming.datatypes) number
  | Object leaf -> Leaf_map.find leaf naming.objects
  | Closure code -> closure_name naming code

let kind_name kind = (Image.shape_kind_info kind).name

let declarations layout table checked =
  let shapes = Layout.shape_list table in
  let naming = naming layout shapes in
  let buffer = Buffer.create 1024 in
  Buffer.add_string buffer "scalar(id: :bool).\n";
  Printf.bprintf buffer "reference(id: :%s).\n" function_type;
  Printf.bprintf buffer "reference(id: :%s).\n" owner_type;
  List.iter
    (fun (declaration : Core_ir.datatype_declaration) ->
      let name = Datatype_map.find declaration.declared naming.datatypes in
      Printf.bprintf buffer "datatype(id: :%s) {\n" name;
      Buffer.add_string buffer
        (match declaration.exemption with
        | Exempt -> "  exempt().\n"
        | Exempt_outside_refs -> "  exempt().\n  names_in_ref().\n"
        | Not_exempt -> "");
      List.iteri
        (fun number (constructor : Core_ir.constructor_declaration) ->
          Printf.bprintf buffer "  constructor(id: :%s, ord: %d) {"
            (constructor_name name number) number;
          List.iteri
            (fun ord leaf ->
              Printf.bprintf buffer " arg(ord: %d, type: :%s)." ord
                (leaf_name naming leaf))
            constructor.payload_types;
          Buffer.add_string buffer " }\n")
        declaration.constructors;
      Buffer.add_string buffer "}\n")
    (Layout.declarations layout);
  List.iter
    (fun leaves ->
      Printf.bprintf buffer "product(id: :%s) {"
        (Leaves_map.find leaves naming.products);
      List.iteri
        (fun ord leaf ->
          Printf.bprintf buffer " field(ord: %d, type: :%s)." ord
            (leaf_name naming leaf))
        leaves;
      Buffer.add_string buffer " }\n")
    naming.product_order;
  List.iter
    (fun (shape : Layout.shape) ->
      match shape.subject with
      | Object leaf ->
          Printf.bprintf buffer "object_type(id: :%s, kind: :%s, element: :%s).\n"
            (shape_name naming shape) (kind_name shape.kind)
            (element_name naming (elements leaf))
      | Constructor _ | Closure _ -> ())
    shapes;
  List.iter
    (fun (code, name) ->
      Printf.bprintf buffer "closure(id: :%s, function: :%s_code) {" name name;
      List.iteri
        (fun ord leaf ->
          Printf.bprintf buffer " capture(ord: %d, type: :%s)." ord
            (leaf_name naming leaf))
        (captured checked code);
      Buffer.add_string buffer " }\n")
    naming.closures;
  Buffer.contents buffer

let repr_and_layout : Layout.representation -> string * (int * string) option =
  function
  | Enumeration -> ("scalar", Some (1, ""))
  | Nullable _ -> ("nullable", Some (0, "n"))
  | Flat { tagged; payload } ->
      ("flat", Some ((if tagged then 1 else 0), letters payload))
  | Boxed _ -> ("boxed", None)

let role_name : Layout.number_role -> string = function
  | Tag -> "tag"
  | Value -> "value"
  | Shape -> "shape"

let datatype_results buffer layout naming
    (declaration : Core_ir.datatype_declaration) =
  let datatype = declaration.declared in
  let name = Datatype_map.find datatype naming.datatypes in
  let representation = Layout.representation layout datatype in
  let null = Layout.null_constructor layout datatype in
  let repr, laid_out = repr_and_layout representation in
  Printf.bprintf buffer "repr(datatype: :%s, representation: :%s).\n" name
    repr;
  Option.iter
    (fun (tag, kinds) ->
      Printf.bprintf buffer
        "layout(datatype: :%s, tag: %d, width: %d, kinds: \"%s\").\n" name tag
        (String.length kinds) kinds)
    laid_out;
  if
    not
      (String.exists
         (fun letter -> letter <> 's')
         (letters (Layout.words layout (Core_type.Datatype datatype))))
  then Printf.bprintf buffer "scalar_only(type: :%s).\n" name;
  List.iteri
    (fun number _ ->
      let ctor = constructor_name name number in
      Printf.bprintf buffer "expansion(ctor: :%s, slots: \"%s\").\n" ctor
        (letters (Layout.expansion layout datatype number));
      Option.iter
        (fun role ->
          Printf.bprintf buffer
            "tag(ctor: :%s, datatype: :%s, value: %d, role: :%s).\n" ctor name
            number (role_name role))
        (Layout.number_role layout datatype number);
      if null = Some number then
        Printf.bprintf buffer "null_constructor(ctor: :%s, datatype: :%s).\n"
          ctor name;
      if Layout.placement layout datatype number = Image_singleton then
        Printf.bprintf buffer "singleton(ctor: :%s).\n" ctor)
    declaration.constructors

let element_results buffer name (element : Layout.element) =
  match element with
  | Packed width ->
      Printf.bprintf buffer "packed(shape: :%s, bytes: %d).\n" name
        (Layout.packed_bytes width)
  | Run words -> Printf.bprintf buffer "run(shape: :%s, slots: \"%s\").\n" name (letters words)

let shape_results buffer table naming (shape : Layout.shape) =
  let name = shape_name naming shape in
  Printf.bprintf buffer "shape(id: :%s, kind: :%s).\n" name (kind_name shape.kind);
  (match shape.description with
  | Bitmap words ->
      Printf.bprintf buffer "box(shape: :%s, words: %d, bytes: %d).\n" name
        (List.length words) (Layout.object_bytes words);
      List.iteri
        (fun index bits ->
          Printf.bprintf buffer "bitmap(shape: :%s, index: %d, bits: %d).\n" name
            index bits)
        (Layout.bitmap words)
  | Element element ->
      element_results buffer name element;
      if Layout.count_word element then
        Printf.bprintf buffer "count_word(shape: :%s, word: %d).\n" name
          Image.count_word
  | Named_array { array } ->
      Printf.bprintf buffer "freezes(vector: :%s, array: :%s).\n" name
        (shape_name naming (Layout.shape_of_id table array)));
  Option.iter
    (Printf.bprintf buffer "element_slots(shape: :%s, slots: %d).\n" name)
    (Layout.element_slots table shape.description);
  Option.iter
    (Printf.bprintf buffer "capacity(shape: :%s, count: %d).\n" name)
    (Layout.capacity shape.description)

let results layout table =
  let shapes = Layout.shape_list table in
  let naming = naming layout shapes in
  let buffer = Buffer.create 1024 in
  List.iter (datatype_results buffer layout naming) (Layout.declarations layout);
  List.iter (shape_results buffer table naming) shapes;
  Buffer.contents buffer
