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
let stated ?(name = "main") ?(entry = "main") ?(rest = "") () =
  Printf.sprintf
    "[app]\nmax_message_bytes = 64\n[[process]]\nname = \"%s\"\nentry = \"%s\"\nstart = 1\nslots = 1\n\
     memory = \"normal\"\nstack_bytes = 4096\nheap_space_bytes = 8192\nscratch_bytes = 1024\n\
     on_fault = \"stop\"\non_exit = \"stop\"\n%s"
    name entry rest

let same name file other text =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check bool) "one image" true (String.equal (image file text) (image other text)))

let written =
  let rings bytes registrations =
    stated ~rest:(Printf.sprintf "mailbox_bytes = %d\nregistrations = %d\n" bytes registrations) ()
  in
  [
    same "an empty file" "" (stated ()) unit_main;
    same "tables without a key" "[app]\n[[process]]\n" (stated ()) unit_main;
    same "no table of a list of none" "process = []\n" (stated ()) unit_main;
    same "a mailbox and no registration" "" (rings 512 0) receives;
    same "a mailbox with a timer" devices (devices ^ rings 512 4) ticks;
    same "the name from the entry" "[[process]]\nentry = \"Log.run\"\n"
      (stated ~name:"run" ~entry:"Log.run" ())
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
       stack_bytes = 4096               # default\n\
       heap_space_bytes = 8192          # default\n\
       scratch_bytes = 1024             # default\n\
       # mailbox_bytes: none, since no operation of the program uses a mailbox of the class\n\
       # registrations: none, since no operation of the program uses a mailbox of the class\n\
       on_fault = \"stop\"                # default\n\
       on_exit = \"stop\"                 # default\n\
       # restart_limit, restart_window_ms: none, since the class never restarts\n";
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
  Alcotest.run "left_out" [ ("written", written); ("listing", listing); ("refusals", refusals); ("no project file", no_file) ]
