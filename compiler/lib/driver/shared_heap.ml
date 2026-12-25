(* Shared_heap: see shared_heap.mli. *)

let sum bytes_of classes = List.fold_left (fun sum stated -> sum + bytes_of stated) 0 classes

let slots classes =
  sum
    (fun (stated : Manifest.process_class) ->
      if Option.is_none stated.heap_space_bytes then stated.slots else 0)
    classes

let bytes classes =
  let settled =
    sum
      (fun ((stated : Manifest.process_class), beside_heap) ->
        stated.slots * (beside_heap + Option.value stated.heap_space_bytes ~default:0))
      classes
  in
  match slots (List.map fst classes) with
  | 0 -> Budget.least_heap_space_bytes
  | slots ->
      let words = (Budget.default_memory_bytes - settled) / (slots * Image.word_bytes) in
      max Budget.least_heap_space_bytes (words * Image.word_bytes)
