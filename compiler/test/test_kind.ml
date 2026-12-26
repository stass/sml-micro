(* Tests of Kind and Kinds, the readers of the declarations of kinds of
   device.

   One declaration, [bus], is changed in one place at a time: what a program
   cannot tell leaves the identification and every number as they were, what
   it can tell changes the identification, and a fault is refused with exactly
   its reason and its line.  The identification of each kind of the release is
   pinned to the digest that another implementation of BLAKE2b computed. *)

let bus =
  "structure = \"Bus\"\n\
   [kind.device]\n\
   ends = [\"cancel\", \"abort\"]\n\
   default_end = \"cancel\"\n\
   identity = [\"address\"]\n\
   [kind.device.parameters]\n\
   address = { type = \"u8\", least = 8, greatest = 0x77 }\n\
   pull = { words = [\"up\", \"none\"], default = \"up\" }\n\
   [kind.device.operations.probe]\n\
   form = \"call\"\n\
   arguments = [\"u8\", \"u64\"]\n\
   results = [\"i16\"]\n\
   price = 3\n\
   errors = { Unavailable = [], Busy = [\"u8\"] }\n\
   [kind.device.operations.exchange]\n\
   form = \"fill\"\n\
   arguments = [\"u8\"]\n\
   price = 5\n\
   errors = { Unavailable = [], Busy = [] }\n"

(* [swapped from into] is [bus] with its one [from] replaced. *)
let split_at mark = Str.split_delim (Str.regexp_string mark)

let swapped from into =
  match split_at from bus with
  | [ before; after ] -> before ^ into ^ after
  | pieces -> Alcotest.failf "%s is there %d times" from (List.length pieces - 1)

let read text =
  match Kind.read ~path:"k.toml" text with
  | Ok structure -> structure
  | Error reason -> Alcotest.failf "%s\nrefused: %s" text reason

let only_kind text =
  match (read text).kinds with
  | [ kind ] -> kind
  | kinds -> Alcotest.failf "%d kinds" (List.length kinds)

(* The two operations of [bus] and their cases, declared the other way. *)
let bus_reversed =
  "structure = \"Bus\"\n\
   [kind.device.operations]\n\
   exchange = { price = 5, errors = { Busy = [], Unavailable = [] }, arguments = [\"u8\"], form = \
   \"fill\" }\n\
   probe = { price = 3, errors = { Busy = [\"u8\"], Unavailable = [] }, arguments = [\"u8\", \
   \"u64\"], results = [\"i16\"], form = \"call\" }\n\
   [kind.device]\n\
   identity = [\"address\"]\n\
   ends = [\"abort\", \"cancel\"]\n\
   default_end = \"cancel\"\n\
   parameters.pull = { default = \"up\", words = [\"none\", \"up\"] }\n\
   parameters.address = { greatest = 119, least = 8, type = \"u8\" }\n"

(* [bus] whose address is a string of 1 to 16 bytes, or of what [range] says. *)
let named_bus ?(range = "least = 1, greatest = 16") () =
  swapped "\"u8\", least = 8, greatest = 0x77" ("\"bytes\", " ^ range)

let canonical_form () =
  let expected : Kind.structure =
    { structure = "Bus";
      basis = false;
      kinds =
        [ { name = "Bus.device";
            identification = (only_kind bus).identification;
            operations =
              [ { operation = "exchange"; form = Fill; arguments = [ Integer U8 ]; results = [];
                  errors = [ { case = "Busy"; carries = [] }; { case = "Unavailable"; carries = [] } ];
                  price = 5 };
                { operation = "probe"; form = Call; arguments = [ Integer U8; Integer U64 ];
                  results = [ Integer I16 ];
                  errors =
                    [ { case = "Busy"; carries = [ Integer U8 ] }; { case = "Unavailable"; carries = [] } ];
                  price = 3 } ];
            ends = [ "abort"; "cancel" ];
            default_end = "cancel";
            parameters =
              [ { parameter = "address"; values = Integers { integer = U8; least = 8; greatest = 119 };
                  default = None };
                { parameter = "pull"; values = Words [ "none"; "up" ]; default = Some 1 } ];
            identity = [ "address" ];
            setting = false } ] }
  in
  Alcotest.(check bool) "as declared" true (read bus = expected);
  Alcotest.(check bool) "in the other order" true (read bus_reversed = expected);
  Alcotest.(check (list (pair int int))) "words" [ (1, 1); (3, 2) ]
    (List.map
       (fun operation -> (Kind.argument_words operation, Kind.answer_words operation))
       (only_kind bus).operations);
  let string = List.hd (only_kind (named_bus ())).parameters in
  Alcotest.(check bool) "a string of bytes" true
    (string = { parameter = "address"; values = Bytes { least = 1; greatest = 16 }; default = None });
  let kind = only_kind (swapped "[kind.device]\n" "[kind.device]\nsetting = true\n") in
  Alcotest.(check bool) "a setting" true (kind = { (only_kind bus) with setting = true });
  Alcotest.(check bool) "the Basis's own" true
    (read ("basis = true\n" ^ bus) = { (read bus) with basis = true })

let untold =
  [ ("a comment", swapped "[kind.device]\n" "# a bus\n[kind.device] # of parts\n");
    ("the order", bus_reversed);
    ("a parameter's range", swapped "least = 8, greatest = 0x77" "greatest = 0x7F");
    ("a parameter's default", swapped "default = \"up\"" "default = \"none\"");
    ("a default less", swapped ", default = \"up\"" "");
    ("a default more", swapped "0x77" "0x77, default = 9");
    ("the default end policy", swapped "default_end = \"cancel\"" "default_end = \"abort\"");
    ("the identity", swapped "[\"address\"]" "[\"address\", \"pull\"]");
    ("that a need may be a setting", swapped "[kind.device]\n" "[kind.device]\nsetting = true\n");
    ("that a need may be no setting", swapped "[kind.device]\n" "[kind.device]\nsetting = false\n");
    ("that the structure is the Basis's own", "basis = true\n" ^ bus) ]

let told =
  [ ("the structure's name", swapped "\"Bus\"" "\"Bus2\"");
    ("the kind's name", String.concat "[kind.part" (split_at "[kind.device" bus));
    ("an operation's name", swapped "operations.probe" "operations.scan");
    ("a form", swapped "form = \"fill\"" "form = \"take\"");
    ("what a take's close takes", swapped "form = \"fill\"" "form = \"take_prefix\"");
    ("an argument's type", swapped "[\"u8\", \"u64\"]" "[\"i8\", \"u64\"]");
    ("the order of arguments", swapped "[\"u8\", \"u64\"]" "[\"u64\", \"u8\"]");
    ("an argument less", swapped "\"u8\", \"u64\"" "\"u64\"");
    ("a result's type", swapped "\"i16\"" "\"bool\"");
    ("an error case's name", swapped "Busy = []" "Stuck = []");
    ("what an error case carries", swapped "Busy = [\"u8\"]" "Busy = [\"u16\"]");
    ("an error case less", swapped "Unavailable = [], Busy = [] " "Unavailable = [] ");
    ("a price", swapped "price = 3" "price = 4");
    ("a parameter's name", swapped "pull = {" "on = {");
    ("a parameter's type", swapped "type = \"u8\"" "type = \"i8\"");
    ("a parameter that is a string of bytes", named_bus ());
    ("a parameter's word", swapped "\"none\"]" "\"down\"]");
    ("a word more", swapped "\"none\"]" "\"none\", \"down\"]");
    ("a parameter less", swapped "pull = { words = [\"up\", \"none\"], default = \"up\" }\n" "");
    ("an end policy's name", swapped "\"abort\"]" "\"drop\"]");
    ("an end policy less", swapped ", \"abort\"" "") ]

let numbers (kind : Kind.t) =
  List.map
    (fun ({ operation; errors; _ } : Kind.operation) ->
      (operation, List.map (fun ({ case; _ } : Kind.error_case) -> case) errors))
    kind.operations

let what_identifies () =
  let kind = only_kind bus in
  List.iter
    (fun (what, text) ->
      let other = only_kind text in
      Alcotest.(check string) what kind.identification other.identification;
      Alcotest.(check (list (pair string (list string)))) what (numbers kind) (numbers other))
    untold;
  let identifications =
    kind.identification :: List.map (fun (_, text) -> (only_kind text).identification) told
  in
  List.iter2
    (fun (what, _) identification ->
      Alcotest.(check bool) what false (String.equal kind.identification identification))
    told (List.tl identifications);
  Alcotest.(check int) "all apart" (List.length identifications)
    (List.length (List.sort_uniq compare identifications));
  Alcotest.(check string) "a string's length" (only_kind (named_bus ())).identification
    (only_kind (named_bus ~range:"least = 0, greatest = 255" ())).identification

let hex bytes =
  let digits c = Printf.sprintf "%02x" (Char.code c) in
  String.concat "" (List.map digits (List.of_seq (String.to_seq bytes)))

let release () =
  let stated (kind : Kind.t) = (kind.name, hex kind.identification) in
  Alcotest.(check (list (pair string string)))
    "the kinds, each with its identification"
    [ ("Analog.input", "22766d49608026a1"); ("ColorLed.strip", "bdc7ae4932278fd1"); ("Pin.input", "94e37cae533467db");
      ("Pin.output", "0eff753db215f522");
      ("Pwm.output", "4c63ee040962afcc"); ("Stream.reader", "a2279cf9b349aebc");
      ("Stream.writer", "ed6ea5322d2779d7") ]
    (List.concat_map
       (fun (declared : Kind.structure) -> List.map stated declared.kinds)
       (Kinds.release ()))

(* [count] operations, as short as a text can declare them. *)
let many_operations count =
  "structure = \"Bus\"\nkind.a={ends=[\"x\"],default_end=\"x\"}\n[kind.a.operations]\n"
  ^ String.concat "" (List.init count (Printf.sprintf "a%d={form=\"call\",price=1}\n"))

let two_kinds other =
  bus ^ "[kind.probe]\nends = [\"off\"]\ndefault_end = \"off\"\n[kind.probe.operations]\n" ^ other
  ^ " = { form = \"call\", price = 1 }\n"

let refusals =
  [ ("", "k.toml: has no key structure, which has no default");
    ("structure = \"Bus\"\n", "k.toml: the declaration has no [kind.NAME] table");
    ("structure = \"Bus\"\nkind = 1\n", "k.toml:2:1: kind is not a table");
    ("structure = \"Bus\"\n[kind]\n", "k.toml:2:1: [kind] has no kind");
    ("structure = \"Bus\"\n[kind]\na = 1\n", "k.toml:3:1: [kind] a is not a table");
    ("[kind", "k.toml:1:6: not TOML: ");
    (bus ^ "[driver]\n", "k.toml:20:1: driver: a kind's declaration has no such key");
    (swapped "structure = \"Bus\"" "structure = 1", "k.toml:1:1: structure is not a string");
    (swapped "\nends" "\nend", "k.toml:3:1: [kind.device] end: a kind's declaration has no such key");
    (swapped "form = \"call\"" "number = 0\nform = \"call\"",
     "k.toml:10:1: [kind.device.operations.probe] number: a kind's declaration has no such key");
    (swapped "[\"cancel\", \"abort\"]" "[]",
     "k.toml:3:1: [kind.device] ends is empty, and every device has an end policy");
    (swapped "default_end = \"cancel\"\n" "",
     "k.toml:2:1: [kind.device] has no key default_end, which has no default");
    (swapped "default_end = \"cancel\"" "default_end = \"Cancel\"",
     "k.toml:4:1: [kind.device] default_end: Cancel is none of the end policies");
    (swapped "[\"cancel\", \"abort\"]" "[1]", "k.toml:3:1: [kind.device] ends is not an array of strings");
    (swapped "\"abort\"]" "\"abort\", \"Abort\"]",
     "k.toml:3:1: [kind.device] ends names abort and Abort, which are one but for the case of letters");
    (swapped "\"abort\"]" "\"abort\", \"abort\"]",
     "k.toml:3:1: [kind.device] ends names abort and abort, which are one but for the case of letters");
    (swapped "\"abort\"" "\"a b\"",
     "k.toml:3:1: [kind.device] ends: a b is no name: at most 32 letters, digits and _ from a letter on");
    (swapped "pull" "at",
     "k.toml:8:1: [kind.device.parameters] at: a project file has the key for every device, so no parameter \
      has the name");
    (swapped "pull" "end",
     "k.toml:8:1: [kind.device.parameters] end: a project file has the key for every device, so no parameter \
      has the name");
    (swapped "pull = {" "Address = {",
     "k.toml:8:1: [kind.device.parameters] Address: address and Address differ only in the case of their \
      letters");
    (swapped "type = \"u8\"" "type = \"void *\"",
     "k.toml:7:13: [kind.device.parameters.address] type: void * is none of the types bool, i8, i16, i32, \
      i64, u8, u16, u32, u64, bytes");
    (swapped "[\"u8\", \"u64\"]" "[\"bytes\"]",
     "k.toml:11:1: [kind.device.operations.probe] arguments: bytes is none of the types bool, i8, i16, i32, \
      i64, u8, u16, u32, u64");
    (named_bus ~range:"least = 1" (),
     "k.toml:7:1: [kind.device.parameters.address] has no key greatest, which has no default");
    (named_bus ~range:"greatest = 1" (),
     "k.toml:7:1: [kind.device.parameters.address] has no key least, which has no default");
    (named_bus ~range:"least = -1, greatest = 1" (),
     "k.toml:7:29: [kind.device.parameters.address] least is not from 0 to 255");
    (named_bus ~range:"least = 1, greatest = 256" (),
     "k.toml:7:40: [kind.device.parameters.address] greatest is not from 1 to 255");
    (named_bus ~range:"least = 2, greatest = 1" (),
     "k.toml:7:40: [kind.device.parameters.address] greatest is not from 2 to 255");
    (named_bus ~range:"least = 0, greatest = 1, default = \"\"" (),
     "k.toml:7:54: [kind.device.parameters.address] default: a string of bytes cannot be stated here");
    (swapped "[kind.device]\n" "[kind.device]\nsetting = 1\n",
     "k.toml:3:1: [kind.device] setting is not true or false");
    ("basis = \"yes\"\n" ^ bus, "k.toml:1:1: basis is not true or false");
    (swapped "type = \"u8\"" "type = \"u64\"",
     "k.toml:7:13: [kind.device.parameters.address] type: a parameter's value has 32 bits at most");
    (swapped "type = \"u8\", " "",
     "k.toml:7:1: [kind.device.parameters.address] has no key type, which has no default");
    (swapped "least" "lowest",
     "k.toml:7:26: [kind.device.parameters.address] lowest: a kind's declaration has no such key");
    (swapped "least = 8" "least = -1", "k.toml:7:26: [kind.device.parameters.address] least is not from 0 to 255");
    (swapped "0x77" "0x100", "k.toml:7:37: [kind.device.parameters.address] greatest is not from 8 to 255");
    (swapped "0x77" "7", "k.toml:7:37: [kind.device.parameters.address] greatest is not from 8 to 255");
    (swapped "\"u8\", least = 8" "\"i8\", least = 0x7FFFFFFFFFFFFF80", "k.toml:7:1: not TOML: ");
    (swapped "0x77" "0x77, default = 120",
     "k.toml:7:54: [kind.device.parameters.address] default is not from 8 to 119");
    (swapped "\"u8\", least = 8, greatest = 0x77" "\"bool\", greatest = 1",
     "k.toml:7:28: [kind.device.parameters.address] greatest: a bool has none");
    (swapped "\"u8\", least = 8, greatest = 0x77" "\"bool\", default = 1",
     "k.toml:7:28: [kind.device.parameters.address] default is not true or false");
    (swapped "words =" "least = 0, words =",
     "k.toml:8:10: [kind.device.parameters.pull] least: a closed list of words has none");
    (swapped "[\"up\", \"none\"]" "[]", "k.toml:8:10: [kind.device.parameters.pull] words is empty");
    (swapped "\"none\"]" "\"Up\"]",
     "k.toml:8:10: [kind.device.parameters.pull] words names up and Up, which are one but for the case of \
      letters");
    (swapped "default = \"up\"" "default = \"down\"",
     "k.toml:8:34: [kind.device.parameters.pull] default: down is none of the words none, up");
    (swapped "default = \"up\"" "default = 1",
     "k.toml:8:34: [kind.device.parameters.pull] default is not a string");
    (swapped "identity = [\"address\"]" "identity = [\"adress\"]",
     "k.toml:5:1: [kind.device] identity: adress is no parameter of the kind");
    (swapped "\"call\"" "\"stream\"",
     "k.toml:10:1: [kind.device.operations.probe] form is not \"call\", \"take\", \"take_prefix\" or \"fill\"");
    (swapped "form = \"call\"\n" "",
     "k.toml:9:1: [kind.device.operations.probe] has no key form, which has no default");
    (swapped "price = 3\n" "",
     "k.toml:9:1: [kind.device.operations.probe] has no key price, which has no default");
    (swapped "price = 3" "price = -1", "k.toml:13:1: [kind.device.operations.probe] price is not from 0 to 13");
    (swapped "price = 3" "price = 14", "k.toml:13:1: [kind.device.operations.probe] price is not from 0 to 13");
    (swapped "price = 3" "price = 3.0", "k.toml:13:1: [kind.device.operations.probe] price is not an integer");
    (swapped "[\"u8\", \"u64\"]" "[\"u64\", \"u64\"]",
     "k.toml:11:1: [kind.device.operations.probe] arguments take 4 words, and a call has registers for 3");
    (swapped "\"i16\"" "\"i64\"",
     "k.toml:9:1: [kind.device.operations.probe] answers in 3 words, one of them a status where it can fail, \
      and a call has registers for 2");
    (swapped "Busy = [\"u8\"]" "Busy = [\"u8\", \"u8\"]",
     "k.toml:9:1: [kind.device.operations.probe] answers in 3 words, one of them a status where it can fail, \
      and a call has registers for 2");
    (swapped "price = 5\n\
   errors = { Unavailable = [], Busy = [] }\n" "price = 5\n",
     "k.toml:15:1: [kind.device.operations.exchange] declares no case of an error, and a driver needs one \
      to decline a take or a fill with");
    (swapped "price = 5\n\
   errors = { Unavailable = [], Busy = [] }\n" "price = 5\nerrors = { Busy = [], Callback = [] }\n",
     "k.toml:19:1: [kind.device.operations.exchange] errors: Callback is the case of every fill for the \
      error of its callback, and none declares it");
    (swapped "form = \"call\"" "form = \"take\"",
     "k.toml:12:1: [kind.device.operations.probe] results: a take and a fill have none, their callback's value \
      being what comes back");
    (swapped "Busy = []" "UNAVAILABLE = []",
     "k.toml:19:30: [kind.device.operations.exchange.errors] UNAVAILABLE: Unavailable and UNAVAILABLE differ \
      only in the case of their letters");
    (swapped "Busy = []" "Err = []",
     "k.toml:19:30: [kind.device.operations.exchange.errors] Err: Err is no name that a program can declare: it \
      is a reserved word, an operator or a built-in constructor");
    (swapped "Busy = []" "Busy = 1",
     "k.toml:19:30: [kind.device.operations.exchange.errors] Busy is not an array of strings");
    (swapped "operations.probe" "operations.val",
     "k.toml:9:1: [kind.device.operations] val: val is no name that a program can declare: it is a reserved \
      word, an operator or a built-in constructor");
    (two_kinds "Probe",
     "k.toml:24:1: [kind.probe.operations] Probe: Bus.device has the operation probe, and the kinds of one \
      structure have no two of one name, whatever the case of its letters");
    (two_kinds "exchange",
     "k.toml:24:1: [kind.probe.operations] exchange: Bus.device has the operation exchange, and the kinds of \
      one structure have no two of one name, whatever the case of its letters");
    (many_operations 257, "k.toml:3:1: [kind.a.operations] has more than 256 names");
    ("structure = \"Bus\"\n[kind.a]\ndefault_end = \"a0\"\nends = [" ^ String.concat "," (List.init 257 (Printf.sprintf "\"a%d\""))
     ^ "]\n[kind.a.operations]\nset = { form = \"call\", price = 1 }\n",
     "k.toml:4:1: [kind.a] ends has more than 256 names") ]

let refused () =
  List.iter
    (fun (text, reason) ->
      match Kind.read ~path:"k.toml" text with
      | Ok _ -> Alcotest.failf "%s\nread" text
      | Error refusal when String.ends_with ~suffix:": " reason ->
        Alcotest.(check bool) reason true (String.starts_with ~prefix:reason refusal)
      | Error refusal -> Alcotest.(check string) text reason refusal)
    refusals;
  Alcotest.(check int) "256 operations" 256
    (List.length (only_kind (many_operations 256)).operations);
  Alcotest.(check int) "a kind beside it" 2 (List.length (read (two_kinds "open_probe")).kinds)

(* A name is told by its grammar wherever the text has one: what the C, a
   file's name or a terminal could take for more than a name is refused. *)
let hostile_names () =
  let hostile =
    [ "a; system(1)"; "a\\\"b"; "../a"; "a'"; "1a"; "_a"; ""; "a\\u001b[2J"; "a\\u0000"; "\xc3\xa9";
      "\\u202e"; String.make 33 'a' ]
  in
  let places =
    [ ("structure = \"Bus\"", fun name -> "structure = \"" ^ name ^ "\"");
      ("[kind.device]", fun name -> "[kind.\"" ^ name ^ "\"]");
      ("[kind.device.operations.probe]", fun name -> "[kind.device.operations.\"" ^ name ^ "\"]");
      ("Busy = []", fun name -> "\"" ^ name ^ "\" = []");
      ("pull", fun name -> "\"" ^ name ^ "\"");
      ("\"none\"", fun name -> "\"" ^ name ^ "\"");
      ("default = \"up\"", fun name -> "default = \"" ^ name ^ "\"");
      ("\"abort\"", fun name -> "\"" ^ name ^ "\"");
      ("identity = [\"address\"]", fun name -> "identity = [\"" ^ name ^ "\"]");
      ("type = \"u8\"", fun name -> "type = \"" ^ name ^ "\"") ]
  in
  List.iter
    (fun (from, into) ->
      List.iter
        (fun name ->
          match Kind.read ~path:"k.toml" (swapped from (into name)) with
          | Ok _ -> Alcotest.failf "%S read in place of %s" name from
          | Error reason ->
            Alcotest.(check bool) reason true (String.for_all (fun c -> c >= ' ' && c <= '~') reason))
        hostile)
    places;
  Alcotest.(check int) "the longest name" 1
    (List.length (read (swapped "\"abort\"" ("\"" ^ String.make 32 'a' ^ "\""))).kinds)

let of_a_build () =
  let names files =
    Result.map
      (List.map (fun ({ structure; _ } : Kind.structure) -> structure))
      (Kinds.with_product files)
  in
  let check what expected files =
    Alcotest.(check (result (list string) string)) what expected (names files)
  in
  let door = swapped "\"Bus\"" "\"Door\"" in
  check "with a product's" (Ok [ "Analog"; "Bus"; "ColorLed"; "Door"; "Pin"; "Pwm"; "Stream" ]) [ ("d.toml", door); ("b.toml", bus) ];
  check "in the other order" (Ok [ "Analog"; "Bus"; "ColorLed"; "Door"; "Pin"; "Pwm"; "Stream" ])
    [ ("b.toml", bus); ("d.toml", door) ];
  check "one of the release" (Error "p.toml: structure Pin: this smlmc's release has a structure Pin")
    [ ("p.toml", swapped "\"Bus\"" "\"Pin\"") ];
  check "one of the Basis" (Error "l.toml: structure List: the Basis has a structure List")
    [ ("l.toml", swapped "\"Bus\"" "\"List\"") ];
  check "that of an app's services"
    (Error "s.toml: structure Services: every app has a structure Services")
    [ ("s.toml", swapped "\"Bus\"" "\"Services\"") ];
  check "one but for the case of letters"
    (Error "p.toml: structure PIN: this smlmc's release has a structure Pin")
    [ ("p.toml", swapped "\"Bus\"" "\"PIN\"") ];
  check "twice" (Error "c.toml: structure Bus: another of the files has a structure Bus")
    [ ("b.toml", bus); ("c.toml", bus_reversed) ];
  check "one that would be the Basis's own"
    (Error "b.toml: structure Bus: the Basis stands behind none but the kinds of the release: remove the key basis")
    [ ("b.toml", "basis = true\n" ^ bus) ];
  check "a refused file" (Error "a\\010b:1:1: structure is not a string")
    [ ("b.toml", bus); ("a\nb", swapped "\"Bus\"" "1") ]

(* Every structure that the Basis leaves a program is taken, wherever its files
   declare it. *)
let basis_structures_taken () =
  match Infer.program ~basis:(Basis.declarations ()) [] with
  | Error error -> Alcotest.fail (Type_error.describe error)
  | Ok closed ->
    let names =
      List.filter_map
        (fun (binding : Env.binding) ->
          match binding with
          | Structure_name { name; structure = _ } -> Some name
          | Value_name _ | Type_name _ | Opened _ -> None)
        (Env.bindings closed.basis_environment)
    in
    Alcotest.(check bool) "Process is one" true (List.mem "Process" names);
    List.iter
      (fun ({ structure; basis; _ } : Kind.structure) ->
        Alcotest.(check bool) (structure ^ " is the Basis's own") basis (List.mem structure names))
      (Kinds.release ());
    List.iter
      (fun name ->
        Alcotest.(check bool) name true
          (Result.is_error
             (Kinds.with_product
                [ ("k.toml", swapped "\"Bus\"" (Printf.sprintf "%S" name)) ])))
      names

let one_identification () =
  let bus = read bus in
  Alcotest.(check bool) "apart" true
    (Kinds.same_identification (bus :: Kinds.release ()) = None);
  let forged = { bus with kinds = List.map (fun kind -> { kind with Kind.name = "Door.lock" }) bus.kinds } in
  match Kinds.same_identification ((forged :: Kinds.release ()) @ [ bus ]) with
  | Some (a, b) ->
    Alcotest.(check (list string)) "both" [ "Bus.device"; "Door.lock" ] (List.sort compare [ a.name; b.name ])
  | None -> Alcotest.fail "not found"

let () =
  Alcotest.run "kind"
    [ ( "declarations",
        [ Alcotest.test_case "the canonical form" `Quick canonical_form;
          Alcotest.test_case "what identifies a kind" `Quick what_identifies;
          Alcotest.test_case "the release's kinds" `Quick release;
          Alcotest.test_case "refusals" `Quick refused;
          Alcotest.test_case "hostile names" `Quick hostile_names;
          Alcotest.test_case "the kinds of a build" `Quick of_a_build;
          Alcotest.test_case "the structures of the Basis" `Quick basis_structures_taken;
          Alcotest.test_case "two kinds of one identification" `Quick one_identification ] ) ]
