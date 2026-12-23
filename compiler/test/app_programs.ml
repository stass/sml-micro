type t = {
  name : string;
  limit : int;
  classes : Manifest.process_class list;
  text : string;
  settled : int list;
  shows : string list;
}

let class_ ?(start = 1) ?(ring = 128) ?(heap = 4096) ?(mailbox = true) name entry :
    Manifest.process_class =
  {
    name;
    entry = { qualifiers = []; name = entry };
    start;
    slots = start;
    memory = Normal;
    stack_bytes = 2048;
    heap_space_bytes = heap;
    scratch_bytes = 1024;
    mailbox_bytes = (if mailbox then Some ring else None);
    registrations = 0;
    restart = None;
  }

let program ?(limit = 64) ?(settled = []) ?(shows = []) name classes text =
  { name; limit; classes; text; settled; shows }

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
