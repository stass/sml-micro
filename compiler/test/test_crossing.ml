(* The check of a type that travels from one app to another: the types it
   refuses, each with the place inside the type and its diagnostic, and those
   near a refusal that it accepts.  Every one of them is a message inside an
   app. *)

let crossed declarations ty =
  let text =
    Printf.sprintf
      "%s\n\
       fun message (_ : %s) = ()\n\
       fun main () = let val f = message in () end"
      declarations ty
  in
  match Message_types.of_text text with
  | Error message -> Alcotest.fail message
  | Ok types -> (
      let ty = Option.get (Message_types.ty types "message") in
      match Message_types.check types ty ~limit:64 with
      | Error error -> Alcotest.fail (Sendable.describe error)
      | Ok message -> Crossing.check message)

let crosses name ?(declarations = "") ty =
  Alcotest.test_case name `Quick (fun () ->
      match crossed declarations ty with
      | Ok () -> ()
      | Error error -> Alcotest.fail (Crossing.describe error))

let stays name ?(declarations = "") ty (part : Crossing.part) place =
  Alcotest.test_case name `Quick (fun () ->
      match crossed declarations ty with
      | Ok () -> Alcotest.fail (ty ^ " crosses")
      | Error error ->
          if error.part <> part || error.place <> place then
            Alcotest.fail (Crossing.describe error))

let diagnostic name ?(declarations = "") ty text =
  Alcotest.test_case name `Quick (fun () ->
      match crossed declarations ty with
      | Ok () -> Alcotest.fail (ty ^ " crosses")
      | Error error ->
          Alcotest.(check string) ty text (Crossing.describe error))

let tag = "datatype 'a tag = Tag of int"
let sealed =
  "structure M :> sig datatype d = A | B of u8 end = struct datatype d = A | B \
   of u8 end"

let hidden datatype argument = Crossing.Hidden_argument { datatype; argument }

let accepted =
  [
    crosses "leaves, labels and constructors"
      ~declarations:"datatype event = Started | Read of {when : u32, value : f32}"
      "event * string * u8 vector * bool option";
    crosses "a parameter that a payload mentions"
      ~declarations:"datatype 'a held = Nothing | Held of 'a * u8" "u16 held";
    crosses "a parameter that one constructor of two mentions" "(u8, i32) result";
    crosses "a datatype without a parameter" ~declarations:"datatype t = T of int"
      "t vector";
    crosses "an abbreviation without a trace of its argument"
      ~declarations:"type 'a plain = int" "u8 plain";
    crosses "a datatype and a type that a transparent signature shows"
      ~declarations:
        "structure M : sig type t datatype d = D of t end = struct type t = \
         int datatype d = D of t end"
      "M.t * M.d";
  ]

let refused =
  [
    stays "a parameter in no payload" ~declarations:tag "u8 tag"
      (hidden "tag" "u8") [];
    stays "the second of two parameters"
      ~declarations:"datatype ('a, 'b) half = Half of 'a" "(u8, u16) half"
      (hidden "half" "u16") [];
    stays "the first of two parameters"
      ~declarations:"datatype ('a, 'b) half = Half of 'b" "(u8, u16) half"
      (hidden "half" "u8") [];
    stays "a parameter that only an address mentions"
      ~declarations:"datatype 'a reply = Reply of 'a Process.pid" "u8 reply"
      (Address "u8 pid") [ Payload "Reply" ];
    stays "a parameter without a payload" ~declarations:"datatype 'a none = None"
      "u8 none" (hidden "none" "u8") [];
    stays "an argument an abbreviation drops"
      ~declarations:"type 'a plain = int datatype 'a tag = Tag of 'a plain"
      "u8 tag" (hidden "tag" "u8") [];
    stays "an argument that only another datatype hides"
      ~declarations:(tag ^ " datatype 'a outer = Outer of {inside : 'a tag}")
      "bool * u8 outer" (hidden "tag" "u8")
      [ Component 2; Payload "Outer"; Field "inside" ];
    stays "in an element" ~declarations:tag "u8 tag vector" (hidden "tag" "u8")
      [ Element ];
    stays "a reply address" "u8 * int Reply.replyTo option" (Address "int replyTo")
      [ Component 2; Payload "SOME" ];
    stays "an address" "u8 * int Process.pid option" (Address "int pid")
      [ Component 2; Payload "SOME" ];
    stays "an abstract type of a number"
      ~declarations:
        "structure Meters :> sig type t val of_int : int -> t end = struct \
         type t = int fun of_int n = n end"
      "Meters.t option" (Abstract "Meters.t") [ Payload "SOME" ];
    stays "a datatype that an opaque signature shows" ~declarations:sealed
      "M.d vector" (Sealed_datatype "M.d") [ Element ];
  ]

let diagnostics =
  [
    diagnostic "a hidden argument" ~declarations:tag "int * u8 tag"
      "a value of type int * u8 tag cannot be sent to another app: it holds a \
       value of the datatype tag, whose type argument u8 is part of none of its \
       values, so the other app could take it for a tag of another type, \
       at component 2; declare one datatype for each meaning";
    diagnostic "an address" "int Process.pid"
      "a value of type int pid cannot be sent to another app: it holds \
       a value of type int pid, the address of a process of this app, \
       which no other app can use; send a number or a constructor that the \
       other app knows it by";
    diagnostic "a sealed datatype" ~declarations:sealed "M.d"
      "a value of type M.d cannot be sent to another app: it holds a value of \
       the datatype M.d, whose structure is sealed with :>; seal the structure \
       with : or declare the datatype outside it";
    diagnostic "an abstract type"
      ~declarations:
        "structure Meters :> sig type t end = struct type t = int end"
      "Meters.t"
      "a value of type Meters.t cannot be sent to another app: it holds a value \
       of the abstract type Meters.t, which only its own module can make; send \
       the plain data and check it on arrival";
  ]

let () =
  Alcotest.run "crossing"
    [
      ("accepted", accepted); ("refused", refused); ("diagnostics", diagnostics);
    ]
