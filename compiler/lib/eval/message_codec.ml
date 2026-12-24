(* Message_codec: messages to bytes and back; message_codec.mli states the
   contract.

   Both directions follow one classification of a type, [shape]: a number, a
   byte string, a vector, an address, or fields and constructors that hold
   others.  Read next: Value; Sendable, the check of the types. *)

module Tycon_map = Map.Make (struct
  type t = Types.tycon

  let compare = Types.compare_tycon
end)

type t = {
  declared : (Constructor.t * Types.scheme) list Tycon_map.t;
      (** the constructors of each datatype the program declares *)
  services : string list;
}

(* A message type is one of the program's top level, where every structure's
   declarations stand, so no datatype inside an expression is one. *)
let rec declare declared (dec : Typed_tree.dec) =
  match dec.desc with
  | Datatype declarations ->
      List.fold_left
        (fun declared ({ datatype; constructors } : Typed_tree.datatype_declaration) ->
          Tycon_map.add (Types.Datatype datatype) constructors declared)
        declared declarations
  | Local { hidden; visible } ->
      List.fold_left declare (List.fold_left declare declared hidden) visible
  | Val _ | Fun _ -> declared

let of_program program ~services =
  { declared = List.fold_left declare Tycon_map.empty program; services }

let not_sendable what =
  Internal_error.unlocated ("Eval: a message that holds " ^ what ^ ", which has no bytes")

(* ---- The shape of a type ---- *)

type shape =
  | Integer of Types.integer
  | Float of Types.float_format
  | Char
  | Text
  | Bytes
  | Vector of Types.t
  | Address
  | Reply_address
  | Service
  | Fields of Types.t list
  | Constructors of {
      constructors : Constructor.t list;
      payload : Constructor.t -> Types.t;  (** of a constructor that takes an argument *)
    }

(* The payload in a value of the datatype applied to [args], of a constructor
   of type [scheme]. *)
let payload_of_scheme scheme args =
  match Types.apply (Types.start ()) scheme args with
  | Beyond _ -> Internal_error.unlocated "Eval: a payload type past typing's bounds"
  | Within ty -> (
      match Types.revealed_view ty with
      | Function { domain; _ } -> domain
      | Variable _ | Constructed _ | Tuple _ | Record _ ->
          Internal_error.unlocated "Eval: a constructor with an argument and no function type")

let declared_payload t tycon args con =
  let constructors = Option.value ~default:[] (Tycon_map.find_opt tycon t.declared) in
  match List.find_opt (fun (other, _) -> Constructor.equal con other) constructors with
  | Some (_, scheme) -> payload_of_scheme scheme args
  | None -> Internal_error.unlocated "Eval: a datatype of a message that no declaration makes"

let shape t ty =
  match Types.revealed_view ty with
  | Variable _ -> not_sendable "a value of an unsettled type"
  | Function _ -> not_sendable "a function"
  | Tuple components -> Fields components
  | Record fields -> Fields (List.map (fun ({ field_ty; _ } : Types.field) -> field_ty) fields)
  | Constructed { tycon; args } -> (
      match (tycon, args) with
      | Builtin (Integer integer), _ -> Integer integer
      | Builtin (Float format), _ -> Float format
      | Builtin Char, _ -> Char
      | Builtin String, _ -> Text
      | Builtin Bytes, _ -> Bytes
      | Builtin Pid, _ -> Address
      | Builtin Reply_to, _ -> Reply_address
      | Builtin Service, _ -> Service
      | Builtin Vector, [ element ] -> Vector element
      | Builtin Vector, ([] | _ :: _ :: _) ->
          Internal_error.unlocated "Eval: a vector type of another arity than one"
      | Builtin ((Bool | List | Option | Result) as builtin), _ ->
          Constructors
            {
              constructors = Constructor.of_builtin builtin;
              payload = (fun con -> payload_of_scheme (Initial.constructor_scheme con) args);
            }
      | Datatype datatype, _ -> (
          match Constructor.of_datatype datatype with
          | [] -> not_sendable ("a " ^ Types.tycon_name tycon)
          | _ :: _ as constructors ->
              Constructors { constructors; payload = declared_payload t tycon args })
      | Builtin Bits, _ -> not_sendable "a bits value"
      | Builtin Ref, _ -> not_sendable "a ref"
      | Builtin Array, _ -> not_sendable "an array"
      | Builtin Mailbox, _ -> not_sendable "a mailbox"
      | Builtin (Device | Kind _), _ -> not_sendable "a device"
      | Abstract _, _ -> Internal_error.unlocated "Eval: an abstract type after its seal is read")

(* ---- Widths ---- *)

let leaf_bytes leaf = (Codec.leaf_info leaf).bytes

let integer_leaf : Types.integer -> Codec.leaf = function
  | I8 -> I8
  | I16 -> I16
  | I32 -> I32
  | I64 -> I64
  | U8 -> U8
  | U16 -> U16
  | U32 -> U32
  | U64 -> U64

let float_leaf : Types.float_format -> Codec.leaf = function F32 -> F32 | F64 -> Real

(* An address is two numbers of one width. *)
let address_part_bytes = leaf_bytes Pid / 2

(* A reply address is a word and then its serial. *)
let reply_word_bytes = leaf_bytes U32
let reply_serial_bytes = leaf_bytes Reply_to - reply_word_bytes

(* The bytes that number one of [constructors]: none for a single one. *)
let tag_bytes constructors =
  let greatest = List.length constructors - 1 in
  let rec from bytes = if greatest lsr (8 * bytes) = 0 then bytes else from (bytes + 1) in
  from 0

(* ---- Encoding ---- *)

let put_number out ~bytes bits =
  for i = 0 to bytes - 1 do
    Buffer.add_uint8 out (Int64.to_int (Int64.shift_right_logical bits (8 * i)) land 0xff)
  done

let put_int out ~bytes n = put_number out ~bytes (Int64.of_int n)

let service_number t class_name =
  match List.find_index (String.equal class_name) t.services with
  | Some number -> number
  | None -> Internal_error.unlocated ("Eval: a service the app does not have, " ^ class_name)

let rec put t out ty (value : Value.t) =
  match (shape t ty, value) with
  | Integer integer, Integer n ->
      put_number out ~bytes:(leaf_bytes (integer_leaf integer)) (Exact.low_bits n)
  | Float format, Float pattern ->
      put_number out ~bytes:(leaf_bytes (float_leaf format)) (Float_pattern.bits pattern)
  | Char, Char character ->
      put_int out ~bytes:(leaf_bytes Char) (Source_text.ordinal character)
  | Text, String { bits; _ } -> put_byte_string out (leaf_bytes String) bits
  | Bytes, Bit_string { bits; _ } -> put_byte_string out (leaf_bytes Bytes) bits
  | Vector element, Vector { elements; _ } ->
      put_int out ~bytes:(leaf_bytes Vector) (Iarray.length elements);
      Iarray.iter (fun held -> put t out element (held : Value.global :> Value.t)) elements
  | Address, Process (Address { slot; generation }) ->
      put_int out ~bytes:address_part_bytes slot;
      put_int out ~bytes:address_part_bytes generation
  | Reply_address, Process (Reply_target { target; serial }) ->
      put_int out ~bytes:reply_word_bytes target;
      put_int out ~bytes:reply_serial_bytes serial
  | Service, Process (Class { class_name }) ->
      put_int out ~bytes:(leaf_bytes Service) (service_number t class_name)
  | Fields types, Record fields when List.length types = Iarray.length fields ->
      List.iteri (fun i ty -> put t out ty (Iarray.get fields i)) types
  | Constructors { constructors; payload }, Constructed { con; arg; _ } ->
      put_int out ~bytes:(tag_bytes constructors) con.index;
      Option.iter (fun arg -> put t out (payload con) arg) arg
  | ( ( Integer _ | Float _ | Char | Text | Bytes | Vector _ | Address | Reply_address | Service
      | Fields _ | Constructors _ ),
      ( Integer _ | Float _ | Char _ | String _ | Bit_string _ | Vector _ | Record _
      | Constructed _ | Ref _ | Array _ | Function _ | Region _ | Writer _
      | Process (Class _ | Address _ | Mailbox _ | Device _ | Reply_target _) ) ) ->
      Internal_error.unlocated "Eval: a message with a value that its type does not have"

and put_byte_string out count_bytes bits =
  let bytes = Bit_string.bytes bits in
  put_int out ~bytes:count_bytes (String.length bytes);
  Buffer.add_string out bytes

let encode t ty value =
  let out = Buffer.create 16 in
  put t out ty value;
  Buffer.contents out

(* ---- Decoding ---- *)

type builder = {
  construct : Constructor.t -> Value.t option -> Value.t;
  stamp : unit -> int;
  home : Value.origin;
}

(* A decode under way: the message and the place of the next byte. *)
type reader = { t : t; builder : builder; bytes : string; mutable next : int }

let not_encoded () = Internal_error.unlocated "Eval: a message whose bytes no encoding gives"

let take reader count =
  if count < 0 || count > String.length reader.bytes - reader.next then not_encoded ();
  let at = reader.next in
  reader.next <- at + count;
  String.sub reader.bytes at count

let take_number reader ~bytes =
  String.fold_right
    (fun byte bits -> Int64.logor (Int64.shift_left bits 8) (Int64.of_int (Char.code byte)))
    (take reader bytes) 0L

let take_int reader ~bytes = Int64.to_int (take_number reader ~bytes)

let take_character reader =
  match Source_text.of_ordinal (take_int reader ~bytes:(leaf_bytes Char)) with
  | Some character -> character
  | None -> not_encoded ()

let take_byte_string reader leaf =
  Bit_string.of_bytes (take reader (take_int reader ~bytes:(leaf_bytes leaf)))

(* [count] parts, each read by [part] after those before it. *)
let in_order count part =
  let parts = ref [] in
  for i = 0 to count - 1 do
    parts := part i :: !parts
  done;
  List.rev !parts

(* An element holds no object, so it reaches no region. *)
let element value =
  match Value.global value with
  | Ok element -> element
  | Error _ -> not_sendable "a vector whose elements hold an object"

let rec value reader ty : Value.t =
  let { construct; stamp; home } = reader.builder in
  match shape reader.t ty with
  | Integer integer ->
      let bits = take_number reader ~bytes:(leaf_bytes (integer_leaf integer)) in
      Integer (Integer_arithmetic.truncate integer (Exact.of_unsigned_int64 bits))
  | Float format ->
      let bits = take_number reader ~bytes:(leaf_bytes (float_leaf format)) in
      Float (Float_pattern.of_bits format bits)
  | Char -> Char (take_character reader)
  | Text -> String { bits = take_byte_string reader String; home }
  | Bytes -> Bit_string { bits = take_byte_string reader Bytes; home }
  | Vector ty ->
      let count = take_int reader ~bytes:(leaf_bytes Vector) in
      let elements = in_order count (fun _ -> element (value reader ty)) in
      Vector { elements = Iarray.of_list elements; stamp = stamp (); home }
  | Address ->
      let slot = take_int reader ~bytes:address_part_bytes in
      Process (Address { slot; generation = take_int reader ~bytes:address_part_bytes })
  | Reply_address ->
      let target = take_int reader ~bytes:reply_word_bytes in
      Process (Reply_target { target; serial = take_int reader ~bytes:reply_serial_bytes })
  | Service -> (
      match List.nth_opt reader.t.services (take_int reader ~bytes:(leaf_bytes Service)) with
      | Some class_name -> Process (Class { class_name })
      | None -> not_encoded ())
  | Fields types -> Record (Iarray.of_list (List.map (value reader) types))
  | Constructors { constructors; payload } -> (
      match List.nth_opt constructors (take_int reader ~bytes:(tag_bytes constructors)) with
      | None -> not_encoded ()
      | Some con when con.has_argument -> construct con (Some (value reader (payload con)))
      | Some con -> construct con None)

let decode t builder ty bytes =
  let reader = { t; builder; bytes; next = 0 } in
  let decoded = value reader ty in
  if reader.next < String.length bytes then not_encoded () else decoded
