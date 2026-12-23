(* The numbering of an app's message descriptors: which types share one, and
   that the numbers follow from the content of the tables. *)

let limit = 64

(* The messages of the functions of a program, by name. *)
let messages declarations =
  match Message_types.of_text (String.concat "\n" declarations) with
  | Error message -> Alcotest.fail message
  | Ok types ->
      List.map
        (fun name ->
          let ty = Option.get (Message_types.ty types name) in
          match Message_types.check types ty ~limit with
          | Ok message -> (name, message)
          | Error error -> Alcotest.fail (Sendable.describe error))
        (Message_types.names types)

let main names =
  Printf.sprintf "fun main () = let %s in () end"
    (String.concat " " (List.map (Printf.sprintf "val _ = %s") names))

let numbers messages =
  let descriptors = Descriptors.number ~limit:64 (List.map snd messages) in
  List.sort
    (fun (a, _) (b, _) -> String.compare a b)
    (List.map
       (fun (name, message) ->
         (name, Descriptors.number_of descriptors message))
       messages)

let numbering = Alcotest.(list (pair string int))

(* The functions [f] and [g] of the types [a] and [b] name one descriptor
   exactly when [shared]. *)
let pair name ?(declarations = []) ~shared a b =
  Alcotest.test_case name `Quick (fun () ->
      let functions =
        [
          Printf.sprintf "fun f (_ : %s) = ()" a;
          Printf.sprintf "fun g (_ : %s) = ()" b;
        ]
      in
      Alcotest.check numbering "the numbers"
        [ ("f", 0); ("g", if shared then 0 else 1) ]
        (numbers (messages (declarations @ functions @ [ main [ "f"; "g" ] ]))))

let boxed = "datatype node = Near of u32 * u32 * u32 * u32 | Far of bytes"

let sharing =
  [
    pair "a type and a record of it" ~shared:true "int" "{ a : int }";
    pair "a bool and an enumeration of two" ~shared:true "bool" "switch"
      ~declarations:[ "datatype switch = On | Off" ];
    pair "a byte string and a text" ~shared:false "bytes" "string";
    pair "a signed and an unsigned number" ~shared:false "i8" "u8";
    pair "a character and a number" ~shared:false "char" "u8";
    pair "a float and a number of one width" ~shared:false "f32" "u32";
    pair "a packed vector and one of wrapped elements" ~shared:false
      "u8 vector" "wrapped vector"
      ~declarations:[ "datatype wrapped = W of u8" ];
    pair "vectors of two datatypes of one table" ~shared:false "a vector"
      "b vector"
      ~declarations:[ "datatype a = A of u8"; "datatype b = B of u8" ];
    pair "a boxed datatype and a record of it" ~shared:true "node"
      "{ only : node }" ~declarations:[ boxed ];
    pair "two boxed datatypes of one table" ~shared:false "node" "other"
      ~declarations:
        [
          boxed;
          "datatype other = Close of u32 * u32 * u32 * u32 | Off of bytes";
        ];
  ]

(* A second datatype of the first one's name hides it, and its objects have
   a shape of their own. *)
let one_name () =
  Alcotest.check numbering "the numbers"
    [ ("f", 0); ("g", 1) ]
    (numbers
       (messages
          [
            boxed; "fun f (_ : node) = ()"; boxed; "fun g (_ : node) = ()";
            main [ "f"; "g" ];
          ]))

(* Each function with the datatype it alone names.  Two take instances of one
   datatype, whose numbers follow the order in which the program reaches
   them. *)
let functions =
  [
    ("a", [ boxed; "fun a (_ : node) = ()" ]);
    ( "b",
      [
        "datatype wide = Wide of real * real | Narrow of string";
        "fun b (_ : wide * u8) = ()";
      ] );
    ("c", [ "fun c (_ : u16 vector * u32 option) = ()" ]);
    ("d", [ "fun d (_ : u64 crate) = ()" ]);
    ("e", [ "fun e (_ : u8 crate) = ()" ]);
  ]

let program functions =
  ("datatype 'a crate = Crate of 'a * u32 * u32 * u32"
  :: List.concat_map snd functions)
  @ [ main (List.map fst functions) ]

let any_order () =
  let first = messages (program functions) in
  let check what found =
    Alcotest.check numbering what (numbers first) (numbers found)
  in
  check "the messages in the other order" (List.rev first);
  check "the program settled again" (messages (program functions));
  check "the program in the other order"
    (messages (program (List.rev functions)))

(* The type stays as the source has it: its seal and its labels are not in
   the table. *)
let source_types () =
  let messages =
    messages
      [
        "signature S = sig type t end";
        "structure M :> S = struct type t = int end"; "fun f (_ : M.t) = ()";
        "fun g (_ : { a : int }) = ()"; main [ "f"; "g" ];
      ]
  in
  let numbered = Descriptors.number ~limit:64 (List.map snd messages) in
  match Descriptors.descriptors numbered with
  | [ { types; _ } ] ->
      Alcotest.(check (list string))
        "the types" [ "M.t"; "{a : int}" ]
        (List.concat_map (fun ty -> Types.describe [ ty ]) types)
  | [] | _ :: _ :: _ -> Alcotest.fail "one table has one descriptor"

let stops name run =
  Alcotest.test_case name `Quick (fun () ->
      match run () with
      | () -> Alcotest.fail "no internal error"
      | exception Internal_error.Stop _ -> ())

let types =
  lazy (Message_types.of_text "fun f (_ : u8) = () fun main () = f 0")

let message_of types ~limit =
  match types with
  | Error message -> Alcotest.fail message
  | Ok types ->
      Result.get_ok
        (Message_types.check types
           (Option.get (Message_types.ty types "f"))
           ~limit)

let one_message ~limit = message_of (Lazy.force types) ~limit

let another_programs ~limit =
  message_of
    (Message_types.of_text "fun f (_ : u8) = () fun main () = f 0")
    ~limit

let misuses =
  [
    stops "two limits in one app" (fun () ->
        ignore
          (Descriptors.number ~limit:64
             [ one_message ~limit:64; one_message ~limit:65 ]));
    stops "another limit than the app's" (fun () ->
        ignore (Descriptors.number ~limit:200 [ one_message ~limit:64 ]));
    stops "two programs in one app" (fun () ->
        ignore
          (Descriptors.number ~limit:64
             [ one_message ~limit:64; another_programs ~limit:64 ]));
    stops "a limit of no bytes" (fun () -> ignore (one_message ~limit:0));
    stops "a limit past an int" (fun () ->
        ignore (one_message ~limit:(1 lsl 31)));
    stops "a message type that was not numbered" (fun () ->
        ignore
          (Descriptors.number_of (Descriptors.number ~limit:64 [])
             (one_message ~limit:64)));
  ]

let () =
  Alcotest.run "descriptors"
    [
      ("sharing", sharing);
      ( "content",
        [
          Alcotest.test_case "two datatypes of one name" `Quick one_name;
          Alcotest.test_case "no order changes a number" `Quick any_order;
          Alcotest.test_case "the types of the source" `Quick source_types;
        ] );
      ("misuse", misuses);
    ]
