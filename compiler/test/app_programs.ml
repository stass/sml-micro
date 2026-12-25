type t = {
  name : string;
  manifest : Manifest.t;
  text : string;
  settled : int list;
  shows : string list;
}

let class_ ?(start = 1) ?(ring = 128) ?(heap = 4096) ?(mailbox = true) ?registrations name entry :
    Manifest.process_class =
  {
    name;
    entry = { qualifiers = []; name = entry };
    start;
    slots = start;
    memory = Normal;
    stack_bytes = None;
    heap_space_bytes = Some heap;
    scratch_bytes = 1024;
    mailbox_bytes = (if mailbox then Some ring else None);
    registrations;
    restart = None; table = App_fixture.no_table;
  }

let program ?(limit = 64) ?(settled = []) ?(shows = []) name classes text =
  { name; text; settled; shows;
    manifest = { max_message_bytes = limit; classes; devices = App_fixture.no_devices; app = App_fixture.no_table } }

(* ---- Messages of one type, there and back ---- *)

let echo_ring ~limit = 2 * (Image.record_framing_bytes + ((limit + 3) / 4 * 4))

(* Slot 0 answers; the two clients are the slots 1 and 2.  Each has one message
   on its way at a time, so no ring is ever full. *)
let echoes ?(shows = []) ~limit ~declarations ~ty ~values name =
  let classes =
    [ class_ "echo" "echo" ~ring:(echo_ring ~limit) ~heap:8192;
      class_ "client" "client" ~start:2 ~ring:(echo_ring ~limit) ~heap:8192 ]
  in
  program name ~limit ~settled:[ 1; 2 ] ~shows classes
    (Printf.sprintf
       "%s\n\
        type message = %s\n\
        datatype errand = Errand of message * message Process.pid\n\
        fun echo ((), self : errand Process.mailbox) : unit =\n\
        case Process.receive self of Errand (m, from) =>\n\
        (ignore (Process.send (from, m)); echo ((), self))\n\
        fun client ((), self : message Process.mailbox) =\n\
        let\n\
        val me = Process.self self\n\
        fun ask (m, n) =\n\
        if n = 0 then ()\n\
        else case Service.send (Services.echo, Errand (m, me)) of\n\
        Ok () => ask (Process.receive self, n - 1)\n\
        | Err _ => ()\n\
        in\n\
        %s\n\
        end\n"
       declarations ty
       (String.concat ";\n" (List.map (Printf.sprintf "ask (%s, 2)") values)))

(* ---- The programs ---- *)

let int_classes = [ class_ "asker" "ask" ~ring:64; class_ "player" "play" ~ring:64 ]

let ping_pong =
  program "ping-pong" int_classes ~settled:[ 0; 1 ]
    "datatype ball = Ping of int * int Process.pid | Stop\n\
     fun play ((), self : ball Process.mailbox) =\n\
     case Process.receive self of\n\
     Ping (n, from) => (ignore (Process.send (from, n + 1)); play ((), self))\n\
     | Stop => ()\n\
     fun ask ((), self : int Process.mailbox) =\n\
     let fun rally n =\n\
     if n >= 6 then ignore (Service.send (Services.player, Stop))\n\
     else (ignore (Service.send (Services.player, Ping (n, Process.self \
     self)));\n\
     rally (Process.receive self))\n\
     in rally 0 end"

let written =
  [
    ping_pong;
    program "two services find each other"
      [ class_ "left" "left"; class_ "right" "right" ] ~settled:[ 0; 1 ]
      "datatype note = Hello of note Process.pid | Word of string\n\
       fun meet (self : note Process.mailbox, other, word) =\n\
       (ignore (Process.send (other, Hello (Process.self self)));\n\
       case Process.receive self of\n\
       Hello found =>\n\
       (ignore (Process.send (if found = other then found else Process.self \
       self, Word word));\n\
       ignore (Process.receive self))\n\
       | Word _ => ())\n\
       fun left ((), self) =\n\
       case Service.whereis Services.right of SOME p => meet (self, p, \"from \
       left\") | NONE => ()\n\
       fun right ((), self) =\n\
       case Process.receive self of\n\
       Hello p =>\n\
       (ignore (Service.send (Services.left, Hello (Process.self self)));\n\
       case Process.receive self of\n\
       Word w => ignore (Process.send (p, Word (w ^ \", and back\")))\n\
       | Hello _ => ())\n\
       | Word _ => ()";
    program "a count in a ref over each receive"
      [ class_ "counter" "count" ~start:2; class_ "echo" "echo" ~ring:512 ]
      "fun count ((), self : int Process.mailbox) =\n\
       let val sum = ref 0 val left = ref 4 val last = ref \"none\" in\n\
       while !left > 0 do\n\
       (ignore (Service.send (Services.echo, (Process.self self, !left)));\n\
       let val n = Process.receive self in\n\
       sum := !sum * 3 + n; last := Int.toString n ^ !last end;\n\
       left := !left - 1);\n\
       ignore (Service.send (Services.echo, (Process.self self, !sum + String.size (!last)))) end\n\
       fun echo ((), self : (int Process.pid * int) Process.mailbox) =\n\
       let val served = ref 0 in while !served < 10 do\n\
       (let val (p, n) = Process.receive self in ignore (Process.send (p, n)) end;\n\
       served := !served + 1) end";
    program "two senders into one mailbox"
      [ class_ "sender" "send" ~start:2; class_ "collector" "collect" ~ring:512 ]
      "fun send ((), self : (bool * int) Process.mailbox) =\n\
       let val me = Process.self self\n\
       fun give n = if n > 5 then () else\n\
       (ignore (Service.send (Services.collector, (me, n))); give (n + 1))\n\
       fun take n = if n = 0 then () else (ignore (Process.receive self); \
       take (n - 1))\n\
       in give 1; take 5 end\n\
       fun collect ((), self : ((bool * int) Process.pid * int) \
       Process.mailbox) =\n\
       let val (first, n) = Process.receive self\n\
       fun answer (from, n) = ignore (Process.send (from, (from = first, n * \
       10)))\n\
       fun rest n = if n = 0 then () else (answer (Process.receive self); \
       rest (n - 1))\n\
       in answer (first, n); rest 9 end";
    program "a full mailbox, then room" [ class_ "one" "main" ~ring:48 ] ~settled:[ 0 ]
      ~shows:[ "Full" ]
      "fun main ((), self : int Process.mailbox) =\n\
       let val me = Process.self self\n\
       fun fill n = case Process.send (me, n) of\n\
       Ok () => fill (n + 1) | Err Process.Full => n | Err _ => ~1\n\
       fun drain n = if n = 0 then () else (ignore (Process.receive self); \
       drain (n - 1))\n\
       val n = fill 0\n\
       in ignore (Process.receive self); drain (fill 100 - 98); ignore (fill \
       n) end";
    program "a receiver slower than its sender"
      [ class_ "maker" "make"; class_ "taker" "take" ~ring:32 ] ~settled:[ 1 ] ~shows:[ "Full" ]
      "fun work (n, sum) = if n = 0 then sum else work (n - 1, sum + n mod 7)\n\
       fun make ((), _ : int Process.mailbox) =\n\
       let fun give n = if n = 0 then () else\n\
       case Service.send (Services.taker, n) of Err Process.Full => give n | \
       _ => give (n - 1)\n\
       in give 12 end\n\
       fun take ((), self : int Process.mailbox) =\n\
       let fun go (n, sum) = if n = 0 then ignore (Process.send (Process.self \
       self, sum))\n\
       else go (n - 1, sum + Process.receive self * work (300, 0))\n\
       in go (12, 0) end";
    program "long messages of two senders" ~limit:128
      [ class_ "taker" "take" ~ring:280 ~heap:8192; class_ "hues" "hues" ~heap:8192;
        class_ "texts" "texts" ~heap:8192 ]
      "datatype hue = Red of u8 | Blue of u16\n\
       datatype note = Hues of hue vector | Text of string * string | Deep of \
       {a : int, rest : note2}\n\
       and note2 = End of (u16 * bool) vector * string\n\
       fun give (n, m : note) = if n = 0 then () else\n\
       case Service.send (Services.taker, m) of\n\
       Ok () => give (n - 1, m) | Err Process.Full => give (n, m) | Err _ => \
       ()\n\
       fun hues ((), _ : int Process.mailbox) =\n\
       (give (3, Hues (Vector.tabulate (40, fn i => if i mod 3 = 0 then Red 7 \
       else Blue 300)));\n\
       give (2, Deep {a = 5, rest = End (Vector.tabulate (30, fn i => (9, i \
       mod 2 = 0)), \"tail\")}))\n\
       fun rep (0, _, s) = s | rep (n, x, s) = rep (n - 1, x, s ^ x)\n\
       fun texts ((), _ : int Process.mailbox) =\n\
       (give (3, Text (rep (12, \"a\\226\\130\\172\", \"\"), rep (14, \
       \"\\240\\159\\152\\128\", \"\")));\n\
       give (1, Text (\"\", rep (55, \"\\194\\169\", \"\"))))\n\
       fun weigh (Hues v) = Vector.foldl (fn (Red r, n) => n + U8.toInt r | \
       (Blue b, n) => n + U16.toInt b) 0 v\n\
       | weigh (Text (a, b)) = String.size a * 1000 + String.size b\n\
       | weigh (Deep {a, rest = End (v, s)}) =\n\
       Vector.foldl (fn ((w, b), n) => n + U16.toInt w + (if b then 1 else \
       0)) a v + String.size s\n\
       fun take ((), self : note Process.mailbox) =\n\
       let fun go (0, sum) = sum | go (n, sum) = go (n - 1, sum + weigh \
       (Process.receive self))\n\
       in if go (9, 0) = 0 then ignore (Process.send (Process.self self, Text \
       (\"\", \"\"))) else () end";
    program "closed after a return"
      [ class_ "watcher" "watch"; class_ "quitter" "quit"; class_ "log" "keep" ]
      ~shows:[ "Closed"; "no process" ]
      "fun quit ((), self : int Process.mailbox) =\n\
       ignore (Service.send (Services.watcher, Process.self self))\n\
       fun code (Ok ()) = 0 | code (Err Process.Full) = 1 | code (Err \
       Process.Closed) = 2\n\
       | code (Err Process.TooLarge) = 3\n\
       fun watch ((), self : int Process.pid Process.mailbox) =\n\
       let val p = Process.receive self\n\
       fun until () = case Process.send (p, 7) of Err Process.Closed => () | \
       _ => until ()\n\
       fun tell n = ignore (Service.send (Services.log, n))\n\
       in until (); tell (code (Process.send (p, 8)));\n\
       tell (10 + code (Service.send (Services.quitter, 9)));\n\
       tell (case Service.whereis Services.quitter of NONE => 20 | SOME _ => \
       21) end\n\
       fun keep ((), self : int Process.mailbox) : unit = (ignore \
       (Process.receive self); keep ((), self))";
    program "too large, by one byte" [ class_ "one" "main" ] ~settled:[ 0 ] ~shows:[ "TooLarge" ]
      "fun main ((), self : string Process.mailbox) =\n\
       let val me = Process.self self\n\
       fun take () = ignore (Process.receive self)\n\
       fun go s = if String.size s > 62 then () else\n\
       (case Process.send (me, s) of\n\
       Ok () => take ()\n\
       | Err Process.TooLarge => (ignore (Process.send (me, \"no\")); take \
       ())\n\
       | Err _ => (); go (s ^ \"x\"))\n\
       in go \"0123456789012345678901234567890123456789012345678901234567\" \
       end";
    program "addresses stored, sent and compared"
      [ class_ "member" "join" ~start:3 ~ring:256; class_ "hub" "hub" ~ring:256 ]
      "datatype news = Members of news Process.pid vector\n\
       datatype word = Join of news Process.pid | Found of int * int\n\
       fun join ((), self : news Process.mailbox) =\n\
       let val me = Process.self self in\n\
       ignore (Service.send (Services.hub, Join me));\n\
       case Process.receive self of Members all =>\n\
       let fun mine (i, n) = if i = Vector.length all then n\n\
       else mine (i + 1, if Vector.sub (all, i) = me then n + 1 else n)\n\
       in ignore (Service.send (Services.hub, Found (mine (0, 0), \
       Vector.length all))) end end\n\
       fun hub ((), self : word Process.mailbox) =\n\
       let fun gather (0, all) = all\n\
       | gather (n, all) = (case Process.receive self of\n\
       Join p => gather (n - 1, p :: all) | Found _ => all)\n\
       val all = gather (3, [])\n\
       val told = Members (Vector.fromList all)\n\
       fun tell [] = () | tell (p :: rest) = (ignore (Process.send (p, \
       told)); tell rest)\n\
       fun hear 0 = () | hear n = (ignore (Process.receive self); hear (n - \
       1))\n\
       in tell all; hear 3 end";
    program "a service looked up" [ class_ "one" "main"; class_ "other" "other" ]
      ~settled:[ 0 ]
      "fun other ((), self : int Process.mailbox) : unit = ignore \
      (Process.receive self)\n\
       fun main ((), self : int Process.mailbox) =\n\
       (case Service.whereis Services.one of\n\
       NONE => ()\n\
       | SOME p => ignore (Process.send (p, if p = Process.self self then 1 \
       else 2));\n\
       case Service.whereis Services.other of\n\
       NONE => ()\n\
       | SOME p => ignore (Process.send (p, Process.receive self)))";
    program "a service sent in a message"
      [ class_ "one" "main" ~mailbox:false; class_ "other" "other"; class_ "log" "keep" ] ~settled:[ 0; 1; 2 ]
      "fun keep ((), self : int Process.mailbox) : unit = ignore \
      (Process.receive self)\n\
       fun other ((), self : (bool * int Service.service) Process.mailbox) =\n\
       let val (yes, log) = Process.receive self in\n\
       if yes then ignore (Service.send (log, 5)) else () end\n\
       fun main () = ignore (Service.send (Services.other, (true, \
       Services.log)))";
    program "a message received into a region"
      [ class_ "reader" "read" ~ring:256; class_ "writer" "write" ] ~settled:[ 0; 1 ]
      "fun write ((), self : int Process.mailbox) =\n\
       let fun give n = if n = 0 then () else\n\
       (ignore (Service.send (Services.reader,\n\
       (Vector.tabulate (n, fn i => (i * n, i > 1)), Int.toString n, n)));\n\
       ignore (Process.receive self); give (n - 1))\n\
       in give 4 end\n\
       fun read ((), self : ((int * bool) vector * string * int) \
       Process.mailbox) =\n\
       let fun sum (v, i, n) = if i = Vector.length v then n else\n\
       let val (a, b) = Vector.sub (v, i) in sum (v, i + 1, if b then n + a \
       else n) end\n\
       fun go 0 = ()\n\
       | go n =\n\
       let val total = region r limit 1024 in\n\
       let val (v, s, k) = Process.receiveIn (r, self) in sum (v, 0, k * 1000 \
       + String.size s) end end\n\
       in ignore (Service.send (Services.writer, total)); go (n - 1) end\n\
       in go 4 end";
    program "a receiver that collects between messages"
      [ class_ "keeper" "keep" ~heap:2048; class_ "giver" "give" ] ~settled:[ 0; 1 ]
      "datatype item = Item of string * string option | Last\n\
       fun churn (0, l) = List.length l | churn (n, l) = churn (n - 1, if n \
       mod 8 = 0 then [] else n :: l)\n\
       fun give ((), self : int Process.mailbox) =\n\
       let fun go n = if n = 0 then ignore (Service.send (Services.keeper, \
       Last)) else\n\
       (ignore (Service.send (Services.keeper, Item (Int.toString n, SOME \
       \"x\"))); \n\
       ignore (Process.receive self); go (n - 1))\n\
       in go 6 end\n\
       fun keep ((), self : item Process.mailbox) =\n\
       let fun texts [] = 0 | texts (Item (s, _) :: rest) = String.size s + \
       texts rest\n\
       | texts (Last :: rest) = texts rest\n\
       fun go kept = case Process.receive self of\n\
       Last => ()\n\
       | item => let val kept = item :: kept in\n\
       ignore (Service.send (Services.giver, churn (100, []) * 100 + texts \
       kept)); go kept end\n\
       in go [] end";
    program "a process that faults"
      [ class_ "divider" "divide"; class_ "asker" "ask" ] ~shows:[ "Div"; "Closed" ]
      "fun divide ((), self : (int * int Process.pid) Process.mailbox) : unit \
      =\n\
       let val (n, from) = Process.receive self in\n\
       ignore (Process.send (from, 100 div n)); divide ((), self) end\n\
       fun ask ((), self : int Process.mailbox) =\n\
       let val me = Process.self self\n\
       fun until () = case Service.send (Services.divider, (1, me)) of\n\
       Err Process.Closed => () | _ => until ()\n\
       in ignore (Service.send (Services.divider, (5, me))); ignore \
       (Process.receive self);\n\
       ignore (Service.send (Services.divider, (0, me))); until () end";
  ]

(* ---- Time ---- *)

(* The process of slot 0 asks for answers until a deadline of 4 ms each, of a
   server that works longer for each than for the last and leaves the final
   question without an answer.  After a wait that ended with none it waits again,
   until an answer that comes late. *)
let every_order_of_an_answer =
  program "an answer and a deadline in every order"
    [ class_ "client" "client" ~ring:64; class_ "server" "server" ~ring:64 ]
    ~shows:
      [ "an answer in time"; "an answer in time, taken after the deadline";
        "an answer after the deadline, before the turn"; "no answer by the deadline" ]
    "datatype question = Question of int * int Process.pid | Stop\n\
     fun work 0 = () | work n = work (n - 1)\n\
     fun server ((), self) = case Process.receive self of\n\
     Question (n, from) =>\n\
     (if n < 12 then (work (n * 8); ignore (Process.send (from, n))) else (); server ((), self))\n\
     | Stop => ()\n\
     fun client ((), self : int Process.mailbox) =\n\
     let val me = Process.self self\n\
     fun wait (n, limit) = case Process.receiveBy (self, limit) of\n\
     SOME m => m = n | NONE => false\n\
     fun ask n = if n > 12 then ignore (Service.send (Services.server, Stop)) else\n\
     let val limit = Time.deadline (Time.fromMilliseconds 4) in\n\
     ignore (Service.send (Services.server, Question (n, me)));\n\
     if wait (n, limit) then ()\n\
     else ignore (wait (n, Time.deadline (Time.fromSeconds 1000)));\n\
     ask (n + 1) end\n\
     in ask 0 end"

(* A message of each layout that an option of it can have, taken by a deadline
   that has come and so found or not found: what each wait gave is kept over an
   allocation, and what it found is sent once more, so its words are compared. *)
let taken_by_deadline ?(declarations = "") ~ty ~value name =
  program ("by a deadline: " ^ name) ~limit:64
    [ class_ "one" "main" ~ring:160 ]
    ~shows:[ "receives nothing by its deadline" ]
    (Printf.sprintf
       "%s\n\
        fun value n : %s = %s\n\
        fun main ((), self : (%s) Process.mailbox) =\n\
        let val me = Process.self self\n\
        val limit = Time.deadline (Time.fromMilliseconds 3)\n\
        fun again (m : %s) = ignore (Process.send (me, m))\n\
        fun rounds (0, size) = size\n\
        | rounds (n, size) =\n\
        let val earlier = Int.toString n ^ \"-\"\n\
        val none = Process.receiveBy (self, limit)\n\
        val between = earlier ^ Int.toString size\n\
        val () = case none of SOME m => (again m; again m) | NONE => ()\n\
        val () = again (value n)\n\
        val some = Process.receiveBy (self, limit)\n\
        val later = between ^ Int.toString n\n\
        in\n\
        case some of SOME m => again m | NONE => ();\n\
        ignore (Process.receive self);\n\
        rounds (n - 1, String.size later mod 7)\n\
        end\n\
        in ignore (rounds (4, 1)) end"
       declarations ty value ty ty)

(* Waits that pass messages over, until the one they want or their instant.  An
   answer that comes after its wait has ended meets the next wait, which passes it
   over.  The process of slot 2 is told how each wait ended: 01 with its answer,
   02 with its answer after others, 03 with no message, 04 with others alone. *)
let every_end_of_a_wait =
  let told outcome = "process 0.0 sends " ^ outcome ^ " to Services.log" in
  program "a wait for one message among others"
    [ class_ "client" "client" ~ring:64; class_ "server" "server" ~ring:64;
      class_ "log" "log" ~ring:64 ]
    ~shows:(List.map told [ "01"; "02"; "03"; "04" ])
    "datatype question = Question of int * int Process.pid | Stop\n\
     fun log ((), self : u8 Process.mailbox) =\n\
     if Process.receive self = 0w0 then () else log ((), self)\n\
     fun work 0 = () | work n = work (n - 1)\n\
     fun server ((), self) = case Process.receive self of\n\
     Question (n, from) => (work (n mod 5 * 24);\n\
     ignore (Process.send (from, n)); server ((), self))\n\
     | Stop => ()\n\
     fun client ((), self : int Process.mailbox) =\n\
     let val me = Process.self self\n\
     val passed = ref false\n\
     fun tell n = ignore (Service.send (Services.log, n))\n\
     fun ask n = if n > 24 then (ignore (Service.send (Services.server, Stop)); tell 0w0) else\n\
     let val limit = Time.deadline (Time.fromMilliseconds 4) in\n\
     ignore (Service.send (Services.server, Question (n, me)));\n\
     passed := false;\n\
     case Process.receiveUntil (self, limit,\n\
     fn m => if m = n then SOME (m + 1) else (passed := true; NONE)) of\n\
     SOME m => if m = n + 1 then tell (if !passed then 0w2 else 0w1) else tell 0w9\n\
     | NONE => if Time.reached limit then tell (if !passed then 0w4 else 0w3) else tell 0w9;\n\
     ask (n + 1) end\n\
     in ask 1 end"

(* Each message that the wait passes over sends another, so the mailbox is never
   empty.  Where the clock moves, the wait ends at its instant, with messages of
   the 500 unsent; the process of slot 1 is told 01 then and 02 where all came. *)
let flood =
  program "a wait whose mailbox is never empty"
    [ class_ "main" "main" ~ring:64; class_ "log" "log" ~ring:64 ]
    ~shows:[ "process 0.0 sends 01 to Services.log" ]
    "fun log ((), self : u8 Process.mailbox) = ignore (Process.receive self)\n\
     fun main ((), self : int Process.mailbox) =\n\
     let val me = Process.self self\n\
     val left = ref 500\n\
     fun refill () = if !left = 0 then () else\n\
     (left := !left - 1; ignore (Process.send (me, !left)))\n\
     val limit = Time.deadline (Time.fromMilliseconds 5)\n\
     in refill (); refill ();\n\
     case Process.receiveUntil (self, limit, fn _ => (refill (); NONE)) of\n\
     SOME () => () | NONE =>\n\
     ignore (Service.send (Services.log, if !left > 0 then 0w1 else 0w2)) end"

let timed =
  [
    every_order_of_an_answer;
    every_end_of_a_wait;
    flood;
    taken_by_deadline "the unit" ~ty:"unit" ~value:"ignore (n + 0)";
    taken_by_deadline "a bool" ~ty:"bool" ~value:"n mod 2 = 0";
    taken_by_deadline "an int" ~ty:"int" ~value:"n * 1000";
    taken_by_deadline "a u64" ~ty:"u64" ~value:"U64.fromInt n * 0w6000000000";
    taken_by_deadline "an option" ~ty:"int option" ~value:"if n = 2 then NONE else SOME n";
    taken_by_deadline "a string" ~ty:"string" ~value:"\"n = \" ^ Int.toString n";
    taken_by_deadline "a vector" ~ty:"int vector" ~value:"Vector.tabulate (n, fn i => i + n)";
    taken_by_deadline "two ints and a vector" ~ty:"int * int * int vector"
      ~value:"(n, n + 1, Vector.tabulate (3, fn i => i * n))";
    taken_by_deadline "four ints" ~ty:"int * int * int * int" ~value:"(n, n + 1, n + 2, n + 3)";
    taken_by_deadline "a record of objects" ~ty:"{name : string, count : int, more : int vector}"
      ~value:"{name = \"m\" ^ Int.toString n, count = n, more = Vector.tabulate (2, fn i => n)}";
    taken_by_deadline "a boxed datatype"
      ~declarations:"datatype word = Said of string * int | Counted of int * int * int * int"
      ~ty:"word" ~value:"if n = 3 then Said (\"three\", n) else Counted (n, 2, 3, n)";
    program "a deadline that a loop keeps"
      [ class_ "taker" "take" ~ring:256; class_ "giver" "give" ~start:2 ~mailbox:false ]
      ~shows:[ "receives nothing by its deadline" ]
      "fun give () = let fun go n = if n = 0 then () else\n\
       (ignore (Service.send (Services.taker, n)); go (n - 1)) in go 20 end\n\
       fun take ((), self : int Process.mailbox) =\n\
       let val limit = Time.deadline (Time.fromMilliseconds 6)\n\
       fun loop sum = case Process.receiveBy (self, limit) of\n\
       SOME n => if Time.reached limit then sum + n else loop (sum + n)\n\
       | NONE => sum\n\
       val sum = loop 0\n\
       in ignore (Process.send (Process.self self, sum)) end";
    program "durations and instants"
      [ class_ "one" "main"; class_ "two" "none" ~mailbox:false ]
      ~shows:[ "Overflow" ]
      "fun none () = ignore (Time.deadline (Time.fromMilliseconds (0 - 1)))\n\
       fun main ((), self : int Process.mailbox) =\n\
       let val me = Process.self self\n\
       val now = Time.deadline (Time.fromSeconds 0)\n\
       val soon = Time.deadline (Time.fromMicroseconds 1)\n\
       val far = Time.deadline (Time.fromSeconds 2147483647)\n\
       fun code order = case order of LESS => 1 | EQUAL => 2 | GREATER => 3\n\
       fun tell n = ignore (Process.send (me, n))\n\
       fun told () = ignore (Process.receive self)\n\
       in tell (code (Time.compare (now, now))); told ();\n\
       tell (code (Time.compare (soon, far))); told ();\n\
       tell (code (Time.compare (far, now))); told ();\n\
       tell (if Time.reached now then 4 else 5); told ();\n\
       tell (if Time.reached far then 6 else 7); told ();\n\
       ignore (Process.receiveBy (self, far)) end";
  ]

(* ---- Timers ---- *)

(* A message of each layout, which a timer delivers and which is then sent once
   more, so that its words are compared, while another timer of the same message
   repeats, late, over an allocation. *)
let delivered_by_timer ?(declarations = "") ?(limit = 64) ?(ring = 192) ~ty ~value name =
  program ("by a timer: " ^ name) ~limit
    [ class_ "one" "main" ~ring ~registrations:2 ~heap:8192 ]
    ~shows:[ "registers timer"; "from timer"; "cancels registration" ]
    (Printf.sprintf
       "%s\n\
        fun value n : %s = %s\n\
        fun main ((), self : (%s) Process.mailbox) =\n\
        let val me = Process.self self\n\
        val period = Time.fromMilliseconds 3\n\
        fun again () = ignore (Process.send (me, Process.receive self))\n\
        fun rounds (0, size) = size\n\
        | rounds (n, size) =\n\
        let val earlier = Int.toString n ^ \"-\"\n\
        val every = Process.sendEvery (self, period, value n)\n\
        val once = Process.sendAfter (self, Time.fromMilliseconds 1, value (n + 1))\n\
        val () = again ()\n\
        val () = ignore (Process.receive self)\n\
        val later = earlier ^ Int.toString size\n\
        in\n\
        ignore (Process.receive self);\n\
        Process.cancel once; Process.cancel every;\n\
        rounds (n - 1, String.size later mod 7)\n\
        end\n\
        in ignore (rounds (3, 1)) end"
       declarations ty value ty)

let ticks = "fun ms n = Time.fromMilliseconds n\nfun work 0 = () | work n = work (n - 1)\n"

let timers =
  [
    (* Its timers, an open one of an hour among them, and the questions behind
       the one it takes go with it; the beat beside it misses nothing. *)
    program "a process with timers that faults beside others"
      [ class_ "worker" "worker" ~registrations:3; class_ "beat" "beat" ~registrations:1;
        class_ "first" "ask" ~registrations:1; class_ "second" "ask" ~registrations:1 ]
      ~shows:[ "Div"; "Closed"; "process 1.0 returns" ]
      (ticks
     ^ "fun worker ((), self : int Process.mailbox) : unit =\n\
        let val hour = Process.sendAfter (self, ms 3600000, 1)\n\
        val every = Process.sendEvery (self, ms 2, 2)\n\
        fun go n = let val m = Process.receive self\n\
        in if m = 0 then go (100 div m) else go (n + m) end\n\
        in work 50; go 0 end\n\
        fun beat ((), self : int Process.mailbox) =\n\
        let val every = Process.sendEvery (self, ms 1, 7)\n\
        fun take 0 = Process.cancel every\n\
        | take n = (ignore (Process.receive self); take (n - 1))\n\
        in take 12 end\n\
        fun ask ((), self : unit Process.mailbox) =\n\
        let val worker = Service.whereis Services.worker\n\
        val every = Process.sendEvery (self, ms 1, ())\n\
        fun until n = case (Service.send (Services.worker, n), worker) of\n\
        (Err Process.Closed, SOME address) => ignore (Process.send (address, 5))\n\
        | (Err Process.Closed, NONE) => ()\n\
        | _ => (ignore (Process.receive self); until (n - 1))\n\
        in until 3 end");
    program "ticks served late"
      [ class_ "one" "main" ~registrations:1 ]
      ~shows:[ "fires 1 times"; "fires 2 times"; "0 missed"; "1 missed"; "2 missed" ]
      (ticks
     ^ "fun main ((), self : int Process.mailbox) =\n\
        let val tick = Process.sendEvery (self, ms 3, 7)\n\
        fun take 0 = Process.cancel tick\n\
        | take n = (work (n * 40); ignore (Process.receive self); take (n - 1))\n\
        in take 9 end");
    program "cancellations before and after the firing"
      [ class_ "one" "main" ~registrations:3 ]
      ~shows:
        [ "removes the place of a canceled registration"; "receives nothing by its deadline";
          "process 0.0 returns" ]
      (ticks
     ^ "fun main ((), self : int Process.mailbox) =\n\
        let fun quiet n = case Process.receiveBy (self, Time.deadline (ms n)) of\n\
        NONE => true | SOME _ => false\n\
        fun one n =\n\
        let val first = Process.sendAfter (self, ms 2, n)\n\
        val second = Process.sendEvery (self, ms 2, n + 100)\n\
        val () = work (n * 9)\n\
        in\n\
        Process.cancel first; Process.cancel first; Process.cancel second;\n\
        if quiet 5 then () else ignore (1 div 0)\n\
        end\n\
        in one 0; one 1; one 2; one 3; one 4; one 5; one 6; one 7; one 9 end");
    program "a slot used again"
      [ class_ "main" "main" ~registrations:1; class_ "peer" "peer" ~mailbox:false ]
      ~shows:
        [ "process 0.0 cancels registration 1"; "from timer 2"; "from timer 3"; "process 0.0 returns" ]
      (ticks
     ^ "fun peer () = (ignore (Service.send (Services.main, 50));\n\
        ignore (Service.send (Services.main, 51)))\n\
        fun main ((), self : int Process.mailbox) =\n\
        let val old = Process.sendAfter (self, ms 1, 1)\n\
        val () = work 12\n\
        val () = Process.cancel old\n\
        fun until want = if Process.receive self = want then () else until want\n\
        val _ = Process.sendAfter (self, ms 1, 2)\n\
        val () = (Process.cancel old; until 2)\n\
        val last = Process.sendEvery (self, ms 1, 3)\n\
        in Process.cancel old; until 3; until 3; Process.cancel last end");
    program "a message and a tick that arrive together"
      [ class_ "main" "main" ~registrations:1 ~ring:64; class_ "peer" "peer" ~registrations:1 ]
      ~shows:[ "from timer"; "sends 05 00 00 00 to Services.main" ]
      (ticks
     ^ "fun peer ((), self : unit Process.mailbox) =\n\
        let val beat = Process.sendEvery (self, ms 4, ())\n\
        fun go 0 = Process.cancel beat\n\
        | go n = (Process.receive self; ignore (Service.send (Services.main, n)); go (n - 1))\n\
        in go 8 end\n\
        fun main ((), self : int Process.mailbox) =\n\
        let val tick = Process.sendEvery (self, ms 4, 100)\n\
        fun take sum = case Process.receive self of\n\
        1 => Process.cancel tick | 100 => take (sum + 1) | n => (work sum; take (sum + n))\n\
        in take 0 end");
    program "a timer beside a deadline"
      [ class_ "one" "main" ~registrations:2 ]
      ~shows:[ "from timer"; "receives nothing by its deadline"; "process 0.0 returns" ]
      (ticks
     ^ "fun main ((), self : int Process.mailbox) =\n\
        let val tick = Process.sendEvery (self, ms 2, 1)\n\
        fun count (n, limit) = case Process.receiveBy (self, limit) of\n\
        SOME m => if n = 40 then n else count (n + m, limit) | NONE => n\n\
        val () = work (count (0, Time.deadline (ms 9)))\n\
        in Process.cancel tick; ignore (count (0, Time.deadline (ms 6))) end");
    program "no registration is free"
      [ class_ "one" "one" ~registrations:1; class_ "two" "two" ~registrations:0;
        class_ "three" "three" ~registrations:1 ]
      ~shows:
        [ "process 0.0 registers timer 1"; "process 0.0 ends with the fault Quota";
          "process 1.0 ends with the fault Quota"; "process 2.0 returns" ]
      (ticks
     ^ "fun one ((), self : int Process.mailbox) =\n\
        (ignore (Process.sendAfter (self, ms 1, 1)); ignore (Process.sendAfter (self, ms 1, 2)))\n\
        fun two ((), self : int Process.mailbox) = ignore (Process.sendEvery (self, ms 1, 1))\n\
        fun three ((), self : int Process.mailbox) =\n\
        (ignore (Process.sendAfter (self, ms 1, 1)); ignore (Process.receive self);\n\
        ignore (Process.sendAfter (self, ms 1, 2)); ignore (Process.receive self))");
    program "a message as long as the limit and one longer" ~limit:16
      [ class_ "one" "main" ~registrations:1 ]
      ~shows:[ "from timer"; "process 0.0 ends with the fault Quota" ]
      (ticks
     ^ "fun main ((), self : string Process.mailbox) =\n\
        let fun grow (text, 0) = text | grow (text, n) = grow (text ^ \"x\", n - 1)\n\
        fun go n : unit = (ignore (Process.sendAfter (self, ms 0, grow (\"\", n)));\n\
        ignore (Process.receive self); go (n + 1))\n\
        in go 10 end");
    program "timers as values, and ends that leave them armed"
      [ class_ "one" "one" ~registrations:4; class_ "two" "two" ~registrations:1 ]
      ~shows:[ "cancels registration"; "process 0.0 returns"; "process 1.0 returns" ]
      (ticks
     ^ "fun each (register, self, messages) =\n\
        List.map (fn m => register (self, Time.fromSeconds 2147483647, m)) messages\n\
        fun one ((), self : int Process.mailbox) =\n\
        let val kept = each (Process.sendEvery, self, [1, 2]) in\n\
        List.app Process.cancel (each (Process.sendAfter, self, [3, 4]));\n\
        ignore (Process.sendAfter (self, ms 0, 5));\n\
        ignore (Process.receive self);\n\
        List.app Process.cancel kept;\n\
        ignore (Process.sendEvery (self, ms 1, 6)) end\n\
        fun two ((), self : string Process.mailbox) =\n\
        (ignore (each (Process.sendEvery, self, [\"never\"])); work 30)");
    delivered_by_timer "the unit" ~ty:"unit" ~value:"ignore (n + 0)";
    delivered_by_timer "a bool" ~ty:"bool" ~value:"n mod 2 = 0";
    delivered_by_timer "an int" ~ty:"int" ~value:"n * 1000";
    delivered_by_timer "a u64" ~ty:"u64" ~value:"U64.fromInt n * 0w6000000000";
    delivered_by_timer "an option" ~ty:"int option" ~value:"if n = 2 then NONE else SOME n";
    delivered_by_timer "a string" ~ty:"string" ~value:"\"n = \" ^ Int.toString n";
    delivered_by_timer "two ints and a vector" ~ty:"int * int * int vector"
      ~value:"(n, n + 1, Vector.tabulate (3, fn i => i * n))";
    delivered_by_timer "a boxed datatype"
      ~declarations:"datatype word = Said of string * int | Counted of int * int * int * int"
      ~ty:"word" ~value:"if n = 3 then Said (\"three\", n) else Counted (n, 2, 3, n)";
    delivered_by_timer "a walk of several steps" ~limit:256 ~ring:1024 ~ty:"int vector"
      ~value:"Vector.tabulate (60, fn i => i * n)";
  ]

(* ---- Where a message came from ---- *)

(* A message of each layout, taken by each form that tells its origin: from a
   timer, which its token then cancels, from the process itself, and not at all
   by a deadline.  The one that is kept over an allocation is looked at last.
   What the program learns goes to a log, whose bytes are compared. *)
let taken_with_origin ?(declarations = "") ?(limit = 64) ?(ring = 192) ~ty ~value name =
  program ("with its origin: " ^ name) ~limit
    [ class_ "main" "main" ~ring ~registrations:1 ~heap:8192; class_ "log" "log" ~registrations:0 ]
    ~shows:[ "from timer"; "cancels registration"; "receives nothing by its deadline" ]
    (Printf.sprintf
       "%s\n\
        fun log ((), self : int Process.mailbox) : unit = (ignore (Process.receive self); log ((), self))\n\
        fun tell n = ignore (Service.send (Services.log, n))\n\
        fun value n : %s = %s\n\
        fun main ((), self : (%s) Process.mailbox) =\n\
        let val me = Process.self self\n\
        fun ms n = Time.deadline (Time.fromMilliseconds n)\n\
        fun said (Process.Peer {app}) = tell (~1 - U16.toInt app)\n\
        | said (Process.Timer {missed, token}) = (tell missed; Process.cancel token)\n\
        | said (Process.Reply {token}) = Reply.cancel token\n\
        | said (Process.Device {token}) = Process.cancel token\n\
        fun again message = ignore (Process.send (me, message))\n\
        val _ = Process.sendEvery (self, Time.fromMilliseconds 2, value 1)\n\
        val {message, origin} = Process.receiveFrom self\n\
        val () = (again message; said origin)\n\
        val kept = Process.receiveFromBy (self, ms 1000)\n\
        val () = again (value 2)\n\
        val () = region r limit 1024 in\n\
        let val {message, origin} = Process.receiveFromIn (r, self)\n\
        in again message; said origin end end\n\
        val size = String.size (Int.toString (Array.length (Array.array (30, 7))))\n\
        val more = Process.receiveFromBy (self, ms size)\n\
        fun shown NONE = tell 100\n\
        | shown (SOME {message, origin}) = (again message; said origin)\n\
        in shown (Process.receiveFromBy (self, ms 3)); shown kept; shown more end"
       declarations ty value ty)

let origins =
  [
    (* The sleeper's ring has room for two of the four, so the busy sender meets
       a full one; what was taken before the sleep's end shows in the log. *)
    program "a process asleep beside a busy one"
      [ class_ "sleeper" "sleeper" ~ring:40; class_ "busy" "busy"; class_ "idler" "idler" ~mailbox:false;
        class_ "log" "log" ]
      ~shows:[ "ends a sleep"; "Full"; "process 1.0 returns"; "process 2.0 returns" ]
      (ticks
     ^ "fun log ((), self : int Process.mailbox) : unit = (ignore (Process.receive self); log ((), self))\n\
        fun tell n = ignore (Service.send (Services.log, n))\n\
        fun sleeper ((), self : int Process.mailbox) : unit =\n\
        (Process.sleep (ms 3); tell 100;\n\
        tell (Process.receive self); tell (Process.receive self);\n\
        Process.sleep (ms 0); sleeper ((), self))\n\
        fun busy ((), self : unit Process.mailbox) =\n\
        let fun go 5 = () | go n =\n\
        (work 40;\n\
        case Service.send (Services.sleeper, n) of Ok () => () | Err _ => tell (0 - n);\n\
        go (n + 1))\n\
        in go 1 end\n\
        fun idler ((), self : unit Process.mailbox) =\n\
        (Process.sleep (ms 2); tell 200; Process.sleep (ms 2); tell 201)");
    (* Neither entry states a type: the messages of both are units, and so is
       the result of the one that never returns. *)
    program "entries that leave their types free"
      [ class_ "waiter" "waiter"; class_ "main" "main" ~mailbox:false; class_ "log" "log" ]
      ~shows:[ "process 1.0 returns" ]
      "fun log ((), self) = (ignore (Process.receive self + 0); log ((), self))\n\
       fun tell n = ignore (Service.send (Services.log, n))\n\
       fun wait (self, n) = (ignore (Process.receive self); tell n; wait (self, n + 1))\n\
       fun waiter ((), self) = wait (self, 1)\n\
       fun main ((), _) =\n\
       (tell 7; ignore (Service.send (Services.waiter, ()));\n\
       ignore (Service.send (Services.waiter, ())); tell 8)";
    (* The signatures give the free messages a type, at which each entry
       receives: a word, and a pair. *)
    program "entries whose free types a signature states"
      [ class_ "word" "word"; class_ "pair" "pair"; class_ "main" "main" ~mailbox:false ]
      ~shows:[ "process 0.0 returns"; "process 1.0 returns" ]
      "structure Echo = struct\n\
       fun twice self = (ignore (Process.send (Process.self self, Process.receive self));\n\
       ignore (Process.receive self))\n\
       end\n\
       structure W :> sig val word : unit * int Process.mailbox -> unit end =\n\
       struct fun word ((), self) = Echo.twice self end\n\
       structure P :> sig val pair : unit * (int * int) Process.mailbox -> unit end =\n\
       struct fun pair ((), self) = Echo.twice self end\n\
       open W\n\
       open P\n\
       fun main ((), _) = (ignore (Service.send (Services.word, 5));\n\
       ignore (Service.send (Services.pair, (7, 9))))";
    program "which of two timers"
      [ class_ "main" "main" ~registrations:2; class_ "log" "log" ~registrations:0 ]
      ~shows:[ "2 missed"; "process 0.0 returns" ]
      (ticks
     ^ "fun log ((), self : int Process.mailbox) : unit = (ignore (Process.receive self); log ((), self))\n\
        fun tell n = ignore (Service.send (Services.log, n))\n\
        fun main ((), self : int Process.mailbox) =\n\
        let val _ = (Process.sendEvery (self, ms 3, 1); Process.sendEvery (self, ms 5, 2))\n\
        fun take (counted, 0) = tell counted\n\
        | take (counted, left) = (work (counted * 30);\n\
        case Process.receiveFrom self of\n\
        {message, origin = Process.Peer _} => take (counted, left)\n\
        | {message, origin = Process.Reply _} => take (counted, left)\n\
        | {message, origin = Process.Device _} => take (counted, left)\n\
        | {message, origin = Process.Timer {token, missed}} =>\n\
        (tell (10 * message + missed);\n\
        if message = 1 andalso counted > 7 then (Process.cancel token; take (counted + missed, left - 1))\n\
        else if left = 1 then (Process.cancel token; take (counted, 0))\n\
        else take (counted + missed + 1, left)))\n\
        in take (0, 2) end");
    program "a tick beside the same value from a process"
      [ class_ "main" "main" ~registrations:1; class_ "peer" "peer" ~registrations:1;
        class_ "log" "log" ~registrations:0 ]
      ~shows:[ "from timer"; "sends ff ff ff ff to Services.log" ]
      (ticks
     ^ "fun log ((), self : int Process.mailbox) : unit = (ignore (Process.receive self); log ((), self))\n\
        fun tell n = ignore (Service.send (Services.log, n))\n\
        fun peer ((), self : unit Process.mailbox) =\n\
        let val beat = Process.sendEvery (self, ms 3, ())\n\
        fun go 0 = Process.cancel beat\n\
        | go n = (Process.receive self; ignore (Service.send (Services.main, 7)); go (n - 1))\n\
        in go 5 end\n\
        fun main ((), self : int Process.mailbox) =\n\
        let val tick = Process.sendEvery (self, ms 2, 7)\n\
        fun take 0 = Process.cancel tick\n\
        | take n = case Process.receiveFrom self of\n\
        {message = 7, origin = Process.Timer {missed, ...}} => (tell missed; take n)\n\
        | {message, origin = Process.Peer _} => (tell (6 - message); take (n - 1))\n\
        | _ => ignore (1 div 0)\n\
        in take 5 end");
    taken_with_origin "the unit" ~ty:"unit" ~value:"ignore (n + 0)";
    taken_with_origin "an int" ~ty:"int" ~value:"n * 1000";
    taken_with_origin "a u64" ~ty:"u64" ~value:"U64.fromInt n * 0w6000000000";
    taken_with_origin "a string" ~ty:"string" ~value:"\"n = \" ^ Int.toString n";
    taken_with_origin "nine slots" ~ty:"int * u64 * (int * int) * string * int"
      ~value:"(n, 0w7, (n + 1, 3), Int.toString n, ~n)";
    taken_with_origin "a boxed datatype"
      ~declarations:"datatype word = Said of string * int | Counted of int * int * int * int"
      ~ty:"word" ~value:"if n = 2 then Said (\"two\", n) else Counted (n, 2, 3, n)";
  ]

(* ---- Replies ---- *)

(* What a program learns of its replies goes to a log, whose bytes are compared. *)
let logs =
  "fun log ((), self : int Process.mailbox) : unit = (ignore (Process.receive self); log ((), self))\n\
   fun tell n = ignore (Service.send (Services.log, n))\n\
   fun code (Ok ()) = 0 | code (Err Reply.Closed) = 1 | code (Err Reply.TooLarge) = 2\n"

let log = class_ "log" "log" ~registrations:0 ~ring:512

(* An answer of each layout, taken in the heap and in a region, and kept with its
   origin over an allocation; the last one is canceled when it has come. *)
let answered_with ?(declarations = "") ?(limit = 64) ?(ring = 192) ~ty ~value name =
  program ("in an answer: " ^ name) ~limit
    [ class_ "main" "main" ~ring ~registrations:2 ~heap:8192;
      class_ "server" "server" ~ring:64 ~registrations:0 ~heap:8192 ]
    ~shows:[ "as the answer of token 2"; "cancels registration"; "process 0.0 returns" ]
    (Printf.sprintf
       "%s\n\
        fun value n : %s = %s\n\
        fun server ((), self : (int * (%s) Reply.replyTo) Process.mailbox) : unit =\n\
        let val (n, replyTo) = Process.receive self\n\
        in ignore (Reply.send (replyTo, value n)); server ((), self) end\n\
        fun main ((), self : (%s) Process.mailbox) =\n\
        let val me = Process.self self\n\
        val far = Time.deadline (Time.fromSeconds 1000)\n\
        fun again message = ignore (Process.send (me, message))\n\
        fun ask n =\n\
        let val {replyTo, token} = Reply.expect self\n\
        in ignore (Service.send (Services.server, (n, replyTo))); token end\n\
        val first = ask 1\n\
        val kept = Reply.receiveFromBy (self, first, far)\n\
        val second = ask 2\n\
        val () = region r limit 1024 in\n\
        case Process.receiveFromIn (r, self) of\n\
        {message, origin = Process.Reply {token}} => if token = second then again message else ignore (1 div 0)\n\
        | _ => ignore (1 div 0) end\n\
        val size = String.size (Int.toString (Array.length (Array.array (30, 7))))\n\
        val () = case kept of\n\
        SOME {message, origin = Process.Reply {token}} =>\n\
        if token = first andalso token <> second then again message else ignore (1 div 0)\n\
        | _ => ignore (1 div 0)\n\
        val third = ask (size + 1)\n\
        in ignore (Process.receive self); ignore (Process.receive self);\n\
        ignore (Reply.receiveBy (self, third, far)); Reply.cancel third end"
       declarations ty value ty ty)

let answers_of_two =
  program "one answer of two processes, and one that the asker gives itself"
    [ class_ "main" "main" ~registrations:2; class_ "server" "server" ~registrations:0;
      class_ "other" "server" ~registrations:0; log ]
    ~shows:[ "answers reply target 0.1 with"; "is refused an answer to reply target 0.1: Closed";
             "process 0.0 answers reply target 1.2"; "is refused an answer to reply target 1.2: Closed" ]
    (logs
   ^ "datatype question = Ask of int Reply.replyTo | Pass of int Reply.replyTo\n\
      fun server ((), self : question Process.mailbox) : unit =\n\
      ( case Process.receive self of\n\
      Ask replyTo => (ignore (Service.send (Services.other, Pass replyTo));\n\
      tell (code (Reply.send (replyTo, 1))))\n\
      | Pass replyTo => tell (code (Reply.send (replyTo, 2)))\n\
      ; server ((), self) )\n\
      fun main ((), self : int Process.mailbox) =\n\
      let val {replyTo, token} = Reply.expect self\n\
      val own = Reply.expect self\n\
      in ignore (Service.send (Services.server, Ask replyTo));\n\
      tell (Process.receive self);\n\
      tell (code (Reply.send (#replyTo own, 9)));\n\
      tell (code (Reply.send (#replyTo own, 10)));\n\
      tell (Process.receive self); Reply.cancel token end")

let replies =
  [
    program "a question asked again while the last answer is on its way"
      [ class_ "main" "main" ~registrations:1; class_ "server" "server" ~registrations:0; log ]
      ~shows:
        [ "as the answer of token"; "receives nothing by its deadline"; "is refused an answer to";
          "process 0.0 returns" ]
      (ticks ^ logs
     ^ "fun server ((), self : (int * int Reply.replyTo) Process.mailbox) : unit =\n\
        let val (n, replyTo) = Process.receive self\n\
        in work (n * 7); tell (code (Reply.send (replyTo, n))); server ((), self) end\n\
        fun main ((), self : int Process.mailbox) =\n\
        let fun ask n =\n\
        let val {replyTo, token} = Reply.expect self\n\
        val limit = Time.deadline (ms (n mod 4))\n\
        in ignore (Service.send (Services.server, (n, replyTo)));\n\
        case Reply.receiveBy (self, token, limit) of\n\
        SOME m => if m = n then tell (100 + n) else ignore (1 div 0)\n\
        | NONE => tell (200 + n)\n\
        end\n\
        fun from 12 = () | from n = (ask n; from (n + 1))\n\
        in from 0 end");
    answers_of_two;
    program "two questions open at once, answered in the other order"
      [ class_ "main" "main" ~registrations:2; class_ "server" "server" ~registrations:0; log ]
      ~settled:[ 0; 1 ]
      ~shows:
        [ "answers reply target 1.2 with"; "sends 16 00 00 00 to Services.log";
          "sends 0b 00 00 00 to Services.log"; "process 0.0 returns" ]
      (logs
     ^ "fun server ((), self : (int * int Reply.replyTo) Process.mailbox) =\n\
        let val (m, first) = Process.receive self\n\
        val (n, second) = Process.receive self\n\
        in ignore (Reply.send (second, n)); ignore (Reply.send (first, m)) end\n\
        fun main ((), self : int Process.mailbox) =\n\
        let fun ask n = let val {replyTo, token} = Reply.expect self\n\
        in ignore (Service.send (Services.server, (n, replyTo))); token end\n\
        val a = ask 10\n\
        val b = ask 20\n\
        fun take 0 = ()\n\
        | take n = case Process.receiveFrom self of\n\
        {message, origin = Process.Reply {token}} =>\n\
        (tell (if token = a then message + 1 else if token = b then message + 2 else 0); take (n - 1))\n\
        | _ => ignore (1 div 0)\n\
        in take 2 end");
    program "a target canceled before its answer, and after"
      [ class_ "main" "main" ~registrations:1; log ]
      ~shows:
        [ "is refused an answer to reply target 0.1: Closed"; "answers reply target 0.2 with";
          "removes the place of a canceled registration"; "receives nothing by its deadline";
          "is refused an answer to reply target 0.2: Closed"; "as the answer of token 3";
          "process 0.0 returns" ]
      (ticks ^ logs
     ^ "fun main ((), self : int Process.mailbox) =\n\
        let fun quiet token = case Reply.receiveBy (self, token, Time.deadline (ms 2)) of\n\
        NONE => () | SOME _ => ignore (1 div 0)\n\
        val one = Reply.expect self\n\
        val () = (Reply.cancel (#token one); Reply.cancel (#token one))\n\
        val () = tell (code (Reply.send (#replyTo one, 1)))\n\
        val two = Reply.expect self\n\
        val () = tell (code (Reply.send (#replyTo two, 2)))\n\
        val () = Reply.cancel (#token two)\n\
        val () = quiet (#token two)\n\
        val three = Reply.expect self\n\
        in Reply.cancel (#token one); quiet (#token two);\n\
        tell (code (Reply.send (#replyTo two, 4)));\n\
        tell (code (Reply.send (#replyTo three, 3))); tell (Process.receive self) end");
    program "a timeout closes the target it names and no other"
      [ class_ "main" "main" ~registrations:3; log ]
      ~shows:
        [ "is refused an answer to reply target 0.1: Closed"; "answers reply target 1.2 with";
          "from timer"; "process 0.0 returns" ]
      (ticks ^ logs
     ^ "fun main ((), self : int Process.mailbox) =\n\
        let val closed = Reply.expect self and kept = Reply.expect self\n\
        val () = case Reply.receiveBy (self, #token closed, Time.deadline (ms 0)) of\n\
        NONE => () | SOME _ => ignore (1 div 0)\n\
        val _ = Process.sendAfter (self, ms 2, 50)\n\
        val () = case Reply.receiveBy (self, #token closed, Time.deadline (ms 1)) of\n\
        NONE => () | SOME n => tell n\n\
        in tell (code (Reply.send (#replyTo closed, 1))); tell (code (Reply.send (#replyTo kept, 2)));\n\
        tell (Process.receive self + Process.receive self) end");
    program "an answer finds a full mailbox" ~limit:16
      [ class_ "main" "main" ~registrations:1 ~ring:32; log ]
      ~shows:[ "is refused a send to process 0.0: Full"; "answers reply target 0.1"; "process 0.0 returns" ]
      (logs
     ^ "fun main ((), self : int Process.mailbox) =\n\
        let val me = Process.self self\n\
        val {replyTo, token} = Reply.expect self\n\
        fun fill n = case Process.send (me, n) of Ok () => fill (n + 1) | Err _ => n\n\
        val sent = fill 0\n\
        val () = tell (code (Reply.send (replyTo, 99)))\n\
        fun empty n = case Process.receiveFrom self of\n\
        {message, origin = Process.Reply {token = t}} => tell (if t = token then message + n else 0)\n\
        | _ => empty (n + 1)\n\
        in empty 0 end");
    program "an asker that has ended" ~limit:16
      [ class_ "main" "main" ~registrations:1; class_ "server" "server" ~registrations:0; log ]
      ~shows:
        [ "process 0.0 returns"; "is refused an answer to reply target 0.1: TooLarge";
          "is refused an answer to reply target 0.1: Closed" ]
      (ticks ^ logs
     ^ "fun server ((), self : string Reply.replyTo Process.mailbox) =\n\
        let val replyTo = Process.receive self\n\
        in ignore (Process.receiveBy (self, Time.deadline (ms 20)));\n\
        tell (code (Reply.send (replyTo, \"thirteen long\")));\n\
        tell (code (Reply.send (replyTo, \"short\"))) end\n\
        fun main ((), self : string Process.mailbox) =\n\
        ignore (Service.send (Services.server, #replyTo (Reply.expect self)))");
    program "askers of several slots and counts of registrations"
      [ log; class_ "one" "asker" ~registrations:1; class_ "three" "asker_of_two" ~registrations:3;
        class_ "server" "server" ~registrations:0 ]
      ~shows:
        [ "answers reply target 3.1 with"; "answers reply target 6.1 with";
          "answers reply target 7.2 with"; "process 1.0 returns"; "process 2.0 returns" ]
      (logs
     ^ "fun server ((), self : (int * int Reply.replyTo) Process.mailbox) : unit =\n\
        let val (n, replyTo) = Process.receive self\n\
        in tell (code (Reply.send (replyTo, n))); server ((), self) end\n\
        fun ask (self, n) = let val {replyTo, token} = Reply.expect self\n\
        in ignore (Service.send (Services.server, (n, replyTo))) end\n\
        fun asker ((), self : int Process.mailbox) = (ask (self, 1); tell (10 + Process.receive self))\n\
        fun asker_of_two ((), self : int Process.mailbox) =\n\
        (ask (self, 2); ask (self, 3);\n\
        tell (10 + Process.receive self); tell (10 + Process.receive self))");
    program "an answer as long as the limit and one longer" ~limit:16
      [ class_ "main" "main" ~registrations:1; log ]
      ~shows:
        [ "is refused an answer to reply target 0.1: TooLarge"; "as the answer of token 1";
          "process 0.0 returns" ]
      (logs
     ^ "fun main ((), self : string Process.mailbox) =\n\
        let val {replyTo, token} = Reply.expect self\n\
        fun grow (text, 0) = text | grow (text, n) = grow (text ^ \"x\", n - 1)\n\
        fun answer n = tell (code (Reply.send (replyTo, grow (\"\", n))))\n\
        in answer 13; answer 12; answer 13; answer 0; tell (String.size (Process.receive self));\n\
        Reply.cancel token end");
    program "no registration is free for a target"
      [ class_ "one" "one" ~registrations:1; class_ "two" "two" ~registrations:0 ]
      ~shows:
        [ "process 0.0 opens reply target 0.1 with token 1"; "process 0.0 ends with the fault Quota";
          "process 1.0 ends with the fault Quota" ]
      "fun one ((), self : int Process.mailbox) =\n\
       (ignore (Reply.expect self); ignore (Reply.expect self))\n\
       fun two ((), self : int Process.mailbox) = ignore (Reply.expect self)";
    answered_with "the unit" ~ty:"unit" ~value:"ignore (n + 0)";
    answered_with "an int" ~ty:"int" ~value:"n * 1000";
    answered_with "a u64" ~ty:"u64" ~value:"U64.fromInt n * 0w6000000000";
    answered_with "a string" ~ty:"string" ~value:"\"n = \" ^ Int.toString n";
    answered_with "nine slots" ~ty:"int * u64 * (int * int) * string * int"
      ~value:"(n, 0w7, (n + 1, 3), Int.toString n, ~n)";
    answered_with "a boxed datatype"
      ~declarations:"datatype word = Said of string * int | Counted of int * int * int * int"
      ~ty:"word" ~value:"if n = 2 then Said (\"two\", n) else Counted (n, 2, 3, n)";
    answered_with "a walk of several steps" ~limit:256 ~ring:1536 ~ty:"int vector"
      ~value:"Vector.tabulate (60, fn i => i * n)";
  ]

let shades = "datatype shade = Red | Green of u8 | Blue of {b : bool, a : int option}\n\
              datatype 'a only = Only of 'a"

let kinds =
  let kind ?(declarations = shades) ?(limit = 128) ty values =
    echoes ("messages of " ^ ty) ~limit ~declarations ~ty ~values
  in
  [
    kind "u8 * i8 * u16 * i32 * u64 * i64"
      [ "(255, ~1, 258, ~2, 0wxFFFFFFFFFFFFFFFF, ~3)"; "(0, 0, 0, 0, 0w0, 0)" ];
    kind "int * int" [ "(1, 2)" ];
    kind "real * f32" [ "(~0.0, 1.5)"; "(1.0e300, ~2.25)" ];
    kind "unit" [ "()" ];
    kind "char * string * bytes"
      [ "(#\"a\", \"bc\", Bytes.fromList [1, 2])"; "(#\"\\000\", \"\", Bytes.fromList [])" ];
    kind "{b : u8, a : bool, c : u16}" [ "{b = 7, a = true, c = 513}" ];
    kind "shade * shade" [ "(Red, Green 5)"; "(Blue {b = true, a = SOME 9}, Red)" ];
    kind "shade only" [ "Only Red"; "Only (Blue {a = NONE, b = false})" ];
    kind "(u8 * bool) vector" [ "Vector.fromList [(1, true), (2, false)]"; "Vector.fromList []" ];
    kind "string option option" [ "NONE"; "SOME NONE"; "SOME (SOME \"deep\")" ];
    kind "bytes * u16 vector"
      [ "(Bytes.slice (Bytes.fromList [1, 2, 3, 4], 1, 2), Vector.fromList [1, 2, 515])" ];
  ]

(* ---- The programs of the notes for programmers ---- *)

(* The classes and the acts of the program under each heading. *)
let noted =
  [
    program "One step"
      [ class_ "main" "main" ~registrations:1; class_ "sensor" "sensor"; class_ "screen" "screen" ]
      ~shows:[ "process 0.0 sends 15 00 00 00 to Services.screen"; "process 0.0 returns" ]
      "";
    program "A question and its answer"
      [ class_ "main" "main" ~registrations:1; class_ "sensor" "sensor"; class_ "screen" "screen" ]
      ~shows:
        [ "process 0.0 sends 01 15 00 00 00 to Services.screen";
          "process 0.0 sends 00 to Services.screen";
          "process 1.0 is refused an answer to reply target 0.2: Closed" ]
      "";
    program "A sequence"
      [ class_ "main" "main"; class_ "sensor" "sensor"; class_ "screen" "screen" ]
      ~shows:
        [ "process 0.0 receives nothing by its deadline";
          "process 0.0 sends 15 00 00 00 to Services.screen"; "process 0.0 returns" ]
      "";
    program "A timer or another process"
      [ class_ "clock" "clock" ~registrations:1; class_ "button" "button";
        class_ "screen" "screen" ]
      ~shows:
        [ "from timer"; "process 1.0 sends"; "process 0.0 sends"; "process 0.0 returns" ]
      "";
    program "Modes"
      [ class_ "main" "main"; class_ "heater" "heater"; class_ "events" "events" ~mailbox:false ]
      ~settled:[ 0 ]
      ~shows:
        [ "process 0.0 sends 01 to Services.heater";
          "process 0.0 sends 00 to Services.heater" ]
      "";
    program "A shared device"
      [ class_ "chip" "chip"; class_ "room" "room"; class_ "oven" "oven";
        class_ "screen" "screen" ]
      ~shows:
        [ "process 1.0 sends 01 15 00 00 00 to Services.screen";
          "process 2.0 sends 01 16 00 00 00 to Services.screen" ]
      "";
  ]

type note_line = Heading of string | Code_begins | Fence | Text

let note_line line =
  if String.starts_with ~prefix:"## " line then
    Heading (String.sub line 3 (String.length line - 3))
  else if line = "```sml" then Code_begins
  else if String.starts_with ~prefix:"```" line then Fence
  else Text

(* The code under each heading that has any, its blocks joined in order. *)
let code_by_heading note =
  let rec outside heading code = function
    | [] -> finished heading code []
    | line :: rest -> (
        match note_line line with
        | Heading next -> finished heading code (outside next [] rest)
        | Code_begins -> inside heading code rest
        | Fence -> failwith ("a block of another kind under " ^ heading)
        | Text -> outside heading code rest)
  and inside heading code = function
    | [] -> failwith ("a block without an end under " ^ heading)
    | line :: rest -> (
        match note_line line with
        | Fence -> outside heading code rest
        | Heading _ | Code_begins | Text -> inside heading (line :: code) rest)
  and finished heading code others =
    if code = [] then others else (heading, String.concat "\n" (List.rev code)) :: others
  in
  outside "no heading" [] (String.split_on_char '\n' note)

let of_note note =
  let codes = code_by_heading note in
  let headings = List.map fst codes and names = List.map (fun program -> program.name) noted in
  if headings <> names then
    failwith ("the note has programs under: " ^ String.concat ", " headings);
  List.map2 (fun program (_, text) -> { program with text }) noted codes
