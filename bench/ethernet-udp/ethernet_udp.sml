(* ethernet-udp: a station that answers UDP datagrams, from the Ethernet
   frame up.

   main () runs the benchmark [iterations] times and returns ~1338597408, the
   check value, or the first result that differs from it. One iteration makes
   18 frames, 8 sound and 10 with something wrong or unusual, takes them 10
   times and gives a checksum of the answers and of the reasons for refusing
   the others. *)

val iterations = 1

(* An address: the station's on its link, its internet address and a port. *)
datatype address = Address of {mac : u64, ip : u32, port : u16}

(* The internet checksum of RFC 1071: the ones' complement of the ones'
   complement sum of the 16-bit words.  [sumBytes] adds the words of a byte
   string to a sum, an odd last byte as the high byte of a word; sums are
   folded to 16 bits only at the end, which leaves room for more than any
   frame holds. *)
fun sumBytes (b : local bytes, sum) =
  case b of
    <<x:u16, rest:bytes>> => sumBytes (rest, sum + U16.toInt x)
  | <<x:u8, _:bytes>> => sum + U8.toInt x * 256
  | <<>> => sum

fun addWord (x, sum) =
  sum + U32.toInt (U32.shiftRight (x, 0w16)) + U32.toInt (U32.andb (x, 0wxFFFF))

fun fold sum =
  if sum > 0xFFFF then fold (sum div 65536 + sum mod 65536) else sum

(* A run of bytes that holds its own checksum adds up to this. *)
val sound = 0xFFFF

fun checksum sum = U16.fromInt (0xFFFF - fold sum)

(* The sum of what a UDP checksum covers beside the datagram: the two
   internet addresses, the protocol and the length. *)
fun sumPseudoHeader (source, target, length) =
  addWord (source, addWord (target, 17 + length))

(* The IPv4 header of [words] 32-bit words before a UDP datagram, its
   checksum given. *)
fun header (r, Address {ip = source, ...}, Address {ip = target, ...},
    words, options, length, check) =
  Bytes.buildIn (r,
    <<4:u4, (U8.fromInt words):u4, 0:u8,
      (U16.fromInt length):u16, 0:u16, 0:u1, 1:u1, 0:u14,
      64:u8, 17:u8, check:u16, source:u32, target:u32, options:bytes>>)

(* The frame that carries count and the [size] bytes of data in a UDP
   datagram, padded to the 60 bytes an Ethernet frame has at least. *)
fun makeFrame (from, to, words, options, count, data : local bytes, size) =
  let
    val Address {mac = fromMac, ip = source, port = fromPort} = from
    val Address {mac = toMac, ip = target, port = toPort} = to
    val length = 8 + 4 + size
    val total = words * 4 + length
    val padding = if total < 46 then 46 - total else 0
    val sum =
      sumPseudoHeader (source, target, length)
      + U16.toInt fromPort + U16.toInt toPort + length
    val check = checksum (sumBytes (data, addWord (count, sum)))
    (* A checksum of 0 says that there is none, so 0 goes as its other form. *)
    val check = if check = 0w0 then 0wxFFFF else check
  in
    region r limit 256 in
      let
        val blank = header (r, from, to, words, options, total, 0w0)
        val whole =
          header (r, from, to, words, options, total,
            checksum (sumBytes (blank, 0)))
      in
        Bytes.buildHeap
          <<toMac:u48, fromMac:u48, 0x0800:u16, whole:bytes,
            fromPort:u16, toPort:u16, (U16.fromInt length):u16, check:u16,
            count:u32, data:bytes, _:pad(8 * padding)>>
      end
    end
  end

datatype refusal =
    Short         (* ends inside a header *)
  | NotOurs       (* for another station or port *)
  | WrongType     (* not a whole UDP datagram over IPv4 *)
  | BadLength     (* a length field that cannot be true *)
  | BadChecksum

datatype outcome = Answer of bytes | Refused of refusal

val noBytes = Bytes.buildHeap <<>>

(* The three layers.  Each takes its header off and hands the rest to the
   next; the answer to a datagram is its payload behind the count of the
   answers so far, sent back to where it came from. *)

fun takeDatagram (host, mac, ip, datagram : local bytes, count) =
  let val Address {port = ours, ip = target, ...} = host in
    case datagram of
      <<port:u16, ^ours:u16, length:u16, check:u16,
        data:bytes(length - 8), _:bytes>> =>
        let
          val length = U16.toInt length
          fun sum () =
            sumBytes (data,
              sumPseudoHeader (ip, target, length)
              + U16.toInt port + U16.toInt ours + length + U16.toInt check)
        in
          if check = 0w0 orelse fold (sum ()) = sound then
            let
              val peer = Address {mac = mac, ip = ip, port = port}
              val size = length - 8
            in
              Answer (makeFrame (host, peer, 5, noBytes, count, data, size))
            end
          else Refused BadChecksum
        end
    | <<_:u16, ^ours:u16, _:u32, _:bytes>> => Refused BadLength
    | <<_:u64, _:bytes>> => Refused NotOurs
    | _ => Refused Short
  end

(* The sum of an IPv4 header: 20 bytes and the options.  The packet has those
   20 bytes, so the last clause is never reached. *)
fun sumHeader (packet : local bytes, options : local bytes) =
  case packet of
    <<fixed:bytes(20), _:bytes>> => sumBytes (options, sumBytes (fixed, 0))
  | _ => 0

fun takePacket (host, mac, packet : local bytes, count) =
  let val Address {ip = ours, ...} = host in
    case packet of
      <<4:u4, words:u4, _:u8, total:u16, _:u16, _:u2, 0:u14, _:u8, 17:u8, _:u16,
        source:u32, ^ours:u32, options:bytes(words * 4 - 20),
        datagram:bytes(total - words * 4), _:bytes>> =>
        if fold (sumHeader (packet, options)) = sound then
          takeDatagram (host, mac, source, datagram, count)
        else Refused BadChecksum
    | <<4:u4, _:u44, _:u2, 0:u14, _:u8, 17:u8, _:u48, ^ours:u32, _:bytes>> =>
        Refused BadLength
    | <<4:u4, _:u44, _:u2, 0:u14, _:u8, 17:u8, _:u48, _:u32, _:bytes>> =>
        Refused NotOurs
    | <<_:bytes(20), _:bytes>> => Refused WrongType
    | _ => Refused Short
  end

fun takeFrame (host, frame : local bytes, count) =
  let val Address {mac = ours, ...} = host in
    case frame of
      <<^ours:u48, mac:u48, 0x0800:u16, packet:bytes>> =>
        takePacket (host, mac, packet, count)
    | <<^ours:u48, _:u48, _:u16, _:bytes>> => Refused WrongType
    | <<_:bytes(14), _:bytes>> => Refused NotOurs
    | _ => Refused Short
  end

(* The addresses are of the ranges set aside for documentation and for
   local use. *)
val host = Address {mac = 0wx020000000001, ip = 0wxC0000201, port = 0w7}
val peer = Address {mac = 0wx0200000000FE, ip = 0wxC6336417, port = 0w49152}

(* [words] 32-bit words of a linear congruential generator before [made]. *)
fun randomBytes (0, _, made) = Bytes.concatHeap made
  | randomBytes (words, x, made) =
      randomBytes (words - 1, x * 0w1664525 + 0w1013904223,
        Bytes.buildHeap <<x:u32>> :: made)

(* The nth sound frame: 24 n bytes of data and one more when n is odd, and
   IPv4 options in every third. *)
fun request n =
  let
    val count = U32.fromInt n
    val odd = n mod 2
    val last = if odd = 1 then [Bytes.buildHeap <<0xA5:u8>>] else []
    val data = randomBytes (6 * n, count, last)
    val (words, options) =
      if n mod 3 = 2 then (6, Bytes.buildHeap <<0x01010100:u32>>)
      else (5, noBytes)
  in makeFrame (peer, host, words, options, count, data, 24 * n + odd) end

(* The first n bytes of a frame, and the frame with another 16-bit word
   behind them.  A pattern takes a length only from its own subject, so n is
   put before the frame.  Every n is inside its frame, so the last clauses
   are never reached. *)

fun cut (frame, n : u16) =
  case Bytes.buildHeap <<n:u16, frame:bytes>> of
    <<size:u16, front:bytes(size), _:bytes>> => Bytes.buildHeap <<front:bytes>>
  | _ => frame

fun patch (frame, n : u16, word : u16) =
  case Bytes.buildHeap <<n:u16, frame:bytes>> of
    <<size:u16, front:bytes(size), _:u16, back:bytes>> =>
      Bytes.buildHeap <<front:bytes, word:u16, back:bytes>>
  | _ => frame

fun makeFrames () =
  let
    val frame = request 4
  in
    [request 0, request 1, request 2, request 3, frame,
     cut (frame, 0w10),               (* inside the Ethernet header *)
     cut (frame, 0w30),               (* inside the IPv4 header *)
     patch (frame, 0w4, 0w2),         (* another station *)
     patch (frame, 0w12, 0wx0806),    (* not IPv4 *)
     request 5,
     patch (frame, 0w22, 0wx4006),    (* TCP *)
     patch (frame, 0w16, 0w1400),     (* a packet longer than its frame *)
     patch (frame, 0w24, 0w0),        (* a wrong IPv4 checksum *)
     request 6,
     patch (frame, 0w38, 0w7),        (* a datagram shorter than its header *)
     patch (frame, 0w50, 0w0),        (* damaged data *)
     patch (frame, 0w40, 0w0),        (* no UDP checksum *)
     request 7]
  end

fun mix (sum, x : word) = sum * 0w31 + x

fun mixBytes (b : local bytes, sum) =
  case b of
    <<x:u32, rest:bytes>> => mixBytes (rest, mix (sum, x))
  | <<x:u8, rest:bytes>> => mixBytes (rest, mix (sum, U32.fromInt (U8.toInt x)))
  | <<>> => sum

fun code Short = 0w1
  | code NotOurs = 0w2
  | code WrongType = 0w3
  | code BadLength = 0w4
  | code BadChecksum = 0w5

fun benchmark () =
  let
    val frames = makeFrames ()
    fun take ([], count, sum) = (count, sum)
      | take (frame :: rest, count, sum) =
          case takeFrame (host, frame, count) of
            Answer answer => take (rest, count + 0w1, mixBytes (answer, sum))
          | Refused refusal => take (rest, count, mix (sum, code refusal))
    fun repeat (0, count, sum) = mix (sum, count)
      | repeat (n, count, sum) =
          let val (count, sum) = take (frames, count, sum)
          in repeat (n - 1, count, sum) end
  in Int.fromBits (repeat (10, 0w0, 0w0)) end

val check = ~1338597408

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
