(* The messages of a program: which message operations are checked, what the
   build says of each that is refused, and the descriptors that the types it
   sends are given.  No process exists yet, so a program takes the address it
   sends to from [none], which never returns one. *)

let none =
  "fun none () : 'a Process.pid = General.unreachable ()\n\
   fun some () : 'a = General.unreachable ()\n"

let build text =
  match Driver.program Driver.chosen ~path:"m.sml" (none ^ text) with
  | Ok _ -> []
  | Error (Refused texts) -> texts
  | Error (Internal text) -> Alcotest.fail ("internal error: " ^ text)

let diagnostics name text expected =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check (list string)) "the diagnostics" expected (build text))

let accepted name text = diagnostics name text []

(* A refusal at [at] of a message of type [ty], reached by [path]. *)
let refusal ~at ty reason path =
  Printf.sprintf
    "m.sml:%s: a value of type %s cannot be a message: %s; instantiation path: \
     %s"
    at ty reason path

let holds_bits place =
  Printf.sprintf
    "it holds a bits value%s; send its bits as a bytes value, padded to whole \
     bytes, and their number beside it"
    place

let holds_ref = "it holds a ref; send what the ref holds"
let holds_array = "it holds an array; send its elements as a vector"

let holds_mailbox place =
  Printf.sprintf
    "it holds a mailbox, which only its own process receives from%s; send its \
     address, which Process.self gives"
    place

let holds_function place =
  Printf.sprintf
    "it holds a function%s; send the data the function would be applied to or \
     a constructor that names what to do, and let the receiver apply its own \
     function"
    place

(* ---- The room of a receive with a deadline ---- *)

(* The opcodes of [text]'s listing that reserve, take or receive, in order. *)
let allocating text =
  let manifest =
    match
      Manifest.read ~path:"m.toml"
        "[app]\nmax_message_bytes = 64\n[[process]]\nname = \"one\"\nentry = \"main\"\nstart = 1\n\
         stack_bytes = 1024\nheap_space_bytes = 2048\nscratch_bytes = 1024\nmailbox_bytes = 128\n\
         on_fault = \"stop\"\n"
    with
    | Ok manifest -> manifest
    | Error text -> Alcotest.fail text
  in
  match Driver.app { Driver.chosen with repeats = Compute_again } ~kinds:(Kinds.release ()) ~manifest ~path:"m.sml" text with
  | Error _ -> Alcotest.fail "the program was not built"
  | Ok built -> (
      match Driver.listing built with
      | Error _ -> Alcotest.fail "the program has no listing"
      | Ok listing ->
          let words line = List.filter (( <> ) "") (String.split_on_char ' ' line) in
          List.filter
            (fun word -> List.mem word [ "RESERVE"; "ALLOC"; "RECVBY" ])
            (List.concat_map words (String.split_on_char '\n' listing)))

(* An option that is an object of its own is made of the message with no RESERVE
   between, unless the message has no object and so no RESERVE before it. *)
let option_reserved () =
  let of_type ty =
    allocating
      (Printf.sprintf
         "fun main ((), self : (%s) Process.mailbox) =\n\
          case Process.receiveBy (self, Time.deadline (Time.fromSeconds 1)) of\n\
          SOME m => ignore (Process.send (Process.self self, m)) | NONE => ()\n"
         ty)
  in
  let check name expected ty = Alcotest.(check (list string)) name expected (of_type ty) in
  check "a message of objects" [ "RESERVE"; "RECVBY"; "ALLOC" ] "int * int * int vector * int";
  check "a message of none" [ "RECVBY"; "RESERVE"; "ALLOC" ] "int * int * int * int";
  check "an option in slots" [ "RESERVE"; "RECVBY" ] "string"

(* ---- Time and timers ---- *)

let box = "fun box () : int Process.mailbox = General.unreachable ()\nfun main () = "

let timers =
  let refused name text expected = diagnostics name (box ^ text) [ expected ] in
  [
    accepted "durations, which need no clock"
      "val limit = Time.fromSeconds 5\nfun main () = (limit, Time.fromMilliseconds 1)";
    accepted "a deadline" (box ^ "Time.deadline (Time.fromSeconds 1)\n");
    accepted "an instant that has come" (box ^ "fn t => Time.reached t\n");
    accepted "a receive with a deadline"
      (box ^ "ignore (Process.receiveBy (box (), Time.deadline (Time.fromSeconds 1)))\n");
    accepted "a receive with a deadline, not applied" (box ^ "fn t => Process.receiveBy (box (), t)\n");
    accepted "a timer" (box ^ "Process.sendAfter (box (), Time.fromSeconds 1, 1)\n");
    accepted "a timer that repeats" (box ^ "Process.sendEvery (box (), Time.fromSeconds 1, 1)\n");
    accepted "a cancellation" (box ^ "fn t => Process.cancel t\n");
    refused "a function in a timer's message"
      "fn (b : (int -> int) Process.mailbox) => Process.sendAfter (b, Time.fromSeconds 1, fn n => n)"
      "basis/process.sml:174:7: a value of type int -> int cannot be a message: it holds a function; send the data the function would be applied to or a constructor that \
       names what to do, and let the receiver apply its own function; \
       instantiation path: main.0 -> sendAfter.1 (used at m.sml:4:56)";
    refused "a token sent" "fn (p : Process.token Process.pid, t) => Process.send (p, t)"
      "m.sml:4:56: a value of type token cannot be a message: it holds a token, which \
       only the process that has it can use; instantiation path: main.0";
    refused "an origin sent" "fn (p : Process.origin Process.pid, t) => Process.send (p, t)"
      "m.sml:4:57: a value of type origin cannot be a message: it holds a token, which \
       only the process that has it can use, at the payload of Timer, field token; \
       instantiation path: main.0";
    refused "an origin of one kind alone"
      "fn (Process.Peer {app}) => app"
      "m.sml:4:15: this match is not exhaustive: no rule matches Timer _";
    accepted "every form with an origin, and the origin's type named"
      (box
     ^ "fn (r, t) =>\n\
        let val {message, origin} = Process.receiveFrom (box ())\n\
        val from : Process.origin = #origin (Process.receiveFromIn (r, box ()))\n\
        in case Process.receiveFromBy (box (), t) of\n\
        SOME {origin = Process.Timer {token, missed}, message} => (Process.cancel token; missed)\n\
        | SOME {origin = Process.Peer {app}, message} => U16.toInt app + message\n\
        | SOME {origin = Process.Reply {token}, message} => (Reply.cancel token; message)\n\
        | SOME {origin = Process.Device {token}, message} => (Process.cancel token; message)\n\
        | NONE => 0 end\n");
    refused "a duration as a deadline" "Process.receiveBy (box (), Time.fromSeconds 1)"
      "m.sml:4:33: type mismatch in the argument of an application: expected int \
       mailbox * Time.instant, found int mailbox * Time.duration";
    refused "a number as a duration" "Process.sendAfter (box (), 50, 1)"
      "m.sml:4:33: type mismatch in the argument of an application: expected int \
       mailbox * Time.duration * int, found int mailbox * int * int";
    refused "a timer's message of another type" "Process.sendAfter (box (), Time.fromSeconds 1, true)"
      "m.sml:4:33: type mismatch in the argument of an application: expected int \
       mailbox * Time.duration * int, found int mailbox * Time.duration * bool";
    accepted "tokens compared"
      (box ^ "fn (a : Process.token, b, c : Reply.token, d) => a = b andalso c <> d\n");
    refused "a timer's token compared with a target's"
      "fn (a : Process.token, b : Reply.token) => a = b"
      "m.sml:4:58: type mismatch in the argument of an application: expected token * \
       token, found token * Reply.token";
    refused "tokens ordered" "fn (a : Process.token, b) => a < b"
      "m.sml:4:44: `<` does not apply to token";
    accepted "a question with a deadline"
      (box
     ^ "fn limit =>\n\
        let val {replyTo, token} = Reply.expect (box ())\n\
        in case Reply.receiveFromBy (box (), token, limit) of\n\
        SOME {message, origin = Process.Reply {token = t}} => if t = token then message else 0\n\
        | _ => (Reply.cancel token; 1) end\n");
    accepted "a reply address passed on"
      (box
     ^ "fn (p : {n : int, to : int Reply.replyTo} Process.pid, {n, to}) =>\n\
        case Process.send (p, {n = n + 1, to = to}) of\n\
        Ok () => Ok () | Err _ => Reply.send (to, n)\n");
    refused "an answer of another type" "fn (to : int Reply.replyTo) => Reply.send (to, true)"
      "m.sml:4:57: type mismatch in the argument of an application: expected int \
       replyTo * int, found int replyTo * bool";
    refused "a timer's token where a wait closes a target"
      "fn (token : Process.token, t) => Reply.receiveBy (box (), token, t)"
      "m.sml:4:64: type mismatch in the argument of an application: expected int \
       mailbox * Reply.token * Time.instant, found int mailbox * token * 'a";
    refused "a target's token canceled as a timer" "fn (token : Reply.token) => Process.cancel token"
      "m.sml:4:58: type mismatch in the argument of an application: expected token, \
       found Reply.token";
    refused "a target's token sent" "fn (p : Reply.token Process.pid, t) => Process.send (p, t)"
      "m.sml:4:54: a value of type Reply.token cannot be a message: it holds a \
       Reply.token, which only the process that has it can use; instantiation path: main.0";
    refused "reply addresses compared" "fn (a : int Reply.replyTo, b) => a = b"
      "m.sml:4:48: `=` does not apply to reply addresses, which have no comparison: \
       compare the tokens that `Reply.expect` gave beside them";
    refused "a function in an answer" "fn (to : (int -> int) Reply.replyTo) => Reply.send (to, fn n => n)"
      "m.sml:4:55: a value of type int -> int cannot be a message: it holds a function; \
       send the data the function would be applied to or a constructor that names what \
       to do, and let the receiver apply its own function; instantiation path: main.0";
    refused "an answer matched as a full mailbox"
      "fn (to : int Reply.replyTo) => case Reply.send (to, 1) of Err Process.Full => 1 | _ => 0"
      "m.sml:4:73: type mismatch in the patterns of a match: expected (unit, \
       replyError) result, found (unit, sendError) result";
    refused "instants compared" "fn (a : Time.instant, b) => a = b"
      "m.sml:4:43: `=` does not apply to an abstract type its signature specifies with \
       `type`; specify it with `eqtype` if its representation admits `=`, or export a \
       comparison";
    refused "durations added" "Time.fromSeconds 1 + Time.fromSeconds 1"
      "m.sml:4:15: `+` does not apply to Time.duration";
    refused "instants ordered" "fn (a : Time.instant, b) => a < b"
      "m.sml:4:43: `<` does not apply to Time.instant";
    refused "a deadline made at build time" "1\nval limit = Time.deadline (Time.fromSeconds 1)"
      "unsupported: reading the clock, which build-time evaluation may not run (create \
       the state in the process that uses it; for a table, a vector built by \
       Vector.tabulate or Vector.fromList) at basis/process.sml:138:29, in the \
       declaration at m.sml:5:1";
    refused "a negative duration made at build time" "1\nval back = Time.fromSeconds ~5"
      "fault Overflow at basis/process.sml:202:40, in the declaration at m.sml:5:1";
    refused "the time of day" "Time.now ()"
      "m.sml:4:15: this name is not bound; `Time.now` is not offered, since SML's \
       reads the calendar and `Time` counts on the engine's clock: write \
       `Time.deadline (Time.fromSeconds 5)` for the instant five seconds from now, and \
       `Time.reached` to ask whether an instant has come; calendar time comes only \
       from an import of the app";
    refused "times added" "Time.+ (1, 2)"
      "m.sml:4:15: SMLMicro 0.1 has no qualified operator names: `Time` adds no times; \
       write `Time.deadline (Time.fromSeconds 5)` for the instant five seconds from \
       now";
    refused "times subtracted" "Time.- (1, 2)"
      "m.sml:4:15: SMLMicro 0.1 has no qualified operator names: `Time` does not give \
       the time between two instants; `Time.compare` orders them, and \
       `Process.sendEvery` does something at every period";
    refused "times ordered" "Time.<= (1, 2)"
      "m.sml:4:15: SMLMicro 0.1 has no qualified operator names: write `Time.compare \
       (a, b)`, which orders two instants, or `Time.reached t`, which asks whether the \
       instant `t` has come";
    refused "a stopwatch" "Timer.startRealTimer ()"
      "m.sml:4:15: this structure name is not bound";
  ]

(* ---- Which operations are checked ---- *)

let direct =
  [
    accepted "a number" "fun main () = Process.send (none (), 1)";
    accepted "the errors, by name"
      "fun main () =\n\
       case Process.send (none (), 1) of\n\
       Ok () => 0 | Err Process.Full => 1 | Err Process.Closed => 2\n\
       | Err Process.TooLarge => 3";
    accepted "an address, and the type of its own messages"
      "datatype request = Ask of request Process.pid * int | Stop\n\
       fun main () = Process.send (none (), Ask (none (), 1))";
    accepted "a sealed type"
      "signature S = sig type t val make : int -> t end\n\
       structure M :> S = struct type t = int fun make n = n end\n\
       fun main () = Process.send (none (), M.make 1)";
    accepted "a value kept in a region"
      "datatype wide = Wide of u32 * u32 * u32 * u32\n\
       fun main () = region r limit 64 in\n\
       let val w = Wide (1, 2, 3, 4) at r in\n\
       Process.send (none (), w) end end";
    accepted "a type nothing fixes, which is unit"
      "fun main () = Process.send (none (), some ())";
    diagnostics "a bits value, a ref, an array and a function, each refused"
      "fun main () = (\n\
       Process.send (none () : { a : int, b : bits } Process.pid, some ());\n\
       Process.send (none () : int ref Process.pid, some ());\n\
       Process.send (none () : int array Process.pid, some ());\n\
       Process.send (none (), SOME (fn n => n + 1)))"
      [
        refusal ~at:"4:1" "{a : int, b : bits}" (holds_bits ", at field b")
          "main.0";
        refusal ~at:"5:1" "int ref" holds_ref "main.0";
        refusal ~at:"6:1" "int array" holds_array "main.0";
        refusal ~at:"7:1" "(int -> int) option"
          (holds_function ", at the payload of SOME")
          "main.0";
      ];
    diagnostics "a part behind a seal"
      "signature S = sig type t end\n\
       structure M :> S = struct type t = int ref end\n\
       fun main () = Process.send (none () : M.t Process.pid, some ())"
      [ refusal ~at:"5:15" "M.t" holds_ref "main.0" ];
    diagnostics "a type no value of which is within the default limit"
      (Printf.sprintf
         "datatype big = Big of %s\n\
          fun main () = Process.send (none () : big Process.pid, some ())"
         (String.concat " * " (List.init 17 (fun _ -> "u32"))))
      [
        refusal ~at:"4:15" "big"
          "its smallest value takes 68 bytes, more than the message limit of 64"
          "main.0"
        ^ "; the build has no project file, so the limit is 64: write a project file with [app] \
           and under it max_message_bytes = 68";
      ];
    diagnostics "a region is no message"
      "fun main () = region r limit 64 in Process.send (none (), r) end"
      [
        "m.sml:3:36: a type variable is instantiated here with region, \
         which holds `region`: a polymorphic function or datatype does \
         not take a region; write a function that takes the region as a \
         parameter of its own";
      ];
    diagnostics "a message of another type than the process takes"
      "fun main () = Process.send (none () : int Process.pid, true)"
      [
        "m.sml:3:28: type mismatch in the argument of an application: \
         expected int pid * int, found int pid * bool";
      ];
    diagnostics "a send at build time"
      "fun f (p : int Process.pid) = Process.send (p, 1)\n\
       val sent = f (none ())\n\
       fun main () = 0"
      [
        "fault Unreachable at m.sml:1:32, in the declaration at \
         m.sml:4:1";
      ];
  ]

(* Code no entry reaches is neither walked nor refused. *)
let unused =
  "fun unused (p : bits Process.pid, x) = Process.send (p, x)\n"

let reach =
  [
    diagnostics "a send no entry reaches is not checked"
      (unused ^ "fun main () = 0") [];
    accepted "nor does it stop the check of another"
      (unused ^ "fun main () = Process.send (none (), 1)");
    diagnostics "a send that an entry reaches is"
      (unused ^ "fun main () = unused (none (), some ())")
      [
        refusal ~at:"3:40" "bits" (holds_bits "")
          "main.0 -> unused.1 (used at m.sml:4:15)";
      ];
    diagnostics "a forwarder that no use gives a type"
      "fun forward (p, x) = Process.send (p, x)\nfun main () = 0" [];
  ]

(* ---- Other names, and uses as a value ---- *)

let aliases =
  [
    diagnostics "a top-level name of send"
      "val tell = Process.send\n\
       fun main () = (tell (none (), 1); tell (none (), some () : int ref))"
      [
        refusal ~at:"4:35" "int ref" holds_ref
          "main.0";
      ];
    diagnostics "a local name of send"
      "fun main () = let val tell = Process.send in\n\
       tell (none (), 1); tell (none (), some () : int ref) end"
      [
        refusal ~at:"3:30" "int ref" holds_ref
          "main.0 -> tell [int ref] (used at m.sml:4:20)";
      ];
    diagnostics "send opened"
      "open Process\nfun main () = send (none (), some () : int ref)" [
        refusal ~at:"4:15" "int ref" holds_ref
          "main.0";
      ];
    diagnostics "send passed as a value"
      "fun apply f x = f x\n\
       fun main () = apply Process.send (none (), some () : int ref)"
      [
        refusal ~at:"4:21" "int ref" holds_ref
          "main.0";
      ];
    diagnostics "send in a data structure"
      "datatype 'a way = Way of 'a Process.pid * local 'a -> (unit, \
       Process.sendError) result\n\
       val way = Way Process.send\n\
       fun main () = case way of Way f => f (none (), some () : int ref)"
      [
        refusal ~at:"5:20" "int ref" holds_ref
          "main.0";
      ];
    diagnostics "a fn that sends"
      "fun main () = let val tell = fn (p, x) => Process.send (p, x) in\n\
       tell (none (), 1); tell (none (), some () : int ref) end"
      [
        refusal ~at:"3:43" "int ref" holds_ref
          "main.0 -> tell [int ref] (used at m.sml:4:20)";
      ];
  ]

(* ---- Receiving, and the mailbox of a process ---- *)

(* No entry is handed a mailbox yet, so a program takes one from [box], which
   never returns one. *)
let receiving name text expected =
  diagnostics name
    ("fun box () : 'a Process.mailbox = General.unreachable ()\n" ^ text)
    expected

let receives name text = receiving name text []

let mailboxes =
  [
    receives "receive" "fun main () = Process.receive (box () : int Process.mailbox)";
    receives "receiveIn"
      "fun main () = region r limit 64 in\n\
       Bytes.length (Process.receiveIn (r, box ())) end";
    receives "self"
      "fun main () = let val me = Process.self (box () : bytes Process.mailbox) in () end";
    receives "a mailbox passed on, captured and kept in a value"
      "fun main () =\n\
       let val m : int Process.mailbox = box ()\n\
       val kept = ref (SOME m)\n\
       fun next () = Process.receive m\n\
       fun loop (m : int Process.mailbox, n) = if n = 0 then next () else loop (m, n - 1)\n\
       in loop (m, 3) end";
    receives "more mailboxes in one value than a value has slots"
      (Printf.sprintf
         "fun main () = let val m : int Process.mailbox = box () val all = (%s) in\n\
          Process.receive m end"
         (String.concat ", " (List.init 257 (fun _ -> "m"))));
    receiving "the messages of a mailbox are checked at each operation"
      "fun main () = region r limit 64 in\n\
       (Process.receive (box () : int ref Process.mailbox);\n\
       Process.receiveIn (r, box () : (int * bits) Process.mailbox);\n\
       Process.self (box () : u8 array Process.mailbox); ()) end"
      [
        refusal ~at:"5:2" "int ref" holds_ref "main.0";
        refusal ~at:"6:1" "int * bits" (holds_bits ", at component 2") "main.0";
        refusal ~at:"7:1" "u8 array" holds_array "main.0";
      ];
    receiving "through a function, at its types"
      "fun next m = Process.receive m\n\
       fun main () = (next (box () : int Process.mailbox);\n\
       next (box () : int ref Process.mailbox); ())"
      [
        refusal ~at:"4:14" "int ref" holds_ref
          "main.0 -> next.3 (used at m.sml:6:1)";
      ];
    receiving "a top-level name, a value passed on and an opened name"
      "val take = Process.receive\n\
       fun apply f x = f x\n\
       open Process\n\
       fun main () = (take (box () : int ref mailbox);\n\
       apply Process.self (box () : int ref mailbox);\n\
       receive (box () : int ref mailbox); ())"
      [
        refusal ~at:"7:16" "int ref" holds_ref "main.0";
        refusal ~at:"8:7" "int ref" holds_ref "main.0";
        refusal ~at:"9:1" "int ref" holds_ref "main.0";
      ];
    receiving "a mailbox sent, alone, inside a value and under a seal"
      "structure Own :> sig type t val make : unit -> t end =\n\
       struct type t = int Process.mailbox fun make () = box () end\n\
       fun main () = (Process.send (none (), box () : int Process.mailbox);\n\
       Process.send (none (), SOME (1, box () : int Process.mailbox));\n\
       Process.send (none (), Own.make ()); ())"
      [
        refusal ~at:"6:16" "int mailbox" (holds_mailbox "") "main.0";
        refusal ~at:"7:1" "(int * int mailbox) option"
          (holds_mailbox ", at the payload of SOME, component 2") "main.0";
        refusal ~at:"8:1" "Own.t" (holds_mailbox "") "main.0";
      ];
    receiving "a closure over a mailbox sent"
      "fun main () = let val m : int Process.mailbox = box () in\n\
       Process.send (none (), fn () => Process.receive m) end"
      [ refusal ~at:"5:1" "unit -> int" (holds_function "") "main.0" ];
    receiving "a mailbox of mailboxes"
      "fun main () = Process.receive (box () : int Process.mailbox Process.mailbox)"
      [ refusal ~at:"4:15" "int mailbox" (holds_mailbox "") "main.0" ];
    receiving "a cell for a mailbox at the top level"
      "val kept : int Process.mailbox option ref = ref NONE\n\
       fun main () = kept := SOME (box ())"
      [
        "unsupported: creating a ref, which build-time evaluation may not run \
         (create the state in the process that uses it; for a table, a vector \
         built by Vector.tabulate or Vector.fromList) at m.sml:4:45, in the \
         declaration at m.sml:4:1";
      ];
    receiving "the address of another message type"
      "fun main () = let val m : int Process.mailbox = box () in\n\
       Process.send (Process.self m, \"one\") end"
      [
        "m.sml:5:14: type mismatch in the argument of an application: expected \
         int pid * int, found int pid * string";
      ];
    receiving "a receive from an address"
      "fun main () = Process.receive (none () : int Process.pid)"
      [
        "m.sml:4:32: type mismatch in the argument of an application: expected \
         'a mailbox, found int pid";
      ];
    receiving "a message of a region taken for one of the heap"
      "val take : region * bytes Process.mailbox -> bytes = Process.receiveIn\n\
       fun main () = ()"
      [
        "m.sml:4:5: two function types differ in a `local` mark: one has bytes \
         where the other has local bytes, and marks must be equal wherever a \
         type can hold a reference: write the same marks on both";
      ];
    receiving "two mailboxes compared"
      "fun main () = (box () : int Process.mailbox) = box ()"
      [
        "m.sml:4:15: `=` does not apply to mailboxes, which have no comparison; \
         compare the addresses that Process.self gives";
      ];
  ]

(* ---- One function at several types ---- *)

let forwarders =
  "fun forward (p, x) = Process.send (p, x)\n\
   fun twice (p, x) = forward (p, x)\n"

let at_bytes = "twice (none (), some () : bytes)"
let at_bits = "twice (none (), some () : bits)"
let main uses = Printf.sprintf "fun main () = (%s)" (String.concat "; " uses)

let settled =
  [
    diagnostics "bits after bytes, whose leaves are the same"
      (forwarders ^ main [ at_bytes; at_bits ])
      [
        refusal ~at:"3:22" "bits" (holds_bits "")
          "main.0 -> twice.4 (used at m.sml:5:50) -> forward.6 (used at \
         m.sml:4:20)";
      ];
    diagnostics "bits before bytes"
      (forwarders ^ main [ at_bits; at_bytes ])
      [
        refusal ~at:"3:22" "bits" (holds_bits "")
          "main.0 -> twice.1 (used at m.sml:5:16) -> forward.5 (used at \
         m.sml:4:20)";
      ];
    diagnostics "a top-level fn, used by a polymorphic function"
      ("val tell = fn (p, x) => Process.send (p, x)\n\
        fun forward (p, x) = tell (p, x)\n"
      ^ main
          [ "forward (none (), some () : bytes)";
            "forward (none (), some () : bits)" ])
      [
        refusal ~at:"3:25" "bits" (holds_bits "")
          "main.0 -> forward.4 (used at m.sml:5:52) -> tell.6 (used at \
           m.sml:4:22)";
      ];
    diagnostics "a function in a top-level value, used by a polymorphic one"
      ("fun send (p, x) = Process.send (p, x)\n\
        val sends = (send, SOME send)\n\
        val (_, again) = sends\n\
        fun forward (p, x) = case again of SOME f => f (p, x) | NONE => Ok ()\n"
      ^ main
          [ "forward (none (), some () : bytes)";
            "forward (none (), some () : bits)" ])
      [
        refusal ~at:"3:19" "bits" (holds_bits "")
          "main.0 -> forward.4 (used at m.sml:7:52) -> send.6 (used at \
           m.sml:6:27)";
      ];
    diagnostics "a function of the variable around it"
      "fun relay p = let fun each x = Process.send (p, x) in each end\n\
       fun main () = (relay (none ()) (some () : bytes);\n\
       relay (none ()) (some () : bits))"
      [
        refusal ~at:"3:32" "bits" (holds_bits "")
          "main.0 -> relay.4 (used at m.sml:5:1) -> each.6 (used at \
         m.sml:3:55)";
      ];
    diagnostics "a list of messages, through the Basis"
      "fun main () = List.app\n\
       (fn x => case Process.send (none (), x) of Ok () => () | Err _ => ())\n\
       (some () : bits list)"
      [
        refusal ~at:"4:15" "bits" (holds_bits "")
          "main.0";
      ];
    diagnostics "a variable of units alone is counted"
      ("fun f0 x = Process.send (none (), x)\n"
      ^ String.concat "\n"
          (List.init 13 (fun i ->
               Printf.sprintf "fun f%d x = f%d (x, x)" (i + 1) i))
      ^ "\nfun main () = f13 ()")
      [
        "m.sml:6:12: this type has more than 4096 nodes; instantiation \
         path: main.0 -> f13.1 (used at m.sml:17:15) -> f12.2 (used at \
         m.sml:16:13) -> f11.3 (used at m.sml:15:13) -> ... 4 more ... \
         -> f6.8 (used at m.sml:10:12) -> f5.9 (used at m.sml:9:12) -> \
         f4.10 (used at m.sml:8:12) -> f3.11 (used at m.sml:7:12)";
      ];
  ]

(* A sealed type whose argument no value shows, and a value of it that names
   its argument twice as often each time. *)
let tagged =
  "structure S :> sig type 'a t val make : 'a -> 'a t\n\
   val double : 'a t -> ('a * 'a) t end = struct\n\
   type 'a t = int fun make _ = 1 fun double n = n end\n"

let rec repeated count make inner =
  if count = 0 then inner else make (repeated (count - 1) make inner)

(* A top-level value [value] of a type that a seal alone gives a variable,
   used at a type of which only that variable says what is sent. *)
let held name value ~at ~message ~path =
  diagnostics
    (Printf.sprintf "%s in a sealed value whose type has no variable" name)
    (Printf.sprintf
       "type 'a way = 'a Process.pid * local 'a -> (unit, Process.sendError) \
        result\n\
        fun send (p, x) = Process.send (p, x) fun make () : 'a way list = [send]\n\
        structure S :> sig type 'a t val some : 'a -> 'a t\n\
        val ways : 'a t way list end = struct\n\
        type 'a t = int ref fun some _ = General.unreachable ()\n\
        val ways : int ref way list = %s end\n\
        fun h (p, x) = List.hd S.ways (p, S.some x)\n\
        fun main () = h (none (), 1)" value)
    [ refusal ~at message holds_ref
        ("main.0 -> h.1 (used at m.sml:10:15)" ^ path) ]

let hidden_arguments =
  [
    accepted "the argument of a sealed type"
      (tagged
     ^ "fun forward (p, x) = Process.send (p, S.make x)\n\
        fun main () = (forward (none (), 1); forward (none (), true))");
    diagnostics "an argument that doubles behind a seal is counted"
      (tagged ^ "fun main () = Process.send (none (), "
      ^ repeated 20 (Printf.sprintf "S.double (%s)") "S.make 1"
      ^ ")")
      [ "m.sml:6:15: this type has more than 4096 nodes; instantiation path: \
         main.0" ];
    held "a function" "[send]" ~at:"4:19" ~message:"int S.t"
      ~path:" -> send.4 (used at m.sml:9:24)";
    held "send itself" "[Process.send]" ~at:"9:24" ~message:"int S.t" ~path:"";
    held "a fn" "[fn (p, x) => Process.send (p, x)]" ~at:"8:45"
      ~message:"int ref" ~path:" -> fn.4 (used at m.sml:9:24)";
    held "what a function gives" "make ()" ~at:"4:19" ~message:"int S.t"
      ~path:" -> send.4 (used at m.sml:9:24)";
    diagnostics "a type sealed twice keeps its argument"
      "structure B :> sig type 'a t val make : 'a -> 'a t end =\n\
       struct type 'a t = int fun make _ = 1 end\n\
       structure A :> sig type 'a t val make : 'a -> 'a t\n\
       val send : 'a t -> unit end = struct type 'a t = 'a B.t\n\
       fun make x = B.make x\n\
       fun send (x : 'a B.t) =\n\
       ignore (Process.send (none (), NONE : 'a option)) end\n\
       fun main () = A.send (A.make (ref 1))"
      [
        refusal ~at:"9:9" "int ref option"
          "it holds a ref, at the payload of SOME; send what the ref holds"
          "main.0 -> send.1 (used at m.sml:10:15)";
      ];
    accepted "a seal in the argument of a seal, many deep"
      ("structure S :> sig type 'a t val make : 'a -> 'a t end =\n\
        struct datatype 'a u = U of 'a type 'a t = 'a u fun make x = U x end\n\
        fun send (p, x) = Process.send (p, x)\n\
        fun main () = send (none (), "
      ^ repeated 12 (Printf.sprintf "S.make (%s)") "1"
      ^ ")");
    diagnostics "a use too large to read hides no send"
      (Printf.sprintf
         "datatype ('a, 'b) v = V\n\
          type 'a d = ('a, 'a) v\n\
          val pair = (fn (p, x) => Process.send (p, x), V : %s)\n\
          val pick = fn y => #1 pair y\n\
          fun forward (p, x) = pick (p, x)\n\
          fun main () = (forward (none (), 1); forward (none (), \"a\"))"
         (repeated 12 (Printf.sprintf "%s d") "int"))
      [ "m.sml:6:23: this type has more than 4096 nodes; instantiation path: \
         main.0 -> forward.1 (used at m.sml:8:16) -> pick.5 (used at \
         m.sml:7:22)" ];
  ]

(* A function of [count] variables that sends them all, and as many uses of it
   in a function no entry reaches: each use is read once. *)
let many_uses () =
  let count = 200 in
  let each form = List.init count form in
  let text =
    Printf.sprintf
      "fun wide (%s) = (%s)\nfun unused () = (%s)\nfun main () = 0"
      (String.concat ", " (each (Printf.sprintf "x%d")))
      (String.concat "; "
         (each (fun i ->
              Printf.sprintf "ignore (Process.send (none (), x%d))" i)))
      (String.concat "; " (each (fun _ -> "ignore wide")))
  in
  let before = Gc.minor_words () in
  Alcotest.(check (list string)) "the diagnostics" [] (build text);
  let words = Gc.minor_words () -. before in
  Alcotest.(check bool)
    (Printf.sprintf "%.0f words allocated, within the bound" words)
    true (words < 4e8)

(* ---- Descriptors ---- *)

let program text =
  match Message_types.of_text (none ^ text) with
  | Error message -> Alcotest.fail message
  | Ok types -> Message_types.settled types

let messages ?(limit = 64) text =
  let mono = program text in
  match App_messages.check mono ~limit with
  | Ok messages -> (mono, messages)
  | Error refusals ->
      Alcotest.fail (String.concat "\n" (List.map App_messages.describe refusals))

let described (_, messages) =
  List.map
    (fun ({ table; types; _ } : Descriptors.descriptor) ->
      ( Codec_table.text ~name:Core_type.datatype_text table,
        List.sort String.compare
          (List.map (fun ty -> String.concat "" (Types.describe [ ty ])) types) ))
    (Descriptors.descriptors (App_messages.descriptors messages))

let types_of found = List.map snd (described found)

(* How many instances [name] has. *)
let instances (mono, _) name =
  List.length
    (List.filter
       (fun instance ->
         String.equal (Value_var.name (Mono.binding instance).var) name)
       (Mono.functions mono))

(* The descriptors of [text], as the types that share each, and the number of
   instances of [forward]. *)
let descriptors name text ~shared ~forward =
  Alcotest.test_case name `Quick (fun () ->
      let found = messages text in
      Alcotest.(check (list (list string)))
        "the types of each descriptor" (List.sort compare shared)
        (List.sort compare (types_of found));
      Alcotest.(check int) "the instances" forward (instances found "forward"))

let both name uses ~shared ~forward =
  [
    descriptors name (forwarders ^ main uses) ~shared ~forward;
    descriptors (name ^ ", the calls exchanged")
      (forwarders ^ main (List.rev uses))
      ~shared ~forward;
  ]

let numbering =
  both "one table, two types"
    [ "twice (none (), 1)"; "twice (none (), {a = 1})" ]
    ~shared:[ [ "int"; "{a : int}" ] ]
    ~forward:2
  @ both "two tables of the same leaves"
      [ at_bytes; "twice (none (), some () : string)" ]
      ~shared:[ [ "bytes" ]; [ "string" ] ]
      ~forward:2
  @ [
      descriptors "one type at two calls"
        (forwarders ^ main [ "twice (none (), 1)"; "forward (none (), 2)" ])
        ~shared:[ [ "int" ] ] ~forward:1;
      descriptors "two functions that call each other"
        "fun forward (p, x, n) = if n = 0 then Process.send (p, x)\n\
         else other (p, x, n - 1)\n\
         and other (p, x, n) = forward (p, x, n)\n\
         fun main () = (forward (none (), 1, 1); forward (none (), {a = 1}, 1))"
        ~shared:[ [ "int"; "{a : int}" ] ]
        ~forward:2;
      descriptors "a variable no message reaches keeps to its leaves"
        "fun forward (p, x, y) = (y; Process.send (p, x))\n\
         fun main () = (forward (none (), 1, 1); forward (none (), 1, {a = 1}))"
        ~shared:[ [ "int" ] ] ~forward:1;
      descriptors "addresses of two processes and two numbers"
        "fun forward (p, x) = Process.send (p, x)\n\
         fun main () = (forward (none (), none () : int Process.pid);\n\
         forward (none (), none () : bits Process.pid);\n\
         forward (none (), some () : u32 * u32))"
        ~shared:[ [ "bits pid"; "int pid" ]; [ "u32 * u32" ] ]
        ~forward:3;
      descriptors "the argument of a sealed type, sent itself"
        (tagged
       ^ "fun forward (_ : 'a S.t) = Process.send (none (), some () : 'a)\n\
          fun main () = (forward (S.make 1); forward (S.make {a = 1});\n\
          forward (S.make (1, true)))")
        ~shared:[ [ "int"; "{a : int}" ]; [ "int * bool" ] ]
        ~forward:3;
      descriptors "a sealed type and the type it stands for"
        "signature S = sig type t end\n\
         structure M :> S = struct type t = int end\n\
         fun forward (p, x) = Process.send (p, x)\n\
         fun main () = (forward (none (), some () : M.t); forward (none (), 1))"
        ~shared:[ [ "M.t"; "int" ] ]
        ~forward:2;
    ]

let types_sent =
  [
    "twice (none (), some () : bytes)"; "twice (none (), some () : string)";
    "twice (none (), some () : wide option)"; "twice (none (), {a = 1})";
    "twice (none (), 1)"; "twice (none (), none () : int Process.pid)";
    "twice (none (), some () : (u8 * u16) vector)";
  ]

let same_twice () =
  let text uses =
    "datatype wide = Wide of u32 * u32 * u32 * u32 | Text of string\n"
    ^ forwarders ^ main uses
  in
  let first = described (messages (text types_sent)) in
  let same what found =
    Alcotest.(check (list (pair string (list string)))) what first found
  in
  Alcotest.(check int) "the descriptors" 6 (List.length first);
  same "built again" (described (messages (text types_sent)));
  same "the uses in the other order"
    (described (messages (text (List.rev types_sent))))

(* What the lowering of a message operation asks: its type as the function's
   text has it, at each instance. *)
let asked () =
  let mono, found =
    messages
      (forwarders
      ^ main [ at_bytes; "twice (none (), some () : string)"; "twice (none (), 1)" ])
  in
  let numbers =
    List.filter_map
      (fun instance ->
        let binding = Mono.binding instance in
        if Value_var.name binding.var <> "forward" then None
        else
          Option.map
            (App_messages.descriptor_at found
               (Mono.function_place instance)
               (Value_var.span binding.var))
            (Primitive.message_type (Named Process_send) binding.function_ty))
      (Mono.functions mono)
  in
  Alcotest.(check (list int))
    "one number each" [ 0; 1; 2 ]
    (List.sort Int.compare
       (List.map (fun ({ number; _ } : App_messages.numbered) -> number) numbers))

(* The limit decides what is refused: 2 bytes hold no int. *)
let limit () =
  let mono = program "fun main () = Process.send (none (), 1)" in
  match App_messages.check mono ~limit:2 with
  | Ok _ -> Alcotest.fail "accepted"
  | Error [ refusal ] ->
      Alcotest.(check string)
        "the diagnostic"
        "a value of type int cannot be a message: its smallest value takes 4 \
         bytes, more than the message limit of 2; instantiation path: main.0"
        (App_messages.describe refusal)
  | Error _ -> Alcotest.fail "one refusal for one operation"

(* An address and the errors of a send are values like any other. *)
let addresses_alone () =
  match
    Driver.program Driver.chosen ~path:"m.sml"
      "fun kept (NONE : int Process.pid option) = 1 | kept (SOME _) = 2\n\
       fun why Process.Full = 1 | why Process.Closed = 2\n\
       | why Process.TooLarge = 3\n\
       fun main () = kept NONE + why Process.Closed"
  with
  | Ok _ -> ()
  | Error (Refused texts) -> Alcotest.fail (String.concat "\n" texts)
  | Error (Internal text) -> Alcotest.fail text

(* ---- Addresses compared ---- *)

let compiles name text = diagnostics name text []

let comparisons =
  [
    compiles "at one message type"
      "fun main () = (none () : int Process.pid) = none ()\n\
       andalso (none () : bits Process.pid) <> none ()";
    compiles "in a function over every message type"
      "fun among (who : 'a Process.pid, others) = List.exists (fn p => p = who) others\n\
       fun main () = among (none () : int Process.pid, [])\n\
       orelse among (none () : bytes Process.pid, [])";
    compiles "= as a value"
      "fun holds f = f (none () : int Process.pid, none ())\n\
       fun main () = holds (op =) orelse holds (op <>)";
    compiles "an eqtype that is an address"
      "structure Peer :> sig eqtype t val find : unit -> t end =\n\
       struct type t = int Process.pid fun find () = none () end\n\
       fun main () = Peer.find () = Peer.find ()";
    diagnostics "of two message types"
      "fun main () = (none () : int Process.pid) = (none () : bool Process.pid)"
      [
        "m.sml:3:15: type mismatch in the argument of an application: expected \
         int pid * int pid, found int pid * bool pid";
      ];
    diagnostics "an address inside a value"
      "fun main () = SOME (none () : int Process.pid) = NONE"
      [
        "m.sml:3:15: `=` does not apply to a datatype with a constructor that \
         takes an argument; compare these with a function that matches both";
      ];
    diagnostics "two addresses ordered"
      "fun main () = (none () : int Process.pid) < none ()"
      [ "m.sml:3:15: `<` does not apply to int pid" ];
  ]

let () =
  Alcotest.run "messages"
    [
      ("time and timers", timers);
      ("direct", direct);
      ("reach", reach);
      ("other names", aliases);
      ("mailboxes", mailboxes);
      ("addresses compared", comparisons);
      ("settled", settled);
      ("hidden arguments", hidden_arguments);
      ( "cost",
        [ Alcotest.test_case "many uses of many variables" `Quick many_uses ] );
      ( "descriptors",
        numbering
        @ [
            Alcotest.test_case "the same over two builds" `Quick same_twice;
            Alcotest.test_case "asked at each instance" `Quick asked;
            Alcotest.test_case "the limit" `Quick limit;
          ] );
      ( "with a deadline",
        [ Alcotest.test_case "the option's object is reserved before the wait" `Quick
            option_reserved ] );
      ( "without a message",
        [ Alcotest.test_case "compiled" `Quick addresses_alone ] );
    ]
