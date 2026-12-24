(* The sendable check: the types it refuses, each with the place inside the
   type and its diagnostic, and those near a refusal that it accepts.  The
   figures of the accepted types of spec/codec's cases are compared with the
   specification in codec_facts. *)

(* The declarations of a program, and the type [ty] in it as the message of
   its one function. *)
let checked ?(limit = 64) declarations ty =
  let text =
    Printf.sprintf
      "%s\n\
       fun message (_ : %s) = ()\n\
       fun main () = let val f = message in () end"
      declarations ty
  in
  match Message_types.of_text text with
  | Error message -> Alcotest.fail message
  | Ok types ->
      let ty = Option.get (Message_types.ty types "message") in
      (ty, Message_types.check types ty ~limit)

let type_text ty = String.concat "" (Types.describe [ ty ])

(* [found], the check's answer for [ty], is the refusal [expected] of that
   type. *)
let same_refusal (ty, found) (expected : Sendable.refusal) =
  match found with
  | Ok _ -> Alcotest.fail (type_text ty ^ " is accepted")
  | Error ({ ty = reported; span = _; refusal } as error : Sendable.error) ->
      if refusal <> expected then Alcotest.fail (Sendable.describe error);
      Alcotest.(check string) "the type" (type_text ty) (type_text reported)

let refused name ?limit ?(declarations = "") ty expected =
  Alcotest.test_case name `Quick (fun () ->
      same_refusal (checked ?limit declarations ty) expected)

let holds name ?declarations ty part place =
  refused name ?declarations ty (Holds { part; place })

let accepted name ?(declarations = "") ?limit ty expected =
  Alcotest.test_case name `Quick (fun () ->
      match checked ?limit declarations ty with
      | _, Error error -> Alcotest.fail (Sendable.describe error)
      | _, Ok { figures = { slots; objects; words; smallest; largest }; _ } ->
          Alcotest.(check (list int))
            ty expected
            [ slots; objects; words; smallest; largest ])

let deep =
  "datatype handler = Handler of { name : bytes, run : int -> int }\n\
   datatype event = Tick | Call of u8 * handler option"

let sealed =
  "signature S = sig type t type f end\n\
   structure M :> S = struct type t = u8 * u16 type f = int -> int end"

let tree = "datatype tree = Leaf | Node of { left : tree, item : u8 }"

let mutual =
  "datatype even = Zero | Even of odd\n\
   and odd = Odd of u8 * even"

let boxed = "datatype wide = Wide of u32 * u32 * u32 * u32"
let empty_element = "datatype mark = Mark"

let parts =
  [
    holds "a function" "int -> int" Function [];
    holds "a function deep in a datatype" ~declarations:deep "event" Function
      [ Payload "Call"; Component 2; Payload "SOME"; Payload "Handler";
        Field "run" ];
    holds "a ref" "int * int ref" Ref [ Component 2 ];
    holds "an array" "{ samples : u8 array }" Array [ Field "samples" ];
    holds "a bits value" "u8 * bits" Bits [ Component 2 ];
    holds "a list" "u8 list" (Recursive "list")
      [ Payload "::"; Component 2 ];
    holds "a recursive datatype" ~declarations:tree "tree" (Recursive "tree")
      [ Payload "Node"; Field "left" ];
    holds "datatypes that hold each other" ~declarations:mutual "u8 * even"
      (Recursive "even")
      [ Component 2; Payload "Even"; Payload "Odd"; Component 2 ];
    holds "a unit vector" "u8 * unit vector" Empty_element [ Component 2 ];
    holds "a vector of a datatype that says nothing"
      ~declarations:empty_element "(mark * unit) vector" Empty_element [];
    holds "a vector of byte strings" "bytes vector" Object_in_vector
      [ Element ];
    holds "a vector of texts" "string option vector" Object_in_vector
      [ Element; Payload "SOME" ];
    holds "a vector of vectors" "(u8 * u8 vector) vector" Object_in_vector
      [ Element; Component 2 ];
    holds "a vector of a boxed datatype" ~declarations:boxed "wide vector"
      Object_in_vector
      [ Element; Payload "Wide" ];
    holds "a function behind a seal" ~declarations:sealed "u8 * M.f" Function
      [ Component 2 ];
  ]

(* A type whose values only the runtime makes has no constructor.  Typing
   refuses a program that would name one in a message, so the type is made
   here. *)
let runtime_value () =
  match Message_types.of_text "fun main () = ()" with
  | Error message -> Alcotest.fail message
  | Ok types ->
      List.iter
        (fun (part, ty) ->
          let ty = Types.record [ ("a", Types.tuple []); ("b", ty) ] in
          same_refusal
            (ty, Message_types.check types ty ~limit:64)
            (Holds { part; place = [ Field "b" ] }))
        [ (Region, Types.region); (Runtime_value "writer", Types.writer) ]

let enumeration count =
  Printf.sprintf "datatype many = %s"
    (String.concat " | " (List.init count (Printf.sprintf "N%d")))

let accepts =
  [
    accepted "256 constructors, numbered in a byte" "many"
      ~declarations:(enumeration 256) [ 1; 0; 0; 1; 1 ];
    accepted "257 constructors, numbered in two bytes" "many"
      ~declarations:(enumeration 257) [ 1; 0; 0; 2; 2 ];
    accepted "a vector of u16" "u16 vector" [ 1; 1; 18; 4; 508 ];
    accepted "characters, packed in a vector" "char * char vector"
      [ 2; 1; 17; 5; 509 ];
    accepted "a bool and an order" "bool * order" [ 2; 0; 0; 2; 2 ];
    accepted "one datatype inside another use of itself" "u8 option option"
      [ 3; 0; 0; 1; 3 ];
    accepted "a sealed type, as the type it stands for" ~declarations:sealed
      "M.t" [ 2; 0; 0; 3; 3 ];
    accepted "an address" "bits Process.pid" [ 2; 0; 0; 8; 8 ];
    accepted "a reply address" "string Reply.replyTo" [ 3; 0; 0; 12; 12 ];
    accepted "a vector of reply addresses" "int Reply.replyTo vector" [ 1; 1; 16; 4; 512 ];
    accepted "a vector of addresses" "int Process.pid vector" [ 1; 1; 16; 4; 512 ];
    accepted "a datatype that holds its own address"
      ~declarations:
        "datatype request = Ask of request Process.pid * u8 | Stop"
      "request" [ 4; 0; 0; 1; 10 ];
    accepted "a type argument no value holds"
      ~declarations:"datatype 'a tagged = Tagged of u8" "(int -> int) tagged"
      [ 1; 0; 0; 1; 1 ];
  ]

(* ---- Bounds ---- *)

(* n datatypes, each holding the one before it twice: 2,557 nodes for nine,
   5,117 for ten, and never a byte. *)
let doubling n =
  String.concat "\n"
    ("datatype d0 = D0"
    :: List.init n (fun i ->
           let n = i + 1 in
           Printf.sprintf "datatype d%d = D%d of d%d * d%d" n n i i))

(* n datatypes in a chain around a u8, each two levels of the form. *)
let chain n payload =
  String.concat "\n"
    ("datatype c0 = C0 of u8"
    :: List.init n (fun i ->
           Printf.sprintf "datatype c%d = C%d of %s" (i + 1) (i + 1)
             (payload (Printf.sprintf "c%d" i))))

let wide n = String.concat " * " (List.init n (fun _ -> "u32"))
let boxes = chain 9 (fun inner -> Printf.sprintf "%s * %s" inner (wide 3))

(* n datatypes, each holding the next at a type argument of twice its own
   size, which is of units: a settled payload counts such an argument as one
   node, so the program is accepted, and its written-out type has 2^n. *)
let doubled_argument n =
  String.concat "\n"
    (Printf.sprintf "datatype 'a t%d = T%d of 'a" n n
    :: List.init (n - 1) (fun i ->
           let k = n - 1 - i in
           Printf.sprintf "datatype 'a t%d = T%d of ('a * 'a) t%d" k k (k + 1)))

(* The node past the bound is deep in the type; the test asks for the part
   alone. *)
let too_many_nodes declarations ty () =
  let part =
    match checked declarations ty with
    | _, Error { refusal = Holds { part; _ }; _ } -> Some part
    | _, Error
        {
          refusal =
            ( Too_many_slots _ | Too_many_objects _ | Too_many_words _
            | Beyond_limit _ );
          _;
        }
    | _, Ok _ ->
        None
  in
  Alcotest.(check bool)
    "refused" true
    (part = Some Sendable_types.Too_many_nodes)

let bounds =
  [
    accepted "2,557 nodes" ~declarations:(doubling 9) "d9" [ 0; 0; 0; 0; 0 ];
    Alcotest.test_case "5,117 nodes" `Quick
      (too_many_nodes (doubling 10) "d10");
    Alcotest.test_case "4,096 units in a type argument" `Quick
      (too_many_nodes (doubled_argument 13) "unit t1");
    accepted "64 units in a type argument" ~declarations:(doubled_argument 7)
      "unit t1" [ 0; 0; 0; 0; 0 ];
    accepted "31 levels" ~declarations:(chain 14 Fun.id) "c14"
      [ 1; 0; 0; 1; 1 ];
    refused "33 levels" ~declarations:(chain 15 Fun.id) "c15"
      (Holds
         {
           part = Too_many_levels;
           place =
             List.init 16 (fun i ->
                 Sendable_types.Payload (Printf.sprintf "C%d" (15 - i)));
         });
    accepted "nine slots" (wide 9) [ 9; 0; 0; 36; 36 ];
    refused "ten slots" (wide 10) (Too_many_slots 10);
    accepted "eight objects" ~declarations:boxes ~limit:256 "c8"
      [ 1; 8; 40; 97; 97 ];
    refused "nine objects" ~limit:256 ~declarations:boxes "c9"
      (Too_many_objects
         {
           objects = 9;
           by = [ "C9"; "C8"; "C7"; "C6"; "C5"; "C4"; "C3"; "C2"; "C1" ];
         });
    accepted "an element of 128 words" ~limit:4
      (Printf.sprintf "(%s) vector" (wide 128))
      [ 1; 1; 1; 4; 512 ];
    refused "an element of 129 words" ~limit:4
      (Printf.sprintf "(%s) vector" (wide 129))
      (Holds { part = Too_wide_element 129; place = [ Element ] });
    accepted "127 words" ~limit:67 "u8 option vector" [ 1; 1; 127; 4; 131 ];
    refused "129 words" ~limit:68 "u8 option vector"
      (Too_many_words { words = 129; limit = 68; by = [] });
    refused "the constructor that takes the words" ~limit:68
      ~declarations:"datatype packet = Small of u8 | Large of u8 option vector"
      "packet"
      (Too_many_words { words = 129; limit = 68; by = [ "Large" ] });
    refused "only the constructors that hold an object" ~limit:71
      "bool * (u8 option * u8 option vector option)"
      (Too_many_words { words = 129; limit = 71; by = [ "SOME" ] });
    refused "no value within the limit" ~limit:7 "u64 * u8 option"
      (Beyond_limit { smallest = 9; limit = 7 });
  ]

(* ---- Diagnostics ---- *)

let diagnostic name ?limit ?(declarations = "") ty expected =
  Alcotest.test_case name `Quick (fun () ->
      match checked ?limit declarations ty with
      | _, Ok _ -> Alcotest.fail (ty ^ " is accepted")
      | _, Error error ->
          Alcotest.(check string) name expected (Sendable.describe error))

(* A diagnostic names so long a type cut short. *)
let too_wide_element () =
  match checked "" (Printf.sprintf "(%s) vector" (wide 129)) with
  | _, Ok _ -> Alcotest.fail "accepted"
  | ty, Error error ->
      Alcotest.(check string)
        "the diagnostic"
        ("a value of type " ^ type_text ty
       ^ " cannot be a message: it holds a vector whose element takes 129 \
          words, and an element of a message takes at most 128, at the element")
        (Sendable.describe error)

let region () =
  match Message_types.of_text "fun main () = ()" with
  | Error message -> Alcotest.fail message
  | Ok types -> (
      match Message_types.check types Types.region ~limit:64 with
      | Ok _ -> Alcotest.fail "accepted"
      | Error error ->
          Alcotest.(check string)
            "the diagnostic"
            "a value of type region cannot be a message: it holds a region; \
             send the value kept in the region, which is copied out of it"
            (Sendable.describe error))

let diagnostics =
  [
    diagnostic "the place of a function" ~declarations:deep "event"
      "a value of type event cannot be a message: it holds a function, at the \
       payload of Call, component 2, the payload of SOME, the payload of \
       Handler, field run; send the data the function would be applied to or a \
       constructor that names what to do, and let the receiver apply its own \
       function";
    diagnostic "a ref names what to send instead" "int ref"
      "a value of type int ref cannot be a message: it holds a ref; send what \
       the ref holds";
    diagnostic "an array names what to send instead" "u8 array"
      "a value of type u8 array cannot be a message: it holds an array; send \
       its elements as a vector";
    Alcotest.test_case "a region names what to send instead" `Quick region;
    diagnostic "a vector of objects names the bound" "bytes vector"
      "a value of type bytes vector cannot be a message: it holds a vector \
       whose element is an object, so its objects grow in number with its \
       length and a message has at most 8, at the element";
    diagnostic "a bits value names what to send instead" "u8 * bits"
      "a value of type u8 * bits cannot be a message: it holds a bits value, \
       at component 2; send its bits as a bytes value, padded to whole bytes, \
       and their number beside it";
    diagnostic "a vector of nothing says to send its length" "unit vector"
      "a value of type unit vector cannot be a message: it holds a vector \
       whose elements hold nothing; send its length as an int";
    Alcotest.test_case "an element past the words of a table" `Quick
      too_wide_element;
    diagnostic "ten slots name the wrap" (wide 10)
      ("a value of type " ^ wide 10
     ^ " cannot be a message: it takes 10 slots and a message at most 9; a \
        datatype that wraps it takes one");
    diagnostic "the constructors of too many objects are cut short" ~limit:256
      ~declarations:boxes "c9"
      "a value of type c9 cannot be a message: it can hold 9 objects and a \
       message at most 8, as a value built with C9, C8, C7, C6, C5, C4, C3, C2 \
       and 1 more does";
    diagnostic "words" ~limit:68 "u8 option vector"
      "a value of type u8 option vector cannot be a message: within the \
       message limit of 68 bytes it can decode to 129 words of objects and a \
       message to at most 128";
    diagnostic "no value within the limit" ~limit:7 "u64"
      "a value of type u64 cannot be a message: its smallest value takes 8 \
       bytes, more than the message limit of 7";
  ]

let () =
  Alcotest.run "sendable"
    [
      ( "parts",
        parts
        @ [
            Alcotest.test_case "a value only the runtime makes" `Quick
              runtime_value;
          ] );
      ("accepted", accepts);
      ("bounds", bounds);
      ("diagnostics", diagnostics);
    ]
