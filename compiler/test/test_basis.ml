(* Tests of the Basis (basis/): the exact type of every binder its top
   level declares, each the type SML's signature gives the function, and
   the value the reference evaluator computes for every function on small
   arguments, each worked out by hand from SML's meaning, faults
   included: where SML raises, the Basis faults as SMLMicro maps it. *)

let parse_file path text =
  match Parse.program ~path text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let parse_exn text = parse_file "test.sml" text

let describe_one ty =
  match Types.describe [ ty ] with
  | [ described ] -> described
  | _ -> Alcotest.fail "describe answered the wrong count"

(* Each binder a declaration adds, as "name : type", the hidden part of a
   [local] included. *)
let rec typed_binders (dec : Typed_tree.dec) =
  let shown var ty = Value_var.name var ^ " : " ^ describe_one ty in
  match dec.desc with
  | Val bindings ->
      List.filter_map
        (fun ({ pattern; _ } : Typed_tree.val_binding) ->
          match pattern.desc with
          | Pat_bind var -> Some (shown var pattern.ty)
          | Pat_wildcard | Pat_literal _ | Pat_con _ | Pat_tuple _
          | Pat_record _ | Pat_list _ | Pat_as _ | Pat_bits _ ->
              None)
        bindings
  | Fun { functions; _ } ->
      List.map
        (fun (f : Typed_tree.function_binding) -> shown f.var f.function_ty)
        functions
  | Local { hidden; visible } ->
      List.concat_map typed_binders (hidden @ visible)
  | Datatype _ -> []

(* The conversions of SMLMicro's naming rule: [toInt] and [fromInt], then
   [toI8] to [toU64] into option, each but the structure's own type. *)
let conversions ty =
  let names =
    [ ("I8", "i8"); ("I16", "i16"); ("I32", "int"); ("I64", "i64");
      ("U8", "u8"); ("U16", "u16"); ("U32", "u32"); ("U64", "u64") ]
  in
  [ "toInt : " ^ ty ^ " -> int"; "fromInt : int -> " ^ ty ]
  @ List.filter_map
      (fun (name, other) ->
        if String.equal other ty then None
        else Some ("to" ^ name ^ " : " ^ ty ^ " -> " ^ other ^ " option"))
      names

(* A signed structure, [bits] the unsigned type of its width, which its
   [toBits] and [fromBits] convert to and from. *)
let signed name ty ~bits =
  [ "precision : int option";
    "minInt : " ^ ty ^ " option";
    "maxInt : " ^ ty ^ " option";
    "compare : " ^ ty ^ " * " ^ ty ^ " -> order";
    "min : " ^ ty ^ " * " ^ ty ^ " -> " ^ ty;
    "max : " ^ ty ^ " * " ^ ty ^ " -> " ^ ty;
    "sign : " ^ ty ^ " -> int";
    "sameSign : " ^ ty ^ " * " ^ ty ^ " -> bool" ]
  @ conversions ty
  @ [ "toLarge : " ^ ty ^ " -> i64";
      "fromLarge : i64 -> " ^ ty;
      "truncate : i64 -> " ^ ty;
      "toBits : " ^ ty ^ " -> " ^ bits;
      "fromBits : " ^ bits ^ " -> " ^ ty ]
  @ [ "quot : " ^ ty ^ " * " ^ ty ^ " -> " ^ ty;
      "rem : " ^ ty ^ " * " ^ ty ^ " -> " ^ ty;
      "abs : " ^ ty ^ " -> " ^ ty;
      "~ : " ^ ty ^ " -> " ^ ty;
      "toString : " ^ ty ^ " -> string";
      "fromString : string -> " ^ ty ^ " option" ]
  |> List.map (fun line -> name ^ "." ^ line)

let unsigned name ty =
  [ "wordSize : int";
    "compare : " ^ ty ^ " * " ^ ty ^ " -> order";
    "min : " ^ ty ^ " * " ^ ty ^ " -> " ^ ty;
    "max : " ^ ty ^ " * " ^ ty ^ " -> " ^ ty ]
  @ conversions ty
  @ [ "toLarge : " ^ ty ^ " -> u64"; "truncate : u64 -> " ^ ty ]
  @ List.map
      (fun op -> op ^ " : " ^ ty ^ " * " ^ ty ^ " -> " ^ ty)
      [ "andb"; "orb"; "xorb" ]
  @ [ "notb : " ^ ty ^ " -> " ^ ty ]
  @ List.map
      (fun op -> op ^ " : " ^ ty ^ " * u32 -> " ^ ty)
      [ "shiftLeft"; "shiftRight"; "shiftRightArithmetic" ]
  @ [ "~ : " ^ ty ^ " -> " ^ ty;
      "toString : " ^ ty ^ " -> string";
      "fromString : string -> " ^ ty ^ " option" ]
  |> List.map (fun line -> name ^ "." ^ line)

let integer_text_types =
  [ "text : int * u64 * u64 * u64 -> string";
    "placed : u64 * u32 * u32 -> u64";
    "digits : u32 * u32 * u64 * u32 * u32 -> u64 * u32";
    "eightDigits : u32 * u32 -> u64";
    "characters : u32 -> int";
    "decimal : bool * u32 * int * u64 * u64 -> string";
    "decimal32 : int -> string";
    "decimal64 : i64 -> string";
    "hexadecimal32 : u32 -> string";
    "hexadecimal64 : u64 -> string";
    "byteAt : bytes * int -> u8";
    "afterSpaces : bytes * int -> int";
    "isDigit : u8 -> bool";
    "decimalOf : string -> i64 option";
    "hexadecimalDigit : u8 -> u8";
    "hexadecimalOf : string -> u64 option" ]

let char_types =
  [ "toU8 : char -> u8";
    "fromU8 : u8 -> char";
    "maxOrd : int";
    "minChar : char";
    "maxChar : char";
    "ord : char -> int";
    "chr : int -> char";
    "succ : char -> char";
    "pred : char -> char";
    "compare : char * char -> order" ]
  @ List.map
      (fun name -> name ^ " : char -> bool")
      [ "isAscii"; "isUpper"; "isLower"; "isDigit"; "isAlpha"; "isAlphaNum";
        "isHexDigit"; "isSpace"; "isGraph"; "isPrint"; "isPunct"; "isCntrl" ]
  @ [ "toUpper : char -> char"; "toLower : char -> char";
      "contains : string -> char -> bool"; "notContains : string -> char -> bool" ]
  |> List.map (fun line -> "Char." ^ line)

let bytes_types =
  [ "longer : bytes * int -> int";
    "totalLength : bytes list * int -> int";
    "bytesConcatHeap : bytes list -> bytes";
    "bytesConcatIn : region * bytes list -> bytes";
    "bytesConcatWith : bytes * bytes list -> bytes";
    "bytesFromWords : int * u64 * u64 * u64 -> bytes";
    "bytesCopyHeap : bytes -> bytes";
    "bytesCopyIn : region * bytes -> bytes";
    "checkedLength : int -> int";
    "bytesFromList : u8 list -> bytes";
    "bytesFromChars : char list -> bytes";
    "bytewise : bytes * bytes * int * int -> order";
    "wordwise : bytes * bytes * int * int -> order";
    "Bytes.empty : bytes";
    "Bytes.length : local bytes -> int";
    "Bytes.sub : local bytes * int -> u8";
    "Bytes.slice : local bytes * int * int -> local bytes";
    "Bytes.toBits : local bytes -> local bits";
    "Bytes.copyHeap : local bytes -> bytes";
    "Bytes.copyIn : region * local bytes -> local bytes";
    "Bytes.concatHeap : local bytes list -> bytes";
    "Bytes.concatIn : region * local bytes list -> local bytes";
    "Bytes.fromList : u8 list -> bytes";
    "Bytes.compare : bytes * bytes -> order";
    "Bytes.equal : bytes * bytes -> bool";
    "Bytes.foldli : (int * u8 * 'a -> 'a) -> 'a -> bytes -> 'a";
    "Bytes.foldl : (u8 * 'a -> 'a) -> 'a -> bytes -> 'a";
    "Bytes.foldri : (int * u8 * 'a -> 'a) -> 'a -> bytes -> 'a";
    "Bytes.foldr : (u8 * 'a -> 'a) -> 'a -> bytes -> 'a";
    "Bytes.appi : (int * u8 -> unit) -> bytes -> unit";
    "Bytes.app : (u8 -> unit) -> bytes -> unit";
    "Bytes.findi : (int * u8 -> bool) -> bytes -> (int * u8) option";
    "Bytes.find : (u8 -> bool) -> bytes -> u8 option";
    "Bytes.exists : (u8 -> bool) -> bytes -> bool";
    "Bytes.all : (u8 -> bool) -> bytes -> bool";
    "Bytes.mapi : (int * u8 -> u8) -> bytes -> bytes";
    "Bytes.map : (u8 -> u8) -> bytes -> bytes";
    "Bytes.tabulate : int * (int -> u8) -> bytes";
    "Bytes.collate : (u8 * u8 -> order) -> bytes * bytes -> order" ]

let bits_types =
  [ "Bits.empty : bits";
    "Bits.length : local bits -> int";
    "Bits.sub : local bits * int -> bool";
    "Bits.slice : local bits * int * int -> local bits";
    "bitwise : bits * bits * int * int -> order";
    "wordwise : bits * bits * int * int -> order";
    "Bits.compare : bits * bits -> order";
    "Bits.equal : bits * bits -> bool";
    "Bits.foldl : (bool * 'a -> 'a) -> 'a -> bits -> 'a";
    "Bits.foldr : (bool * 'a -> 'a) -> 'a -> bits -> 'a";
    "Bits.app : (bool -> unit) -> bits -> unit";
    "Bits.exists : (bool -> bool) -> bits -> bool";
    "Bits.all : (bool -> bool) -> bits -> bool" ]

let color_types =
  [ "part : int -> u32";
    "scaled : u32 * u32 -> u32";
    "Color.rgbw : int * int * int * int -> u32";
    "Color.rgb : int * int * int -> u32";
    "Color.wheel : int -> u32";
    "Color.dim : u32 * int -> u32" ]

let string_types =
  [ "String.toBytes : local string -> local bytes";
    "String.append : string * string -> string";
    "String.concat : string list -> string";
    "String.concatWith : string -> string list -> string";
    "String.maxSize : int";
    "String.size : string -> int";
    "String.sub : string * int -> char";
    "String.compare : string * string -> order";
    "continues : bytes * int -> bool";
    "String.substring : string * int * int -> string";
    "ascii : u32 -> bool";
    "characters : bytes * int * int -> bool";
    "continued : bytes * int * int * int * u8 * u8 -> bool";
    "String.fromBytes : bytes -> string option";
    "ascii : string";
    "String.str : char -> string";
    "String.implode : char list -> string";
    "String.explode : string -> char list";
    "results : (char -> 'a) -> string -> 'a list";
    "String.map : (char -> char) -> string -> string";
    "String.translate : (char -> string) -> string -> string";
    "String.extract : string * int * int option -> string";
    "split : bool -> (char -> bool) -> string -> string list";
    "String.tokens : (char -> bool) -> string -> string list";
    "String.fields : (char -> bool) -> string -> string list";
    "standsAt : string * string * int -> bool";
    "String.isPrefix : string -> string -> bool";
    "String.isSuffix : string -> string -> bool";
    "String.isSubstring : string -> string -> bool";
    "String.collate : (char * char -> order) -> string * string -> order";
    "stringEqual : string * string -> bool";
    "stringUnequal : string * string -> bool";
    "stringLess : string * string -> bool";
    "stringAtMost : string * string -> bool";
    "stringGreater : string * string -> bool";
    "stringAtLeast : string * string -> bool";
    "top.size : string -> int";
    "top.substring : string * int * int -> string";
    "top.str : char -> string";
    "top.concat : string list -> string";
    "top.implode : char list -> string";
    "top.explode : string -> char list" ]

(* The members of a float structure at [ty], whose pattern is the
   unsigned [bits]; [between] are its conversions between the formats. *)
let floats name ty bits between =
  let pair = ty ^ " * " ^ ty in
  [ "radix : int";
    "precision : int";
    "fromBits : " ^ bits ^ " -> " ^ ty;
    "toBits : " ^ ty ^ " -> " ^ bits ]
  @ List.map
      (fun constant -> constant ^ " : " ^ ty)
      [ "posInf"; "negInf"; "nan"; "maxFinite"; "minPos"; "minNormalPos" ]
  @ [ "== : " ^ pair ^ " -> bool";
      "!= : " ^ pair ^ " -> bool";
      "isNan : " ^ ty ^ " -> bool";
      "isFinite : " ^ ty ^ " -> bool";
      "signBit : " ^ ty ^ " -> bool";
      "compareReal : " ^ pair ^ " -> real_order";
      "min : " ^ pair ^ " -> " ^ ty;
      "max : " ^ pair ^ " -> " ^ ty;
      "fromInt : int -> " ^ ty;
      "fromLargeInt : i64 -> " ^ ty ]
  @ between
  @ List.map
      (fun rounding -> rounding ^ " : " ^ ty ^ " -> int")
      [ "floor"; "ceil"; "trunc"; "round" ]
  @ [ "abs : " ^ ty ^ " -> " ^ ty;
      "~ : " ^ ty ^ " -> " ^ ty;
      "write : realfmt * int * " ^ ty ^ " -> string";
      "fmt : realfmt -> " ^ ty ^ " -> string";
      "toString : " ^ ty ^ " -> string" ]
  |> List.map (fun line -> name ^ "." ^ line)

(* The functions the texts of both formats share, hidden from programs. *)
let float_text_types =
  [
    "fives : u64 vector";
    "ups : (u64 * u64) vector";
    "downs : (u64 * u64) vector";
    "upErrors : u32 vector";
    "downErrors : u32 vector";
    "low32 : u64 -> u64";
    "right : u64 * int -> u64";
    "left : u64 * int -> u64";
    "product : u64 * u64 -> u64 * u64";
    "shifted : (u64 * u64) * int -> u64";
    "scaled : u64 * (u64 * u64) -> u64 * u64 * u64";
    "doubled : u64 * u64 * u64 -> u64 * u64 * u64";
    "more : (u64 * u64 * u64) * (u64 * u64) -> u64 * u64";
    "less : (u64 * u64 * u64) * (u64 * u64) -> u64 * u64";
    "bitsOfFive : int -> int";
    "correction : u32 vector * int -> u64";
    "upPower : int -> u64 * u64";
    "downPower : int -> u64 * u64";
    "fivesDivide : u64 * int -> bool";
    "shorten : u64 * u64 * u64 * bool * bool * u64 * int -> u64 * int";
    "shortest : u64 * int * bool -> u64 * int";
    "digitsOf : u64 * int * u64 * int -> u64 * int";
    "sizeOf : u64 * int -> int";
    "withoutZeros : u64 * int -> u64 * int";
    "rounded : u64 * int * int * int -> u64 * int";
    "nothing : u64 * int * u64 * u64 * string list";
    "textOf : int * u64 * u64 * u64 -> string";
    "put : (u64 * int * u64 * u64 * string list) * u64 -> u64 * int *\
     \ u64 * u64 * string list";
    "finished : u64 * int * u64 * u64 * string list -> string";
    "number : (u64 * int * u64 * u64 * string list) * u64 * int * int\
     \ -> u64 * int * u64 * u64 * string list";
    "signed : (u64 * int * u64 * u64 * string list) * bool -> u64 *\
     \ int * u64 * u64 * string list";
    "exponent : int -> u64 * int * u64 * u64 * string list";
    "placesOf : int option -> int";
    "countOfForm : realfmt -> int";
    "textIn : realfmt * int * bool * (u64 * int) -> string";
    "special : bool * bool -> string"
  ]

let float_types =
  floats "Real" "real" "u64" [ "toLarge : real -> real" ]
  @ floats "F32" "f32" "u32"
      [ "toLarge : f32 -> real"; "fromReal : real -> f32" ]
  @ [ "F32.Math.sin : f32 -> f32";
      "F32.Math.cos : f32 -> f32";
      "F32.Math.atan2 : f32 * f32 -> f32";
      "F32.Math.exp : f32 -> f32";
      "F32.Math.ln : f32 -> f32";
      "F32.Math.pow : f32 * f32 -> f32" ]
  @ [ "top.real : int -> real";
      "top.floor : real -> int";
      "top.ceil : real -> int";
      "top.trunc : real -> int";
      "top.round : real -> int" ]

(* Math: the members of Real its code uses, its constants and tables,
   each a [real] but the two tables, then its code, then the structure.
   Real's Math is this structure, which gives no binder of its own. *)
let math_types =
  [ "fromBits : u64 -> real";
    "toBits : real -> u64";
    "posInf : real";
    "negInf : real";
    "nan : real";
    "== : real * real -> bool";
    "isNan : real -> bool";
    "signBit : real -> bool";
    "floor : real -> int";
    "trunc : real -> int";
    "real : int -> real" ]
  @ List.map (fun name -> name ^ " : real")
    [ "sinS1"; "sinS2"; "sinS3"; "sinS4"; "sinS5"; "sinS6"; "cosC1";
      "cosC2"; "cosC3"; "cosC4"; "cosC5"; "cosC6"; "invPio2";
      "pio2Part1"; "pio2Tail1"; "pio2Part2"; "pio2Tail2"; "pio2Part3";
      "pio2Tail3"; "roundingShift" ]
  @ [ "twoOverPiDigits : int vector";
      "pio2Parts : real vector" ]
  @ List.map (fun name -> name ^ " : real")
    [ "twoToMinus24"; "atanHead0"; "atanHead1"; "atanHead2";
      "atanHead3"; "atanTail0"; "atanTail1"; "atanTail2"; "atanTail3";
      "atanT0"; "atanT1"; "atanT2"; "atanT3"; "atanT4"; "atanT5";
      "atanT6"; "atanT7"; "atanT8"; "atanT9"; "atanT10"; "piOver4";
      "piOver2"; "pi"; "piTail"; "expOverflow"; "expUnderflow";
      "ln2Head"; "ln2Tail"; "invLn2"; "expP1"; "expP2"; "expP3";
      "expP4"; "expP5"; "twoToMinus1000"; "twoTo54"; "lnLg1"; "lnLg2";
      "lnLg3"; "lnLg4"; "lnLg5"; "lnLg6"; "lnLg7"; "third";
      "log2Of1p5Head"; "log2Of1p5Tail"; "twoTo53"; "powL1"; "powL2";
      "powL3"; "powL4"; "powL5"; "powL6"; "lg2"; "lg2Head"; "lg2Tail";
      "cp"; "cpHead"; "cpTail"; "invLn2Head"; "invLn2Tail";
      "overflowMargin" ]
  @ [ "highWord : real -> int";
      "clearLowWord : real -> real";
      "fromHighWord : int -> real";
      "withExponent : real * int -> real";
      "twoTo : int -> real";
      "scaleByTwo : real * int -> real";
      "kernelSin : real * real * bool -> real";
      "kernelCos : real * real -> real";
      "sinOfReduced : int * real * real -> real";
      "cosOfReduced : int * real * real -> real";
      "reduceMedium : real -> int * real * real";
      "reduceNear : real * int -> int * real * real";
      "reduceShort : real -> int * real * real";
      "reduceLarge : real -> int * real * real";
      "reduce : real -> int * real * real";
      "sin : real -> real";
      "cos : real -> real";
      "atanSeries : real -> real";
      "atan : real -> real";
      "atan2 : real * real -> real";
      "expReduced : int * real * real -> real";
      "exp : real -> real";
      "lnNormal : real * int -> real";
      "ln : real -> real";
      "integerKind : real -> int";
      "log2NearOne : real -> real * real";
      "log2 : real -> real * real";
      "exp2 : real * real * real -> real";
      "powGeneral : real * real * real -> real";
      "pow : real * real -> real";
      "Math.sin : real -> real";
      "Math.cos : real -> real";
      "Math.atan2 : real * real -> real";
      "Math.exp : real -> real";
      "Math.ln : real -> real";
      "Math.pow : real * real -> real" ]

(* The structure of each binder is written beside it here; the typed tree
   names binders only, so the check compares the part after the name's
   last dot. *)
let expected_types =
  [ "General.compose : ('a -> 'b) * ('c -> 'a) -> 'c -> 'b";
    "General.first : 'a * unit -> 'a";
    "General.ignore : 'a -> unit";
    "General.! : local 'a ref -> 'a";
    "General.assign : 'a ref * 'a -> unit";
    "General.unreachable : unit -> 'a";
    "top.ignore : 'a -> unit";
    "top.! : local 'a ref -> 'a";
    "Bool.not : bool -> bool";
    "top.not : bool -> bool";
    "Option.getOpt : 'a option * 'a -> 'a";
    "Option.valOf : 'a option -> 'a";
    "Option.isSome : 'a option -> bool";
    "Option.filter : ('a -> bool) -> 'a -> 'a option";
    "Option.join : 'a option option -> 'a option";
    "Option.app : ('a -> unit) -> 'a option -> unit";
    "Option.map : ('a -> 'b) -> 'a option -> 'b option";
    "Option.mapPartial : ('a -> 'b option) -> 'a option -> 'b option";
    "Option.compose : ('a -> 'b) * ('c -> 'a option) -> 'c -> 'b option";
    "Option.composePartial : ('a -> 'b option) * ('c -> 'a option) -> 'c \
     -> 'b option";
    "Option.bind : ('a -> 'b option) -> 'a option -> 'b option";
    "Option.withDefault : 'a -> 'a option -> 'a";
    "top.getOpt : 'a option * 'a -> 'a";
    "top.valOf : 'a option -> 'a";
    "top.isSome : 'a option -> bool";
    "Result.map : ('a -> 'b) -> ('a, 'c) result -> ('b, 'c) result";
    "Result.mapErr : ('a -> 'b) -> ('c, 'a) result -> ('c, 'b) result";
    "Result.bind : ('a -> ('b, 'c) result) -> ('a, 'c) result -> ('b, 'c) \
     result";
    "Result.withDefault : 'a -> ('a, 'b) result -> 'a";
    "Result.fromOption : 'a -> 'b option -> ('b, 'a) result";
    "Result.isOk : ('a, 'b) result -> bool";
    "Result.toOption : ('a, 'b) result -> 'a option";
    "Result.app : ('a -> unit) -> ('a, 'b) result -> unit";
    "List.null : 'a list -> bool";
    "List.count : int * 'a list -> int";
    "List.length : 'a list -> int";
    "List.revAppend : 'a list * 'a list -> 'a list";
    "List.rev : 'a list -> 'a list";
    "List.append : 'a list * 'a list -> 'a list";
    "List.getItem : 'a list -> ('a * 'a list) option";
    "List.gather : 'a list list * 'a list -> 'a list";
    "List.concat : 'a list list -> 'a list";
    "List.app : ('a -> unit) -> 'a list -> unit";
    "List.map : ('a -> 'b) -> 'a list -> 'b list";
    "List.mapPartial : ('a -> 'b option) -> 'a list -> 'b list";
    "List.find : ('a -> bool) -> 'a list -> 'a option";
    "List.filter : ('a -> bool) -> 'a list -> 'a list";
    "List.partition : ('a -> bool) -> 'a list -> 'a list * 'a list";
    "List.foldl : ('a * 'b -> 'b) -> 'b -> 'a list -> 'b";
    "List.foldr : ('a * 'b -> 'b) -> 'b -> 'a list -> 'b";
    "List.foldlResult : ('a * 'b -> ('b, 'c) result) -> 'b -> 'a list -> \
     ('b, 'c) result";
    "List.exists : ('a -> bool) -> 'a list -> bool";
    "List.all : ('a -> bool) -> 'a list -> bool";
    "List.collate : ('a * 'a -> order) -> 'a list * 'a list -> order";
    "List.nth : 'a list * int -> 'a";
    "List.tryNth : 'a list * int -> 'a option";
    "List.hd : 'a list -> 'a";
    "List.tl : 'a list -> 'a list";
    "List.last : 'a list -> 'a";
    "List.takeOnto : 'a list * int * 'a list -> 'a list";
    "List.take : 'a list * int -> 'a list";
    "List.drop : 'a list * int -> 'a list";
    "List.tabulate : int * (int -> 'a) -> 'a list";
    "List.sort : ('a * 'a -> order) -> 'a list -> 'a list";
    "top.null : 'a list -> bool";
    "top.hd : 'a list -> 'a";
    "top.tl : 'a list -> 'a list";
    "top.length : 'a list -> int";
    "top.rev : 'a list -> 'a list";
    "top.app : ('a -> unit) -> 'a list -> unit";
    "top.map : ('a -> 'b) -> 'a list -> 'b list";
    "top.foldl : ('a * 'b -> 'b) -> 'b -> 'a list -> 'b";
    "top.foldr : ('a * 'b -> 'b) -> 'b -> 'a list -> 'b";
    "ListPair.pairsOnto : bool * 'a list * 'b list * ('a * 'b) list -> ('a * \
     'b) list";
    "ListPair.zip : 'a list * 'b list -> ('a * 'b) list";
    "ListPair.zipEq : 'a list * 'b list -> ('a * 'b) list";
    "ListPair.foldr : ('a * 'b * 'c -> 'c) -> 'c -> 'a list * 'b list -> 'c";
    "ListPair.foldrEq : ('a * 'b * 'c -> 'c) -> 'c -> 'a list * 'b list -> \
     'c";
    "ListPair.app : ('a * 'b -> unit) -> 'a list * 'b list -> unit";
    "ListPair.appEq : ('a * 'b -> unit) -> 'a list * 'b list -> unit";
    "ListPair.map : ('a * 'b -> 'c) -> 'a list * 'b list -> 'c list";
    "ListPair.mapEq : ('a * 'b -> 'c) -> 'a list * 'b list -> 'c list";
    "ListPair.foldl : ('a * 'b * 'c -> 'c) -> 'c -> 'a list * 'b list -> 'c";
    "ListPair.foldlEq : ('a * 'b * 'c -> 'c) -> 'c -> 'a list * 'b list -> \
     'c";
    "ListPair.splitOnto : ('a * 'b) list * 'a list * 'b list -> 'a list * \
     'b list";
    "ListPair.unzip : ('a * 'b) list -> 'a list * 'b list";
    "ListPair.all : ('a * 'b -> bool) -> 'a list * 'b list -> bool";
    "ListPair.exists : ('a * 'b -> bool) -> 'a list * 'b list -> bool";
    "ListPair.allEq : ('a * 'b -> bool) -> 'a list * 'b list -> bool" ]
  @ integer_text_types
  @ signed "Int" "int" ~bits:"u32" @ signed "I8" "i8" ~bits:"u8"
  @ signed "I16" "i16" ~bits:"u16" @ signed "I64" "i64" ~bits:"u64"
  @ unsigned "U8" "u8" @ unsigned "U16" "u16"
  @ unsigned "U32" "u32" @ unsigned "U64" "u64" @ char_types
  @ [ "top.ord : char -> int"; "top.chr : int -> char" ]
  @ bytes_types @ string_types
  @ [ "fillFrom : 'a array * int * 'a list -> unit";
      "vectorFromList : 'a list -> 'a vector";
      "vectorTabulate : int * (int -> 'a) -> 'a vector";
      "vectorFromListIn : region * 'a list -> 'a vector";
      "vectorTabulateIn : region * int * (int -> 'a) -> 'a vector";
      "vectorConcat : 'a vector list -> 'a vector";
      "Vector.fromList : 'a list -> 'a vector";
      "Vector.tabulate : int * (int -> 'a) -> 'a vector";
      "Vector.fromListIn : region * 'a list -> local 'a vector";
      "Vector.tabulateIn : region * int * (int -> 'a) -> local 'a vector";
      "Vector.sub : local 'a vector * int -> 'a";
      "Vector.length : local 'a vector -> int";
      "Vector.update : 'a vector * int * 'a -> 'a vector";
      "Vector.concat : 'a vector list -> 'a vector";
      "Vector.mapi : (int * 'a -> 'b) -> 'a vector -> 'b vector";
      "Vector.map : ('a -> 'b) -> 'a vector -> 'b vector";
      "Vector.appi : (int * 'a -> unit) -> 'a vector -> unit";
      "Vector.app : ('a -> unit) -> 'a vector -> unit";
      "Vector.foldli : (int * 'a * 'b -> 'b) -> 'b -> 'a vector -> 'b";
      "Vector.foldri : (int * 'a * 'b -> 'b) -> 'b -> 'a vector -> 'b";
      "Vector.foldl : ('a * 'b -> 'b) -> 'b -> 'a vector -> 'b";
      "Vector.foldr : ('a * 'b -> 'b) -> 'b -> 'a vector -> 'b";
      "Vector.findi : (int * 'a -> bool) -> 'a vector -> (int * 'a) option";
      "Vector.find : ('a -> bool) -> 'a vector -> 'a option";
      "Vector.exists : ('a -> bool) -> 'a vector -> bool";
      "Vector.all : ('a -> bool) -> 'a vector -> bool";
      "Vector.collate : ('a * 'a -> order) -> 'a vector * 'a vector -> \
       order";
      "top.vector : 'a list -> 'a vector";
      "arrayTabulate : int * (int -> 'a) -> 'a array";
      "arrayFromList : 'a list -> 'a array";
      "Array.array : int * 'a -> 'a array";
      "Array.newIn : region * int * 'a -> local 'a array";
      "Array.tryNewIn : region * int * 'a -> local 'a array option";
      "Array.sub : local 'a array * int -> 'a";
      "Array.update : local 'a array * int * 'a -> unit";
      "Array.length : local 'a array -> int";
      "Array.tabulate : int * (int -> 'a) -> 'a array";
      "Array.fromList : 'a list -> 'a array";
      "Array.vector : 'a array -> 'a vector";
      "Array.copy : {di : int, dst : 'a array, src : 'a array} -> unit";
      "Array.copyVec : {di : int, dst : 'a array, src : 'a vector} -> unit";
      "Array.appi : (int * 'a -> unit) -> 'a array -> unit";
      "Array.app : ('a -> unit) -> 'a array -> unit";
      "Array.modifyi : (int * 'a -> 'a) -> 'a array -> unit";
      "Array.modify : ('a -> 'a) -> 'a array -> unit";
      "Array.foldli : (int * 'a * 'b -> 'b) -> 'b -> 'a array -> 'b";
      "Array.foldri : (int * 'a * 'b -> 'b) -> 'b -> 'a array -> 'b";
      "Array.foldl : ('a * 'b -> 'b) -> 'b -> 'a array -> 'b";
      "Array.foldr : ('a * 'b -> 'b) -> 'b -> 'a array -> 'b";
      "Array.findi : (int * 'a -> bool) -> 'a array -> (int * 'a) option";
      "Array.find : ('a -> bool) -> 'a array -> 'a option";
      "Array.exists : ('a -> bool) -> 'a array -> bool";
      "Array.all : ('a -> bool) -> 'a array -> bool";
      "Array.collate : ('a * 'a -> order) -> 'a array * 'a array -> \
       order" ]
  @ math_types @ float_text_types @ float_types
  @ bits_types @ color_types
  @ [ "Time.duration : u64 -> u64";
      "Time.microseconds : u64 -> u64";
      "Time.ticks : u64 -> u64";
      "Time.deadline : u64 -> u64";
      "Time.reached : u64 -> bool";
      "Process.send : 'a pid * local 'a -> (unit, sendError) result";
      "Process.receive : 'a mailbox -> 'a";
      "Process.receiveIn : region * 'a mailbox -> local 'a";
      "Process.receiveFrom : 'a mailbox -> {message : 'a, origin : origin}";
      "Process.receiveFromIn : region * 'a mailbox -> local {message : 'a, origin : origin}";
      "Process.self : 'a mailbox -> 'a pid";
      "Process.receiveBy : 'a mailbox * Time.instant -> 'a option";
      "Process.receiveFromBy : 'a mailbox * Time.instant -> \
       {message : 'a, origin : origin} option";
      "Process.receiveUntil : 'a mailbox * Time.instant * ('a -> 'b option) -> 'b option";
      "Process.sleep : Time.duration -> unit";
      "Process.sendAfter : 'a mailbox * Time.duration * 'a -> token";
      "Process.sendEvery : 'a mailbox * Time.duration * 'a -> token";
      "Process.watch : 'a device * 'b mailbox * local 'b -> token";
      "Process.cancel : token -> unit";
      "Reply.expect : 'a mailbox -> {replyTo : 'a replyTo, token : Reply.token}";
      "Reply.send : 'a replyTo * local 'a -> (unit, replyError) result";
      "Reply.cancel : Reply.token -> unit";
      "Reply.receiveBy : 'a mailbox * Reply.token * Time.instant -> 'a option";
      "Reply.receiveFromBy : 'a mailbox * Reply.token * Time.instant -> \
       {message : 'a, origin : origin} option";
      "Time.fromMicroseconds : int -> Time.duration";
      "Time.fromMilliseconds : int -> Time.duration";
      "Time.fromSeconds : int -> Time.duration";
      "Time.deadline : Time.duration -> Time.instant";
      "Time.compare : Time.instant * Time.instant -> order";
      "Time.reached : Time.instant -> bool";
      "Service.send : 'a service * local 'a -> (unit, sendError) result";
      "Service.whereis : 'a service -> 'a pid option" ]

let after_dot line =
  let name_end = Option.value (String.index_opt line ' ') ~default:(String.length line) in
  match String.rindex_from_opt line (name_end - 1) '.' with
  | Some dot -> String.sub line (dot + 1) (String.length line - dot - 1)
  | None -> line

let basis_types () =
  match Basis_fixture.infer [] with
  | Error error -> Alcotest.fail (Type_error.describe error)
  | Ok typed ->
      Alcotest.(check (list string))
        "types"
        (List.map after_dot expected_types)
        (List.concat_map typed_binders typed)

(* Each binder of the program as "name = value", then the stop, if any. *)
let run_program ?step_bound program =
  let typed =
    match Basis_fixture.infer program with
    | Ok typed -> typed
    | Error error -> Alcotest.fail (Type_error.describe error)
  in
  (match Match_check.program typed with
  | Ok () -> ()
  | Error errors ->
      Alcotest.fail
        (String.concat "\n" (List.map Match_check.describe errors)));
  let outcome = Eval.program ?step_bound typed in
  let bound =
    List.map
      (fun (binding : Eval.binding) ->
        Value_var.name binding.var ^ " = " ^ Value_text.describe binding.value)
      (Basis_fixture.program_bindings outcome.bindings)
  in
  match outcome.stopped with
  | None -> bound
  | Some stopped -> bound @ [ Eval.describe_stop stopped ]

let run text = run_program (parse_exn text)

let stop_reason line =
  match String.split_on_char (Char.chr 32) line with
  | "fault" :: name :: _ -> "fault " ^ name
  | _ -> line

(* A stop line keeps its reason only: where Basis code faults moves with
   every edit of the Basis, and [positions] checks that once. *)
let run_reasons text =
  List.map
    (fun line ->
      if String.starts_with ~prefix:"fault " line then stop_reason line
      else line)
    (run text)

let case (text, expected) =
  Alcotest.test_case text `Quick (fun () ->
      Alcotest.(check (list string)) text expected (run_reasons text))

let position_case (text, expected) =
  Alcotest.test_case text `Quick (fun () ->
      Alcotest.(check (list string)) text expected (run text))

(* A program of two files, elaborated in order as the Basis's files are:
   each diagnostic names the file of each place it reports. *)
let two_files () =
  let first = parse_file "app/first.sml" "fun f n = n div 0" in
  let faulting = parse_file "app/second.sml" "val a = 1\nval b = f 4" in
  Alcotest.(check (list string))
    "fault"
    [ "f = fn";
      "a = 1";
      "fault DivideByZero at app/first.sml:1:11, in the declaration at \
       app/second.sml:2:1" ]
    (run_program (first @ faulting));
  let refused = parse_file "app/second.sml" "val a = 1\nval b = f true" in
  match Basis_fixture.infer (first @ refused) with
  | Ok _ -> Alcotest.fail "accepted"
  | Error error ->
      Alcotest.(check string)
        "refusal"
        "app/second.sml:2:11: type mismatch in the argument of an \
         application: expected int, found bool"
        (Type_error.describe error)

(* [General.unreachable] at any type, and passed as a value, which
   applies nothing over an empty list; applied, it stops the build with
   [Unreachable]. *)
let general =
  [ ("val a = 1 before ()", [ "a = 1" ]);
    ("val a = ignore 5 val b = General.ignore [true]", [ "a = ()"; "b = ()" ]);
    ( "val a = List.map General.unreachable ([] : unit list) : int list",
      [ "a = []" ] );
    ( "val a = if 1 < 2 then 1 else General.unreachable ()",
      [ "a = 1" ] );
    ( "val a = 1 val b : bool = General.unreachable () val c = 2",
      [ "a = 1"; "fault Unreachable" ] ) ]

let bool =
  [ ( "val a = Bool.not true val b = Bool.not false val c = not true val d = \
       not false",
      [ "a = false"; "b = true"; "c = false"; "d = true" ] ) ]

let option =
  [ ( "val a = Option.getOpt (SOME 1, 2) val b = Option.getOpt (NONE, 2)",
      [ "a = 1"; "b = 2" ] );
    ( "val a = Option.isSome (SOME 1) val b = Option.isSome (NONE : int \
       option)",
      [ "a = true"; "b = false" ] );
    ( "val a = Option.filter (fn x => x > 0) 1 val b = Option.filter (fn x \
       => x > 0) ~1",
      [ "a = SOME 1"; "b = NONE" ] );
    ( "val a = Option.join (SOME (SOME 1)) val b = Option.join (SOME (NONE \
       : int option))",
      [ "a = SOME 1"; "b = NONE" ] );
    ("val a = Option.app (fn x => ()) (SOME 1)", [ "a = ()" ]);
    ( "val a = Option.map (fn x => x + 1) (SOME 1) val b = Option.map (fn \
       x => x + 1) NONE",
      [ "a = SOME 2"; "b = NONE" ] );
    ( "fun pos x = if x > 0 then SOME x else NONE val a = \
       Option.mapPartial pos (SOME ~1) val b = Option.mapPartial pos (SOME \
       2)",
      [ "pos = fn"; "a = NONE"; "b = SOME 2" ] );
    ( "val a = Option.bind (fn x => SOME (x * 2)) (SOME 3)",
      [ "a = SOME 6" ] );
    ( "val a = Option.withDefault 0 NONE val b = Option.withDefault 0 (SOME \
       5)",
      [ "a = 0"; "b = 5" ] );
    ( "val a = getOpt (NONE, 1) val b = isSome (SOME ())",
      [ "a = 1"; "b = true" ] );
    ( "val a = Option.valOf (SOME 1) val b = valOf (SOME \"s\") val c = valOf \
       Int.maxInt val d = valOf I8.maxInt val e = valOf I64.maxInt",
      [ "a = 1"; "b = \"s\""; "c = 2147483647"; "d = 127";
        "e = 9223372036854775807" ] );
    ("val a = valOf (NONE : int option)", [ "fault Bounds" ]);
    ("val a = Option.valOf (NONE : int option)", [ "fault Bounds" ]) ]

let result =
  [ ( "val a = Result.map (fn x => x + 1) (Ok 1 : (int, bool) result) val \
       b = Result.map (fn x => x + 1) (Err true : (int, bool) result)",
      [ "a = Ok 2"; "b = Err true" ] );
    ( "val a = Result.mapErr (fn e => e + 1) (Err 1 : (bool, int) result) \
       val b = Result.mapErr (fn e => e + 1) (Ok true : (bool, int) result)",
      [ "a = Err 2"; "b = Ok true" ] );
    ( "fun pos x = if x > 0 then Ok x else Err x val a = Result.bind pos \
       (Ok ~1) val b = Result.bind pos (Ok 2) val c = Result.bind pos (Err \
       7)",
      [ "pos = fn"; "a = Err ~1"; "b = Ok 2"; "c = Err 7" ] );
    ( "val a = Result.withDefault 0 (Err true) val b = Result.withDefault 0 \
       (Ok 5 : (int, bool) result)",
      [ "a = 0"; "b = 5" ] );
    ( "val a = Result.fromOption 0 (SOME true) val b = Result.fromOption 0 \
       (NONE : bool option)",
      [ "a = Ok true"; "b = Err 0" ] );
    ( "val a = Result.isOk (Ok 1 : (int, bool) result) val b = Result.isOk \
       (Err true : (int, bool) result) val c = Result.toOption (Ok 1 : (int, \
       bool) result) val d = Result.toOption (Err true : (int, bool) result)",
      [ "a = true"; "b = false"; "c = SOME 1"; "d = NONE" ] );
    (* [app] runs its function on an [Ok] value only. *)
    ( "val a = Result.app (fn x => ignore (x div 0)) (Err true : (int, bool) \
       result)",
      [ "a = ()" ] );
    ( "val a = Result.app (fn x => ignore (x div 0)) (Ok 1 : (int, bool) \
       result)",
      [ "fault DivideByZero" ] ) ]

let list =
  [ ( "val a = List.null ([] : int list) val b = List.null [1]",
      [ "a = true"; "b = false" ] );
    ("val a = List.length [1, 2, 3]", [ "a = 3" ]);
    ("val a = List.rev [1, 2, 3]", [ "a = [3, 2, 1]" ]);
    ("val a = List.revAppend ([1, 2], [3])", [ "a = [2, 1, 3]" ]);
    ( "val a = List.append ([1], [2, 3]) val b = [1, 2] @ []",
      [ "a = [1, 2, 3]"; "b = [1, 2]" ] );
    ( "val a = List.getItem [1, 2] val b = List.getItem ([] : int list)",
      [ "a = SOME (1, [2])"; "b = NONE" ] );
    ("val a = List.concat [[1], [], [2, 3]]", [ "a = [1, 2, 3]" ]);
    ("val a = List.app (fn x => ()) [1, 2]", [ "a = ()" ]);
    ("val a = List.map (fn x => x * x) [1, 2, 3]", [ "a = [1, 4, 9]" ]);
    ( "val a = List.mapPartial (fn x => if x mod 2 = 0 then SOME x else \
       NONE) [1, 2, 3, 4]",
      [ "a = [2, 4]" ] );
    ( "val a = List.find (fn x => x > 1) [1, 2, 3] val b = List.find (fn x \
       => x > 5) [1, 2, 3]",
      [ "a = SOME 2"; "b = NONE" ] );
    ("val a = List.filter (fn x => x > 1) [1, 2, 3]", [ "a = [2, 3]" ]);
    ( "val a = List.partition (fn x => x > 1) [1, 2, 3]",
      [ "a = ([2, 3], [1])" ] );
    ( "val a = List.foldl (fn (x, acc) => x :: acc) [] [1, 2, 3] val b = \
       List.foldr (fn (x, acc) => x :: acc) [] [1, 2, 3] val c = List.foldl \
       op + 0 [1, 2, 3]",
      [ "a = [3, 2, 1]"; "b = [1, 2, 3]"; "c = 6" ] );
    ( "val a = List.exists (fn x => x = 2) [1, 2] val b = List.exists (fn x \
       => x = 2) [] val c = List.all (fn x => x > 0) [1, ~1] val d = \
       List.all (fn x => x > 0) []",
      [ "a = true"; "b = false"; "c = false"; "d = true" ] );
    (* [collate] stops at the first comparison that is not [EQUAL]: the
       one at the third elements would divide by zero. *)
    ( "val a = List.collate Int.compare ([1, 2], [1, 3]) val b = \
       List.collate Int.compare ([2], [1, 5]) val c = List.collate \
       Int.compare ([1], [1, 0]) val d = List.collate Int.compare ([1, 0], \
       [1]) val e = List.collate Int.compare ([], []) val f = List.collate \
       (fn (x, y) => Int.compare (x div y, 1)) ([1, 1, 1], [1, 2, 0])",
      [ "a = LESS"; "b = GREATER"; "c = LESS"; "d = GREATER"; "e = EQUAL";
        "f = LESS" ] );
    (* `length` and `rev` loop by tail calls, so a list far longer than
       the evaluator's nesting bound is counted. *)
    ( "val n = let fun upto (0, acc) = acc | upto (k, acc) = upto (k - 1, k \
       :: acc) in length (rev (upto (100000, []))) end",
      [ "n = 100000" ] );
    ( "val a = map (fn x => x + 1) [1] val b = foldr op + 0 [1, 2] val c = \
       foldl op - 0 [1] val d = null [()] val e = app (fn _ => ()) [1]",
      [ "a = [2]"; "b = 3"; "c = 1"; "d = false"; "e = ()" ] );
    ( "val a = List.sort Int.compare [3, 1, 2, 1] val b = List.sort \
       Int.compare ([] : int list) val c = List.sort Int.compare [5] val d = \
       List.sort (fn (x, y) => Int.compare (y, x)) [1, 3, 2]",
      [ "a = [1, 1, 2, 3]"; "b = []"; "c = [5]"; "d = [3, 2, 1]" ] );
    (* Equal keys keep their order. *)
    ( "val a = List.sort (fn ((x, _), (y, _)) => Int.compare (x, y)) [(2, \
       0), (1, 1), (2, 2), (1, 3), (0, 4), (2, 5), (1, 6)]",
      [ "a = [(0, 4), (1, 1), (1, 3), (1, 6), (2, 0), (2, 2), (2, 5)]" ] );
    (* ... also under a comparison that never answers [EQUAL], as one
       written from a greater-than predicate does. *)
    ( "val a = List.sort (fn ((x, _), (y, _)) => if x > y then GREATER else \
       LESS) [(2, 0), (1, 1), (2, 2), (1, 3), (0, 4), (2, 5), (1, 6)]",
      [ "a = [(0, 4), (1, 1), (1, 3), (1, 6), (2, 0), (2, 2), (2, 5)]" ] ) ]

(* [Vector.collate] compares at each index from 0 up and stops at the
   first comparison that is not [EQUAL]: in [f] the one at the third
   elements would divide by zero.  A prefix is less, and a comparison
   built by [collate] compares vectors of vectors.  Arrays have no
   build-time evaluation: [Array.collate] is compiled against the
   evaluator by a differential program, and its results are checked
   against SML/NJ's by its classification row. *)
let vector =
  [ ( "val a = Vector.collate Int.compare (vector [1, 2], vector [1, 3]) val \
       b = Vector.collate Int.compare (vector [2], vector [1, 5]) val c = \
       Vector.collate Int.compare (vector [1], vector [1, 0]) val d = \
       Vector.collate Int.compare (vector [1, 0], vector [1]) val e = \
       Vector.collate Int.compare (vector [], vector []) val f = \
       Vector.collate (fn (x, y) => Int.compare (x div y, 1)) (vector [1, 1, \
       1], vector [1, 2, 0]) val g = Vector.collate (Vector.collate \
       Int.compare) (vector [vector [1], vector [2, 3]], vector [vector [1], \
       vector [2]])",
      [ "a = LESS"; "b = GREATER"; "c = LESS"; "d = GREATER"; "e = EQUAL";
        "f = LESS"; "g = GREATER" ] ) ]

(* ListPair: the plain forms stop at the shorter
   list's end, whichever it is; the [Eq] forms' faults are in
   [partial_lists]. *)
let list_pair =
  [ ( "val a = ListPair.zip ([1, 2, 3], [4, 5]) val b = ListPair.zip ([1], \
       [4, 5]) val c = ListPair.zip ([] : int list, [] : int list) val d = \
       ListPair.zipEq ([1, 2], [3, 4])",
      [ "a = [(1, 4), (2, 5)]"; "b = [(1, 4)]"; "c = []";
        "d = [(1, 3), (2, 4)]" ] );
    ( "val a = ListPair.unzip [(1, true), (2, false)] val b = ListPair.unzip \
       ([] : (int * bool) list)",
      [ "a = ([1, 2], [true, false])"; "b = ([], [])" ] );
    ( "val a = ListPair.map (fn (x, y) => x - y) ([5, 7, 9], [1, 2]) val b = \
       ListPair.mapEq (fn (x, y) => x - y) ([5, 7], [1, 2]) val c = \
       ListPair.map (fn (x, y) => x - y) ([] : int list, [1])",
      [ "a = [4, 5]"; "b = [4, 5]"; "c = []" ] );
    ( "val a = ListPair.app (fn _ => ()) ([1, 2], [3]) val b = \
       ListPair.appEq (fn _ => ()) ([1], [3])",
      [ "a = ()"; "b = ()" ] );
    ( "val a = ListPair.foldl (fn (x, y, acc) => (x, y) :: acc) [] ([1, 2, \
       3], [4, 5]) val b = ListPair.foldr (fn (x, y, acc) => (x, y) :: acc) \
       [] ([1, 2, 3], [4, 5]) val c = ListPair.foldlEq (fn (x, y, acc) => (x, \
       y) :: acc) [] ([1, 2], [4, 5]) val d = ListPair.foldrEq (fn (x, y, \
       acc) => (x, y) :: acc) [] ([1, 2], [4, 5]) val e = ListPair.foldr (fn \
       (x, y, acc) => x + y + acc) 7 ([] : int list, [1])",
      [ "a = [(2, 5), (1, 4)]"; "b = [(1, 4), (2, 5)]";
        "c = [(2, 5), (1, 4)]"; "d = [(1, 4), (2, 5)]"; "e = 7" ] );
    ( "val a = ListPair.all (fn (x, y) => x < y) ([1, 2, 9], [2, 3]) val b \
       = ListPair.all (fn (x, y) => x < y) ([1, 5], [2, 3]) val c = \
       ListPair.exists (fn (x, y) => x = y) ([1, 9], [2, 3, 9]) val d = \
       ListPair.exists (fn (x, y) => x = y) ([1, 3], [2, 3]) val e = \
       ListPair.all (fn _ => false) ([] : int list, [1])",
      [ "a = true"; "b = false"; "c = false"; "d = true"; "e = true" ] );
    (* [allEq] is [false] for unequal lengths, where [all] ignores the
       longer list's rest. *)
    ( "val a = ListPair.allEq (fn (x, y) => x < y) ([1, 2], [2, 3]) val b = \
       ListPair.allEq (fn (x, y) => x < y) ([1, 2], [2, 3, 4]) val c = \
       ListPair.allEq (fn (x, y) => x < y) ([1, 5], [2, 3]) val d = \
       ListPair.allEq (fn _ => false) ([] : int list, [] : int list)",
      [ "a = true"; "b = false"; "c = false"; "d = true" ] );
    (* The functions run on the pairs left to right, and an [Eq] form that
       calls one calls it on the pairs before the shorter list ends: the
       division by zero of the second pair comes before the [Bounds] fault
       of the third, and the overflow of the first before both.
       [foldrEq] pairs the lists first, so it faults before its function
       runs. *)
    ( "val a = ListPair.appEq (fn (x, y) => ignore (x div y)) ([1, 2, 3], \
       [1, 0])",
      [ "fault DivideByZero" ] );
    ( "val a = ListPair.mapEq (fn (x, y) => x div y + 2147483647) ([1, 2, \
       3], [1, 0])",
      [ "fault Overflow" ] );
    ( "val a = ListPair.foldlEq (fn (x, y, acc) => x div y + acc) 0 ([1, 2, \
       3], [1, 0])",
      [ "fault DivideByZero" ] );
    ( "val a = ListPair.foldrEq (fn (x, y, acc) => x div y + acc) 0 ([1, 2, \
       3], [1, 0])",
      [ "fault Bounds" ] );
    ( "val a = ListPair.allEq (fn (x, y) => x div y > 0) ([1, 2, 3], [1, 0])",
      [ "fault DivideByZero" ] ) ]

let integer =
  [ ( "val a = Int.compare (1, 2) val b = Int.compare (2, 2) val c = \
       Int.compare (3, 2)",
      [ "a = LESS"; "b = EQUAL"; "c = GREATER" ] );
    ( "val a = Int.min (1, ~2) val b = Int.max (1, ~2)",
      [ "a = ~2"; "b = 1" ] );
    ( "val a = Int.sign ~5 val b = Int.sign 0 val c = Int.sign 7",
      [ "a = ~1"; "b = 0"; "c = 1" ] );
    ( "val a = Int.sameSign (~1, ~5) val b = Int.sameSign (0, 1)",
      [ "a = true"; "b = false" ] );
    ( "val a = Int.precision val b = Int.minInt val c = Int.maxInt val d = \
       I32.maxInt",
      [ "a = SOME 32";
        "b = SOME ~2147483648";
        "c = SOME 2147483647";
        "d = SOME 2147483647" ] );
    ( "val a = I8.minInt val b = I8.maxInt val c = I8.compare (~128, 127) \
       val d = I8.sign ~128",
      [ "a = SOME ~128"; "b = SOME 127"; "c = LESS"; "d = ~1" ] );
    ( "val a = I16.minInt val b = I16.max (~32768, 32767)",
      [ "a = SOME ~32768"; "b = 32767" ] );
    ( "val a = I64.minInt val b = I64.maxInt val c = I64.precision",
      [ "a = SOME ~9223372036854775808";
        "b = SOME 9223372036854775807";
        "c = SOME 64" ] );
    ( "val a = U8.max (0w255, 0w1) val b = U8.wordSize val c = U16.min \
       (0w65535, 0w2) val d = U32.compare (0w4294967295, 0w0) val e = \
       U64.compare (0w0, 0w18446744073709551615)",
      [ "a = 255"; "b = 8"; "c = 2"; "d = GREATER"; "e = LESS" ] ) ]

(* SMLMicro's conversion naming rule; [quot] and [rem] truncate; the
   minimum by [~1] faults under [quot]; a zero divisor faults. *)
let conversions_and_division =
  [ ( "val a = U8.toInt 0w255 val b = Int.toU8 300 val c = Int.toU8 255 val \
       d = I8.fromInt 127 val e = U64.toI8 0w5 val f = I64.toU64 ~1",
      [ "a = 255"; "b = NONE"; "c = SOME 255"; "d = 127"; "e = SOME 5";
        "f = NONE" ] );
    ("val a = I8.fromInt 128", [ "fault Overflow" ]);
    ("val a = U64.toInt 0w2147483648", [ "fault Overflow" ]);
    ("val a = U8.fromInt ~1", [ "fault Overflow" ]);
    ( "val a = Int.quot (~7, 2) val b = Int.rem (~7, 2) val c = Int.quot (7, \
       ~2) val d = Int.rem (7, ~2) val e = ~7 div 2 val f = I8.rem (~128, ~1)",
      [ "a = ~3"; "b = ~1"; "c = ~3"; "d = 1"; "e = ~4"; "f = 0" ] );
    ("val a = I8.quot (~128, ~1)", [ "fault Overflow" ]);
    ("val a = Int.quot (1, 0)", [ "fault DivideByZero" ]);
    ("val a = I64.rem (1, 0)", [ "fault DivideByZero" ]) ]

(* [truncate] keeps the low bits of an [i64] or a [u64], read with the
   structure's signedness, and never faults; [toLarge] widens to that
   type; a signed [fromLarge] faults as [fromInt] does.  In [I64] and
   [U64] they are the identity. *)
let large =
  [ ( "val a = I8.truncate 127 val b = I8.truncate 128 val c = I8.truncate \
       200 val d = I8.truncate 255 val e = I8.truncate 256 val f = \
       I8.truncate ~1 val g = I8.truncate ~128 val h = I8.truncate ~129 val i \
       = I8.truncate ~9223372036854775808 val j = I8.truncate \
       9223372036854775807",
      [ "a = 127"; "b = ~128"; "c = ~56"; "d = ~1"; "e = 0"; "f = ~1";
        "g = ~128"; "h = 127"; "i = 0"; "j = ~1" ] );
    ( "val a = I16.truncate 32767 val b = I16.truncate 32768 val c = \
       I16.truncate 65535 val d = I16.truncate ~32769 val e = Int.truncate \
       2147483648 val f = Int.truncate 4294967295 val g = Int.truncate \
       ~2147483649 val h = I64.truncate ~9223372036854775808",
      [ "a = 32767"; "b = ~32768"; "c = ~1"; "d = 32767"; "e = ~2147483648";
        "f = ~1"; "g = 2147483647"; "h = ~9223372036854775808" ] );
    ( "val a = U8.truncate 0w255 val b = U8.truncate 0w256 val c = \
       U8.truncate 0w511 val d = U8.truncate 0w18446744073709551615 val e = \
       U16.truncate 0w65536 val f = U16.truncate 0w65537 val g = \
       U32.truncate 0w4294967296 val h = U32.truncate 0w18446744073709551615 \
       val i = U64.truncate 0w18446744073709551615",
      [ "a = 255"; "b = 0"; "c = 255"; "d = 255"; "e = 0"; "f = 1"; "g = 0";
        "h = 4294967295"; "i = 18446744073709551615" ] );
    ( "val a = I8.toLarge ~128 val b = I8.toLarge 127 val c = I16.toLarge \
       ~32768 val d = Int.toLarge ~2147483648 val e = I64.toLarge \
       9223372036854775807 val f = U8.toLarge 0w255 val g = U16.toLarge \
       0w65535 val h = U32.toLarge 0w4294967295 val i = U64.toLarge \
       0w18446744073709551615",
      [ "a = ~128"; "b = 127"; "c = ~32768"; "d = ~2147483648";
        "e = 9223372036854775807"; "f = 255"; "g = 65535"; "h = 4294967295";
        "i = 18446744073709551615" ] );
    ( "val a = I8.fromLarge 127 val b = I8.fromLarge ~128 val c = \
       I16.fromLarge ~32768 val d = Int.fromLarge 2147483647 val e = \
       I64.fromLarge ~9223372036854775808",
      [ "a = 127"; "b = ~128"; "c = ~32768"; "d = 2147483647";
        "e = ~9223372036854775808" ] );
    ("val a = I8.fromLarge 128", [ "fault Overflow" ]);
    ("val a = I8.fromLarge ~129", [ "fault Overflow" ]);
    ("val a = I16.fromLarge 32768", [ "fault Overflow" ]);
    ("val a = Int.fromLarge ~2147483649", [ "fault Overflow" ]) ]

(* A signed structure's [toBits] gives the two's-complement pattern as the
   unsigned type of its width and [fromBits] reads it back with the sign,
   at the minimum, the maximum, -1 and 0 of every width; each undoes the
   other.  An unsigned [fromInt] faults on a negative value, and
   [Int.toBits ~1] is the all-ones word SML's [Word.fromInt ~1] gives. *)
let bit_patterns =
  (* The values [a] to [d], one per expression, as a program. *)
  let program expressions =
    String.concat " "
      (List.map2
         (fun name expression -> "val " ^ name ^ " = " ^ expression)
         [ "a"; "b"; "c"; "d" ] expressions)
  in
  (* One signed structure's cases: [structure] names it, [bits] is the
     unsigned type of its width, and [minimum], [maximum] and [ones] are
     the magnitudes of its minimum, its maximum and the all-ones
     pattern. *)
  let width structure ~bits ~minimum ~maximum ~ones =
    let to_bits value = structure ^ ".toBits (" ^ value ^ ")" in
    let from_bits pattern = structure ^ ".fromBits (" ^ pattern ^ ")" in
    let word magnitude = "0w" ^ magnitude ^ " : " ^ bits in
    [ ( program
          [ to_bits ("~" ^ minimum); to_bits maximum; to_bits "~1";
            to_bits "0" ],
        [ "a = " ^ minimum; "b = " ^ maximum; "c = " ^ ones; "d = 0" ] );
      ( program
          (List.map
             (fun magnitude -> from_bits (word magnitude))
             [ minimum; maximum; ones; "0" ]),
        [ "a = ~" ^ minimum; "b = " ^ maximum; "c = ~1"; "d = 0" ] );
      ( program
          [ from_bits (to_bits ("~" ^ minimum)); from_bits (to_bits "~1");
            to_bits (from_bits (word ones)); to_bits (from_bits (word maximum)) ],
        [ "a = ~" ^ minimum; "b = ~1"; "c = " ^ ones; "d = " ^ maximum ] ) ]
  in
  width "I8" ~bits:"u8" ~minimum:"128" ~maximum:"127" ~ones:"255"
  @ width "I16" ~bits:"u16" ~minimum:"32768" ~maximum:"32767" ~ones:"65535"
  @ width "Int" ~bits:"u32" ~minimum:"2147483648" ~maximum:"2147483647"
      ~ones:"4294967295"
  @ width "I64" ~bits:"u64" ~minimum:"9223372036854775808"
      ~maximum:"9223372036854775807" ~ones:"18446744073709551615"
  @ [ ("val a = U32.fromInt ~1", [ "fault Overflow" ]);
      ("val a = U8.fromInt ~128", [ "fault Overflow" ]);
      ( "val a = Int.toBits ~1 val b = U32.notb 0w0 val c = U8.truncate \
         (U32.toLarge (Int.toBits ~1)) val d = U8.truncate (U32.toLarge \
         (Int.toBits ~256))",
        [ "a = 4294967295"; "b = 4294967295"; "c = 255"; "d = 0" ] ) ]

(* Bits act on the pattern; shifts are total: at and past the width a
   shift gives 0, or the sign fill. *)
let bits =
  [ ( "val a = U8.andb (0wxF0, 0wx3C) val b = U8.orb (0wxF0, 0wx3C) val c = \
       U8.xorb (0wxF0, 0wx3C) val d = U8.notb 0wx0F val e = U32.notb 0w0",
      [ "a = 48"; "b = 252"; "c = 204"; "d = 240"; "e = 4294967295" ] );
    ( "val a = U8.shiftLeft (0wx81, 0w1) val b = U8.shiftLeft (0w1, 0w7) val \
       c = U8.shiftLeft (0w1, 0w8) val d = U8.shiftLeft (0w1, 0w4294967295)",
      [ "a = 2"; "b = 128"; "c = 0"; "d = 0" ] );
    ( "val a = U8.shiftRight (0wx80, 0w7) val b = U8.shiftRight (0wx80, 0w8) \
       val c = U8.shiftRightArithmetic (0wx80, 0w1) val d = \
       U8.shiftRightArithmetic (0wx80, 0w8) val e = U8.shiftRightArithmetic \
       (0wx40, 0w9) val f = U8.shiftRightArithmetic (0wx40, 0w1)",
      [ "a = 1"; "b = 0"; "c = 192"; "d = 255"; "e = 0"; "f = 32" ] );
    ( "val a = U64.shiftLeft (0w1, 0w63) val b = U64.shiftRightArithmetic \
       (0wx8000000000000000, 0w64) val c = U16.shiftRight (0wxFFFF, 0w15)",
      [ "a = 9223372036854775808"; "b = 18446744073709551615"; "c = 1" ] ) ]

(* [~] is [0 - x] in its own type: checked on signed types, two's
   complement on unsigned ones; [abs] faults at the signed minimum. *)
let signs =
  [ ( "val a = ~ 5 val b = abs ~5 val c = ~ (0w1 : u8) val d = Int.abs ~3 \
       val e = U8.~ 0w1 val f = I8.~ 127 val g = abs (~127 : i8)",
      [ "a = ~5"; "b = 5"; "c = 255"; "d = 3"; "e = 255"; "f = ~127";
        "g = 127" ] );
    ("val a = ~ (~2147483648)", [ "fault Overflow" ]);
    ("val a = abs (~128 : i8)", [ "fault Overflow" ]);
    ("val a = I64.~ ~9223372036854775808", [ "fault Overflow" ]);
    ( "val abs = fn (x : bool) => x val a = abs true val ~ = 3 val b = ~",
      [ "abs = fn"; "a = true"; "~ = 3"; "b = 3" ] ) ]

let char =
  [ ( "val a = Char.ord #\"A\" val b = Char.chr 97 val c = Char.toUpper #\"q\" \
       val d = Char.toLower #\"Q\" val e = Char.succ #\"a\" val f = Char.pred \
       #\"b\" val g = Char.ord Char.maxChar val h = Char.ord Char.minChar",
      [ "a = 65"; "b = #\"a\""; "c = #\"Q\""; "d = #\"q\""; "e = #\"b\"";
        "f = #\"a\""; "g = 255"; "h = 0" ] );
    ( "val a = Char.isDigit #\"7\" val b = Char.isSpace #\"\\n\" val c = \
       Char.isPunct #\"!\" val d = Char.isPunct #\"a\" val e = Char.isCntrl \
       #\"\\t\" val f = Char.isHexDigit #\"F\" val g = Char.isAscii \
       (Char.chr 128) val h = Char.toUpper #\"1\"",
      [ "a = true"; "b = true"; "c = true"; "d = false"; "e = true";
        "f = true"; "g = false"; "h = #\"1\"" ] );
    ("val a = ord #\"a\" val b = chr 98", [ "a = 97"; "b = #\"b\"" ]);
    ("val a = Char.chr 256", [ "fault Overflow" ]);
    ("val a = Char.succ Char.maxChar", [ "fault Overflow" ]);
    ("val a = Char.pred Char.minChar", [ "fault Overflow" ]);
    ( "val a = Char.contains \"abc\" #\"c\" val b = Char.contains \"abc\" #\"d\" \
       val c = Char.notContains \"\" #\"a\"",
      [ "a = true"; "b = false"; "c = true" ] ) ]

let texts =
  [ ( "val a = \"ab\" ^ \"c\" val b = \"\" ^ \"\" val c = [a = \"abc\", a <> \"abc\", a = \"abd\", a = \"\"] \
       val d = [a < \"abd\", a <= \"abc\", \"ab\" > a, a >= \"ab\", \"\\195\\169\" < \"z\"]",
      [ "a = \"abc\""; "b = \"\""; "c = [true, false, false, false]";
        "d = [true, true, false, true, false]" ] );
    ( "val a = size \"\" val b = size \"a\\195\\169\" val c = String.sub (\"abc\", 2) \
       val d = String.sub (\"\\195\\169\", 1) val e = substring (\"abcdef\", 2, 3) \
       val f = substring (\"abc\", 3, 0) val g = substring (\"a\\195\\169b\", 1, 2)",
      [ "a = 0"; "b = 3"; "c = #\"c\""; "d = #\"\\169\""; "e = \"cde\""; "f = \"\"";
        "g = \"\\195\\169\"" ] );
    ( "val a = String.toBytes \"a\\195\\169\" val b = String.fromBytes a \
       val c = String.fromBytes (Bytes.buildHeap <<0xC3:u8>>) \
       val d = case \"ab\" of \"a\" => 1 | \"ac\" => 2 | \"ab\" => 3 | _ => 4",
      [ "a = <<0x61:u8, 0xC3:u8, 0xA9:u8>>"; "b = SOME \"a\\195\\169\""; "c = NONE";
        "d = 3" ] );
    ("val a = String.sub (\"abc\", 3)", [ "fault Bounds" ]);
    ("val a = String.sub (\"abc\", ~1)", [ "fault Bounds" ]);
    ("val a = substring (\"abc\", 2, 2)", [ "fault Bounds" ]);
    ("val a = substring (\"abc\", 4, 0)", [ "fault Bounds" ]);
    ("val a = substring (\"abc\", 1, ~1)", [ "fault Bounds" ]);
    ("val a = substring (\"\\195\\169\", 1, 1)", [ "fault Bounds" ]);
    ("val a = substring (\"\\195\\169\", 0, 1)", [ "fault Bounds" ]);
    ("val a = substring (\"\\195\\169\", 1, 0)", [ "fault Bounds" ]) ]

(* [items] in runs of at most [length], in order. *)
let rec runs length items =
  if List.is_empty items then []
  else
    List.filteri (fun i _ -> i < length) items
    :: runs length (List.filteri (fun i _ -> i >= length) items)

(* Cases whose results are booleans, each an expression with the value OCaml
   gives it, several to a value so that none passes the step bound. *)
let truths items =
  let values = runs 25 items in
  let name i = Printf.sprintf "a%d" i in
  ( String.concat "\n"
      (List.mapi
         (fun i run ->
           Printf.sprintf "val %s = [%s]" (name i) (String.concat ", " (List.map fst run)))
         values),
    List.mapi
      (fun i run ->
        Printf.sprintf "%s = [%s]" (name i)
          (String.concat ", " (List.map (fun (_, truth) -> string_of_bool truth) run)))
      values )

(* Every first byte around a boundary of the UTF-8 forms with every second
   one around a boundary, whole, one byte short and one long, after 0 to 5
   bytes of ASCII: OCaml's own validation is the oracle. *)
let utf_8 =
  let firsts =
    [ 0x7F; 0x80; 0xBF; 0xC0; 0xC1; 0xC2; 0xDF; 0xE0; 0xE1; 0xEC; 0xED; 0xEE; 0xEF; 0xF0;
      0xF1; 0xF3; 0xF4; 0xF5; 0xFF ]
  in
  let seconds = [ 0x41; 0x7F; 0x80; 0x8F; 0x90; 0x9F; 0xA0; 0xBF; 0xC0 ] in
  let tails =
    [ []; [ 0x80 ]; [ 0xBF ]; [ 0x7F ]; [ 0xC0 ]; [ 0x80; 0xBF ]; [ 0xBF; 0x80 ];
      [ 0x80; 0x7F ]; [ 0x80; 0xC0 ]; [ 0x80; 0x80; 0x80 ] ]
  in
  let sequences =
    [ [] ] @ List.map (fun first -> [ first ]) firsts
    @ List.concat_map
        (fun first ->
          List.concat_map
            (fun second -> List.map (fun tail -> first :: second :: tail) tails)
            seconds)
        firsts
  in
  truths
    (List.mapi
       (fun i sequence ->
         let bytes = List.init (i mod 6) (fun _ -> 0x61) @ sequence in
         let text = String.init (List.length bytes) (fun i -> Char.chr (List.nth bytes i)) in
         ( Printf.sprintf
             "(case String.fromBytes (Bytes.buildHeap <<%s>>) of SOME s => size s = %d | NONE => \
              false)"
             (String.concat ", " (List.map (Printf.sprintf "%d:u8") bytes))
             (String.length text),
           String.is_valid_utf_8 text ))
       sequences)

(* Every string of one to four bytes at the boundaries of the UTF-8 forms, as
   runtime/test/test_utf8.c makes them, in the same order: the number of valid
   ones and a digest of every verdict, which that test expects of the judge a
   send uses. *)
let utf_8_digest =
  ( {|val (valid, digest) =
let
val firsts : u8 list = [0wx7F, 0wx80, 0wxBF, 0wxC0, 0wxC1, 0wxC2, 0wxDF, 0wxE0, 0wxE1, 0wxEC,
              0wxED, 0wxEE, 0wxEF, 0wxF0, 0wxF1, 0wxF3, 0wxF4, 0wxF5, 0wxFF]
val seconds : u8 list = [0wx7F, 0wx80, 0wx8F, 0wx90, 0wx9F, 0wxA0, 0wxBF, 0wxC0]
val others : u8 list = [0wx7F, 0wx80, 0wxBF, 0wxC0]
fun judge (bytes, (valid, digest)) =
  let val verdict = case String.fromBytes bytes of SOME _ => 1 | NONE => 0
  in (valid + verdict, (digest * 31 + verdict) mod 65521) end
in
  List.foldl (fn (a, x) =>
    List.foldl (fn (b, x) =>
      List.foldl (fn (c, x) =>
        List.foldl (fn (d, x) =>
          judge (Bytes.buildHeap <<a:u8, b:u8, c:u8, d:u8>>,
            judge (Bytes.buildHeap <<a:u8, b:u8, c:u8>>,
              judge (Bytes.buildHeap <<a:u8, b:u8>>,
                judge (Bytes.buildHeap <<a:u8>>, x)))))
          x others) x others) x seconds) (0, 0) firsts
end|},
    [ "valid = 773"; "digest = 14049" ] )

(* Texts that differ around a boundary of four bytes, by a byte on either
   side of 128 or by their lengths, against OCaml's order of bytes. *)
let string_order =
  let ends = [ ""; "a"; "b"; "\x7F"; "\xC3\xA9"; "\xF0\x9F\x98\x80"; "az" ] in
  let texts =
    List.concat_map
      (fun prefix -> List.map (fun last -> prefix ^ last) ends)
      [ ""; "aaa"; "aaaa"; "aaaaaaa" ]
  in
  truths
    (List.concat_map
       (fun a ->
         List.map
           (fun b ->
             let source text = Source_text.escaped (Option.get (Source_text.of_utf_8 text)) in
             let order = String.compare a b in
             ( Printf.sprintf "String.compare (\"%s\", \"%s\") = %s" (source a) (source b)
                 (if order < 0 then "LESS" else if order = 0 then "EQUAL" else "GREATER"),
               true ))
           texts)
       texts)

(* Where SML raises [Subscript] or [Size], [Bounds]; the boundaries pass. *)
let partial_lists =
  [ ( "val a = List.nth ([1, 2, 3], 0) val b = List.nth ([1, 2, 3], 2) val c \
       = List.take ([1, 2, 3], 2) val d = List.take ([1, 2], 2) val e = \
       List.drop ([1, 2, 3], 1) val f = List.drop ([1], 1)",
      [ "a = 1"; "b = 3"; "c = [1, 2]"; "d = [1, 2]"; "e = [2, 3]";
        "f = []" ] );
    ( "val a = List.hd [1, 2] val b = List.tl [1, 2] val c = List.tl [1] val \
       d = List.last [1, 2, 3] val e = List.last [4] val f = hd [5, 6] val g \
       = tl [5, 6]",
      [ "a = 1"; "b = [2]"; "c = []"; "d = 3"; "e = 4"; "f = 5"; "g = [6]" ] );
    ("val a = List.hd ([] : int list)", [ "fault Bounds" ]);
    ("val a = List.tl ([] : int list)", [ "fault Bounds" ]);
    ("val a = List.last ([] : int list)", [ "fault Bounds" ]);
    ("val a = hd ([] : int list)", [ "fault Bounds" ]);
    ("val a = List.nth ([1], 1)", [ "fault Bounds" ]);
    ("val a = List.nth ([1], ~1)", [ "fault Bounds" ]);
    ( "val a = List.tryNth ([1, 2, 3], 0) val b = List.tryNth ([1, 2, 3], 2) \
       val c = List.tryNth ([1, 2, 3], 3) val d = List.tryNth ([1], ~1) val e \
       = List.tryNth ([] : int list, 0)",
      [ "a = SOME 1"; "b = SOME 3"; "c = NONE"; "d = NONE"; "e = NONE" ] );
    ("val a = List.take ([1], 2)", [ "fault Bounds" ]);
    ("val a = List.take ([1], ~1)", [ "fault Bounds" ]);
    ("val a = List.drop ([1], 2)", [ "fault Bounds" ]);
    ("val a = List.drop ([1], ~1)", [ "fault Bounds" ]);
    ( "val a = List.tabulate (3, fn i => i * i) val b = List.tabulate (0, \
       fn i => i)",
      [ "a = [0, 1, 4]"; "b = []" ] );
    ("val a = List.tabulate (~1, fn i => i)", [ "fault Bounds" ]);
    (* The [Eq] forms of [ListPair] fault where SML raises
       [UnequalLengths], whichever list is the longer. *)
    ("val a = ListPair.zipEq ([1, 2], [3])", [ "fault Bounds" ]);
    ("val a = ListPair.zipEq ([] : int list, [3])", [ "fault Bounds" ]);
    ( "val a = ListPair.mapEq (fn (x, y) => x + y) ([1], [2, 3])",
      [ "fault Bounds" ] );
    ( "val a = ListPair.appEq (fn _ => ()) ([1, 2], [] : int list)",
      [ "fault Bounds" ] );
    ( "val a = ListPair.foldlEq (fn (x, y, acc) => x + y + acc) 0 ([1], [2, \
       3])",
      [ "fault Bounds" ] );
    ( "val a = ListPair.foldrEq (fn (x, y, acc) => x + y + acc) 0 ([1, 2], \
       [3])",
      [ "fault Bounds" ] );
  ]

(* The List builders and [foldr] loop by tail calls,
   and each gives what the textbook recursion below gives: the same
   result, and the same first callback run.  [probe] shows which
   element its caller passed first by the fault it stops with: 1 divides
   by zero, 2 takes the head of [[]], 3 overflows; it returns any other
   element. *)
let textbook =
  "fun probe x = if x = 1 then x div 0 else if x = 2 then hd ([] : int \
   list) else if x = 3 then 2147483647 + x else x\n\
   fun tAppend ([], ys) = ys | tAppend (x :: xs, ys) = x :: tAppend (xs, \
   ys)\n\
   fun tConcat [] = [] | tConcat (xs :: rest) = tAppend (xs, tConcat \
   rest)\n\
   fun tMap _ [] = [] | tMap f (x :: xs) = f x :: tMap f xs\n\
   fun tMapPartial _ [] = [] | tMapPartial f (x :: xs) = (case f x of SOME \
   y => y :: tMapPartial f xs | NONE => tMapPartial f xs)\n\
   fun tFilter _ [] = [] | tFilter keep (x :: xs) = if keep x then x :: \
   tFilter keep xs else tFilter keep xs\n\
   fun tPartition _ [] = ([], []) | tPartition keep (x :: xs) = let val \
   kept = keep x val (yes, no) = tPartition keep xs in if kept then (x :: \
   yes, no) else (yes, x :: no) end\n\
   fun tTake (xs, n) = if n = 0 then [] else case xs of [] => tl ([] : int \
   list) | x :: rest => x :: tTake (rest, n - 1)\n\
   fun tFoldr _ acc [] = acc | tFoldr f acc (x :: xs) = f (x, tFoldr f acc \
   xs)\n"

(* The value of [r], or the stop before it: every line but the textbook's
   own binders. *)
let textbook_outcome expression =
  run_reasons (textbook ^ "val r = " ^ expression)
  |> List.filter (fun line -> not (String.ends_with ~suffix:" = fn" line))

let same_as_textbook (library, recursion) =
  Alcotest.check
    (Alcotest.list Alcotest.string)
    library
    (textbook_outcome recursion)
    (textbook_outcome library)

let element_lists =
  [ "([] : int list)"; "[4]"; "[5, 4, 6, 7]"; "[9, 4, 8, 5, 6]"; "[3, 2, 1]";
    "[1, 2, 3]"; "[6, 2, 9, 1]"; "[4, 5, 3]" ]

let with_callback library recursion callback =
  List.map
    (fun xs ->
      ( Printf.sprintf "List.%s (%s) %s" library callback xs,
        Printf.sprintf "%s (%s) %s" recursion callback xs ))
    element_lists

let with_pairs library recursion firsts seconds =
  List.concat_map
    (fun first ->
      List.map
        (fun second ->
          ( Printf.sprintf "List.%s (%s, %s)" library first second,
            Printf.sprintf "%s (%s, %s)" recursion first second ))
        seconds)
    firsts

let with_fold library recursion callback init =
  List.map
    (fun xs ->
      ( Printf.sprintf "List.%s (%s) %s %s" library callback init xs,
        Printf.sprintf "%s (%s) %s %s" recursion callback init xs ))
    element_lists

let inner_lists =
  [ "([] : int list list)"; "[[] : int list]"; "[[], [], [4]]";
    "[[4], [], [5, 6]]"; "[[4, 5]]"; "[[4], [5, 6], []]"; "[[], [7], []]" ]

let keep_large = "fn x => probe x > 5"

let against_textbook =
  [ ( "append",
      with_pairs "append" "tAppend" element_lists [ "([] : int list)"; "[8, 9]" ]
    );
    ( "concat",
      List.map
        (fun xss -> ("List.concat " ^ xss, "tConcat " ^ xss))
        inner_lists );
    ("map", with_callback "map" "tMap" "probe");
    ( "mapPartial",
      with_callback
        "mapPartial"
        "tMapPartial"
        "fn x => if probe x > 5 then SOME (x * 10) else NONE" );
    ("filter", with_callback "filter" "tFilter" keep_large);
    ("partition", with_callback "partition" "tPartition" keep_large);
    ("take", with_pairs "take" "tTake" element_lists [ "0"; "1"; "2"; "5" ]);
    (* The second callback is not associative, so a fold that combined the
       elements in another order would give another number. *)
    ( "foldr",
      with_fold "foldr" "tFoldr" "fn (x, acc) => probe x :: acc" "[]"
      @ with_fold "foldr" "tFoldr" "fn (x, acc) => probe x - 2 * acc" "7" )
  ]

(* [List.sort] gives what a stable insertion sort gives: the comparison
   looks at the key only, so a sort that let equal keys change places
   would show another order of the tags.  The lengths reach 17, so every
   pass count up to five meets an odd number of runs; the keys repeat
   and come ascending, descending and mixed. *)
let sort_against_insertion =
  let insertion =
    "fun tInsert (x, []) = [x] | tInsert (x, y :: ys) = if byKey (x, y) = \
     LESS then x :: y :: ys else y :: tInsert (x, ys)\n\
     fun tSort xs = List.foldl tInsert [] xs\n"
  in
  let keyed n key =
    "(["
    ^ String.concat
        ", "
        (List.init n (fun tag -> Printf.sprintf "(%d, %d)" (key n tag) tag))
    ^ "] : (int * int) list)"
  in
  let keys =
    [ (fun n tag -> (tag * 5 + n) mod 4);
      (fun _ tag -> tag / 3);
      (fun n tag -> (n - tag) / 2) ]
  in
  List.concat_map
    (fun key ->
      List.init 18 (fun n ->
          let xs = keyed n key in
          ( xs,
            "fun byKey ((a, _), (b, _)) = Int.compare (a, b)\n" ^ insertion
            ^ "val r = List.sort byKey " ^ xs,
            "fun byKey ((a, _), (b, _)) = Int.compare (a, b)\n" ^ insertion
            ^ "val r = tSort " ^ xs )))
    keys

let sort_case (name, library, insertion) =
  Alcotest.test_case name `Quick (fun () ->
      let value text =
        List.filter
          (fun line -> not (String.ends_with ~suffix:" = fn" line))
          (run_reasons text)
      in
      Alcotest.check
        (Alcotest.list Alcotest.string)
        library
        (value insertion)
        (value library))

let textbook_case (name, pairs) =
  Alcotest.test_case name `Quick (fun () -> List.iter same_as_textbook pairs)

(* [partition] runs its predicate on 2 before 1, left to right as SML's
   Basis has it, so the head of [[]] faults before the division by zero. *)
let callback_order =
  [ ( "val a = List.partition (fn x => if x = 1 then x div 0 = 0 else hd [] \
       = x) [2, 1]",
      [ "fault Bounds" ] ) ]

(* [foldlResult] runs its step on the elements left to right and stops at
   the first [Err]: with [probe] in the step, [2, 1] faults on the head of
   [[]] before the division by zero, and the 1 after the [Err] in
   [4, 5, 1], which would divide by zero, never reaches it. *)
let fold_result =
  let fold elements =
    "List.foldlResult (fn (x, acc) => if x = 5 then Err x else Ok (probe x \
     + acc)) 0 " ^ elements
  in
  [ (fold "([] : int list)", [ "r = Ok 0" ]);
    (fold "[4, 6]", [ "r = Ok 10" ]);
    (fold "[4, 5, 1]", [ "r = Err 5" ]);
    (fold "[2, 1]", [ "fault Bounds" ]) ]

let fold_result_case (expression, expected) =
  Alcotest.test_case expression `Quick (fun () ->
      Alcotest.check
        (Alcotest.list Alcotest.string)
        expression
        expected
        (textbook_outcome expression))

(* A list longer than the evaluator's nesting bound: a function that
   recursed once per element would stop with "more than ... evaluations
   open at once" instead of giving the length.  The step bound charges
   the Basis's steps too, and building, walking and counting such a list
   takes more than the default allows, so these run under ten times it.
   Every List function is here. *)
let long_lists =
  let long = Eval.max_depth + 1 in
  let big = Printf.sprintf "List.tabulate (%d, fn i => i)" long in
  let count = string_of_int long in
  let last = string_of_int (long - 1) in
  List.map
    (fun (expression, value) -> ("val n = " ^ expression, [ "n = " ^ value ]))
    [ ( Printf.sprintf "length (List.append (%s, [0]))" big,
        string_of_int (long + 1) );
      ( Printf.sprintf "length (List.concat [%s, [0]])" big,
        string_of_int (long + 1) );
      ( Printf.sprintf "length (List.concat (List.map (fn x => [x]) (%s)))" big,
        count );
      (Printf.sprintf "length (List.map (fn x => x + 1) (%s))" big, count);
      (Printf.sprintf "length (List.mapPartial (fn x => SOME x) (%s))" big, count);
      (Printf.sprintf "length (List.filter (fn x => x >= 0) (%s))" big, count);
      ( Printf.sprintf
          "let val (yes, no) = List.partition (fn x => x mod 2 = 0) (%s) in \
           length yes + length no end"
          big,
        count );
      (Printf.sprintf "length (List.take (%s, %d))" big long, count);
      (Printf.sprintf "length (List.take (%s, %d))" big (long - 1), last);
      (Printf.sprintf "length (List.drop (%s, %d))" big long, "0");
      (Printf.sprintf "List.nth (%s, %d)" big (long - 1), last);
      (Printf.sprintf "List.tryNth (%s, %d)" big (long - 1), "SOME " ^ last);
      (Printf.sprintf "List.tryNth (%s, %d)" big long, "NONE");
      ( Printf.sprintf
          "List.foldlResult (fn (_, n) => Ok (n + 1) : (int, unit) result) 0 \
           (%s)"
          big,
        "Ok " ^ count );
      ( Printf.sprintf
          "List.foldlResult (fn (x, n) => if x = %s then Err n else Ok (n + \
           1)) 0 (%s)"
          last big,
        "Err " ^ last );
      (Printf.sprintf "List.last (%s)" big, last);
      (Printf.sprintf "List.app (fn _ => ()) (%s)" big, "()");
      (Printf.sprintf "List.find (fn x => x < 0) (%s)" big, "NONE");
      (Printf.sprintf "List.exists (fn x => x < 0) (%s)" big, "false");
      (Printf.sprintf "List.all (fn x => x >= 0) (%s)" big, "true");
      (Printf.sprintf "List.foldl (fn (_, n) => n + 1) 0 (%s)" big, count);
      (Printf.sprintf "List.foldr (fn (_, n) => n + 1) 0 (%s)" big, count);
      (Printf.sprintf "length (List.rev (%s))" big, count);
      (* A sort takes about 17 passes over this list, near the step
         bound, so each case sorts once, by [Int.compare] itself, and
         reads one end; the order itself is checked against insertion
         above. *)
      (Printf.sprintf "List.hd (List.sort Int.compare (%s))" big, "0");
      ( Printf.sprintf "List.last (List.sort Int.compare (List.rev (%s)))" big,
        last );
      ( Printf.sprintf "length (ListPair.zip (%s, %s))" big big, count );
      ( Printf.sprintf "length (ListPair.zipEq (%s, %s))" big big, count );
      ( Printf.sprintf
          "let val (xs, ys) = ListPair.unzip (ListPair.zip (%s, %s)) in \
           length xs + length ys end"
          big big,
        string_of_int (2 * long) );
      ( Printf.sprintf "length (ListPair.mapEq op + (%s, %s))" big big, count );
      ( Printf.sprintf "ListPair.appEq (fn _ => ()) (%s, %s)" big big, "()" );
      ( Printf.sprintf "ListPair.foldlEq (fn (_, _, n) => n + 1) 0 (%s, %s)"
          big big,
        count );
      ( Printf.sprintf "ListPair.foldrEq (fn (_, _, n) => n + 1) 0 (%s, %s)"
          big big,
        count );
      ( Printf.sprintf "ListPair.allEq (fn (x, y) => x = y) (%s, %s)" big big,
        "true" );
      ( Printf.sprintf "ListPair.exists (fn (x, y) => x <> y) (%s, %s)" big big,
        "false" );
      (* The plain forms but [all] share their loop with the [Eq] forms. *)
      ( Printf.sprintf "ListPair.all (fn (x, y) => x = y) (%s, %s)" big big,
        "true" );
      ( Printf.sprintf "List.collate Int.compare (%s, %s)" big big, "EQUAL" );
      (* A vector as long, whose [collate] loops by a tail call too. *)
      ( Printf.sprintf
          "let val v = Vector.tabulate (%d, fn i => i) in Vector.collate \
           Int.compare (v, v) end"
          long,
        "EQUAL" ) ]

let long_case (text, expected) =
  Alcotest.test_case text `Quick (fun () ->
      Alcotest.check
        (Alcotest.list Alcotest.string)
        text
        expected
        (run_program ~step_bound:(10 * Eval.step_bound) (parse_exn text)))

(* Floats.  Every pattern below is worked
   out by hand from the IEEE 754 formats: binary64 has a 52-bit fraction
   and exponent bias 1023, binary32 a 23-bit fraction and bias 127.  A
   float shows as the [fromBits] of its pattern. *)

(* The constants are the patterns SML's REAL names [L6]; the infinities
   and the NaN are also what the arithmetic gives, and the finite ones
   what their decimal literals round to. *)
let float_constants =
  [ ( "val a = Real.posInf val b = Real.negInf val c = Real.nan val d = \
       Real.maxFinite val e = Real.minPos val f = Real.minNormalPos",
      [ "a = Real.fromBits 0wx7FF0000000000000";
        "b = Real.fromBits 0wxFFF0000000000000";
        "c = Real.fromBits 0wx7FF8000000000000";
        "d = Real.fromBits 0wx7FEFFFFFFFFFFFFF";
        "e = Real.fromBits 0wx0000000000000001";
        "f = Real.fromBits 0wx0010000000000000" ] );
    ( "val a = F32.posInf val b = F32.negInf val c = F32.nan val d = \
       F32.maxFinite val e = F32.minPos val f = F32.minNormalPos",
      [ "a = F32.fromBits 0wx7F800000";
        "b = F32.fromBits 0wxFF800000";
        "c = F32.fromBits 0wx7FC00000";
        "d = F32.fromBits 0wx7F7FFFFF";
        "e = F32.fromBits 0wx00000001";
        "f = F32.fromBits 0wx00800000" ] );
    (* F32's Math at F32's own type. *)
    ( "val a : F32.real = 1.5 val b = F32.Math.pow (a, 2.0) val c = \
       F32.toBits b",
      [ "a = F32.fromBits 0wx3FC00000";
        "b = F32.fromBits 0wx40100000";
        "c = 1074790400" ] );
    (* Real's Math is the top-level Math. *)
    ( "val a = Real.Math.pow (2.0, 10.0) val b = F64.Math.ln 1.0",
      [ "a = Real.fromBits 0wx4090000000000000";
        "b = Real.fromBits 0wx0000000000000000" ] );
    ( "val a = Real.toBits (1.0 / 0.0) = Real.toBits Real.posInf val b = \
       Real.toBits (0.0 / 0.0) = Real.toBits Real.nan val c = Real.== \
       (Real.maxFinite, 1.7976931348623157E308) val d = Real.== \
       (Real.minPos, 4.9E~324) val e = Real.== (Real.minNormalPos, \
       2.2250738585072014E~308) val f = F32.== (F32.maxFinite, \
       3.40282347E38) val g = F32.== (F32.minPos, 1.4E~45) val h = \
       Real.radix val i = Real.precision val j = F32.precision",
      [ "a = true"; "b = true"; "c = true"; "d = true"; "e = true";
        "f = true"; "g = true"; "h = 2"; "i = 53"; "j = 24" ] ) ]

(* [==] and [!=] compare as IEEE 754 does; [compareReal] orders. *)
let float_equality =
  [ ( "val a = Real.== (Real.nan, Real.nan) val b = Real.!= (Real.nan, \
       Real.nan) val c = Real.== (0.0, ~0.0) val d = Real.!= (0.0, ~0.0) \
       val e = Real.== (Real.posInf, Real.posInf) val f = Real.== (1.0, \
       Real.fromBits 0wx3FF0000000000001) val g = F32.== (F32.fromBits \
       0wx7FC00001, F32.fromBits 0wx7FC00001) val h = F64.== (1.5, 1.5)",
      [ "a = false"; "b = true"; "c = true"; "d = false"; "e = true";
        "f = false"; "g = false"; "h = true" ] );
    ( "val a = Real.compareReal (1.0, 2.0) val b = Real.compareReal (2.0, \
       1.0) val c = Real.compareReal (0.0, ~0.0) val d = Real.compareReal \
       (Real.nan, 1.0) val e = Real.compareReal (1.0, Real.nan) val f = \
       F32.compareReal (~0.0, 0.0) val g = F32.compareReal (F32.nan, \
       F32.nan) val h = F32.compareReal (F32.negInf, ~1.0)",
      [ "a = LESS"; "b = GREATER"; "c = EQUAL"; "d = UNORDERED";
        "e = UNORDERED"; "f = EQUAL"; "g = UNORDERED"; "h = LESS" ] ) ]

(* Classification reads the pattern: a signaling NaN is a NaN, and the
   sign bit of a zero and of a NaN counts.  [min] and [max] return the
   other argument when exactly one is a NaN [L6]. *)
let float_classification =
  [ ( "val a = Real.isNan Real.nan val b = Real.isNan (Real.fromBits \
       0wx7FF0000000000001) val c = Real.isNan Real.posInf val d = \
       Real.isFinite Real.maxFinite val e = Real.isFinite Real.minPos val \
       f = Real.isFinite Real.negInf val g = Real.isFinite Real.nan val h = \
       F32.isNan (F32.fromBits 0wxFF800001) val i = F32.isFinite \
       F32.posInf",
      [ "a = true"; "b = true"; "c = false"; "d = true"; "e = true";
        "f = false"; "g = false"; "h = true"; "i = false" ] );
    ( "val a = Real.signBit ~0.0 val b = Real.signBit 0.0 val c = \
       Real.signBit Real.negInf val d = Real.signBit (Real.fromBits \
       0wxFFF8000000000000) val e = Real.signBit Real.nan val f = \
       F32.signBit (~0.0 : f32) val g = F32.signBit F32.minPos",
      [ "a = true"; "b = false"; "c = true"; "d = true"; "e = false";
        "f = true"; "g = false" ] );
    ( "val a = Real.min (1.0, Real.nan) val b = Real.min (Real.nan, 1.0) \
       val c = Real.max (Real.nan, 2.0) val d = Real.min (1.0, 2.0) val e = \
       Real.max (1.0, 2.0) val f = Real.isNan (Real.max (Real.nan, \
       Real.nan)) val g = F32.min (2.0, F32.nan)",
      [ "a = Real.fromBits 0wx3FF0000000000000";
        "b = Real.fromBits 0wx3FF0000000000000";
        "c = Real.fromBits 0wx4000000000000000";
        "d = Real.fromBits 0wx3FF0000000000000";
        "e = Real.fromBits 0wx4000000000000000";
        "f = true";
        "g = F32.fromBits 0wx40000000" ] );
    (* Of two NaNs the first comes back, and so does the first of two
       equal zeros. *)
    ( "val a = Real.min (Real.nan, Real.fromBits 0wxFFF8000000000001) val b = \
       Real.max (Real.fromBits 0wxFFF8000000000001, Real.nan) val c = \
       Real.min (0.0, ~0.0) val d = Real.min (~0.0, 0.0) val e = Real.max \
       (0.0, ~0.0) val f = Real.max (~0.0, 0.0) val g = F32.min (F32.fromBits \
       0wxFFC00001, F32.nan)",
      [ "a = Real.fromBits 0wx7FF8000000000000";
        "b = Real.fromBits 0wxFFF8000000000001";
        "c = Real.fromBits 0wx0000000000000000";
        "d = Real.fromBits 0wx8000000000000000";
        "e = Real.fromBits 0wx0000000000000000";
        "f = Real.fromBits 0wx8000000000000000";
        "g = F32.fromBits 0wxFFC00001" ] ) ]

(* [min] and [max] compare first and test for a NaN only when neither
   comparison holds, as MLton does.  Each gives the same pattern as a
   definition that tests for a NaN first ([nanFirstMin] and [nanFirstMax]
   below) on every pair of operands but two NaNs. *)
let min_max_operands =
  [ ( "Real",
      [ "Real.nan"; "Real.fromBits 0wxFFF8000000000001"; "0.0"; "~0.0"; "1.0";
        "~2.5"; "Real.posInf"; "Real.negInf"; "Real.minPos" ] );
    ( "F32",
      [ "F32.nan"; "F32.fromBits 0wxFFC00001"; "(0.0 : f32)"; "(~0.0 : f32)";
        "(1.0 : f32)"; "(~2.5 : f32)"; "F32.posInf"; "F32.negInf";
        "F32.minPos" ] ) ]

let min_max_nan_first (structure, operands) =
  let pairs =
    List.concat_map (fun x -> List.map (fun y -> (x, y)) operands) operands
  in
  let checks =
    List.mapi
      (fun i (x, y) -> Printf.sprintf "val p%d = agree (%s, %s)" i x y)
      pairs
  in
  let program =
    String.concat
      "\n"
      ([ Printf.sprintf
           "fun nanFirstMin (x, y) = if %s.isNan x then y else if %s.isNan y then \
            x else if y < x then y else x"
           structure
           structure;
         Printf.sprintf
           "fun nanFirstMax (x, y) = if %s.isNan x then y else if %s.isNan y then \
            x else if x < y then y else x"
           structure
           structure;
         Printf.sprintf "fun same (a, b) = %s.toBits a = %s.toBits b" structure
           structure;
         Printf.sprintf
           "fun agree (x, y) = (%s.isNan x andalso %s.isNan y) orelse (same \
            (%s.min (x, y), nanFirstMin (x, y)) andalso same (%s.max (x, y), \
            nanFirstMax (x, y)))"
           structure
           structure
           structure
           structure ]
      @ checks)
  in
  Alcotest.test_case (structure ^ " min and max") `Quick (fun () ->
      Alcotest.check
        (Alcotest.list Alcotest.string)
        structure
        (List.mapi (fun i _ -> Printf.sprintf "p%d = true" i) pairs)
        (run program
        |> List.filter (fun line -> not (String.ends_with ~suffix:" = fn" line))
        ))

(* [toBits] and [fromBits] keep the whole pattern, a NaN's payload and a
   signaling NaN's included. *)
let float_bits =
  [ ( "val a = Real.toBits (Real.fromBits 0wx7FF0000000000001) val b = \
       Real.toBits (Real.fromBits 0wxFFF8000000000001) val c = F32.toBits \
       (F32.fromBits 0wxFFC12345) val d = Real.toBits ~0.0 val e = \
       F32.toBits (~ (F32.fromBits 0wx7F800001))",
      [ "a = 9218868437227405313"; "b = 18444492273895866369";
        "c = 4290847557"; "d = 9223372036854775808"; "e = 4286578689" ] ) ]

(* From an integer: rounded once to nearest with ties to even, directly
   into the format.  2^24 + 1 and 2^24 + 3 are ties in [f32], 2^53 + 1
   and 2^53 + 3 in [real].  2^53 + 2^29 + 1 rounds up to 2^53 + 2^30 in
   [f32]; through binary64 it would first become the tie 2^53 + 2^29 and
   then 2^53. *)
let integer_to_float =
  [ ( "val a = Real.fromInt 0 val b = Real.fromInt ~1 val c = real \
       2147483647 val d = real ~2147483648 val e = Real.fromLargeInt \
       9007199254740993 val f = Real.fromLargeInt 9007199254740995 val g = \
       Real.fromLargeInt 9223372036854775807 val h = Real.fromLargeInt \
       ~9223372036854775808",
      [ "a = Real.fromBits 0wx0000000000000000";
        "b = Real.fromBits 0wxBFF0000000000000";
        "c = Real.fromBits 0wx41DFFFFFFFC00000";
        "d = Real.fromBits 0wxC1E0000000000000";
        "e = Real.fromBits 0wx4340000000000000";
        "f = Real.fromBits 0wx4340000000000002";
        "g = Real.fromBits 0wx43E0000000000000";
        "h = Real.fromBits 0wxC3E0000000000000" ] );
    ( "val a = F32.fromInt 16777217 val b = F32.fromInt 16777219 val c = \
       F32.fromInt 2147483647 val d = F32.fromInt ~16777217 val e = \
       F32.fromLargeInt 9007199791611905 val f = F32.fromLargeInt \
       ~9223372036854775808",
      [ "a = F32.fromBits 0wx4B800000";
        "b = F32.fromBits 0wx4B800002";
        "c = F32.fromBits 0wx4F000000";
        "d = F32.fromBits 0wxCB800000";
        "e = F32.fromBits 0wx5A000001";
        "f = F32.fromBits 0wxDF000000" ] ) ]

(* To an integer by each rounding; [round] breaks a tie toward the even
   integer, and 0.49999999999999994, the float below 0.5, rounds to 0.
   A NaN, an infinity and a value outside [int] fault with [Overflow]. *)
let float_to_integer =
  [ ( "val a = floor 2.5 val b = ceil 2.5 val c = trunc 2.5 val d = round \
       2.5 val e = round 3.5 val f = floor ~2.5 val g = ceil ~2.5 val h = \
       trunc ~2.5 val i = round ~2.5 val j = round 0.49999999999999994 val \
       k = round ~0.5 val l = floor ~0.0 val m = round 1.5",
      [ "a = 2"; "b = 3"; "c = 2"; "d = 2"; "e = 4"; "f = ~3"; "g = ~2";
        "h = ~2"; "i = ~2"; "j = 0"; "k = 0"; "l = 0"; "m = 2" ] );
    ( "val a = floor Real.minPos val b = ceil Real.minPos val c = floor (~ \
       Real.minPos) val d = ceil (~ Real.minPos) val e = round Real.minPos \
       val f = trunc 2147483647.9 val g = ceil ~2147483648.5 val h = trunc \
       ~2147483648.9 val i = round ~2147483648.5 val j = F32.round (2.5 : \
       f32) val k = F32.trunc (~2147483648.0 : f32) val l = F32.ceil \
       F32.minPos",
      [ "a = 0"; "b = 1"; "c = ~1"; "d = 0"; "e = 0"; "f = 2147483647";
        "g = ~2147483648"; "h = ~2147483648"; "i = ~2147483648"; "j = 2";
        "k = ~2147483648"; "l = 1" ] );
    ("val a = floor 2147483648.0", [ "fault Overflow" ]);
    ("val a = ceil 2147483647.5", [ "fault Overflow" ]);
    ("val a = floor ~2147483648.5", [ "fault Overflow" ]);
    ("val a = round 2147483647.5", [ "fault Overflow" ]);
    ("val a = trunc Real.maxFinite", [ "fault Overflow" ]);
    ("val a = floor Real.nan", [ "fault Overflow" ]);
    ( "val a = round (Real.fromBits 0wxFFF0000000000001)",
      [ "fault Overflow" ] );
    ("val a = ceil Real.posInf", [ "fault Overflow" ]);
    ("val a = trunc Real.negInf", [ "fault Overflow" ]);
    ("val a = F32.floor F32.nan", [ "fault Overflow" ]);
    ("val a = F32.trunc (2147483648.0 : f32)", [ "fault Overflow" ]) ]

(* Between the formats: [f32] to [real] is exact and makes every NaN the
   canonical one; [real] to [f32] rounds once, ties to even, and gives an
   infinity exactly when the rounded value overflows.  0x47EFFFFFF0000000
   is the midpoint between the largest [f32] and 2^128, a tie that rounds
   to the even 2^128 and so to the infinity; 0x47EFFFFFE0000001 lies just
   above the largest [f32] and rounds down to it.  0x3FF0000010000000 is
   1 + 2^-24, the tie between 1 and the next [f32], and 0x3FF0000030000000
   the next tie up; 0x3690000000000000 is 2^-150, half the least
   subnormal. *)
let float_formats =
  [ ( "val a = F32.toLarge (F32.fromBits 0wx7FC00001) val b = F32.toLarge \
       (F32.fromBits 0wxFF800001) val c = F32.toLarge F32.minPos val d = \
       F32.toLarge (~0.0 : f32) val e = F32.toLarge F32.maxFinite val f = \
       Real.toLarge 1.5",
      [ "a = Real.fromBits 0wx7FF8000000000000";
        "b = Real.fromBits 0wx7FF8000000000000";
        "c = Real.fromBits 0wx36A0000000000000";
        "d = Real.fromBits 0wx8000000000000000";
        "e = Real.fromBits 0wx47EFFFFFE0000000";
        "f = Real.fromBits 0wx3FF8000000000000" ] );
    ( "val a = F32.fromReal Real.maxFinite val b = F32.fromReal \
       (Real.fromBits 0wx47EFFFFFF0000000) val c = F32.fromReal \
       (Real.fromBits 0wx47EFFFFFEFFFFFFF) val d = F32.fromReal \
       (Real.fromBits 0wx47EFFFFFE0000001) val e = F32.fromReal \
       (Real.fromBits 0wx3FF0000010000000) val f = F32.fromReal \
       (Real.fromBits 0wx3FF0000030000000) val g = F32.fromReal \
       (Real.fromBits 0wx7FF0000000000001) val h = F32.fromReal \
       (Real.fromBits 0wx3690000000000000) val i = F32.fromReal \
       (Real.fromBits 0wx3690000000000001) val j = F32.fromReal ~0.0 val \
       k = F32.fromReal (Real.fromBits 0wxC7EFFFFFF0000000)",
      [ "a = F32.fromBits 0wx7F800000";
        "b = F32.fromBits 0wx7F800000";
        "c = F32.fromBits 0wx7F7FFFFF";
        "d = F32.fromBits 0wx7F7FFFFF";
        "e = F32.fromBits 0wx3F800000";
        "f = F32.fromBits 0wx3F800002";
        "g = F32.fromBits 0wx7FC00000";
        "h = F32.fromBits 0wx00000000";
        "i = F32.fromBits 0wx00000001";
        "j = F32.fromBits 0wx80000000";
        "k = F32.fromBits 0wxFF800000" ] ) ]

(* A fault inside Basis code is reported where the Basis faults, in the
   Basis file that holds it; the declaration that ran into it is the
   program's. *)
let positions =
  [ ( "val s = foldl op + 0 [2147483647, 1]",
      [ "fault Overflow at basis/list.sml:119:47, in the declaration at \
         test.sml:1:1" ] );
    ( "val a = List.nth ([1], 1)",
      [ "fault Bounds at basis/list.sml:181:15, in the declaration at \
         test.sml:1:1" ] );
    ( "val a = List.hd ([] : int list)",
      [ "fault Bounds at basis/list.sml:192:15, in the declaration at \
         test.sml:1:1" ] );
    ( "val a = List.tl ([] : int list)",
      [ "fault Bounds at basis/list.sml:195:15, in the declaration at \
         test.sml:1:1" ] );
    ( "val a = List.last ([] : int list)",
      [ "fault Bounds at basis/list.sml:198:17, in the declaration at \
         test.sml:1:1" ] );
    ( "val a = valOf (NONE : int option)",
      [ "fault Bounds at basis/option.sml:10:20, in the declaration at \
         test.sml:1:1" ] );
    ( "val a = Char.chr ~1",
      [ "fault Overflow at basis/char.sml:22:23, in the declaration at \
         test.sml:1:1" ] );
    (* [General.unreachable] faults where the program applies it, in the
       program's file: it is the primitive, not a function of the Basis
       whose body faults in basis/general.sml. *)
    ( "val n = 3\nval _ =\n  case n of\n    3 => ()\n\
      \  | _ => General.unreachable ()\n",
      [ "n = 3" ] );
    ( "val n = 4\nval _ =\n  case n of\n    3 => ()\n\
      \  | _ => General.unreachable ()\n",
      [ "n = 4";
        "fault Unreachable at test.sml:5:10, in the declaration at \
         test.sml:2:1" ] ) ]

(* Typing: [~] and [abs] default to [int]; [abs] is refused on an
   unsigned type with the replacement named; the structure [Primitive]
   is the Basis's alone. *)
let typed_as text =
  match Basis_fixture.infer (parse_exn text) with
  | Error error -> "refused: " ^ Type_error.describe error
  | Ok typed ->
      String.concat "; "
        (List.concat_map typed_binders (Basis_fixture.program_part typed))

let typing_cases =
  [ ("fun f x = ~ x", "f : int -> int");
    ("fun g x = abs x", "g : int -> int");
    ("fun h (x : u16) = ~ x", "h : u16 -> u16");
    ( "val a = abs (0w1 : u8)",
      "refused: test.sml:1:14: `abs` at test.sml:1:9 does not apply \
       to u8; an unsigned value is its own absolute value: use the value \
       itself" );
    ( "val f = Primitive.quotI32",
      "refused: test.sml:1:9: this structure name is not bound" );
    ( "val n = Primitive.boundsFault ()",
      "refused: test.sml:1:9: this structure name is not bound" );
    ( "val n = Primitive.unreachableFault ()",
      "refused: test.sml:1:9: this structure name is not bound" );
    ( "val a = U8.fromLarge 0w1",
      "refused: test.sml:1:9: this name is not bound; an unsigned \
       structure has no `fromLarge`, because SML's keeps the low bits: \
       `truncate` does that" );
    ( "val a = fromLarge 1",
      "refused: test.sml:1:9: this name is not bound" );
    ( "fun f (x : u64) = U64.fromLarge x",
      "refused: test.sml:1:19: this name is not bound; an unsigned \
       structure has no `fromLarge`, because SML's keeps the low bits: \
       `truncate` does that" );
    ( "val a = Real.compare (1.0, 2.0)",
      "refused: test.sml:1:9: this name is not bound; `Real.compare` is \
       not offered, since it fails on a NaN: `Real.compareReal` cannot, \
       and its result includes `IEEEReal.UNORDERED`" );
    ( "val a = F32.compare",
      "refused: test.sml:1:9: this name is not bound; `F32.compare` is not \
       offered, since it fails on a NaN: `F32.compareReal` cannot, and its \
       result includes `IEEEReal.UNORDERED`" );
    ( "fun s (x : real) = F64.sign x",
      "refused: test.sml:1:20: this name is not bound; `F64.sign` is not \
       offered, since it fails on a NaN: `F64.compareReal (x, 0.0)` \
       cannot, and gives `EQUAL` for either zero and `UNORDERED` for a \
       NaN; `F64.signBit` reads the sign of the representation, which a \
       zero has too" );
    ( "val a = F32.sign",
      "refused: test.sml:1:9: this name is not bound; `F32.sign` is not \
       offered, since it fails on a NaN: `F32.compareReal (x, 0.0)` \
       cannot, and gives `EQUAL` for either zero and `UNORDERED` for a \
       NaN; `F32.signBit` reads the sign of the representation, which a \
       zero has too" );
    ( "val a = F32.fromLarge 1.0",
      "refused: test.sml:1:9: this name is not bound; `F32.fromLarge` is \
       not offered, since SML's takes a rounding mode and only rounding to \
       nearest exists: `F32.fromReal` rounds a `real` into `f32`" );
    ("val a = Int.compare (1, 2)", "a : order");
    ( "val a = M.compare",
      "refused: test.sml:1:9: this structure name is not bound" );
    ( "fun s (x : f32) = F32.compareReal (x, 0.0)",
      "s : f32 -> real_order" );
    ( "fun t (x : real) = Real.compareReal (x, 0.0)",
      "t : real -> real_order" ) ]

(* The Basis cannot re-export the structure [Primitive]: a Basis that
   opens it is a defect of the compiler, refused while it elaborates. *)
let reexport_refused () =
  match Infer.program ~basis:(parse_exn "open Primitive") [] with
  | Ok _ | Error _ -> Alcotest.fail "a Basis opening Primitive was accepted"
  | exception Internal_error.Stop _ -> ()

let typing_case (text, expected) =
  Alcotest.test_case text `Quick (fun () ->
      Alcotest.(check string) text expected (typed_as text))

let () =
  Alcotest.run
    "basis"
    [ ("types", [ Alcotest.test_case "every binder" `Quick basis_types ]);
      ("General", List.map case general);
      ("Bool", List.map case bool);
      ("Option", List.map case option);
      ("Result", List.map case result);
      ("List", List.map case list);
      ("ListPair", List.map case list_pair);
      ("Vector", List.map case vector);
      ("List.sort against insertion", List.map sort_case sort_against_insertion);
      ("integers", List.map case integer);
      ("conversions", List.map case conversions_and_division);
      ("truncate and large", List.map case large);
      ("toBits and fromBits", List.map case bit_patterns);
      ("bits", List.map case bits);
      ("signs", List.map case signs);
      ("Char", List.map case char);
      ("String", List.map case texts);
      ("String.fromBytes against OCaml", [ case utf_8 ]);
      ("String.fromBytes against the runtime", [ case utf_8_digest ]);
      ("String.compare against OCaml", [ case string_order ]);
      ("float constants", List.map case float_constants);
      ("float equality", List.map case float_equality);
      ("float classification", List.map case float_classification);
      ("float min and max", List.map min_max_nan_first min_max_operands);
      ("float bits", List.map case float_bits);
      ("integer to float", List.map case integer_to_float);
      ("float to integer", List.map case float_to_integer);
      ("float formats", List.map case float_formats);
      ("partial lists", List.map case partial_lists);
      ("against the textbook", List.map textbook_case against_textbook);
      ("callback order", List.map case callback_order);
      ("foldlResult", List.map fold_result_case fold_result);
      ("long lists", List.map long_case long_lists);
      ( "positions",
        List.map position_case positions
        @ [ Alcotest.test_case "two files" `Quick two_files ] );
      ( "typing",
        List.map typing_case typing_cases
        @ [ Alcotest.test_case "no re-export" `Quick reexport_refused ] ) ]
