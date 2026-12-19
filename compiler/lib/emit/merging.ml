(* Merging: the classes of equal keys, callees first.

   The cycles of calls are the strongly connected components of the call
   graph, found by Tarjan's algorithm, which finishes each component after
   every component it calls: walking them in that order, every callee
   outside the walked function's own component already has its class.

   Entry point: [kept].  Caller: Emit. *)

type callee = Self | Member of int | Class of int

module Key_map = Map.Make (String)

let outside f c =
  Internal_error.unlocated
    (Printf.sprintf "merging met function %d calling %d, no function of the program" f c)

(* The components of the call graph, each as its functions in ascending
   order, every component after each one it calls; and the component of
   each function, by number. *)
let components ~count ~callees =
  let index = Array.make count (-1) in
  let low = Array.make count 0 in
  let on_stack = Array.make count false in
  let component = Array.make count (-1) in
  let stack = ref [] in
  let next = ref 0 in
  let found = ref [] in
  let rec pop root members =
    match !stack with
    | f :: rest ->
        stack := rest;
        on_stack.(f) <- false;
        component.(f) <- root;
        if f = root then f :: members else pop root (f :: members)
    | [] -> Internal_error.unlocated "merging emptied its stack before a component's root"
  in
  let rec visit f =
    index.(f) <- !next;
    low.(f) <- !next;
    incr next;
    stack := f :: !stack;
    on_stack.(f) <- true;
    List.iter
      (fun c ->
        if c < 0 || c >= count then outside f c
        else if index.(c) < 0 then begin
          visit c;
          low.(f) <- Int.min low.(f) low.(c)
        end
        else if on_stack.(c) then low.(f) <- Int.min low.(f) index.(c))
      (callees f);
    if low.(f) = index.(f) then
      found := List.sort Int.compare (pop f []) :: !found
  in
  for f = 0 to count - 1 do
    if index.(f) < 0 then visit f
  done;
  (List.rev !found, component)

let kept ~count ~callees ~key =
  let order, component = components ~count ~callees in
  let class_of = Array.make count (-1) in
  let classes = ref Key_map.empty in
  let count_classes = ref 0 in
  let named f c =
    if c = f then Self
    else if c < 0 || c >= count then outside f c
    else if component.(c) = component.(f) then Member c
    else if class_of.(c) >= 0 then Class class_of.(c)
    else Internal_error.unlocated "merging keyed a function before a callee outside its cycle"
  in
  List.iter
    (List.iter (fun f ->
         let k = key f (named f) in
         match Key_map.find_opt k !classes with
         | Some found -> class_of.(f) <- found
         | None ->
             let fresh = !count_classes in
             incr count_classes;
             classes := Key_map.add k fresh !classes;
             class_of.(f) <- fresh))
    order;
  (* The lowest function of each class: functions in ascending order, so
     each class's first is its lowest. *)
  let lowest = Array.make !count_classes (-1) in
  Array.iteri (fun f c -> if lowest.(c) < 0 then lowest.(c) <- f) class_of;
  Array.map (fun c -> lowest.(c)) class_of
