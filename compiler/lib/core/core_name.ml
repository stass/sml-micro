(* Core_name: variables, functions and regions of the core IR, numbered from one
   supply in the order lowering makes them, so the numbering, and the
   listing that shows it, is deterministic.  Callers: Core_ir, Core_check,
   Core_print, and the stages that build the IR. *)

type var = {
  var_id : int;
  var_name : string;
  leaf : Core_type.leaf;
  var_at : Span.t;
}

type func = { func_id : int; func_name : string; func_at : Span.t; func_wraps : func option }

type region = { region_id : int; region_name : string; region_at : Span.t }

type supply = { mutable next_id : int }

let supply () = { next_id = 0 }

let next supply =
  let id = supply.next_id in
  supply.next_id <- id + 1;
  id

let var supply name leaf span =
  { var_id = next supply; var_name = name; leaf; var_at = span }

let func supply name span =
  { func_id = next supply; func_name = name; func_at = span; func_wraps = None }

let wrapper supply name span ~wraps =
  { func_id = next supply; func_name = name; func_at = span; func_wraps = Some wraps }

let wrapped func = func.func_wraps

let region supply name span =
  { region_id = next supply; region_name = name; region_at = span }

let var_type var = var.leaf

let var_span var = var.var_at

let var_name var = var.var_name

(* Identity is the value itself: numbers from two supplies can collide. *)
let same_var (a : var) b = a == b

let compare_var a b = Int.compare a.var_id b.var_id

let func_span func = func.func_at

let same_func (a : func) b = a == b

let compare_func a b = Int.compare a.func_id b.func_id

let var_text var = Printf.sprintf "%s.%d" var.var_name var.var_id

let func_text func = Printf.sprintf "%s.%d" func.func_name func.func_id

let func_name func = func.func_name

let region_span region = region.region_at

let same_region (a : region) b = a == b

let compare_region a b = Int.compare a.region_id b.region_id

let region_name region = region.region_name

let region_text region = Printf.sprintf "%s.%d" region.region_name region.region_id
