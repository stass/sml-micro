(* What a build writes for the keys that a project file leaves out, and what it
   says where one of them cannot be left out. *)

let built ?(kinds = App_fixture.kinds) file text =
  match Manifest.read ~path:"p.toml" file with
  | Error text -> Error [ text ]
  | Ok manifest -> (
      match Driver.app Driver.chosen ~kinds ~manifest ~path:"p.sml" text with
      | Ok built -> Ok built
      | Error (Refused texts) -> Error texts
      | Error (Internal text) -> Alcotest.fail ("internal error: " ^ text))

let done_ = function
  | Ok answer -> answer
  | Error (Driver.Refused texts) -> Alcotest.fail (String.concat "\n" texts)
  | Error (Internal text) -> Alcotest.fail text

let accepted file text =
  match built file text with
  | Ok built -> built
  | Error texts -> Alcotest.fail (String.concat "\n" texts)

let image file text = done_ (Driver.image (accepted file text))

(* What the listing says of the project file, without the part's name. *)
let tables file text =
  let lines = String.split_on_char '\n' (done_ (Driver.listing (accepted file text))) in
  let rec part = function "slots" :: _ | [] -> [] | line :: lines -> line :: part lines in
  String.concat "\n" (List.tl (part lines))

let unit_main = "fun main () = ()"
let receives = "fun main ((), self : int Process.mailbox) = ignore (Process.receive self)"

let ticks =
  "datatype msg = Tick\n\
   fun main ({led : Pin.output}, self) =\n\
  \  (ignore (Process.sendEvery (self, Time.fromMilliseconds 1, Tick));\n\
  \   case Process.receive self of Tick => Pin.set (led, true))"

let devices = "[devices]\nled = \"D7\"\n"

(* A file that states every key, with the figures that stand for those left out. *)
let stated ?(name = "main") ?(entry = "main") ?(rest = "") ~stack ~heap () =
  Printf.sprintf
    "[app]\nmax_message_bytes = 64\n[[process]]\nname = \"%s\"\nentry = \"%s\"\nstart = 1\nslots = 1\n\
     memory = \"normal\"\nstack_bytes = %d\nheap_space_bytes = %d\nscratch_bytes = 1024\n\
     on_fault = \"stop\"\non_exit = \"stop\"\n%s"
    name entry stack heap rest

let same name file other text =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check bool) "one image" true (String.equal (image file text) (image other text)))

let written =
  let rings ~stack ~heap bytes registrations =
    stated ~stack ~heap ~rest:(Printf.sprintf "mailbox_bytes = %d\nregistrations = %d\n" bytes registrations) ()
  in
  [
    same "an empty file" "" (stated ~stack:4 ~heap:89084 ()) unit_main;
    same "tables without a key" "[app]\n[[process]]\n" (stated ~stack:4 ~heap:89084 ()) unit_main;
    same "no table of a list of none" "process = []\n" (stated ~stack:4 ~heap:89084 ()) unit_main;
    same "a mailbox and no registration" "" (rings ~stack:16 ~heap:88560 512 0) receives;
    same "a mailbox with a timer" devices (devices ^ rings ~stack:16 ~heap:88560 512 4) ticks;
    same "the name from the entry" "[[process]]\nentry = \"Log.run\"\n"
      (stated ~name:"run" ~entry:"Log.run" ~stack:4 ~heap:89084 ())
      "structure Log = struct fun run () = () end";
    same "the slots of a class that starts two"
      "[[process]]\nstart = 2\n" "[[process]]\nstart = 2\nslots = 2\n" unit_main;
    same "the least ring where the default is short"
      "[[process]]\nregistrations = 200\n" "[[process]]\nregistrations = 200\nmailbox_bytes = 816\n"
      receives;
  ]

(* The listing's tables, copied into the file, give the image again. *)
let copied name file text =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check bool)
        "one image" true
        (String.equal (image file text) (image ((if file = devices then devices else "") ^ tables file text) text)))

let listing =
  let shows name file text expected =
    Alcotest.test_case name `Quick (fun () ->
        Alcotest.(check string) "the tables" expected (tables file text))
  in
  [
    copied "copied, for a light on a pin" devices ticks;
    copied "copied, for a class without a mailbox" "" unit_main;
    copied "copied, for a class that restarts"
      "[[process]]\non_exit = \"restart\"\nrestart_limit = 2\nrestart_window_ms = 5\n" receives;
    copied "copied, for two classes"
      "[[process]]\nentry = \"M.one\"\nstart = 3\n[[process]]\nentry = \"two\"\nstart = 0\nslots = 2\n\
       memory = \"fast\"\n"
      "structure M = struct fun one () = () end fun two () = ()";
    shows "what is stated and what is not"
      "[app]\nmax_message_bytes = 32\n[[process]]\nstack_bytes = 64\nheap_space_bytes = 2048\n\
       scratch_bytes = 0\nmailbox_bytes = 16\n"
      receives
      "[app]\n\
       max_message_bytes = 32           # stated\n\n\
       [[process]]\n\
       name = \"main\"                    # default\n\
       entry = \"main\"                   # default\n\
       start = 1                        # default\n\
       slots = 1                        # default\n\
       memory = \"normal\"                # default\n\
       stack_bytes = 64                 # stated\n\
       heap_space_bytes = 2048          # stated\n\
       scratch_bytes = 0                # stated\n\
       mailbox_bytes = 16               # stated\n\
       registrations = 0                # default\n\
       on_fault = \"stop\"                # default\n\
       on_exit = \"stop\"                 # default\n\
       # restart_limit, restart_window_ms: none, since the class never restarts\n";
    shows "a class without a mailbox" "" unit_main
      "[app]\n\
       max_message_bytes = 64           # default\n\n\
       [[process]]\n\
       name = \"main\"                    # default\n\
       entry = \"main\"                   # default\n\
       start = 1                        # default\n\
       slots = 1                        # default\n\
       memory = \"normal\"                # default\n\
       stack_bytes = 4                  # derived: main.0\n\
       heap_space_bytes = 89084         # default, 90112 bytes shared among 1 slot\n\
       scratch_bytes = 1024             # default\n\
       # mailbox_bytes: none, since no operation of the program uses a mailbox of the class\n\
       # registrations: none, since no operation of the program uses a mailbox of the class\n\
       on_fault = \"stop\"                # default\n\
       on_exit = \"stop\"                 # default\n\
       # restart_limit, restart_window_ms: none, since the class never restarts\n";
  ]

(* The heap of each class of an app, with where the listing says it is from.  One
   slot of a class of these programs takes 1,552 bytes beside its heap: a stack of
   16, a ring of 512 and a scratch of 1,024. *)
let shares =
  let gives name classes expected =
    let table stated = "[[process]]\nentry = \"main\"\n" ^ stated in
    let file =
      String.concat "" (List.mapi (fun at stated -> table (Printf.sprintf "name = \"p%d\"\n%s" at stated)) classes)
    in
    let heap line =
      try Some (Scanf.sscanf line "heap_space_bytes = %d # %[^\n]" (Printf.sprintf "%d, %s"))
      with Scanf.Scan_failure _ | End_of_file -> None
    in
    Alcotest.test_case name `Quick (fun () ->
        Alcotest.(check (list string)) "the heaps" expected
          (List.filter_map heap (String.split_on_char '\n' (tables file receives))))
  in
  let shared bytes slots =
    Printf.sprintf "%d, default, 90112 bytes shared among %d slot%s" bytes slots
      (if slots = 1 then "" else "s")
  in
  let least slots = Printf.sprintf "8192, default, the least heap, for %d slot%s" slots (if slots = 1 then "" else "s") in
  let stated bytes = Printf.sprintf "%d, stated" bytes in
  let several count = Printf.sprintf "start = %d\n" count in
  [
    gives "one process" [ "" ] [ shared 88560 1 ];
    gives "three classes" [ ""; ""; "" ] (List.init 3 (fun _ -> shared 28484 3));
    gives "a class of three slots" [ several 3 ] [ shared 28484 3 ];
    gives "a class whose processes are spawned" [ ""; "start = 0\nslots = 2\n" ]
      [ shared 28484 3; shared 28484 3 ];
    gives "nine slots" [ several 4; several 5 ] [ shared 8460 9; shared 8460 9 ];
    gives "past the shares" [ several 9; "" ] [ least 10; least 10 ];
    gives "one heap stated" [ ""; "heap_space_bytes = 40000\n"; "" ]
      [ shared 22728 2; stated 40000; shared 22728 2 ];
    gives "nothing left to share" [ ""; "heap_space_bytes = 90112\n" ] [ least 1; stated 90112 ];
    gives "stated heaps past the default memory" [ "heap_space_bytes = 80000\n"; "heap_space_bytes = 80000\n" ]
      [ stated 80000; stated 80000 ];
  ]

let refused name file text expected =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check (list string))
        "the refusal" [ expected ]
        (match built file text with Ok _ -> [] | Error texts -> texts))

let tuple = String.concat " * " (List.init 9 (fun _ -> "real"))
let takes ty =
  Printf.sprintf "datatype msg = Msg of %s\nfun main ((), _ : msg Process.mailbox) = ()" ty

let too_long rest =
  "p.sml:2:5: process class main: the messages of its mailbox: a value of type msg cannot be a \
   message: its smallest value takes 72 bytes, more than the message limit of 64; instantiation path: main.0" ^ rest

let refusals =
  [
    refused "no entry, and no table for one" "" "fun blink () = ()"
      "p.toml: the file has no [[process]] table with a key entry, so the entry is main, and the \
       program has no function main: add [[process]] and under it entry = \"NAME\", the function \
       that the process starts at";
    refused "no entry in the table" "[app]\n[[process]]\nstart = 1\n" "val main = 1"
      "p.toml:2:1: [[process]] has no key entry, so the entry is main, and main is not a function \
       that a top-level fun declares: add entry = \"NAME\", the function that the process starts at";
    refused "a main that is no entry" "" "fun main x = x + 1"
      "p.sml:1:5: process class main: its entry main has type int -> int; expected unit * t mailbox \
       -> unit, where t is the type of the process's messages, or with a record of the devices of \
       the process in the place of unit, each field of the type of a kind of device, such as \
       Pin.output; the file has no [[process]] table with a key entry, so the entry is main";
    refused "two classes of one entry" "[[process]]\n[[process]]\nstack_bytes = 64\n" unit_main
      "p.toml:2:1: [[process]] has no key name, so its name is main, the last word of its entry, as \
       is that of a class before it: add name = \"NAME\", and entry = \"FUNCTION\" where it starts \
       at another";
    refused "an entry whose last word is reserved" "[[process]]\nentry = \"M.end\"\n" unit_main
      "p.toml:1:1: [[process]] has no key name, and end, the last word of the entry, is no name \
       that a program can give a value: add name = \"NAME\"";
    refused "a class of spawned processes without slots" "[[process]]\nstart = 0\n" unit_main
      "p.toml:1:1: [[process]] has no key slots, and start is 0: add slots = 1, or as many of its \
       processes as may exist at once";
    refused "slots without start" "[[process]]\nslots = 3\n" unit_main
      "p.toml:1:1: [[process]] has no key start, so 1 process starts, and slots is 3: add start = \
       3, or start = 0 for a class whose processes are spawned";
    refused "an allowance of restarts without a policy"
      "[[process]]\nrestart_limit = 3\nrestart_window_ms = 60000\n" unit_main
      "p.toml:1:1: [[process]] has no key on_fault, so nothing of the class restarts, and \
       restart_limit is stated: add on_fault = \"restart\", or remove restart_limit and \
       restart_window_ms";
    refused "an allowance of restarts for spawned processes"
      "[[process]]\nstart = 0\nslots = 1\nrestart_limit = 3\nrestart_window_ms = 5\n" unit_main
      "p.toml:4:1: [[process]] restart_limit is stated, and a class with start = 0 restarts no \
       process: remove restart_limit and restart_window_ms";
    refused "a type of too many words under the default limit" ""
      "datatype e = N | L of int * int * int\n\
       datatype ob = O of bool * bool * bool * bool * bool * bool * bool * bool\n\
       datatype msg = Msg of ob * ob * ob * ob * e vector\n\
       fun main ((), _ : msg Process.mailbox) = ()"
      "p.sml:4:5: process class main: the messages of its mailbox: a value of type msg cannot be a \
       message: within the message limit of 64 bytes it can decode to 155 words of objects and a \
       message to at most 128, as a value built with Msg, O, O, O, O does; instantiation path: \
       main.0; the file has no [app] table with a key max_message_bytes, so the limit is 64: add \
       [app] and under it max_message_bytes = FIGURE, below 64, where a smaller one admits it";
    refused "a type past the default limit" "" (takes tuple)
      (too_long
         "; the file has no [app] table with a \
       key max_message_bytes, so the limit is 64: add [app] and under it max_message_bytes = 72");
    refused "a type past the limit of a table without the key" "[app]\n" (takes tuple)
      (too_long
         "; [app] has no key \
       max_message_bytes, so the limit is 64: add max_message_bytes = 72");
    refused "a type past a stated limit" "[app]\nmax_message_bytes = 64\n" (takes tuple)
      (too_long "");
    refused "a device and no table at all" "" ticks
      "p.toml: the entry of the class main takes a device led, and the file has no [devices] table \
       with a key led: add [devices] and under it led = \"NAME\", where NAME is the name that the board prints beside it, \
       such as D7 or I2C0";
  ]

(* The stack of a class that states none, as the listing gives it, and what the
   build says of one that is stated too small. *)
let stacks =
  let stack_line text =
    String.split_on_char '\n' (tables "" text)
    |> List.find (String.starts_with ~prefix:"stack_bytes")
  in
  let shows name text expected =
    Alcotest.test_case name `Quick (fun () ->
        Alcotest.(check string) "the stack" expected (stack_line text))
  in
  let unbounded call = "stack_bytes = 4096               # default, since nothing bounds the calls: " ^ call in
  let steps functions = "val steps = Vector.fromList [" ^ functions ^ "]\n" in
  (* Function [n] of a chain holds [held] elements of an array over its call of the next. *)
  let link ~held n =
    let each text = List.init held text in
    Printf.sprintf "fun f%d (a, n) = let %s val r = f%d (a, n - 1) + f%d (a, n - 2) in r%s end\n" n
      (String.concat " " (each (fun i -> Printf.sprintf "val x%d = Array.sub (a, %d)" i i)))
      (n - 1) (n - 1)
      (String.concat "" (each (Printf.sprintf " + x%d")))
  in
  let recursive = "fun f0 (a, n) = if n < 1 then Array.sub (a, 0) else f0 (a, n - 1) + f0 (a, n - 2)\n" in
  let deep = recursive ^ String.concat "" (List.init 6 (fun n -> link ~held:180 (n + 1))) in
  (* A function that reads 150 elements before and after a write of another array. *)
  let loads =
    let sum = String.concat " + " (List.init 150 (Printf.sprintf "Array.sub (a, %d)")) in
    "fun f n = if n < 0 then 0 else let val a = Array.array (150, n) val b = Array.array (150, 1) \
     val x = " ^ sum ^ " in (Array.update (b, n, x); x + " ^ sum ^ " + Array.sub (b, n)) end\n\
     fun main () = f 1 + f ~1 + f 2"
  in
  let warnings name ~stated text expected =
    Alcotest.test_case name `Quick (fun () ->
        Alcotest.(check (list string)) "the warnings" expected
          (Driver.warnings
             (accepted (Printf.sprintf "[[process]]\nstack_bytes = %d\n" stated) text)))
  in
  let chain = "fun f (a, 0) = a | f (a, n) = f (a * 3 mod 7, n - 1)\n\
               fun g (0, t) = t | g (n, t) = g (n - 1, t + f (n, n) * f (t, 2))\n\
               fun main () = g (3, 1) + g (4, 2)" in
  [
    shows "a loop alone" "fun go 0 = 1 | go n = go (n - 1)\nfun main () = go 4 + go 5"
      "stack_bytes = 4                  # derived: main.0";
    shows "recursion of one function" "fun f 0 = 0 | f n = n + f (n - 1)\nfun main () = f 4"
      (unbounded "the call at p.sml:1:25 runs f.1 again before it returns");
    shows "recursion of two functions"
      "fun f 0 = 0 | f n = n + g (n - 1) and g 0 = 1 | g n = n * f (n - 1)\nfun main () = f 4"
      (unbounded "the call at p.sml:1:5 runs f.16 again before it returns");
    shows "recursion by way of a tail call"
      "fun f (0, a) = a | f (n, a) = n + g (n - 1, a) and g (0, a) = 1 | g (n, a) = f (n - 1, a + n)\n\
       fun main () = f (4, 1) + g (3, 2)"
      (unbounded "the call at p.sml:1:52 runs f.24 again before it returns");
    shows "a value that may be its caller"
      ("fun sum (0, t) = t | sum (n, t) = sum (n - 1, t + n)\n" ^ steps "sum"
      ^ "fun over (0, t) = t | over (n, t) = t + Vector.sub (steps, 0) (n - 1, t)\n"
      ^ "datatype holder = Holder of (int * int -> int) vector\n"
      ^ "fun by (Holder fs, 0) = 0 | by (Holder fs, n) = 1 + Vector.sub (fs, 0) (n, n)\n"
      ^ "fun main () = let val h = Holder (Vector.fromList [over, sum]) \
         fun again (n, t) = by (h, n) + t in by (Holder (Vector.fromList [again, over]), 2) end")
      (unbounded "the function value that over.12 calls at p.sml:3:41 may run a function again that has not \
         returned");
    shows "values of other types than the one called"
      "fun f (n, t) = if n < 1 then t else f (n - 1, t + 1)\n\
       fun g n = if n < 1 then 0 else 1 + Vector.sub (Vector.fromList [f, f], n mod 2) (n, 1)\n\
       val gs = Vector.fromList [g, g]\n\
       fun main () = Vector.sub (gs, 1) 3" "stack_bytes = 20                 # derived: g.9";
    shows "a long chain, its middle counted"
      ("fun f0 (a, n) = Array.sub (a, n)\n"
      ^ String.concat "" (List.init 30 (fun n -> link ~held:12 (n + 1)))
      ^ "fun main () = f30 (Array.array (200, 1), 90)")
      "stack_bytes = 1184               # derived: main.0 > f28.3 > f26.5 > f24.7 > (7 more) > f8.23 \
       > f6.25 > f4.27 > f2.29";
    shows "more than the default" (deep ^ "fun main () = f6 (Array.array (200, 1), 1)")
      "stack_bytes = 4488               # more than the default, for main.0 > f5.2 > f4.3 > f3.4 > \
       f2.5 > f1.6 > f0.2222, since nothing bounds the calls: the call at p.sml:1:17 runs f0.2222 \
       again before it returns";
    warnings "a stated stack that is too small" ~stated:36 chain [ "p.toml:2:1: [[process]] stack_bytes is 36, and the calls main.0 > g.1 need 40: a process \
         that gets that deep stops with StackLimit; write stack_bytes = 40, or remove the line and \
         the build writes it" ];
    warnings "a stated stack that holds the calls" ~stated:40 chain [];
    warnings "a frame that the compiler's choices lengthen" ~stated:400 loads
      [ "p.toml:2:1: [[process]] stack_bytes is 400, and the calls main.0 > f.1 need 632: a process \
         that gets that deep stops with StackLimit; write stack_bytes = 632, or remove the line and \
         the build writes it" ];
    warnings "a stated stack without a bound" ~stated:36 "fun f 0 = 0 | f n = n + f (n - 1)\nfun main () = f 40" [];
  ]

(* A build with no project file, against one with an empty file. *)
let no_file =
  let compiled text = Driver.program Driver.chosen ~path:"p.sml" text in
  let same name text =
    Alcotest.test_case name `Quick (fun () ->
        let built = done_ (compiled text) in
        Alcotest.(check bool) "one image" true
          (String.equal (image "" text) (done_ (Driver.image built)));
        Alcotest.(check string) "one listing"
          (done_ (Driver.listing (accepted "" text))) (done_ (Driver.listing built)))
  in
  let refused name text expected =
    Alcotest.test_case name `Quick (fun () ->
        match compiled text with
        | Error (Refused texts) -> Alcotest.(check (list string)) "the refusal" [ expected ] texts
        | Ok _ | Error (Internal _) -> Alcotest.fail "not refused")
  in
  [
    same "a unit main" unit_main;
    same "a main with a mailbox" receives;
    refused "no main" "fun go () = ()"
      "the build has no project file, so the entry is main, and the program has no function main: \
       write a project file with [[process]] and under it entry = \"NAME\", the function that the \
       process starts at";
    refused "a main of another type" "fun main (n : int) = n"
      "p.sml:1:5: process class main: its entry main has type int -> int; expected unit * t mailbox \
       -> unit, where t is the type of the process's messages, or with a record of the devices of \
       the process in the place of unit, each field of the type of a kind of device, such as \
       Pin.output; the build has no project file, so the entry is main";
    refused "a device" ticks
      "the entry of the class main takes a device led, and the build has no project file: write a \
       project file with [devices] and under it led = \"NAME\", where NAME is the name that the \
       board prints beside it, such as D7 or I2C0";
  ]

let () =
  Alcotest.run "left_out" [ ("written", written); ("listing", listing); ("shares", shares); ("refusals", refusals); ("no project file", no_file);
      ("stacks", stacks) ]
