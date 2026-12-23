(* The shape images: each program of a directory compiled with the Basis
   to the core program, and its shapes written as an image's shape
   section (Shape_entries, Shape_section) in the container Container
   writes, beside one assembled function, for admitted.rb to hand to the
   runtime's admission through smlm-verify.  The pipeline stops at
   lowering because no later stage compiles an object yet.

     shape_image.exe OUTPUT DIRECTORY

   writes OUTPUT/NAME.img for every NAME.sml of DIRECTORY, in name order,
   and, for a program with a vector shape, OUTPUT/NAME.faulted.img: the
   same image with a fault seeded in its entries, each vector naming its
   own shape ID in place of its array's, which admission must refuse
   with vector_names_no_array at the least vector's shape ID, which
   OUTPUT/NAME.faulted.expected states as smlm-verify's line.  A program that does not compile stops the
   run with its diagnostic. *)

(* Every closure shape links to the image's one function: these images
   test the shape section, and admission judges a link against the
   function table alone. *)
let the_function _ = 0

(* One function, which admission requires of an image: it returns at
   once. *)
let functions : Code_sections.func list =
  match Asm.assemble "RET r0,0\n" with
  | Ok bytes -> [ { code = Option.get (Code_units.of_bytes bytes); last_slot = 0; root_maps = [] } ]
  | Error e -> Program_shapes.fail "shape_image" (Asm.describe e)

let image path entries =
  match (Code_sections.write functions, Shape_section.write entries) with
  | Ok sections, Ok shapes -> Container.write sections shapes ~schemas:Schema_section.empty ~constants:"" ~message_limit:64 ~classes:[]
  | Error rule, _ -> Program_shapes.fail path (Image.form_rule_info rule).name
  | Ok _, Error rule -> Program_shapes.fail path (Image.shape_rule_info rule).name

(* The seeded fault: each vector's link names the vector itself, none
   where the program has no vector. *)
let faulted shapes =
  let seeded = ref false in
  let entries =
    List.map2
      (fun (shape : Layout.shape) (entry : Shape_section.entry) ->
        match entry with
        | Vector _ ->
            seeded := true;
            Shape_section.Vector { array = Layout.shape_id shapes shape.subject }
        | Constructor _ | Cell _ | Packed_array _ | Run_array _ | Closure _ -> entry)
      (Layout.shape_list shapes)
      (Shape_entries.entries ~function_id:the_function shapes)
  in
  if !seeded then Some entries else None

(* The verdict on the faulted image: the least shape ID among the vectors. *)
let expected shapes =
  let vector = List.find (fun (shape : Layout.shape) -> shape.kind = Shape_kind_vector) (Layout.shape_list shapes) in
  Printf.sprintf "refused: vector_names_no_array, shape %d\n"
    (Layout.shape_id shapes vector.subject)

let write path bytes =
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel bytes)

let () =
  match Array.to_list Sys.argv with
  | [ _; output; directory ] ->
      List.iter
        (fun path ->
          let _, shapes, _ = Program_shapes.of_file path in
          let name =
            Filename.concat output (Filename.remove_extension (Filename.basename path))
          in
          write (name ^ ".img")
            (image path
               (Shape_entries.entries ~function_id:the_function shapes));
          Option.iter
            (fun entries ->
              write (name ^ ".faulted.img") (image path entries);
              write (name ^ ".faulted.expected") (expected shapes))
            (faulted shapes))
        (Program_shapes.programs directory)
  | _ -> Program_shapes.fail "shape_image" "usage: shape_image.exe OUTPUT DIRECTORY"
