(* The test side of the SML/NJ oracle (design 18): the fault mapping,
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
  (* Design 4, "Where SML raises": the one fault mapping, from an
     exception that escapes to the fault it stands for.  Shim.Fault is
     the Basis's own fault, raised by a primitive; Narrowed is an int
     outside 32 bits (below).  `Size` maps to `Bounds`: the inputs reach
     it only through a negative length (design 18, "What a comparison
     observes").  `Domain` is a fault only from a conversion, which
     [conversion] marks.  Any other exception is no fault, and its case
     is a disagreement. *)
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
     NaN, is `Overflow` here, as design 4 maps it from a conversion. *)
  fun conversion f x = f x handle Domain => raise Overflow

  (* Printers: one text per value, the same for both sides.  [int] reads
     an `i32`, SML/NJ's 63-bit int in the shim: a value outside 32 bits is
     one SMLMicro faults with Overflow on producing, so it raises Narrowed
     (design 18, "Level 1"). *)
  fun int n =
    if n < ~2147483648 orelse 2147483647 < n then raise Narrowed
    else if n < 0 then "-" ^ Int.toString (~ n)
    else Int.toString n
  fun bool b = if b then "true" else "false"
  fun list show xs = "[" ^ String.concatWith "," (List.map show xs) ^ "]"
  fun option _ NONE = "NONE"
    | option show (SOME x) = "SOME " ^ show x
  fun pair (left, right) (x, y) = "(" ^ left x ^ "," ^ right y ^ ")"

  (* The arguments the current case's callbacks saw, latest first. *)
  val calls : string list ref = ref []

  (* [callback show f] is [f], recording each argument it is applied to. *)
  fun callback show f x = (calls := show x :: !calls; f x)

  datatype 'a result = Value of 'a | Raised of exn

  (* Applies [thunk], writes its observation as the answer of case [label].
     The printer runs outside the handler of [thunk]: Narrowed is the one
     exception it raises by design, and any other escapes, leaving the
     case without an answer. *)
  fun observe label show thunk =
    let
      val () = calls := []
      val result = Value (thunk ()) handle e => Raised e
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
        observation ^ "\ncalls " ^ String.concatWith ";" (List.rev (!calls))
    in
      Frame.write (label, status, answer)
    end
end
