(* The test side of the SML/NJ oracle: the fault mapping,
   the printers of observations and the framing of answers.  It loads
   after the shim and the structure Frame that Smlnj_oracle writes (the
   markers its reader looks for), and before the Basis, so every name
   here is SML/NJ's own.

   An observation is the outcome of one application, a value or a fault,
   and the arguments of the callbacks it made, in order.  [observe]
   writes it as one answer through Frame.write, with the status
   "complete", or "unmapped" for an exception the mapping does not
   know. *)

structure Oracle = struct
  (* The one fault mapping, where SML raises: from an exception that escapes
     to the fault it stands for.  Shim.Fault is the Basis's own fault, raised
     by a primitive; Narrowed is an int outside 32 bits (below).  `Size` maps
     to `Bounds`: the inputs reach it only through a negative length.
     `Domain` is a fault only from a conversion, which [conversion] marks.
     Any other exception is no fault, and its case is a disagreement. *)
  exception Narrowed

  fun fault (Shim.Fault name) = SOME name
    | fault Narrowed = SOME "Overflow"
    | fault Subscript = SOME "Bounds"
    | fault Size = SOME "Bounds"
    | fault Empty = SOME "Bounds"
    | fault Option = SOME "Bounds"
    | fault ListPair.UnequalLengths = SOME "Bounds"
    | fault Overflow = SOME "Overflow"
    | fault Chr = SOME "Overflow"
    | fault Div = SOME "DivideByZero"
    | fault _ = NONE

  (* SML's conversion [f] to an integer: `Domain`, which SML raises on a
     NaN, is `Overflow` here, as SMLMicro maps it from a conversion. *)
  fun conversion f x = f x handle Domain => raise Overflow

  (* Printers: one text per value, the same for both sides.  [int] reads
     an `i32`, SML/NJ's 63-bit int in the shim: a value outside 32 bits is
     one SMLMicro faults with Overflow on producing, so it raises Narrowed. *)
  fun int n =
    if n < ~2147483648 orelse 2147483647 < n then raise Narrowed
    else if n < 0 then "-" ^ Int.toString (~ n)
    else Int.toString n
  fun i64 n = String.map (fn #"~" => #"-" | c => c) (Int64.toString n)
  fun word8 w = "0x" ^ Word8.toString w
  fun word32 w = "0x" ^ Word32.toString w
  fun word64 w = "0x" ^ Word64.toString w
  fun bool b = if b then "true" else "false"
  fun char c = "#" ^ Int.toString (Char.ord c)
  fun string s = "\"" ^ String.toString s ^ "\""
  (* [utf8 s] is [s], or the fault of a text that would not be UTF-8. *)
  fun utf8 s =
    let
      fun ok [] = true
        | ok (c :: rest) =
            let
              val n = Char.ord c
              fun follow (count, least) =
                let
                  fun go (0, value, rest) =
                        value >= least andalso value <= 0x10FFFF
                        andalso not (value >= 0xD800 andalso value <= 0xDFFF)
                        andalso ok rest
                    | go (_, _, []) = false
                    | go (k, value, c :: rest) =
                        Char.ord c div 64 = 2
                        andalso go (k - 1, value * 64 + Char.ord c mod 64, rest)
                in
                  go (count, n mod (if count = 1 then 32 else if count = 2 then 16 else 8), rest)
                end
            in
              if n < 128 then ok rest
              else if n < 192 then false
              else if n < 224 then follow (1, 0x80)
              else if n < 240 then follow (2, 0x800)
              else if n < 248 then follow (3, 0x10000)
              else false
            end
    in
      if ok (String.explode s) then s else raise Shim.Fault "Bounds"
    end
  (* The text of a float in SMLMicro's form [form], which [convert] gives
     as SML/NJ's.  The general form writes two or more digits of which the
     first is the third decimal place without an exponent, as the Basis's
     [gcvt] does, where SML/NJ writes 1.2E~3. *)
  fun fmt convert form =
    let
      val form = convert form
      val write = Real.fmt form
      val general = case form of StringCvt.GEN _ => true | _ => false
      fun plain text =
        "0.00" ^ String.translate (fn #"." => "" | c => str c) (String.substring (text, 0, size text - 3))
      fun respelled text =
        if String.isPrefix "~" text then "~" ^ respelled (String.extract (text, 1, NONE))
        else if String.isSuffix "E~3" text andalso String.isSubstring "." text then plain text
        else text
    in
      fn x => if general then respelled (write x) else write x
    end
  fun unit () = "()"
  fun list show xs = "[" ^ String.concatWith "," (List.map show xs) ^ "]"
  fun option _ NONE = "NONE"
    | option show (SOME x) = "SOME " ^ show x
  fun vector show v =
    "#[" ^ String.concatWith "," (Vector.foldr (fn (x, l) => show x :: l) [] v)
    ^ "]"
  fun array show a =
    "[|" ^ String.concatWith "," (Array.foldr (fn (x, l) => show x :: l) [] a)
    ^ "|]"

  (* A real by its exact binary64 encoding, sixteen hex digits, most
     significant byte first; every NaN alike. *)
  fun hexByte b =
    StringCvt.padLeft #"0" 2 (Word8.fmt StringCvt.HEX b)
  fun bytes b =
    Word8Vector.foldr (fn (b, s) => hexByte b ^ s) "" b
  fun real r =
    if Real.isNan r then "nan"
    else
      bytes (PackReal64Big.toBytes r)

  (* [bits hex] is the real whose encoding is the sixteen hex digits
     [hex], most significant first: how a case writes a real, NaN
     payloads and signed zeros included. *)
  fun bits hex =
    let
      fun byte i =
        case StringCvt.scanString (Word8.scan StringCvt.HEX)
               (String.substring (hex, 2 * i, 2)) of
          SOME b => b
        | NONE => raise Fail ("Oracle.bits: " ^ hex)
    in
      PackReal64Big.fromBytes (Word8Vector.tabulate (8, byte))
    end

  (* What an unqualified name the Basis must define has before it does:
     no binding's type, so a pairing checked against it fails to load. *)
  datatype unbound = Unbound

  (* The arguments the current case's callbacks saw, latest first. *)
  val calls : string list ref = ref []

  (* A printer of the state of each ref and array the current case's
     arguments built, in the order they were built. *)
  val built : (unit -> string) list ref = ref []

  (* [array' show a] is [a], whose contents after the call are observed. *)
  fun array' show a = (built := (fn () => array show a) :: !built; a)

  (* [ref' show r] is [r], whose contents after the call are observed. *)
  fun ref' show r = (built := (fn () => "ref " ^ show (!r)) :: !built; r)

  (* [callback show f] is [f], recording each argument it is applied to. *)
  fun callback show f x = (calls := show x :: !calls; f x)

  (* [pick key show choices x] is the choice of [choices] that a hash of
     [key] and [x] as [show] writes it selects: a generated callback's
     answer, a function of its argument alone, so both sides' callbacks
     answer alike for alike arguments. *)
  fun pick key show choices x =
    let
      fun step (c, h) = (h * 31 + Char.ord c) mod 1000003
      val h = List.foldl step 7 (String.explode (key ^ show x))
    in
      List.nth (choices, h mod List.length choices)
    end

  datatype 'a result = Value of 'a | Raised of exn

  (* Applies [thunk], writes its observation as the answer of case [label].
     The printer runs outside the handler of [thunk]: Narrowed is the one
     exception it raises by design, and any other escapes, leaving the
     case without an answer. *)
  fun observe label show thunk =
    let
      val () = calls := []
      val () = built := []
      val result = Value (thunk ()) handle e => Raised e
      val state =
        case !built of
          [] => ""
        | printers =>
            "\nstate " ^ String.concatWith ";" (List.map (fn p => p ()) (List.rev printers))
      val (status, observation) =
        case result of
          Value v =>
            (("complete", "value " ^ show v)
             handle Narrowed => ("complete", "fault Overflow"))
        | Raised e =>
            (case fault e of
               SOME name => ("complete", "fault " ^ name)
             | NONE => ("unmapped", "exception " ^ exnName e))
      val answer =
        observation ^ state ^ "\ncalls " ^ String.concatWith ";" (List.rev (!calls))
    in
      Frame.write (label, status, answer)
    end

  (* [both label show (basis, smlnj) apply] observes [apply basis] as
     the answer [label]/basis and then [apply smlnj] as [label]/smlnj.
     [apply] builds its arguments anew on each call, so each side runs on
     its own copy of equal initial state. *)
  fun both label show (basis, smlnj) apply =
    (observe (label ^ "/basis") show (fn () => apply basis);
     observe (label ^ "/smlnj") show (fn () => apply smlnj))

  (* A generated callback: [pick] over thunks of its answers, each call
     recorded with the callback's key, so which callback ran is observed
     as well as its argument. *)
  fun cb key show choices x =
    (calls := (key ^ " " ^ show x) :: !calls; pick key show choices x ())
end
