type answer = Value of int | Fault of Isa.fault

type run = { capacity : int; answer : answer; contents : string }

type program = {
  name : string;
  text : string;
  runs : run list;
}

(* A digit for each outcome: 0 for a commit, 1 and 2 for the refusals. *)
let outcome_text =
  "fun code (r : (unit, Buffer.buildError) result) =\n\
  \  case r of Ok () => 0 | Err Buffer.TooLarge => 1 | Err Buffer.Full => 2\n"

let program name runs text =
  { name; text = outcome_text ^ text; runs }

let ends capacity value contents = { capacity; answer = Value value; contents }
let faults capacity fault contents = { capacity; answer = Fault fault; contents }

(* The bytes 0 to n - 1. *)
let counted n = String.init n (fun i -> Char.chr (i land 255))

let programs =
  [ program "appends up to the last byte and past it"
      [ ends 4 122 "\x01\x02\x03\x04"; ends 0 11111 ""; ends 3 2102 "\x01\x02\x06" ]
      "fun main (w : Buffer.writer) =\n\
      \  let val a = code (Buffer.buildInto (w, <<1:u8, 2:u8>>))\n\
      \      val b = code (Buffer.buildInto (w, <<3:u8, 4:u8>>))\n\
      \      val c = code (Buffer.buildInto (w, <<5:u40>>))\n\
      \      val d = code (Buffer.buildInto (w, <<6:u8>>))\n\
      \      val e = code (Buffer.buildInto (w, <<7:u24>>))\n\
      \  in a * 10000 + b * 1000 + c * 100 + d * 10 + e end\n";
    program "fields across byte edges, both byte orders"
      [ ends 9 0 "\xB5\x55\x01\x02\x03\x04\x05\xFF\x7F"; ends 8 1 "" ]
      "fun put (w : Buffer.writer, x : u8, y : u16, z : u64, i : i16) =\n\
      \  Buffer.buildInto (w, <<x:u3, y:u13, z:u40, i:i16le>>)\n\
       fun main (w : Buffer.writer) =\n\
      \  code (put (w, 0w5, 0w5461, 0wx0102030405, 32767))\n";
    program "records until the block is full"
      [ ends 10 3 "\x00\x0F\xFF\x00\x1F\xFE\x00\x2F\xFD"; ends 2 0 "" ]
      "fun fill (w : Buffer.writer, n : int) =\n\
      \  case Buffer.buildInto (w, <<(I16.fromInt n):i12, (I16.fromInt (~1 - n)):i12>>) of\n\
      \    Ok () => fill (w, n + 1)\n\
      \  | Err e => (case e of Buffer.TooLarge => n | Buffer.Full => n)\n\
       fun main (w : Buffer.writer) = fill (w, 0)\n";
    program "an operand that appends to the same writer"
      [ ends 3 0 "\x01\x02\x03"; ends 2 2 "\x01"; ends 1 1 "\x01"; ends 0 1 "" ]
      "fun main (w : Buffer.writer) =\n\
      \  code (Buffer.buildInto (w,\n\
      \    <<(case Buffer.buildInto (w, <<1:u8>>) of Ok () => 2 | Err _ => 9):u8, 3:u8>>))\n";
    program "a field out of range leaves what was committed"
      [ faults 4 Overflow "\x07"; faults 0 Overflow "" ]
      "fun main (w : Buffer.writer) =\n\
      \  let val a = code (Buffer.buildInto (w, <<7:u8>>))\n\
      \      fun wide (n : u8) = Buffer.buildInto (w, <<1:u8, n:u4, 0:u4>>)\n\
      \  in a + code (wide 0w16) end\n";
    program "a destination that appends, before the operands do"
      [ ends 3 0 "\x01\x02\x03"; ends 1 2 "\x01"; ends 0 1 "" ]
      "fun main (w : Buffer.writer) =\n\
      \  let fun put (x : u8) = Buffer.buildInto (w, <<x:u8>>)\n\
      \  in code (Buffer.buildInto ((case put 0w1 of Ok () => w | Err _ => w),\n\
      \       <<(case put 0w2 of Ok () => 3 | Err _ => 9):u8>>)) end\n";
    program "a size that faults after an operand has appended"
      [ faults 3 Divide_by_zero "\x01"; faults 0 Divide_by_zero "" ]
      "fun f (w : Buffer.writer, n : int) =\n\
      \  Buffer.buildInto (w,\n\
      \    <<(case Buffer.buildInto (w, <<1:u8>>) of Ok () => 2 | Err _ => 9):u8,\n\
      \      _:pad(8 div n)>>)\n\
       fun main (w : Buffer.writer) = code (f (w, 0))\n";
    program "a value of no whole byte"
      [ faults 4 Bounds "\x07"; faults 0 Bounds "" ]
      "fun zeros (w : Buffer.writer, n : int) = Buffer.buildInto (w, <<1:u1, _:pad(n)>>)\n\
       fun main (w : Buffer.writer) =\n\
      \  code (Buffer.buildInto (w, <<7:u8>>)) + code (zeros (w, 6))\n";
    program "copies longer than a chunk, at two byte phases"
      [ ends 202 0 (counted 100 ^ "\x01" ^ String.sub (counted 100) 1 98 ^ "\x00\x20\x34");
        ends 201 2 (counted 100) ]
      "fun bytes_from (n : int, l : bytes list) = if n < 0 then Bytes.concatHeap l\n\
      \  else bytes_from (n - 1, Bytes.buildHeap <<(U8.fromInt n):u8>> :: l)\n\
       fun main (w : Buffer.writer) =\n\
      \  let val b = bytes_from (99, [])\n\
      \      val a = code (Buffer.buildInto (w, <<b:bytes>>))\n\
      \      val c = case b of <<_:u8, middle:bytes(98), _:bytes>> =>\n\
      \                  code (Buffer.buildInto (w, <<1:u8, middle:bytes, 0:u4, 2:u8, 3:u8, 4:u4>>))\n\
      \              | _ => 7\n\
      \  in a * 10 + c end\n";
    program "a length the block can never hold, and one of no byte"
      [ ends 2 11000 "\x01\x02"; ends 0 11010 "" ]
      "fun zeros (w : Buffer.writer, n : int) = Buffer.buildInto (w, <<_:pad(n)>>)\n\
       fun main (w : Buffer.writer) =\n\
      \  code (Buffer.buildInto (w, <<_:pad(1073741824)>>)) * 10000\n\
      \  + code (zeros (w, 1073741824)) * 1000 + code (zeros (w, 0)) * 100\n\
      \  + code (Buffer.buildInto (w, <<258:u16>>)) * 10 + code (zeros (w, 0))\n";
    program "values built, a region and a writer between them"
      [ ends 6 0 "\x00\x05\x00\x05\x00\x06"; ends 5 2 "\x00\x05\x00\x05"; ends 1 1 "" ]
      "fun both (w : Buffer.writer, n : int) = region r limit 64 in\n\
      \  let val b = Bytes.buildIn (r, <<(U16.fromInt n):u16>>)\n\
      \      val c = Bytes.buildHeap <<(U16.fromInt (n + 1)):u16>>\n\
      \  in case Buffer.buildInto (w, <<b:bytes, b:bytes>>) of\n\
      \       Ok () => Buffer.buildInto (w, <<c:bytes>>)\n\
      \     | Err e => Err e end end\n\
       fun main (w : Buffer.writer) = code (both (w, 5))\n";
    program "a writer in nodes of a region"
      [ ends 3 0 "\x01\x02\x03"; ends 2 2 "\x01\x02"; ends 0 111 "" ]
      "datatype sink = Shut | Sink of Buffer.writer * sink ref\n\
       fun put (Sink (w, _), n : u8) = code (Buffer.buildInto (w, <<n:u8>>)) | put (Shut, _) = 9\n\
       fun main (w : Buffer.writer) = region r limit 64 in\n\
      \  let val last = ref Shut at r val a = Sink (w, last) at r in\n\
      \    put (a, 0w1) * 100 + put (a, 0w2) * 10 + put (Sink (w, ref Shut) at r, 0w3)\n\
      \  end end\n" ]
