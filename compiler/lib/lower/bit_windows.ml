(* Bit_windows: a bit pattern's fields with a value divided into windows,
   from the first field on, each window as long as the largest width
   allows. *)

type t = { fields : (int * int) list; width : int }

(* A window being formed: its fields so far, last first, and the distance
   from its start to the start of the next field. *)
type forming = { members : (int * int) list; distance : int }

let divide ({ fields; schedule } : Typed_tree.bit_pattern) ~has_value =
  let width j = Bit_layout_check.static_width schedule j in
  let close windows = function
    | None | Some { members = []; _ } -> windows
    | Some { members = (last, offset) :: _ as members; _ } -> (
        match width last with
        | Some last_width ->
            { fields = List.rev members; width = offset + last_width } :: windows
        | None -> Internal_error.unlocated "a field with a value of no static width")
  in
  let step (windows, forming) j =
    match (width j, forming) with
    (* A width known only at run time puts the fields after it at no
       constant distance from those before. *)
    | None, _ -> (close windows forming, None)
    | Some w, Some { members; distance }
      when has_value j && distance + w <= Isa.window_bits_max ->
        (windows, Some { members = (j, distance) :: members; distance = distance + w })
    | Some w, _ when has_value j ->
        (close windows forming, Some { members = [ (j, 0) ]; distance = w })
    | Some w, Some { members; distance } ->
        (windows, Some { members; distance = distance + w })
    | Some _, None -> (windows, None)
  in
  let windows, forming =
    List.fold_left step ([], None) (List.init (List.length fields) Fun.id)
  in
  List.rev (close windows forming)

let last { fields; _ } =
  match List.rev fields with
  | (last, _) :: _ -> last
  | [] -> Internal_error.unlocated "a window of no field"
