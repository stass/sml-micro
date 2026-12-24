(* The steps on mailboxes and addresses: the code of small programs as their
   listings show it, the mailbox of each class in the image, and what a build
   refuses.  What the programs mean is the evaluator's to say (test_app_run). *)

let class_ ?(start = 1) ?mailbox_bytes ?registrations name entry : Manifest.process_class =
  {
    name;
    entry = { qualifiers = []; name = entry };
    start;
    slots = max 1 start;
    memory = Normal;
    stack_bytes = 1024;
    heap_space_bytes = 1024;
    scratch_bytes = 0;
    mailbox_bytes;
    registrations;
    restart = None;
  }

let build ?(options = Driver.chosen) classes text =
  match
    Driver.app options ~manifest:{ max_message_bytes = 64; classes } ~path:"p.sml" text
  with
  | Ok built -> Ok built
  | Error (Refused texts) -> Error texts
  | Error (Internal text) -> Alcotest.fail ("internal error: " ^ text)

let built ?options classes text =
  match build ?options classes text with
  | Ok built -> built
  | Error texts -> Alcotest.fail (String.concat "\n" texts)

(* The instructions of the listing's code, one line each, with the class of a
   service that the instruction names; a function's line gives its name. *)
let code built =
  let listing =
    match Driver.listing built with
    | Ok text -> String.split_on_char '\n' text
    | Error _ -> Alcotest.fail "no listing"
  in
  let rec from = function
    | "code" :: rest -> rest
    | _ :: rest -> from rest
    | [] -> Alcotest.fail "a listing without code"
  in
  let rec shown = function
    | "placement" :: _ | [] -> []
    | line :: rest when String.starts_with ~prefix:"function" line ->
        List.nth (String.split_on_char ' ' line) 2 :: shown rest
    | line :: rest ->
        let parts = String.split_on_char ';' line in
        let head = List.hd parts in
        let instruction = String.trim (String.sub head 24 (String.length head - 24)) in
        let service =
          match parts with [ _; _; service ] -> [ String.trim service ] | _ -> []
        in
        String.concat "  " (("  " ^ instruction) :: service) :: shown rest
  in
  shown (from listing)

let golden ?options name classes text expected =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check (list string)) "the code" expected (code (built ?options classes text)))

let refused name classes text expected =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check (list string))
        "the diagnostics" expected
        (match build classes text with Ok _ -> [] | Error texts -> texts))

let ring = 64
(* A mailbox of byte strings needs room for the longest that a message holds. *)
let one = [ class_ "one" "main" ~mailbox_bytes:1024 ]

(* A class of two processes between the two services: a service's number is not
   its class's place in the table. *)
let ping_classes =
  [ class_ "asker" "ask" ~mailbox_bytes:ring;
    class_ "idle" "idle" ~start:2;
    class_ "player" "play" ~mailbox_bytes:ring ]

let ping =
  "datatype ball = Ping of int Process.pid | Stop\n\
   fun play ((), self : ball Process.mailbox) =\n\
   case Process.receive self of\n\
   Ping from => (ignore (Process.send (from, 1)); play ((), self))\n\
   | Stop => ()\n\
   fun ask ((), self : int Process.mailbox) =\n\
   case Service.send (Services.player, Ping (Process.self self)) of\n\
   Ok () => ignore (Process.receive self)\n\
   | Err Process.Full => ask ((), self)\n\
   | Err _ => ()\n\
   fun idle () = ()"

let loop =
  "fun main ((), self : bytes Process.mailbox) =\n\
   let fun go (kept, n) =\n\
   let val next = Process.receive self in\n\
   if Bytes.length next = 0 then n + Bytes.length kept else go (next, n + 1) end\n\
   in ignore (go (Process.receive self, 0)) end"

let in_region =
  "fun main ((), self : bytes Process.mailbox) =\n\
   ignore (region r limit 512 in Bytes.length (Process.receiveIn (r, self)) end)"

let found =
  "fun main ((), self : int Process.mailbox) =\n\
   case Service.whereis Services.one of\n\
   NONE => ()\n\
   | SOME address => if address = Process.self self then () else ignore (Process.send (address, 2))"

let goldens =
  [
    golden "ping-pong" ping_classes ping
      [ "ask.0:";
        "  SELF r0";
        "  LI r2,0";
        "  MOV r3,r0";
        "  MOV r4,r1";
        "  LI r5,1";
        "  MOV r6,r2";
        "  MOV r7,r3";
        "  MOV r8,r4";
        "  SENDS r5,r6,0  service player";
        "  JEQI r5,0,+31";
        "  JEQI r5,1,+37";
        "  JEQI r5,2,+43";
        "  LI r0,1";
        "  LI r1,2";
        "  JEQI r0,0,+41";
        "  JMP +46";
        "  LI r0,0";
        "  LI r1,0";
        "  JMP -16";
        "  LI r0,1";
        "  LI r1,0";
        "  JMP -27";
        "  LI r0,1";
        "  LI r1,1";
        "  JMP -38";
        "  RECV r0,1";
        "  RET r0,0";
        "  JMP -101";
        "  JEQI r1,0,-3";
        "  RET r0,0";
        "idle.1:";
        "  RET r0,0";
        "play.2:";
        "  RECV r0,0";
        "  JEQI r0,0,+8";
        "  JMP +44";
        "  MOV r3,r1";
        "  MOV r4,r2";
        "  LI r5,1";
        "  SEND r3,r5,1";
        "  JEQI r3,0,+29";
        "  JEQI r3,1,+35";
        "  JEQI r3,2,+41";
        "  LI r0,1";
        "  LI r1,2";
        "  JMP -50";
        "  RET r0,0";
        "  LI r0,0";
        "  LI r1,0";
        "  JMP -14";
        "  LI r0,1";
        "  LI r1,0";
        "  JMP -25";
        "  LI r0,1";
        "  LI r1,1";
        "  JMP -36" ];
    golden "timers"
      [ class_ "one" "main" ~mailbox_bytes:1024 ~registrations:3 ]
      "fun main ((), self : int Process.mailbox) =\n\
       let val every = Process.sendEvery (self, Time.fromMicroseconds 500, 7)\n\
       in ignore (Process.sendAfter (self, Time.fromMicroseconds 500, 8));\n\
       ignore (Process.receive self); Process.cancel every end"
      [ "main.0:";
        "  LI r0,500";
        "  MOV r1,r0";
        "  SAR r1,31";
        "  MOV r2,r0";
        "  MOV r3,r1";
        "  LI r4,1";
        "  LI r5,7";
        "  TIMER r2,r5,0";
        "  MOV r3,r0";
        "  MOV r4,r1";
        "  LI r5,0";
        "  LI r6,8";
        "  TIMER r3,r6,0";
        "  RECV r3,0";
        "  CANCEL r2";
        "  RET r0,0" ];
    golden "a timer whose message has no word"
      [ class_ "one" "main" ~mailbox_bytes:1024 ~registrations:1 ]
      "fun main ((), self : unit Process.mailbox) =\n\
       ignore (Process.sendEvery (self, Time.fromMicroseconds 500, ()))"
      [ "main.0:";
        "  LI r0,500";
        "  MOV r1,r0";
        "  SAR r1,31";
        "  LI r2,1";
        "  TIMER r0,r0,0";
        "  RET r0,0" ];
    golden "a receive in a loop" one loop
      [ "main.0:";
        "  RESERVE 18";
        "  RECV r0,0";
        "  LI r0,0";
        "  RESERVE 18";
        "  RECV r3,0";
        "  MOV r1,r5";
        "  SHR r1,3";
        "  JEQI r1,0,+16";
        "  ADDOI r0,r0,1";
        "  MOV r2,r5";
        "  JMP -26";
        "  SHR r2,3";
        "  ADDO r0,r2";
        "  RET r0,0" ];
    golden "a receive into a region" one in_region
      [ "main.0:";
        "  LI r0,512";
        "  ENTER r0";
        "  RECVR r0,0";
        "  SHR r2,3";
        "  LEAVE";
        "  RET r0,0" ];
    golden "a server found by its service, and addresses compared" one found
      [ "main.0:";
        "  LI r0,0";
        "  WHEREIS r1,r0  service one";
        "  JEQI r1,0,+8";
        "  JMP +6";
        "  RET r0,0";
        "  SELF r0";
        "  XOR r0,r2";
        "  XOR r1,r3";
        "  OR r0,r1";
        "  JEQI r0,0,+46";
        "  MOV r4,r2";
        "  MOV r5,r3";
        "  LI r6,2";
        "  SEND r4,r6,0";
        "  JEQI r4,0,+29";
        "  JEQI r4,1,+35";
        "  JEQI r4,2,+41";
        "  LI r0,1";
        "  LI r1,2";
        "  RET r0,0";
        "  RET r0,0";
        "  LI r0,0";
        "  LI r1,0";
        "  JMP -14";
        "  LI r0,1";
        "  LI r1,0";
        "  JMP -25";
        "  LI r0,1";
        "  LI r1,1";
        "  JMP -36" ] ]

(* The slots that the collections before the receives keep: both parts of the
   message that lives across the second wait, and none of where it came from. *)
let roots () =
  let text =
    "fun main ((), self : (string * string) Process.mailbox) =\n\
     let val (a, b) = Process.receive self val (c, d) = Process.receive self in\n\
     ignore (a ^ b ^ c ^ d) end"
  in
  let listing =
    match Driver.listing (built one text) with
    | Ok text -> String.split_on_char '\n' text
    | Error _ -> Alcotest.fail "no listing"
  in
  let kept line =
    let line = String.trim line in
    if String.starts_with ~prefix:"reserve" line then Some line else None
  in
  match List.filter_map kept listing with
  | first :: second :: _ ->
      Alcotest.(check (list string)) "the roots"
        [ "reserve 20 roots {}"; "reserve 20 roots {0, 3}" ]
        [ first; second ]
  | [ _ ] | [] -> Alcotest.fail "no two reservations"

(* The words of where a message came from are the receive's own: the three slots
   free below a live value are too few for a message of one word. *)
let origin () =
  let text =
    "fun main ((), self : int Process.mailbox) =\n\
     let val me = Process.self self val n = Array.length (Array.array (3, 0)) in\n\
     ignore (Process.send (me, 1)); ignore (100 div (n + Process.receive self)) end"
  in
  Alcotest.(check (list string))
    "the receive" [ "RECV r4,0" ]
    (List.filter (String.starts_with ~prefix:"RECV") (List.map String.trim (code (built one text))))

(* The mailbox and the ring of each class entry of the image. *)
let mailboxes () =
  let image =
    match Driver.image (built ping_classes ping) with
    | Ok image -> image
    | Error _ -> Alcotest.fail "no image"
  in
  let word at = Int32.to_int (String.get_int32_le image at) in
  let entry found index =
    let base = found + (index * Image.process_class_size) in
    (word (base + Image.process_class_mailbox.offset),
     word (base + Image.process_class_mailbox_bytes.offset))
  in
  (* The table is where the three entries' stacks, heaps and rings stand. *)
  let rec table at =
    if word (at + 4) = 1024 && word (at + 8) = 1024
       && word (at + Image.process_class_size + 4) = 1024 then at
    else table (at + 4)
  in
  let found = table 0 in
  let entries = List.init (List.length ping_classes) (entry found) in
  Alcotest.(check (list int)) "the rings" [ ring; 0; ring ]
    (List.map snd entries);
  (* One more than the descriptor that each class's receive names. *)
  Alcotest.(check (list int)) "the descriptors" [ 2; 0; 1 ] (List.map fst entries)

(* The same build twice, and with each optional choice off. *)
let both_ways () =
  List.iter
    (fun (name, classes, text) ->
      List.iter
        (fun options -> ignore (built ~options classes text))
        [ { Driver.chosen with closures = Keep_closures };
          { Driver.chosen with calls = Keep_calls; first_tests = Test_in_callee };
          { Driver.chosen with coalescing = Keep_moves; branches = Compare_then_branch } ];
      let sections options = Driver.sections (built ~options classes text) in
      Alcotest.(check bool) name true (sections Driver.chosen = sections Driver.chosen))
    [ ("ping", ping_classes, ping); ("loop", one, loop); ("found", one, found) ]

(* The program with functions as code asks for its messages' descriptors at its
   own instances: a message operation under a function given as code. *)
let as_code () =
  let text =
    "fun each (f, n) = if n = 0 then () else (f n; each (f, n - 1))\n\
     fun main ((), self : (int * bytes) Process.mailbox) =\n\
     let val me = Process.self self val tag = Bytes.fromList [0w1 : u8] in\n\
     each (fn i => ignore (Process.send (me, (i, tag))), 3);\n\
     each (fn _ => ignore (Process.receive self), 3) end"
  in
  let given = built one text in
  Alcotest.(check bool) "functions as code" true (Driver.gives_code given);
  let sends built =
    List.sort_uniq String.compare
      (List.filter_map
         (fun line ->
           match String.split_on_char ' ' (String.trim line) with
           | ("SEND" | "RECV") :: operands ->
               let operands = String.split_on_char ',' (String.concat "" operands) in
               Some (List.nth operands (List.length operands - 1))
           | _ -> None)
         (code built))
  in
  let written = built ~options:{ Driver.chosen with closures = Keep_closures } one text in
  Alcotest.(check (list string)) "one descriptor" [ "0" ] (sends given);
  Alcotest.(check (list string)) "the same as written" (sends written) (sends given)

(* The descriptors of a program with functions as code name its own instances of
   the datatypes, which it numbers in another order than the program as written:
   the shape that a descriptor states is that of the objects the code builds. *)
let own_datatypes () =
  let text =
    "datatype a = A1 of int * int * int * int | A2 of int * int * int * int * int\n\
     datatype b = B1 of int * int * int * int * int * int | B2 of bytes * bytes * int\n\
     fun toB (p : b Process.pid option, m) =\n\
     case p of NONE => () | SOME p => ignore (Process.send (p, m))\n\
     fun toA (p : a Process.pid option, m) =\n\
     case p of NONE => () | SOME p => ignore (Process.send (p, m))\n\
     fun first (x, y) = x\n\
     fun each (n, f) = if n = 0 then 0 else f n + each (n - 1, f)\n\
     fun g (m : b) (i : int) = (toB (NONE, m); i)\n\
     fun main ((), self : int Process.mailbox) =\n\
     let val k = Process.receive self in\n\
     ignore (each (first (k, fn (x : a) => 1), g (B1 (1, 2, 3, 4, 5, k))));\n\
     ignore (each (first (k, A1 (1, 2, 3, 4)), g (B1 (1, 2, 3, 4, 5, k))));\n\
     toA (NONE, A1 (1, 2, 3, k))\n\
     end"
  in
  let built = built one text in
  Alcotest.(check bool) "functions as code" true (Driver.gives_code built);
  let last_word line = List.hd (List.rev (String.split_on_char ' ' line)) in
  let stated =
    match Driver.listing built with
    | Error _ -> Alcotest.fail "no listing"
    | Ok listing ->
        List.find_map
          (fun line ->
            if String.starts_with ~prefix:"0 A1: object, shape " (String.trim line) then
              Some (last_word line)
            else None)
          (String.split_on_char '\n' listing)
  in
  (* The last object the entry builds is the message sent last, an A1. *)
  let allocated =
    List.fold_left
      (fun found line ->
        if String.starts_with ~prefix:"ALLOC " (String.trim line) then
          Some (List.hd (List.rev (String.split_on_char ',' line)))
        else found)
      None (code built)
  in
  Alcotest.(check (option string)) "the shape of A1" allocated stated

(* Each receive reserves the room of one message, so a program that drops each
   needs no more than that. *)
let successive () =
  let text =
    "fun main ((), self : bytes Process.mailbox) =\n\
     (ignore (Process.receive self); ignore (Process.receive self))"
  in
  Alcotest.(check (list string))
    "the reservations"
    [ "RESERVE 18"; "RECV r0,0"; "RESERVE 18"; "RECV r0,0" ]
    (List.filteri (fun index _ -> index > 0 && index < 5)
       (List.map String.trim (code (built one text))))

(* An operation as a value, under an alias and applied is one step. *)
let forms () =
  let text use =
    Printf.sprintf
      "val alias = Process.send\n\
       fun main ((), self : int Process.mailbox) = ignore (%s (Process.self self, 7))" use
  in
  let count use =
    List.length
      (List.filter
         (fun line -> String.starts_with ~prefix:"SEND " (String.trim line))
         (code (built one (text use))))
  in
  List.iter
    (fun use -> Alcotest.(check int) use 1 (count use))
    [ "Process.send"; "alias"; "(fn f => f) Process.send"; "(let val f = Process.send in f end)" ]

let refusals =
  let receives = "fun main ((), self : int Process.mailbox) = ignore (Process.receive self)" in
  let receives_bytes =
    "fun main ((), self : bytes Process.mailbox) = ignore (Process.receive self)" in
  let main ?mailbox_bytes ?registrations () =
    [ class_ "one" "main" ?mailbox_bytes ?registrations ]
  in
  [
    refused "no ring for a mailbox in use" (main ()) receives
      [ "process class one: [[process]] has no key mailbox_bytes, which a class whose mailbox \
         the program uses states: at least 16, for its largest message" ];
    refused "a ring below the largest record" (main ~mailbox_bytes:12 ()) receives
      [ "process class one: [[process]] mailbox_bytes is 12, and the mailbox needs 16, for \
         its largest message" ];
    refused "a ring of the largest record" (main ~mailbox_bytes:16 ()) receives [];
    refused "a ring of the message limit, below the type's largest"
      (main ~mailbox_bytes:76 ()) receives_bytes [];
    refused "a ring below the message limit" (main ~mailbox_bytes:72 ()) receives_bytes
      [ "process class one: [[process]] mailbox_bytes is 72, and the mailbox needs 76, for \
         its largest message" ];
    refused "no ring for registrations" (main ~registrations:2 ()) receives
      [ "process class one: [[process]] has no key mailbox_bytes, which a class whose mailbox \
         the program uses states: at least 24, for its largest message and the markers of 2 \
         registrations" ];
    refused "a ring a marker short" (main ~mailbox_bytes:20 ~registrations:2 ()) receives
      [ "process class one: [[process]] mailbox_bytes is 20, and the mailbox needs 24, for \
         its largest message and the markers of 2 registrations" ];
    refused "a ring with its markers" (main ~mailbox_bytes:24 ~registrations:2 ()) receives [];
    refused "registrations not stated where the program registers"
      [ class_ "one" "one" ~mailbox_bytes:16; class_ "two" "two" ~mailbox_bytes:16;
        class_ "three" "three" ~mailbox_bytes:20 ~registrations:0 ]
      "fun one ((), self : int Process.mailbox) =\n\
       ignore (Process.sendAfter (self, Time.fromSeconds 1, 1))\n\
       fun two ((), self : bool Process.mailbox) = ignore (Process.receive self)\n\
       fun three ((), self : int Process.mailbox) = ignore (Process.receive self)"
      [ "process class one: [[process]] has no key registrations, which a class states where the \
         program registers a timer or opens a reply target whose message its mailbox takes: the \
         most of both that a process of it holds at once, or 0 where it has none" ];
    refused "registrations not stated where the program opens a target" (main ~mailbox_bytes:16 ())
      "fun main ((), self : int Process.mailbox) = ignore (Reply.expect self)"
      [ "process class one: [[process]] has no key registrations, which a class states where the \
         program registers a timer or opens a reply target whose message its mailbox takes: the \
         most of both that a process of it holds at once, or 0 where it has none" ];
    refused "a cancellation alone" (main ~mailbox_bytes:16 ())
      "fun main ((), self : int Process.mailbox) =\n\
       let fun stop NONE = () | stop (SOME t) = Process.cancel t in\n\
       ignore (Process.receive self); stop NONE end" [];
    refused "registrations for a mailbox never used" (main ~registrations:2 ())
      "fun main ((), _ : int Process.mailbox) = ()" [];
    refused "registrations of a unit entry" (main ~registrations:1 ()) "fun main () = ()"
      [ "process class one: [[process]] registrations: the entry of the class takes no mailbox, \
         which a registration delivers to" ];
    refused "a ring for a unit entry" (main ~mailbox_bytes:16 ()) "fun main () = ()"
      [ "process class one: [[process]] mailbox_bytes: the entry of the class takes no mailbox" ];
    refused "a ring for a mailbox never used" (main ~mailbox_bytes:16 ())
      "fun main ((), _ : int Process.mailbox) = ()" [];
    refused "a wait where none may be" one
      "@nosuspend fun next (m : int Process.mailbox) = Process.receive m\n\
       fun main ((), self) = ignore (next self)"
      [ "p.sml:1:1: next is annotated @nosuspend, but next -> a receive waits for a message at \
         p.sml:1:49" ];
    refused "a received message that leaves its region" one
      "fun main ((), self : bytes Process.mailbox) =\n\
       ignore (region r limit 512 in Process.receiveIn (r, self) end)"
      [ "p.sml:2:9: the result of this region block, the value at 2:31, borrows from the block's own region; copy that value to the heap, or to a region that encloses the block, before the block ends" ];
  ]

(* A wait by receiveUntil costs what the same loop costs written in the program:
   the code is the same, the function given is code in the loop, and the wait
   allocates nothing. *)
let wait_until () =
  let program ~loop ~wait =
    code
      (built one
         (Printf.sprintf
            "datatype message = Said of int | Stop\n\
             fun main ((), self : message Process.mailbox) =\n\
             let val instant = Time.deadline (Time.fromSeconds 1)\n\
             fun take Stop = SOME false | take (Said n) = if n = 7 then SOME true else NONE\n\
             %s\n\
             in case %s of SOME true => () | _ => ignore (1 div 0) end"
            loop wait))
  in
  let given = program ~loop:"" ~wait:"Process.receiveUntil (self, instant, take)" in
  let by_hand =
    program ~wait:"wait ()"
      ~loop:
        "fun wait () = case Process.receiveBy (self, instant) of\n\
         NONE => NONE\n\
         | SOME message => (case take message of\n\
         NONE => if Time.reached instant then NONE else wait ()\n\
         | result => result)"
  in
  Alcotest.(check (list string)) "the code" by_hand given;
  let steps prefix =
    List.length (List.filter (String.starts_with ~prefix:("  " ^ prefix)) given)
  in
  Alcotest.(check (list int)) "receives, allocations, calls" [ 1; 0; 0; 0; 0 ]
    (List.map steps [ "RECVBY"; "ALLOC"; "TRYALLOC"; "CALL"; "TAILCALL" ])

(* What a program pays that keeps the option of a receive with a deadline: of the
   origin, the words of the result in an object of its own, where that of a
   message alone lies in slots.  The object of a message with objects lies in the
   room reserved before the wait, and that of another reserves for itself. *)
let kept_option () =
  let steps ty receive =
    let text =
      Printf.sprintf
        "fun main ((), self : %s Process.mailbox) =\n\
         let val kept = Array.array (1, NONE) val limit = Time.deadline (Time.fromSeconds 1)\n\
         in Array.update (kept, 0, Process.%s (self, limit)); ignore (Array.length kept) end"
        ty receive
    in
    let is_counted line =
      List.exists (fun prefix -> String.starts_with ~prefix line) [ "RESERVE"; "RECVBY"; "ALLOC " ]
    in
    List.filter is_counted (List.map String.trim (code (built one text)))
  in
  let check ty receive expected =
    Alcotest.(check (list string)) (receive ^ " of " ^ ty) expected (steps ty receive)
  in
  check "u32" "receiveBy" [ "RECVBY r3,0" ];
  check "u32" "receiveFromBy" [ "RECVBY r3,0"; "RESERVE 5"; "ALLOC r8,r8,4" ];
  check "string" "receiveBy" [ "RESERVE 18"; "RECVBY r3,0" ];
  check "string" "receiveFromBy" [ "RESERVE 25"; "RECVBY r3,0"; "ALLOC r10,r10,4" ];
  check "unit" "receiveFromBy" [ "RECVBY r3,0" ]

(* A question, its wait and its answer are one step each, beside the send of the
   question, and none of them allocates: the address and the token lie in slots,
   and so does the option of a small message. *)
let question () =
  let text =
    "fun server ((), self : u32 Reply.replyTo Process.mailbox) =\n\
     ignore (Reply.send (Process.receive self, 0w7))\n\
     fun main ((), self : u32 Process.mailbox) =\n\
     let val limit = Time.deadline (Time.fromSeconds 1)\n\
     val {replyTo, token} = Reply.expect self\n\
     in ignore (Service.send (Services.server, replyTo));\n\
     case Reply.receiveBy (self, token, limit) of SOME 0w7 => () | _ => ignore (1 div 0) end"
  in
  let is_counted line =
    List.exists
      (fun prefix -> String.starts_with ~prefix line)
      [ "EXPECT"; "SEND"; "RECV"; "REPLY"; "RESERVE"; "ALLOC"; "CALL" ]
  in
  let classes =
    [ class_ "main" "main" ~mailbox_bytes:20 ~registrations:1;
      class_ "server" "server" ~mailbox_bytes:32 ]
  in
  Alcotest.(check (list string)) "the steps"
    [ "EXPECT r2"; "SENDS r6,r7,0  service server"; "RECVBY r0,1"; "RECV r0,0"; "REPLY r3,r6,1" ]
    (List.filter is_counted (List.map String.trim (code (built classes text))))

(* A receive that tells the origin is the step of one that does not, and to take
   its message alone costs nothing more. *)
let same_step () =
  let text origin =
    let from = if origin then "From" else "" in
    let of_origin = if origin then "#message " else "" in
    Printf.sprintf
      "fun main ((), self : int Process.mailbox) =\n\
       let val a = %s(Process.receive%s self)\n\
       val b = region r limit 64 in %s(Process.receive%sIn (r, self)) + 1 end\n\
       in ignore (a div b) end"
      of_origin from of_origin from
  in
  Alcotest.(check (list string)) "the code" (code (built one (text false)))
    (code (built one (text true)))

let () =
  Alcotest.run "message steps"
    [ ("code", goldens);
      ( "programs",
        [ Alcotest.test_case "the roots across a wait" `Quick roots;
          Alcotest.test_case "the words of the origin" `Quick origin;
          Alcotest.test_case "what a kept option costs" `Quick kept_option;
          Alcotest.test_case "a question and its answer" `Quick question;
          Alcotest.test_case "one step for both forms" `Quick same_step;
          Alcotest.test_case "the mailboxes in the image" `Quick mailboxes;
          Alcotest.test_case "with choices off, and twice" `Quick both_ways;
          Alcotest.test_case "functions as code" `Quick as_code;
          Alcotest.test_case "the datatypes of functions as code" `Quick own_datatypes;
          Alcotest.test_case "successive receives" `Quick successive;
          Alcotest.test_case "a wait and its loop by hand" `Quick wait_until;
          Alcotest.test_case "each form of an operation" `Quick forms ] );
      ("refusals", refusals) ]
