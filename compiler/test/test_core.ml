(* Tests of the core IR (Core_check, Core_print): a hand-built program
   that uses every form of the IR is accepted and printed; then every
   invariant is broken, one change to that program at a time, in each
   way a check of it guards, and refused with its name, its span and its
   reason; a refused program still prints.  The spans of the program are
   on distinct lines, so a refusal's line says which construct it
   blames. *)

let at line =
  { Span.file = Source_text.path "test.sml";
    start = { line; column = 1 };
    stop = { line; column = 2 } }

let names, authority = Core_name.program_names ()

let datatypes = Core_type.supply ()

let var name leaf line = Core_name.var names name leaf (at line)

let u32 : Core_type.leaf = Integer U32

let integer integer n : Core_ir.operand =
  Constant (Integer { integer; value = Exact.of_int n })

let bind defined computation line : Core_ir.binding =
  { defined; computation; span = at line }

(* The accepted program.

   datatype shape = Circle of u32 | Square of u32 * u32 | Empty
   fun twice x = let d = x + x in (d, 100 < d) end
   fun area s = case s of Circle 0 => 0 | Circle r => #1 (twice r)
                        | Square (w, h) => w * h | Empty => 0
   fun unit_square () = Square (1, 1)
   fun first_letter (c, b) = case (b, c) of (true, #"a") => true | _ => b
   datatype color = Red | Green
   fun is_red k = (k = Red, Square (2, 3)) *)

let shape = Core_type.datatype datatypes "shape" (at 1) ~enumeration:false

let color = Core_type.datatype datatypes "color" (at 16) ~enumeration:true

let color_declaration : Core_ir.datatype_declaration =
  {
    declared = color;
    exemption = Not_exempt;
    constructors =
      [
        { constructor_name = "Red"; payload_types = [] };
        { constructor_name = "Green"; payload_types = [] };
      ];
  }

let shape_declaration : Core_ir.datatype_declaration =
  {
    declared = shape;
    exemption = Not_exempt;
    constructors =
      [
        { constructor_name = "Circle"; payload_types = [ u32 ] };
        { constructor_name = "Square"; payload_types = [ u32; u32 ] };
        { constructor_name = "Empty"; payload_types = [] };
      ];
  }

let circle : Core_ir.constructor = { datatype = shape; index = 0 }

let square : Core_ir.constructor = { datatype = shape; index = 1 }

let empty : Core_ir.constructor = { datatype = shape; index = 2 }

let twice_name = Core_name.func names "twice" (at 2)

let x = var "x" u32 2

let d = var "d" u32 3

let big = var "big" Bool 4

let d_binding =
  bind [ d ]
    (Operation
       { operation = Arithmetic Add; at = u32; left = Var x; right = Var x })
    3

let big_binding =
  bind [ big ]
    (Operation
       {
         operation = Ordering Less_than;
         at = u32;
         left = integer U32 100;
         right = Var d;
       })
    4

let twice : Core_ir.func =
  Core_ir.func authority ~region:None
    ~name:twice_name
    ~captured:[]
    ~parameters:[ x ]
    ~results:[ u32; Bool ]
    ~marks:Core_type.{ parameter_marks = [ Plain ]; result_marks = [ Plain; Plain ] }
    ~annotations:[]
    ~body:
      ({ bindings = [ d_binding; big_binding ]; result = [ Var d; Var big ] })

let area_name = Core_name.func names "area" (at 5)

let s = var "s" (Datatype shape) 5

let a = var "a" u32 6

let zero = var "z" u32 7

let r = var "r" u32 8

let m = var "m" u32 9

let unused = var "unused" Bool 9

let w = var "w" u32 10

let h = var "h" u32 10

let p = var "p" u32 11

let bound var : Core_ir.pattern = Pat_bind { var; pattern = Pat_wildcard }

let zero_rule : Core_ir.rule =
  {
    guard = None;
    patterns =
      [
        Pat_constructor
          {
            constructor = circle;
            payload =
              [
                Pat_bind
                  {
                    var = zero;
                    pattern =
                      Pat_constant
                        (Integer { integer = U32; value = Exact.zero });
                  };
              ];
          };
      ];
    body = { bindings = []; result = [ Var zero ] };
  }

let circle_rule_calling computation : Core_ir.rule =
  {
    guard = None;
    patterns =
      [ Pat_constructor { constructor = circle; payload = [ bound r ] } ];
    body =
      { bindings = [ bind [ m; unused ] computation 9 ]; result = [ Var m ] };
  }

let call_twice : Core_ir.computation =
  Core_ir.call authority
    ~contract:None ~region:None ~callee:twice_name ~arguments:[ Var r ]

let square_rule : Core_ir.rule =
  {
    guard = None;
    patterns =
      [
        Pat_constructor
          { constructor = square; payload = [ bound w; bound h ] };
      ];
    body =
      {
        bindings =
          [
            bind [ p ]
              (Operation
                 {
                   operation = Arithmetic Multiply;
                   at = u32;
                   left = Var w;
                   right = Var h;
                 })
              11;
          ];
        result = [ Var p ];
      };
  }

let empty_rule : Core_ir.rule =
  {
    guard = None;
    patterns = [ Pat_constructor { constructor = empty; payload = [] } ];
    body = { bindings = []; result = [ integer U32 0 ] };
  }

(* [area_with ~circle_call ~result]: area, with the call in its circle
   rule and its result as given. *)
let area_with ~circle_call ~result : Core_ir.func =
  let rules =
    [ zero_rule; circle_rule_calling circle_call; square_rule; empty_rule ]
  in
  Core_ir.func authority ~region:None
    ~name:area_name
    ~captured:[]
    ~parameters:[ s ]
    ~results:[ u32 ]
    ~marks:Core_type.{ parameter_marks = [ Plain ]; result_marks = [ Plain ] }
    ~annotations:[]
    ~body:
      ({
        bindings = [ bind [ a ] (Match { subjects = [ Var s ]; rules }) 6 ];
        result;
      })

let area = area_with ~circle_call:call_twice ~result:[ Var a ]

let unit_square_name = Core_name.func names "unit_square" (at 12)

let e = var "e" (Datatype shape) 13

let square_binding operands =
  bind [ e ] (Core_ir.construct authority
    ~constructor:square ~placement:(Core_ir.heap authority)
    ~payload:operands) 13

let unit_square : Core_ir.func =
  Core_ir.func authority ~region:None
    ~name:unit_square_name
    ~captured:[]
    ~parameters:[]
    ~results:[ Datatype shape ]
    ~marks:Core_type.{ parameter_marks = []; result_marks = [ Plain ] }
    ~annotations:[]
    ~body:
      ({
        bindings = [ square_binding [ integer U32 1; integer U32 1 ] ];
        result = [ Var e ];
      })

let letter_name = Core_name.func names "first_letter" (at 14)

let c = var "c" Char 14

let b = var "b" Bool 14

let l = var "l" Bool 15

let letter_rules : Core_ir.rule list =
  [
    {
      guard = None;
      patterns =
        [
          Pat_constant (Bool true);
          Pat_constant (Char (Source_text.character 'a'));
        ];
      body = { bindings = []; result = [ Constant (Bool true) ] };
    };
    {
      guard = None;
      patterns = [ Pat_wildcard; Pat_wildcard ];
      body = { bindings = []; result = [ Var b ] };
    };
  ]

let first_letter : Core_ir.func =
  Core_ir.func authority ~region:None
    ~name:letter_name
    ~captured:[]
    ~parameters:[ c; b ]
    ~results:[ Bool ]
    ~marks:Core_type.{ parameter_marks = [ Plain; Plain ]; result_marks = [ Plain ] }
    ~annotations:[]
    ~body:
      ({
        bindings =
          [
            bind [ l ]
              (Match { subjects = [ Var b; Var c ]; rules = letter_rules })
              15;
          ];
        result = [ Var l ];
      })

let is_red_name = Core_name.func names "is_red" (at 17)

let k = var "k" (Datatype color) 17

let t = var "t" Bool 18

let red : Core_ir.constant =
  Constructed { constructor = { datatype = color; index = 0 }; payload = [] }

let red_test operation at right =
  bind [ t ] (Operation { operation; at; left = Var k; right }) 18

let square_constant : Core_ir.constant =
  Constructed
    {
      constructor = square;
      payload =
        [
          Integer { integer = U32; value = Exact.of_int 2 };
          Integer { integer = U32; value = Exact.of_int 3 };
        ];
    }

let is_red_with bindings : Core_ir.func =
  Core_ir.func authority ~region:None
    ~name:is_red_name
    ~captured:[]
    ~parameters:[ k ]
    ~results:[ Bool; Datatype shape ]
    ~marks:Core_type.{ parameter_marks = [ Plain ]; result_marks = [ Plain; Plain ] }
    ~annotations:[]
    ~body:({ bindings; result = [ Var t; Constant square_constant ] })

let is_red =
  is_red_with [ red_test (Equality Equal_to) (Datatype color) (Constant red) ]

let accepted : Core_ir.program =
  {
    datatypes = [ shape_declaration; color_declaration ];
    functions = [ twice; area; unit_square; first_letter; is_red ];
    entries = [ twice_name ];
    objects = [];
  }

let expected_text =
  {|datatype shape.0 =
  | Circle of u32
  | Square of u32, u32
  | Empty
datatype color.1 =
  | Red
  | Green
fun twice.0 (x.1 : u32) : (u32, bool) =
  let d.2 : u32 = add@u32 x.1 x.1
  let big.3 : bool = lt@u32 100:u32 d.2
  in (d.2, big.3)
fun area.4 (s.5 : shape.0) : (u32) =
  let a.6 : u32 = match (s.5)
    | Circle (z.7 as 0:u32) =>
      in (z.7)
    | Circle (r.8) =>
      let m.9 : u32, unused.10 : bool = call twice.0 (r.8)
      in (m.9)
    | Square (w.11, h.12) =>
      let p.13 : u32 = mul@u32 w.11 h.12
      in (p.13)
    | Empty =>
      in (0:u32)
  in (a.6)
fun unit_square.14 () : (shape.0) =
  let e.15 : shape.0 = Square (1:u32, 1:u32)
  in (e.15)
fun first_letter.16 (c.17 : char, b.18 : bool) : (bool) =
  let l.19 : bool = match (b.18, c.17)
    | true, #"a" =>
      in (true)
    | _, _ =>
      in (b.18)
  in (l.19)
fun is_red.20 (k.21 : color.1) : (bool, shape.0) =
  let t.22 : bool = eq@color.1 k.21 Red
  in (t.22, Square (2:u32, 3:u32))
|}

let accepted_and_printed () =
  (match Core_check.check accepted with
  | Ok _ -> ()
  | Error failure -> Alcotest.fail failure.what);
  Alcotest.(check string) "listing" expected_text (Core_print.program accepted)

let empty_program () =
  match Core_check.check { datatypes = []; functions = []; entries = []; objects = [] } with
  | Ok validated ->
      Alcotest.(check string) "listing" ""
        (Core_print.program (Core_check.program validated))
  | Error failure -> Alcotest.fail failure.what

(* Refusals: each a program that differs from [accepted] in one function
   or one declaration, refused with (invariant, line, reason). *)

let refusal (invariant, line, what) =
  Printf.sprintf "%s at line %d: %s"
    (Core_check.invariant_name invariant)
    line what

let refused name program expected =
  Alcotest.test_case name `Quick (fun () ->
      let found =
        match Core_check.check program with
        | Ok _ -> "accepted"
        | Error failure ->
            refusal (failure.invariant, failure.span.start.line, failure.what)
      in
      Alcotest.(check string) name (refusal expected) found)

let replace_function (replacement : Core_ir.func) =
  {
    accepted with
    functions =
      List.map
        (fun (func : Core_ir.func) ->
          if Core_name.same_func func.name replacement.name then
            replacement
          else func)
        accepted.functions;
  }

let with_twice_bindings bindings =
  replace_function (Core_ir.with_body authority twice { twice.body with bindings })

let with_circle_call circle_call =
  replace_function (area_with ~circle_call ~result:[ Var a ])

(* Names the refusals need, made before the list, whose elements OCaml
   evaluates in no stated order. *)

let missing = Core_name.func names "missing" (at 20)

let twice_bound = var "y" Bool 19

let twice_bound_rules : Core_ir.rule list =
  [
    {
      guard = None;
      patterns = [ bound twice_bound; Pat_wildcard ];
      body = { bindings = []; result = [ Var b ] };
    };
    {
      guard = None;
      patterns = [ bound twice_bound; Pat_wildcard ];
      body = { bindings = []; result = [ Var b ] };
    };
  ]

(* A variable of another supply, whose number is that of [x]. *)
let stranger =
  let other, _ = Core_name.program_names () in
  ignore (Core_name.var other "first" u32 (at 21));
  Core_name.var other "stranger" u32 (at 21)

(* A function and a datatype of other supplies, whose numbers are those
   of [twice] and [shape]. *)
let lookalike_func = Core_name.func (fst (Core_name.program_names ())) "other" (at 22)

let lookalike_datatype =
  Core_type.datatype (Core_type.supply ()) "ghost" (at 22) ~enumeration:false

let integer_constant integer n : Core_ir.constant =
  Integer { integer; value = Exact.of_int n }

(* [with_square_constant payload]: is_red, with the payload of the
   [Square] constant in its result as given. *)
let with_square_constant payload =
  replace_function
    (Core_ir.with_body authority is_red
         {
           is_red.body with
           result =
             [
               Var t;
               Constant (Constructed { constructor = square; payload });
             ];
         })

let negative_index =
  replace_function
    (Core_ir.with_body authority unit_square
        {
          unit_square.body with
          bindings =
            [
              bind [ e ]
                (Core_ir.construct authority
                  ~constructor:{ datatype = shape; index = -1 }
                  ~placement:(Core_ir.heap authority) ~payload:[])
                13;
            ];
        })

(* The listing of a refused program names an undeclared constructor by
   its datatype and index. *)
let refused_printed () =
  let lines = String.split_on_char '\n' (Core_print.program negative_index) in
  Alcotest.(check bool)
    "undeclared constructor printed" true
    (List.mem "  let e.15 : shape.0 = shape.0#-1" lines)

let in_scope_message var =
  Core_name.var_text var ^ " is used outside the scope of its definition"

(* Constant objects: a table of u32, and a table of tables whose element
   references the first. *)
let u32_table : Core_type.leaf = Vector [ Integer U32 ]

let table_object : Core_ir.constant_object =
  {
    object_id = 0;
    object_type = u32_table;
    contents =
      Elements [ [ Integer { integer = U32; value = Exact.of_int 1 } ] ];
    span = at 40;
  }

let reference object_id object_type : Core_ir.constant = Object { object_id; object_type }

let rows_object element : Core_ir.constant_object =
  {
    object_id = 1;
    object_type = Vector [ u32_table ];
    contents = Elements [ [ element ] ];
    span = at 41;
  }

let i32_table : Core_type.leaf = Vector [ Integer I32 ]

let objects_accepted () =
  match Core_check.check { accepted with objects = [ table_object; rows_object (reference 0 u32_table) ] } with
  | Ok _ -> ()
  | Error failure -> Alcotest.fail failure.what

let again_name = Core_name.func names "again" (at 30)

let refusals =
  [
    refused "a reference to a constant object declared after it"
      {
        accepted with
        objects =
          [ { (rows_object (reference 1 u32_table)) with object_id = 0 }; { table_object with object_id = 1 } ];
      }
      (Declared, 41, "constant object 1 is not declared before this use");
    refused "a reference to a constant object at another type"
      { accepted with objects = [ table_object; rows_object (reference 0 i32_table) ] }
      ( Operand_type,
        41,
        Printf.sprintf "the constant object: a leaf of type %s where %s is expected"
          (Core_type.text i32_table) (Core_type.text u32_table) );
    refused "a constant object out of its number's place"
      { accepted with objects = [ { table_object with object_id = 1 } ] }
      (Declared, 40, "constant object 1 is declared at position 0");
    refused "an entry the program does not declare"
      { accepted with entries = [ again_name ] }
      ( Declared,
        30,
        Printf.sprintf "function %s is not declared"
          (Core_name.func_text again_name) );
    refused "more captured leaves than parameters"
      (replace_function
         (Core_ir.updated twice ~captured:[ { variable = "x"; leaves = 2; known = None } ]))
      ( Exact_leaves,
        2,
        Printf.sprintf "function %s: 2 captured leaves, more than its parameters (1)"
          (Core_name.func_text twice_name) );
    refused "a capture of no leaf"
      (replace_function
         (Core_ir.updated twice ~captured:[ { variable = "u"; leaves = 0; known = None } ]))
      ( Exact_leaves,
        2,
        Printf.sprintf "function %s: capture u holds no leaf"
          (Core_name.func_text twice_name) );
    refused "a variable used in its own definition"
      (with_twice_bindings
         [
           bind [ d ]
             (Operation
                {
                  operation = Arithmetic Add;
                  at = u32;
                  left = Var x;
                  right = Var d;
                })
             3;
           big_binding;
         ])
      (Scope, 3, in_scope_message d);
    refused "a variable of another supply with an in-scope number"
      (with_twice_bindings
         [
           bind [ d ]
             (Operation
                {
                  operation = Arithmetic Add;
                  at = u32;
                  left = Var x;
                  right = Var stranger;
                })
             3;
           big_binding;
         ])
      (Scope, 3, in_scope_message stranger);
    refused "a pattern variable bound in two rules"
      (replace_function
         (Core_ir.with_body authority first_letter
             {
               bindings =
                 [
                   bind [ l ]
                     (Match
                        {
                          subjects = [ Var b; Var c ];
                          rules = twice_bound_rules;
                        })
                     15;
                 ];
               result = [ Var l ];
             }))
      ( One_definition,
        19,
        Core_name.var_text twice_bound ^ " is defined twice" );
    refused "a datatype declared twice"
      { accepted with datatypes = accepted.datatypes @ [ shape_declaration ] }
      (One_definition, 1, "datatype shape.0 is declared twice");
    refused "a negative constructor index" negative_index
      (Declared, 13, "constructor -1 of datatype shape.0 is not declared");
    refused "a constant with a payload leaf missing"
      (with_square_constant [ integer_constant U32 2 ])
      ( Exact_leaves,
        17,
        "the constant's payload: 1 leaves where its place takes 2" );
    refused "a constant with a payload leaf of another type"
      (with_square_constant [ integer_constant U8 2; integer_constant U32 3 ])
      ( Operand_type,
        17,
        "the constant's payload: a leaf of type u8 where u32 is expected" );
    refused "a constant of an undeclared constructor"
      (replace_function
         (Core_ir.with_body authority is_red
             {
               is_red.body with
               result =
                 [
                   Var t;
                   Constant
                     (Constructed
                        {
                          constructor = { datatype = shape; index = 5 };
                          payload = [];
                        });
                 ];
             }))
      (Declared, 17, "constructor 5 of datatype shape.0 is not declared");
    refused "a function of another supply with a declared number"
      (with_circle_call
         (Core_ir.call authority
           ~contract:None ~region:None ~callee:lookalike_func
           ~arguments:[ Var r ]))
      (Declared, 9, "function other.0 is not declared");
    refused "a datatype of another supply with a declared number"
      (replace_function
         (is_red_with
            [
              red_test (Equality Equal_to) (Datatype lookalike_datatype)
                (Constant red);
            ]))
      (Declared, 18, "datatype ghost.0 is not declared");
    refused "a match with no rules"
      (replace_function
         (is_red_with
            [ bind [ t ] (Match { subjects = [ Var k ]; rules = [] }) 18 ]))
      (Exact_leaves, 18, "the match has no rule to give its leaves");
    refused "equality at a datatype with a payload"
      (replace_function
         (is_red_with
            [
              bind [ t ]
                (Operation
                   {
                     operation = Equality Equal_to;
                     at = Datatype shape;
                     left = Constant square_constant;
                     right = Constant square_constant;
                   })
                18;
            ]))
      (Operation_type, 18, "the operation is not defined at shape.0");
    refused "a variable defined twice"
      (with_twice_bindings [ d_binding; d_binding; big_binding ])
      (One_definition, 3, "d.2 is defined twice");
    refused "a function declared twice"
      { accepted with functions = accepted.functions @ [ twice ] }
      (One_definition, 2, "function twice.0 is declared twice");
    refused "a rule's variable used after its match"
      (replace_function (area_with ~circle_call:call_twice ~result:[ Var r ]))
      (Scope, 5, "r.8 is used outside the scope of its definition");
    refused "another function's variable"
      (replace_function
         (Core_ir.with_body authority unit_square
             {
               unit_square.body with
               bindings = [ square_binding [ Var x; integer U32 1 ] ];
             }))
      (Scope, 13, "x.1 is used outside the scope of its definition");
    refused "a use before the definition"
      (with_twice_bindings [ big_binding; d_binding ])
      (Scope, 4, "d.2 is used outside the scope of its definition");
    refused "a call of an undeclared function"
      (with_circle_call (Core_ir.call authority
        ~contract:None ~region:None ~callee:missing ~arguments:[ Var r ]))
      ( Declared,
        9,
        "function " ^ Core_name.func_text missing ^ " is not declared" );
    refused "an argument of another type"
      (with_circle_call
         (Core_ir.call authority
           ~contract:None ~region:None ~callee:twice_name
           ~arguments:[ integer U8 1 ]))
      ( Operand_type,
        9,
        "the arguments: a leaf of type u8 where u32 is expected" );
    refused "an ordering of booleans"
      (with_twice_bindings
         [
           d_binding;
           bind [ big ]
             (Operation
                {
                  operation = Ordering Less_than;
                  at = Bool;
                  left = Constant (Bool false);
                  right = Constant (Bool true);
                })
             4;
         ])
      (Operation_type, 4, "the operation is not defined at bool");
    refused "a conversion from a boolean"
      (with_twice_bindings
         [
           d_binding;
           bind [ big ]
             (Convert
                {
                  from = Bool;
                  into = Integer U32;
                  misfit = Fault_overflow;
                  operand = Constant (Bool true);
                })
             4;
         ])
      (Operation_type, 4, "no conversion from bool to u32");
    (* Every [u8] is a character, so there are no low bits to keep. *)
    refused "a conversion to a character that keeps the low bits"
      (with_twice_bindings
         [
           d_binding;
           bind [ big ]
             (Convert
                {
                  from = Integer U8;
                  into = Char;
                  misfit = Keep_low_bits;
                  operand =
                    Constant (Integer { integer = U8; value = Exact.of_int 99 });
                })
             4;
         ])
      ( Operation_type,
        4,
        "no conversion from u8 to char that keeps the low bits" );
    (* Only a pass over the SSA form knows what a value can be. *)
    refused "a conversion that says every value fits"
      (with_twice_bindings
         [
           d_binding;
           bind [ big ]
             (Convert
                {
                  from = Integer I32;
                  into = Integer U32;
                  misfit = Always_fits;
                  operand =
                    Constant (Integer { integer = I32; value = Exact.of_int 99 });
                })
             4;
         ])
      ( Operation_type,
        4,
        "a core program converts with no check of what the target holds" );
    refused "a product that says it cannot overflow"
      (with_twice_bindings
         [
           d_binding;
           bind [ big ]
             (Integer_operation
                {
                  operation = Low_product;
                  at = I32;
                  left = Constant (Integer { integer = I32; value = Exact.of_int 9 });
                  right = Constant (Integer { integer = I32; value = Exact.of_int 9 });
                })
             4;
         ])
      (Operation_type, 4, "a core program multiplies with no check for overflow");
    (* A shift's count is a word whatever type it shifts. *)
    refused "a shift by a count of another type"
      (with_twice_bindings
         [
           d_binding;
           bind [ big ]
             (Integer_operation
                {
                  operation = Shift_left;
                  at = U16;
                  left = integer U16 1;
                  right = integer U16 1;
                })
             4;
         ])
      ( Operand_type,
        4,
        "the operands: a leaf of type u16 where u32 is expected" );
    refused "a call with an argument missing"
      (with_circle_call (Core_ir.call authority
        ~contract:None ~region:None ~callee:twice_name ~arguments:[]))
      (Exact_leaves, 9, "the arguments: 0 leaves where its place takes 1");
    refused "a constant its type does not hold"
      (with_twice_bindings
         [
           d_binding;
           {
             big_binding with
             computation =
               Operation
                 {
                   operation = Ordering Less_than;
                   at = u32;
                   left =
                     Constant
                       (Integer
                          {
                            integer = U32;
                            value = Exact.of_int 0x1_0000_0000;
                          });
                   right = Var d;
                 };
           };
         ])
      (Constant_range, 4, "4294967296 is not a value of u32");
  ]

(* Function values.

   pick is the code of [fn y => y + k], which captures k;
   count n takes, as its captured parameter pick_p, a closure known to be
   one of pick, and calls pick's code directly with pick_p as its
   environment; it is direct code, entered by a plain call;
   tally is count's twin as closure code;
   holder k builds the closure c of pick, a closure of pick2 (pick's
   twin) and a closure of tally capturing c, calls through c, calls count
   with it and calls pick's code directly with c as its environment. *)

let closure_type : Core_type.leaf = Function (Core_type.unmarked_function ~parameters:[ u32 ] ~results:[ u32 ])

let pick_name = Core_name.func names "pick" (at 30)

let py = var "y" u32 30

let pk = var "k" u32 30

let sum = var "sum" u32 31

let pick : Core_ir.func =
  Core_ir.func authority ~region:None
    ~name:pick_name
    ~parameters:[ py; pk ]
    ~captured:[ { variable = "k"; leaves = 1; known = None } ]
    ~results:[ u32 ]
    ~marks:Core_type.{ parameter_marks = [ Plain ]; result_marks = [ Plain ] }
    ~annotations:[]
    ~body:
      ({
        bindings =
          [
            bind [ sum ]
              (Operation { operation = Arithmetic Add; at = u32; left = Var py; right = Var pk })
              31;
          ];
        result = [ Var sum ];
      })

let count_name = Core_name.func names "count" (at 32)

let n = var "n" u32 32

let pick_p = var "pick_p" closure_type 32

let picked = var "picked" u32 33

let count_with environment : Core_ir.func =
  Core_ir.func authority ~region:None
    ~name:count_name
    ~parameters:[ n; pick_p ]
    ~captured:[ { variable = "pick"; leaves = 1; known = Some pick_name } ]
    ~results:[ u32 ]
    ~marks:Core_type.{ parameter_marks = [ Plain ]; result_marks = [ Plain ] }
    ~annotations:[]
    ~body:
      ({
        bindings =
          [
            bind [ picked ]
              (Core_ir.call_with_environment authority
                ~callee:pick_name ~region:None ~environment
                ~arguments:[ Var n ])
              33;
          ];
        result = [ Var picked ];
      })

(* tally is count's twin as closure code: a [Fn] names it, so no plain call
   enters it, and its captured parameter, known to hold a closure of pick,
   is given by the captures of its closures. *)
let tally_name = Core_name.func names "tally" (at 43)

let tn = var "n" u32 43

let tally_p = var "pick_p" closure_type 43

let tallied = var "tallied" u32 44

let tally : Core_ir.func =
  Core_ir.func authority ~region:None
    ~name:tally_name
    ~parameters:[ tn; tally_p ]
    ~captured:[ { variable = "pick"; leaves = 1; known = Some pick_name } ]
    ~results:[ u32 ]
    ~marks:Core_type.{ parameter_marks = [ Plain ]; result_marks = [ Plain ] }
    ~annotations:[]
    ~body:
      ({
        bindings =
          [
            bind [ tallied ]
              (Core_ir.call_with_environment authority
                ~callee:pick_name ~region:None ~environment:(Var tally_p)
                ~arguments:[ Var tn ])
              44;
          ];
        result = [ Var tallied ];
      })

let holder_name = Core_name.func names "holder" (at 34)

let hk = var "hk" u32 34

let hb = var "hb" Bool 34

let c = var "c" closure_type 35

let other = var "other" closure_type 35

let joined = var "joined" closure_type 36

let r1 = var "r1" u32 37

let r2 = var "r2" u32 38

let r3 = var "r3" u32 39

(* pick2 is pick's twin: closures of it have pick's type but not its code. *)
let pick2_name = Core_name.func names "pick2" (at 40)

let py2 = var "y" u32 40

let pk2 = var "k" u32 40

let sum2 = var "sum" u32 41

let pick2 : Core_ir.func =
  Core_ir.func authority ~region:None ~name:pick2_name ~parameters:[ py2; pk2 ]
    ~captured:pick.captured ~results:pick.results ~marks:pick.marks
    ~annotations:pick.annotations
    ~body:
      {
        bindings =
          [
            bind [ sum2 ]
              (Operation
                 { operation = Arithmetic Add; at = u32; left = Var py2; right = Var pk2 })
              41;
          ];
        result = [ Var sum2 ];
      }

let c2 = var "c2" closure_type 35

let cc = var "cc" closure_type 35

let closure_of captures = bind [ c ] (Core_ir.fn authority
  ~placement:(Core_ir.heap authority) ~code:pick_name ~captures) 35

let closure_of_pick2 = bind [ c2 ] (Core_ir.fn authority
  ~placement:(Core_ir.heap authority) ~code:pick2_name ~captures:[ Var hk ]) 35

(* A closure of tally, whose capture is known to hold a closure of pick. *)
let tally_closure captured = bind [ cc ] (Core_ir.fn authority
  ~placement:(Core_ir.heap authority) ~code:tally_name
  ~captures:[ captured ]) 35

let call_value_of callee : Core_ir.computation =
  Core_ir.call_value authority
    ~callee ~applied:Known_name ~region:None ~arguments:[ integer U32 1 ]

let call_count_with closure : Core_ir.computation =
  Core_ir.call authority
    ~contract:None ~region:None ~callee:count_name
    ~arguments:[ integer U32 2; closure ]

let call_direct_with environment : Core_ir.computation =
  Core_ir.call_with_environment authority
    ~region:None ~callee:pick_name ~environment ~arguments:[ integer U32 3 ]

(* [holder_with ?bindings ?call_value ?call_count ?call_direct ()] is
   holder with the bindings before its calls, its call through a value,
   its call of count and its direct call of pick's code given; each left
   out is the accepted program's: the closures c (of pick), c2 (of pick2)
   and cc (of tally, capturing c), then the calls through c, of count with
   c and of pick's code with c as its environment. *)
let holder_with
    ?(bindings = [ closure_of [ Var hk ]; closure_of_pick2; tally_closure (Var c) ])
    ?(call_value = call_value_of (Var c)) ?(call_count = call_count_with (Var c))
    ?(call_direct = call_direct_with (Var c)) () : Core_ir.func =
  Core_ir.func authority ~region:None
    ~name:holder_name
    ~parameters:[ hk; hb ]
    ~captured:[]
    ~results:[ u32; u32; u32 ]
    ~marks:Core_type.{ parameter_marks = [ Plain; Plain ]; result_marks = [ Plain; Plain; Plain ] }
    ~annotations:[]
    ~body:
      ({
        bindings =
          bindings
          @ [ bind [ r1 ] call_value 37; bind [ r2 ] call_count 38; bind [ r3 ] call_direct 39 ];
        result = [ Var r1; Var r2; Var r3 ];
      })

let holder = holder_with ()

let closures ?(count = count_with (Var pick_p)) ?(entries = [ holder_name ]) holder :
    Core_ir.program =
  { datatypes = []; functions = [ pick; pick2; count; tally; holder ]; entries; objects = [] }

(* Accepted, with the role the checker derived for each function: closure
   code where a Fn, a known capture or a call with an environment names
   it, direct code where only plain calls and entries do. *)
let closures_accepted () =
  match Core_check.check (closures holder) with
  | Error failure -> Alcotest.fail failure.what
  | Ok checked ->
      List.iter
        (fun (func, expected) ->
          let role = Core_check.role checked func in
          Alcotest.(check bool) (Core_name.func_text func) true (role = expected))
        [
          (pick_name, Core_check.Closure);
          (pick2_name, Core_check.Closure);
          (count_name, Core_check.Direct);
          (tally_name, Core_check.Closure);
          (holder_name, Core_check.Direct);
        ]

(* Two closures of pick joined by a match on hb: of the same function
   type, and neither is known to be the value the join gives. *)
let joined_bindings =
  [
    closure_of [ Var hk ];
    bind [ other ] (Core_ir.fn authority
      ~placement:(Core_ir.heap authority) ~code:pick_name
      ~captures:[ integer U32 5 ]) 35;
    bind [ joined ]
      (Match
         {
           subjects = [ Var hb ];
           rules =
             [
               {
                 guard = None;
                 patterns = [ Pat_constant (Bool true) ];
                 body = { bindings = []; result = [ Var c ] };
               };
               { guard = None; patterns = [ Pat_wildcard ]; body = { bindings = []; result = [ Var other ] } };
             ];
         })
      36;
  ]

let not_a_closure_of_pick what =
  Printf.sprintf "%s is not a closure of %s on every path" what (Core_name.func_text pick_name)

let a_capture_of_count = Printf.sprintf "a capture of %s" (Core_name.func_text count_name)

let a_capture_of_tally = Printf.sprintf "a capture of %s" (Core_name.func_text tally_name)

let r0 = var "r0" u32 36

(* A plain call of pick's code, passing its own leaf and its captured one. *)
let plain_call_of_pick : Core_ir.computation =
  Core_ir.call authority
    ~contract:None ~region:None ~callee:pick_name
    ~arguments:[ integer U32 3; Var hk ]

let closure_code_called_plainly func =
  Printf.sprintf
    "a plain call of %s, which is closure code: a function value, a known capture or a call \
     with an environment names it"
    (Core_name.func_text func)

(* count with [parameter] as its captured parameter, known to hold a
   closure of [code] where [code] is given. *)
let count_capturing parameter code : Core_ir.func =
  let count = count_with (Var parameter) in
  Core_ir.func authority ~region:None ~name:count.name ~parameters:[ n; parameter ]
    ~captured:[ { variable = "pick"; leaves = 1; known = code } ]
    ~results:count.results ~marks:count.marks ~annotations:count.annotations
    ~body:count.body

let pick_u32 = var "pick_p" u32 32

let ghost_name = Core_name.func names "ghost" (at 42)

(* A function type's marks: written in listings, dropped on a leaf that
   holds no reference, and part of its equality everywhere else. *)
let marked_function_types () =
  let refs = Core_type.Ref [ u32 ] in
  let of_marks on_ref on_data : Core_type.leaf =
    Function
      (Core_type.function_type ~passes_region:false
         ~parameters:[ (refs, on_ref); (u32, on_data) ]
         ~results:[ (refs, Plain) ])
  in
  Alcotest.(check string)
    "listed" "((local u32 ref * u32) -> u32 ref)"
    (Core_type.text (of_marks Local Local));
  Alcotest.(check bool)
    "a mark on data changes nothing" true
    (Core_type.equal (of_marks Local Local) (of_marks Local Plain));
  Alcotest.(check bool)
    "a mark on a reference makes another type" false
    (Core_type.equal (of_marks Local Plain) (of_marks Plain Plain))

(* keep_ref is closure code whose one parameter is a ref, a borrowing leaf;
   holder_of_ref builds a closure of it into a variable of the unmarked
   function type.  The program is accepted; marking the parameter [local]
   in keep_ref's code alone, the only difference, makes the closure's type
   another type than the variable's, and a mark count that is not the
   count of own parameters leaves the closure without a type. *)
let u32_ref : Core_type.leaf = Ref [ u32 ]

let keep_ref_name = Core_name.func names "keep_ref" (at 50)

let kept = var "kept" u32_ref 50

let kept_contents = var "contents" u32 51

let keep_ref marks : Core_ir.func =
  Core_ir.func authority ~region:None
    ~name:keep_ref_name
    ~parameters:[ kept ]
    ~captured:[]
    ~results:[ u32 ]
    ~marks
    ~annotations:[]
    ~body:
      ({
        bindings = [ bind [ kept_contents ] (Read_ref { ref = Var kept; leaf = 0 }) 51 ];
        result = [ Var kept_contents ];
      })

let holder_of_ref_name = Core_name.func names "holder_of_ref" (at 52)

let ref_closure =
  var "c" (Function (Core_type.unmarked_function ~parameters:[ u32_ref ] ~results:[ u32 ])) 53

let ref_closure_program parameter_marks : Core_ir.program =
  {
    datatypes = [];
    functions =
      [
        keep_ref Core_type.{ parameter_marks; result_marks = [ Plain ] };
        Core_ir.func authority ~region:None
          ~name:holder_of_ref_name
          ~parameters:[]
          ~captured:[]
          ~results:[]
          ~marks:(Core_type.unmarked ~parameters:[] ~results:[])
          ~annotations:[]
          ~body:
            ({
              bindings = [ bind [ ref_closure ] (Core_ir.fn authority
                ~placement:(Core_ir.heap authority) ~code:keep_ref_name
                ~captures:[]) 53 ];
              result = [];
            })
        ;
      ];
    entries = [ holder_of_ref_name ];
    objects = [];
  }

let ref_closure_accepted () =
  match Core_check.check (ref_closure_program [ Plain ]) with
  | Ok _ -> ()
  | Error failure -> Alcotest.fail failure.what

let function_refusals =
  [
    refused "a closure whose code alone marks its borrowing parameter"
      (ref_closure_program [ Local ])
      ( Operand_type,
        53,
        "a defined leaf: a leaf of type (u32 ref -> u32) where (local u32 ref -> u32) is expected" );
    refused "closure code with fewer marks than own parameters"
      (ref_closure_program [])
      (Exact_leaves, 50, "0 marks for 1 own parameters of " ^ Core_name.func_text keep_ref_name);
    refused "a lifted argument that is a join of two closures of its code"
      (closures
         (holder_with ~bindings:joined_bindings ~call_count:(call_count_with (Var joined)) ()))
      (Known_closure, 38, not_a_closure_of_pick a_capture_of_count);
    refused "a lifted argument that is a closure of other code of its type"
      (closures (holder_with ~call_count:(call_count_with (Var c2)) ()))
      (Known_closure, 38, not_a_closure_of_pick a_capture_of_count);
    refused "a closure's capture that is a closure of other code of its type"
      (closures
         (holder_with ~bindings:[ closure_of [ Var hk ]; closure_of_pick2; tally_closure (Var c2) ] ()))
      (Known_closure, 35, not_a_closure_of_pick a_capture_of_tally);
    refused "a closure's capture that is a join"
      (closures (holder_with ~bindings:(joined_bindings @ [ tally_closure (Var joined) ]) ()))
      (Known_closure, 35, not_a_closure_of_pick a_capture_of_tally);
    refused "a plain call of code a Fn also names"
      (closures (holder_with ~call_direct:plain_call_of_pick ()))
      (One_entry, 39, closure_code_called_plainly pick_name);
    refused "a Fn of code a plain call also enters, the call after it"
      (closures
         (holder_with
            ~bindings:
              [
                closure_of [ Var hk ];
                closure_of_pick2;
                bind [ cc ] (Core_ir.fn authority
                  ~placement:(Core_ir.heap authority) ~code:count_name
                  ~captures:[ Var c ]) 35;
              ]
            ()))
      (One_entry, 38, closure_code_called_plainly count_name);
    refused "a plain call before the only reference that makes its code closure code"
      (closures
         (holder_with
            ~bindings:
              [
                bind [ r0 ] (Core_ir.call authority
                  ~contract:None ~region:None ~callee:pick2_name
                  ~arguments:[ integer U32 3; Var hk ]) 36;
                closure_of [ Var hk ];
                closure_of_pick2;
                tally_closure (Var c);
              ]
            ()))
      (One_entry, 36, closure_code_called_plainly pick2_name);
    refused "a plain call of code a Fn inside a match rule names"
      (closures
         (holder_with
            ~bindings:
              [
                closure_of [ Var hk ];
                bind [ c2 ]
                  (Match
                     {
                       subjects = [ Var hb ];
                       rules =
                         [
                           {
                             guard = None;
                             patterns = [ Pat_wildcard ];
                             body =
                               {
                                 bindings = [ bind [ other ] (Core_ir.fn authority
                                   ~placement:(Core_ir.heap authority)
                                   ~code:pick2_name ~captures:[ Var hk ]) 35 ];
                                 result = [ Var other ];
                               };
                           };
                         ];
                     })
                  35;
                tally_closure (Var c);
                bind [ r0 ] (Core_ir.call authority
                  ~contract:None ~region:None ~callee:pick2_name
                  ~arguments:[ integer U32 3; Var hk ]) 36;
              ]
            ()))
      (One_entry, 36, closure_code_called_plainly pick2_name);
    refused "a plain call of code that only a known capture and a call with an environment name"
      (closures
         (holder_with ~bindings:[ closure_of_pick2 ] ~call_value:(call_value_of (Var c2))
            ~call_count:
              (Operation { operation = Arithmetic Add; at = u32; left = Var hk; right = Var hk })
            ~call_direct:plain_call_of_pick ()))
      (One_entry, 39, closure_code_called_plainly pick_name);
    refused "an entry that is closure code"
      (closures ~entries:[ holder_name; pick_name ] holder)
      ( One_entry,
        30,
        Printf.sprintf
          "entry %s is closure code: a function value, a known capture or a call with an \
           environment names it"
          (Core_name.func_text pick_name) );
    refused "a direct call's environment that is a join"
      (closures
         (holder_with ~bindings:joined_bindings ~call_direct:(call_direct_with (Var joined)) ()))
      (Known_closure, 39, not_a_closure_of_pick "the environment");
    refused "a direct call's environment that is a closure of other code of its type"
      (closures (holder_with ~call_direct:(call_direct_with (Var c2)) ()))
      (Known_closure, 39, not_a_closure_of_pick "the environment");
    refused "a direct call's environment from a parameter not known to hold one"
      (closures ~count:(count_capturing pick_p None) holder)
      (Known_closure, 33, not_a_closure_of_pick "the environment");
    refused "an entry with a known capture"
      (closures ~entries:[ holder_name; count_name ] holder)
      ( Known_closure,
        32,
        Printf.sprintf "entry %s has a capture known to hold a closure"
          (Core_name.func_text count_name) );
    refused "a known capture of no closure type"
      (closures ~count:(count_capturing pick_u32 (Some pick_name)) holder)
      ( Operand_type,
        32,
        Printf.sprintf "%s: a leaf of type u32 where %s is expected"
          (Core_name.var_text pick_u32) (Core_type.text closure_type) );
    refused "a capture known to hold a closure of undeclared code"
      (closures ~count:(count_capturing pick_p (Some ghost_name)) holder)
      (Declared, 32, Printf.sprintf "function %s is not declared" (Core_name.func_text ghost_name));
    refused "a direct call's environment of no closure type"
      (closures (holder_with ~call_direct:(call_direct_with (Var hk)) ()))
      ( Operand_type,
        39,
        Printf.sprintf "the environment: a leaf of type u32 where %s is expected"
          (Core_type.text closure_type) );
    refused "equality of closures"
      (closures
         (holder_with
            ~call_value:
              (Operation
                 { operation = Equality Equal_to; at = closure_type; left = Var c; right = Var c })
            ()))
      (Operation_type, 37, "the operation is not defined at " ^ Core_type.text closure_type);
    refused "a closure with a capture too few"
      (closures (holder_with ~bindings:[ closure_of [] ] ()))
      (Exact_leaves, 35, "the captures: 0 leaves where its place takes 1");
    refused "a closure capturing a leaf of another type"
      (closures (holder_with ~bindings:[ closure_of [ Constant (Bool true) ] ] ()))
      (Operand_type, 35, "the captures: a leaf of type bool where u32 is expected");
    refused "a call through a leaf of no function type"
      (closures (holder_with ~call_value:(call_value_of (Var hk)) ()))
      (Operand_type, 37, "a call through a leaf of type u32");
    refused "a call through a value with an argument too many"
      (closures
         (holder_with
            ~call_value:(Core_ir.call_value authority
              ~region:None ~callee:(Var c) ~applied:Known_name
              ~arguments:[ integer U32 1; integer U32 1 ])
            ()))
      (Exact_leaves, 37, "the arguments: 2 leaves where its place takes 1");
    refused "a direct call with an environment and the captured leaves too"
      (closures
         (holder_with
            ~call_direct:
              (Core_ir.call_with_environment authority
                ~callee:pick_name ~region:None ~environment:(Var c)
                ~arguments:[ integer U32 3; integer U32 4 ])
            ()))
      (Exact_leaves, 39, "the arguments: 2 leaves where its place takes 1");
  ]

(* Regions: a program of its own, on lines 60 to 74.

   fun fill r n = let c = Circle n at r; k = ref n at r in n
   fun build n2 =
     region q limit 64 in
       let y = fill (q, n2); g = (fn (s, m) => step (s, m)) at q; z = g (q, y)
       in z end
   fun step s m = m        (closure code: a function value of it passes s)
   fun plain p = p *)

let region_r = Core_name.region authority names (Block "r") (at 60)

let fill_name = Core_name.func names "fill" (at 60)

let fill_n = var "n" u32 60

let fill_c = var "c" (Datatype shape) 61

let fill_k = var "k" u32_ref 62

let fill_placing placement : Core_ir.func =
  Core_ir.func authority
    ~region:(Some region_r)
    ~name:fill_name
    ~parameters:[ fill_n ]
    ~captured:[]
    ~results:[ u32 ]
    ~marks:(Core_type.unmarked ~parameters:[ () ] ~results:[ () ])
    ~annotations:[]
    ~body:
      ({
        bindings =
          [
            bind [ fill_c ]
              (Core_ir.construct authority
                ~constructor:circle ~placement ~payload:[ Var fill_n ])
              61;
            bind [ fill_k ] (Core_ir.new_ref authority
              ~placement:(Core_ir.in_region authority region_r)
              ~contents:[ Var fill_n ]) 62;
          ];
        result = [ Var fill_n ];
      })

let region_s = Core_name.region authority names (Block "s") (at 70)

let step_name = Core_name.func names "step" (at 70)

let step_m = var "m" u32 70

let step : Core_ir.func =
  Core_ir.func authority
    ~region:(Some region_s)
    ~name:step_name
    ~parameters:[ step_m ]
    ~captured:[]
    ~results:[ u32 ]
    ~marks:(Core_type.unmarked ~parameters:[ () ] ~results:[ () ])
    ~annotations:[]
    ~body:({ bindings = []; result = [ Var step_m ] })

let plain_name = Core_name.func names "plain" (at 71)

let plain_p = var "p" u32 71

let plain : Core_ir.func =
  Core_ir.func authority ~region:None
    ~name:plain_name
    ~parameters:[ plain_p ]
    ~captured:[]
    ~results:[ u32 ]
    ~marks:(Core_type.unmarked ~parameters:[ () ] ~results:[ () ])
    ~annotations:[]
    ~body:({ bindings = []; result = [ Var plain_p ] })

let build_name = Core_name.func names "build" (at 63)

let build_n = var "n2" u32 63

let region_q = Core_name.region authority names (Block "q") (at 64)

let build_v = var "v" u32 64

let build_y = var "y" u32 65

let build_g =
  var "g"
    (Function
       (Core_type.function_type ~passes_region:true ~parameters:[ (u32, Plain) ]
          ~results:[ (u32, Plain) ]))
    66

let build_z = var "z" u32 67

let call_fill region = bind [ build_y ] (Core_ir.call authority
  ~contract:None ~callee:fill_name ~region ~arguments:[ Var build_n ]) 65

let closure_of_step =
  bind [ build_g ] (Core_ir.fn authority
    ~code:step_name ~placement:(Core_ir.in_region authority region_q)
    ~captures:[]) 66

let call_g region =
  bind [ build_z ] (Core_ir.call_value authority
    ~callee:(Var build_g) ~applied:Function_value ~region
    ~arguments:[ Var build_y ]) 67

(* [build_with ?limit bindings result]: [build], its body one region block
   of [bindings] that gives [result]. *)
let build_with ?(limit = Core_ir.Stated (Exact.of_int 64)) bindings result : Core_ir.func =
  Core_ir.func authority ~region:None
    ~name:build_name
    ~parameters:[ build_n ]
    ~captured:[]
    ~results:[ u32 ]
    ~marks:(Core_type.unmarked ~parameters:[ () ] ~results:[ () ])
    ~annotations:[]
    ~body:
      ({
        bindings =
          [
            bind [ build_v ]
              (Core_ir.region_block authority
                ~region:region_q ~limit ~body:{ bindings; result = [ result ] })
              64;
          ];
        result = [ Var build_v ];
      })

let regions_program ?(fill = fill_placing (Core_ir.in_region authority region_r)) build : Core_ir.program =
  {
    datatypes = [ shape_declaration ];
    functions = [ fill; build; step; plain ];
    entries = [ build_name ];
    objects = [];
  }

let regions_accepted_program =
  regions_program
    (build_with [ call_fill (Some region_q); closure_of_step; call_g (Some region_q) ] (Var build_z))

let regions_text =
  {|datatype shape.0 =
  | Circle of u32
  | Square of u32, u32
  | Empty
fun fill.62 region r.61 (n.63 : u32) : (u32) =
  let c.64 : shape.0 = Circle (n.63) at r.61
  let k.65 : u32 ref = ref (n.63) at r.61
  in (n.63)
fun build.71 (n2.72 : u32) : (u32) =
  let v.74 : u32 = region q.73 limit 64
    let y.75 : u32 = call fill.62 (n2.72) passing q.73
    let g.76 : ((region * u32) -> u32) = fn step.67 () at q.73
    let z.77 : u32 = call value g.76 (y.75) passing q.73
    in (z.77)
  in (v.74)
fun step.67 region s.66 (m.68 : u32) : (u32) =
  in (m.68)
fun plain.69 (p.70 : u32) : (u32) =
  in (p.70)
|}

let regions_accepted () =
  (match Core_check.check regions_accepted_program with
  | Ok _ -> ()
  | Error failure -> Alcotest.fail failure.what);
  Alcotest.(check string) "listing" regions_text (Core_print.program regions_accepted_program)

(* A region nested in [build]'s, on lines 72 and 73, where [Circle n2] is
   placed in the outer one. *)
let region_q2 = Core_name.region authority names (Block "q2") (at 72)

let inner_v = var "inner" u32 72

let inner_c = var "c2" (Datatype shape) 73

let placed_in_outer_region =
  bind [ inner_v ]
    (Core_ir.region_block authority
      ~region:region_q2 ~limit:(Stated (Exact.of_int 32))
      ~body:
        {
          bindings =
            [
              bind [ inner_c ]
                (Core_ir.construct authority ~constructor:circle
                   ~placement:(Core_ir.in_region authority region_q)
                   ~payload:[ Var build_n ])
                73;
            ];
          result = [ Var build_n ];
        })
    72

let region_q_again =
  bind [ inner_v ]
    (Core_ir.region_block authority
      ~region:region_q ~limit:(Stated (Exact.of_int 32))
      ~body:{ bindings = []; result = [ Var build_n ] })
    72

(* The copy of a region block renames what it defines itself: the block's
   result and the copy's result name the copies of what the block
   computes, and its caller is asked only about the one variable read
   from outside the block. *)
let copy_renames_its_own () =
  let outside = var "outside" u32 90 in
  let sum = var "sum" u32 91 in
  let held = var "held" u32 92 in
  let block : Core_ir.block =
    {
      bindings =
        [
          bind [ held ]
            (Core_ir.region_block authority ~region:region_r ~limit:(Stated (Exact.of_int 32))
               ~body:
                 {
                   bindings =
                     [
                       bind [ sum ]
                         (Operation
                            {
                              operation = Arithmetic Add;
                              at = u32;
                              left = Var outside;
                              right = integer U32 1;
                            })
                         91;
                     ];
                   result = [ Var sum ];
                 })
            92;
        ];
      result = [ Var held ];
    }
  in
  let asked = ref [] in
  let free var =
    asked := var :: !asked;
    integer U32 7
  in
  let copied = Core_ir.copy_block names block ~free ~step:ignore in
  let only what = function [ x ] -> x | [] | _ :: _ :: _ -> Alcotest.fail (what ^ ", not one") in
  let var what (o : Core_ir.operand) =
    match o with Var v -> v | Constant _ -> Alcotest.fail (what ^ ", a constant")
  in
  let held_binding = only "the copy's bindings" copied.bindings in
  let opened =
    match held_binding.computation with
    | Region_block opened -> opened
    | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
    | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
    | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
    | Decide _ | Scoped_call _ ->
        Alcotest.fail "the copy holds no region block"
  in
  let sum_binding = only "the block's bindings" opened.body.bindings in
  let read =
    match sum_binding.computation with
    | Operation { left; operation = _; at = _; right = _ } -> left
    | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _ | Fn _
    | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
    | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
    | Decide _ | Region_block _ | Scoped_call _ ->
        Alcotest.fail "the block's copy holds no operation"
  in
  let sum_copy = only "what the inner binding defines" sum_binding.defined in
  let held_copy = only "what the region block defines" held_binding.defined in
  let fresh what copy original =
    Alcotest.(check bool) what false (Core_name.same_var copy original)
  in
  fresh "the inner value is a new variable" sum_copy sum;
  fresh "the block's value is a new variable" held_copy held;
  Alcotest.(check bool) "the region is a new one" false
    (Core_name.same_region opened.region region_r);
  Alcotest.(check bool) "the free read is what the caller gave" true
    (match read with Constant _ -> true | Var _ -> false);
  Alcotest.(check bool) "the block results in the inner copy" true
    (Core_name.same_var (var "the block's result" (only "the block's result" opened.body.result)) sum_copy);
  Alcotest.(check bool) "the copy results in the block's copy" true
    (Core_name.same_var (var "the copy's result" (only "the copy's result" copied.result)) held_copy);
  Alcotest.(check bool) "the caller is asked about the free variable alone" true
    (match !asked with [ only ] -> Core_name.same_var only outside | [] | _ :: _ :: _ -> false)

(* The copy of a decision renames what its guard steps and joins define:
   the guard's result names its copy, the join's body reads its own
   parameter's copy, and the jumps' reads of a variable from outside are
   what the caller gave. *)
let copy_renames_a_decision () =
  let outside = var "outside" u32 93 in
  let tested = var "tested" Bool 94 in
  let parameter = var "parameter" u32 95 in
  let next = var "next" u32 96 in
  let chosen = var "chosen" u32 97 in
  let add left : Core_ir.computation =
    Operation { operation = Arithmetic Add; at = u32; left; right = integer U32 1 }
  in
  let guard : Core_ir.block =
    {
      bindings =
        [
          bind [ tested ]
            (Operation
               {
                 operation = Equality Equal_to;
                 at = u32;
                 left = Var outside;
                 right = integer U32 0;
               })
            94;
        ];
      result = [ Var tested ];
    }
  in
  let join : Core_ir.join =
    {
      join_parameters = [ parameter ];
      join_body =
        { bindings = [ bind [ next ] (add (Var parameter)) 96 ]; result = [ Var next ] };
    }
  in
  let jump argument : Core_ir.tree = Jump { join = 0; arguments = [ argument ] } in
  let block : Core_ir.block =
    {
      bindings =
        [
          bind [ chosen ]
            (Decide
               {
                 joins = [ join ];
                 tree =
                   Guard
                     { guard = { test = guard; gives = [] }; pass = jump (Var outside); fail = jump (integer U32 2) };
               })
            97;
        ];
      result = [ Var chosen ];
    }
  in
  let free (_ : Core_name.var) = integer U32 7 in
  let copied = Core_ir.copy_block names block ~free ~step:ignore in
  let only what = function [ x ] -> x | [] | _ :: _ :: _ -> Alcotest.fail (what ^ ", not one") in
  let var what (o : Core_ir.operand) =
    match o with Var v -> v | Constant _ -> Alcotest.fail (what ^ ", a constant")
  in
  let joins, tree =
    match (only "the copy's bindings" copied.bindings).computation with
    | Decide { joins; tree } -> (joins, tree)
    | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
    | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
    | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
    | Region_block _ | Scoped_call _ ->
        Alcotest.fail "the copy holds no decision"
  in
  let guard_copy, pass =
    match tree with
    | Guard { guard = { test = guard; gives = _ }; pass; fail = _ } -> (guard, pass)
    | Jump _ | Switch _ | Test _ | Step _ ->
        Alcotest.fail "the copy's tree is no guard step"
  in
  let tested_binding = only "the guard's bindings" guard_copy.bindings in
  let tested_copy = only "what the guard defines" tested_binding.defined in
  let join_copy = only "the copy's joins" joins in
  let parameter_copy = only "the join's parameters" join_copy.join_parameters in
  let next_binding = only "the join's bindings" join_copy.join_body.bindings in
  let read =
    match next_binding.computation with
    | Operation { left; operation = _; at = _; right = _ } -> left
    | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _ | Fn _
    | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
    | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
    | Decide _ | Region_block _ | Scoped_call _ ->
        Alcotest.fail "the join's copy holds no operation"
  in
  let same what copy original =
    Alcotest.(check bool) what true (Core_name.same_var copy original)
  in
  let fresh what copy original =
    Alcotest.(check bool) what false (Core_name.same_var copy original)
  in
  let guard_read =
    match tested_binding.computation with
    | Operation { left; operation = _; at = _; right = _ } -> left
    | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _ | Fn _
    | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
    | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
    | Decide _ | Region_block _ | Scoped_call _ ->
        Alcotest.fail "the guard's copy holds no operation"
  in
  fresh "the guard's value is a new variable" tested_copy tested;
  Alcotest.(check bool) "the guard's free read is what the caller gave" true
    (match guard_read with Constant _ -> true | Var _ -> false);
  same "the join results in its binding's copy"
    (var "the join's result" (only "the join's result" join_copy.join_body.result))
    (only "what the join's binding defines" next_binding.defined);
  fresh "the join's parameter is a new variable" parameter_copy parameter;
  same "the guard results in its copy"
    (var "the guard's result" (only "the guard's result" guard_copy.result))
    tested_copy;
  same "the join reads its parameter's copy" (var "the join's read" read) parameter_copy;
  Alcotest.(check bool) "the jump's free read is what the caller gave" true
    (match pass with
     | Jump { join = _; arguments = [ argument ] } -> (
         match argument with Constant _ -> true | Var _ -> false)
     | Jump _ | Switch _ | Guard _ | Test _ | Step _ -> false)

(* A clone has a new parameter for each of the code's, a body reading
   them, and the copy's result; code that takes a region is refused. *)
let clone_returns_the_copy () =
  let parameter = var "parameter" u32 98 in
  let next = var "next" u32 99 in
  let marks = Core_type.{ parameter_marks = [ Plain ]; result_marks = [ Plain ] } in
  let code region =
    Core_ir.func authority ~name:(Core_name.func names "code" (at 98)) ~region
      ~parameters:[ parameter ] ~captured:[] ~results:[ u32 ] ~marks ~annotations:[]
      ~body:
        {
          bindings =
            [
              bind [ next ]
                (Operation
                   {
                     operation = Arithmetic Add;
                     at = u32;
                     left = Var parameter;
                     right = integer U32 1;
                   })
                99;
            ];
          result = [ Var next ];
        }
  in
  let name = Core_name.func names "clone" (at 98) in
  let original = code None in
  let clone = Core_ir.clone names original ~name in
  let only what = function [ x ] -> x | [] | _ :: _ :: _ -> Alcotest.fail (what ^ ", not one") in
  let parameter_copy = only "the clone's parameters" clone.parameters in
  let next_binding = only "the clone's bindings" clone.body.bindings in
  let next_copy = only "what the clone's binding defines" next_binding.defined in
  let read_var what (o : Core_ir.operand) =
    match o with Var v -> v | Constant _ -> Alcotest.fail (what ^ ", a constant")
  in
  let reads_its_parameter =
    match next_binding.computation with
    | Operation { left; operation = _; at = _; right = _ } ->
        Core_name.same_var (read_var "the clone's read" left) parameter_copy
    | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
    | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
    | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
    | Decide _ | Region_block _ | Scoped_call _ ->
        false
  in
  Alcotest.(check bool) "the clone has the name given" true
    (Core_name.compare_func clone.name name = 0);
  Alcotest.(check bool) "the parameter is a new variable" false
    (Core_name.same_var parameter_copy parameter);
  Alcotest.(check bool) "the body reads the new parameter" true reads_its_parameter;
  Alcotest.(check bool) "the clone returns the copy's result" true
    (Core_name.same_var
       (read_var "the clone's result" (only "the clone's result" clone.body.result))
       next_copy);
  Alcotest.(check bool) "the clone keeps the results and marks" true
    (clone.results = original.results && clone.marks = original.marks);
  Alcotest.(check bool) "the clone keeps the captures and annotations" true
    (clone.captured == original.captured && clone.annotations == original.annotations);
  Alcotest.check_raises "code that takes a region is refused"
    (Invalid_argument "Core_ir.clone: a function that takes a region") (fun () ->
      ignore (Core_ir.clone names (code (Some region_r)) ~name));
  let unbound = var "unbound" u32 100 in
  let reads_unbound : Core_ir.computation =
    Operation
      { operation = Arithmetic Add; at = u32; left = Var unbound; right = integer U32 1 }
  in
  let open_code = Core_ir.updated original ~bindings:[ bind [ next ] reads_unbound 100 ] in
  Alcotest.check_raises "a body reading a variable it does not bind is refused"
    (Invalid_argument "Core_ir.clone: a body that reads a variable the function does not bind")
    (fun () -> ignore (Core_ir.clone names open_code ~name))

let region_refusals =
  let q = Core_name.region_text region_q in
  [
    refused "an allocation in a region of another function"
      (regions_program ~fill:(fill_placing (Core_ir.in_region authority region_q))
         (build_with [ call_fill (Some region_q) ] (Var build_y)))
      ( Region_scope,
        61,
        Printf.sprintf "the constructor names %s, which is not a region of this function open here" q
      );
    refused "an allocation in a region open but not the innermost"
      (regions_program (build_with [ placed_in_outer_region ] (Var inner_v)))
      ( Innermost_region,
        73,
        Printf.sprintf "the constructor names %s, which is open but not the innermost open region, %s" q
          (Core_name.region_text region_q2) );
    refused "a call that passes a region to a function that takes none"
      (regions_program
         (build_with
            [ bind [ build_y ] (Core_ir.call authority
              ~contract:None ~callee:plain_name ~region:(Some region_q)
              ~arguments:[ Var build_n ]) 65 ]
            (Var build_y)))
      ( Region_passing,
        65,
        Printf.sprintf "the call passes %s to %s, which takes no region" q (Core_name.func_text plain_name) );
    refused "a call that passes no region to a function that takes one"
      (regions_program (build_with [ call_fill None ] (Var build_y)))
      ( Region_passing,
        65,
        Printf.sprintf "the call passes no region to %s, which takes one" (Core_name.func_text fill_name) );
    refused "a call through a function value whose type passes a region, passing none"
      (regions_program
         (build_with [ call_fill (Some region_q); closure_of_step; call_g None ] (Var build_z)))
      (Region_passing, 67, "the call passes no region to the function value, which takes one");
    refused "a region opened twice"
      (regions_program (build_with [ region_q_again ] (Var inner_v)))
      (One_definition, 64, Printf.sprintf "region %s is defined twice" q);
    refused "an entry that takes a region"
      { regions_accepted_program with entries = [ fill_name ] }
      ( Region_passing,
        60,
        Printf.sprintf "entry %s takes a region, which nothing entering it passes"
          (Core_name.func_text fill_name) );
    refused "a region limit of 2^32 bytes"
      (regions_program
         (build_with
            ~limit:(Stated (Exact.of_unsigned_int64 0x1_0000_0000L))
            [ call_fill (Some region_q) ] (Var build_y)))
      (Constant_range, 64, "a region limit of 4294967296 bytes, not a count below 2^32");
    refused "a computed region limit of type i32"
      (regions_program
         (build_with
            ~limit:(Computed (Constant (Integer { integer = I32; value = Exact.of_int 64 })))
            [ call_fill (Some region_q) ] (Var build_y)))
      ( Operand_type,
        64,
        "a region limit: a leaf of type int where u32 is expected" );
  ]

(* The window load and the byte reversal, in a function of an owner and
   an offset: [loaded] the 16 bits 8 bits past the offset, [reversed]
   their two bytes swapped.  Each refusal replaces one of the two. *)
let window_owner = var "o" Owner 30
let window_offset = var "p" (Integer I32) 30
let loaded = var "l" u32 31
let reversed = var "v" u32 32
let window_name = Core_name.func names "window" (at 30)

let window_load : Core_ir.computation =
  Load_window { owner = Var window_owner; offset = Var window_offset; counted = In_bits; width = 16; displacement = 8 }

let window_program ?(load = window_load)
    ?(reverse = Core_ir.Reverse_bytes { at = U32; count = 2; operand = Var loaded }) () :
    Core_ir.program =
  let window =
    Core_ir.func authority ~region:None
      ~name:window_name
      ~captured:[] ~parameters:[ window_owner; window_offset ] ~results:[ u32 ]
      ~marks:Core_type.{ parameter_marks = [ Plain; Plain ]; result_marks = [ Plain ] }
      ~annotations:[]
      ~body:{ bindings = [ bind [ loaded ] load 31; bind [ reversed ] reverse 32 ];
              result = [ Var reversed ] }
  in
  { datatypes = []; functions = [ window ]; entries = []; objects = [] }

let window_accepted () =
  match Core_check.check (window_program ()) with
  | Ok validated ->
      Alcotest.(check string) "listing"
        (String.concat "\n"
           [
             "fun window.85 (o.81 : owner, p.82 : int) : (u32) =";
             "  let l.83 : u32 = window o.81 p.82 at 8 width 16";
             "  let v.84 : u32 = reverse@u32 2 l.83";
             "  in (v.84)";
             "";
           ])
        (Core_print.program (Core_check.program validated))
  | Error failure -> Alcotest.fail failure.what

let window_load_with ~width ~displacement : Core_ir.computation =
  Load_window { owner = Var window_owner; offset = Var window_offset; counted = In_bits; width; displacement }

(* The edges of the window: 32 bits is one slot's u32, 33 bits a u64,
   and the largest displacement is accepted. *)
let window_edges () =
  let gives width displacement integer =
    let defined = var "e" (Integer integer) 33 in
    let load = window_load_with ~width ~displacement in
    let program = window_program () in
    let func = List.hd program.functions in
    let body : Core_ir.block =
      { func.body with bindings = func.body.bindings @ [ bind [ defined ] load 33 ] }
    in
    match Core_check.check { program with functions = [ Core_ir.with_body authority func body ] } with
    | Ok _ -> ()
    | Error failure -> Alcotest.fail failure.what
  in
  gives 32 0 U32;
  gives 33 0 U64;
  gives 64 1023 U64

let window_refusals =
  [
    refused "a window of no bits"
      (window_program ~load:(window_load_with ~width:0 ~displacement:8) ())
      (Operation_type, 31, "a window of 0 bits");
    refused "a window wider than 64 bits"
      (window_program ~load:(window_load_with ~width:65 ~displacement:8) ())
      (Operation_type, 31, "a window of 65 bits");
    refused "a window past the largest displacement"
      (window_program ~load:(window_load_with ~width:16 ~displacement:1024) ())
      (Operation_type, 31, "a window 1024 bits from its base");
    refused "a window of 33 bits defining a u32"
      (window_program ~load:(window_load_with ~width:33 ~displacement:8) ())
      (Operand_type, 31, "a defined leaf: a leaf of type u32 where u64 is expected");
    refused "a window loaded from an int"
      (window_program
         ~load:(Load_window { owner = Var window_offset; counted = In_bits; offset = Var window_offset; width = 16;
                              displacement = 8 })
         ())
      (Operand_type, 31, "the operands: a leaf of type int where owner is expected");
    refused "a build field wider than its value"
      (window_program
         ~load:
           (Core_ir.build authority ~place:(Made { placement = Core_ir.heap authority; string = Bits_view })
              ~length:(Constant (Integer { integer = I32; value = Exact.of_int 33 }))
              ~fields:[ Integer_bits { value = Var window_offset; width = 33 } ])
         ())
      (Whole_build, 31, "a field of 33 bits of a value of type int");
    refused "an append to what is no writer"
      (window_program
         ~load:
           (Core_ir.build authority ~place:(Appended_to (Constant (Integer { integer = U64; value = Exact.of_int 7 })))
              ~length:(Constant (Integer { integer = I32; value = Exact.of_int 8 }))
              ~fields:[ Integer_bits { value = Var window_offset; width = 8 } ])
         ())
      (Whole_build, 31, "a writer of type u64 where writer is expected");
    refused "a check of a field of 65 bits"
      (window_program
         ~load:
           (Check_field
              { at = I32; field = { bits = 65; signed = true }; operand = Var window_offset })
         ())
      (Operation_type, 31, "an integer field of 65 bits");
    refused "a reversal of more bytes than a u32 holds"
      (window_program ~reverse:(Reverse_bytes { at = U32; count = 5; operand = Var loaded }) ())
      (Operation_type, 32, "a reversal of 5 bytes at u32");
    refused "a reversal of one byte"
      (window_program ~reverse:(Reverse_bytes { at = U32; count = 1; operand = Var loaded }) ())
      (Operation_type, 32, "a reversal of 1 bytes at u32");
    refused "a reversal at a signed type"
      (window_program ~reverse:(Reverse_bytes { at = I32; count = 2; operand = Var loaded }) ())
      (Operation_type, 32, "a reversal of 2 bytes at int");
  ]

(* Values a guard or a step gives: [is_red] with [t] the [bool] of a
   decision on [k] whose guard, or step, gives one [u32] leaf to the join
   point that tests it.  [pass] and [fail] are the guard's two subtrees,
   given the variable the guard gives. *)
let red_check = var "red" Bool 18
let red_given = var "given" u32 18
let tested = var "tested" u32 18
let tested_against = var "is_seven" Bool 18

let colored = var "colored" (Datatype color) 18

(* Whether [var] is 7. *)
let seven var : Core_ir.block =
  {
    bindings =
      [
        bind [ tested_against ]
          (Operation
             { operation = Equality Equal_to; at = u32; left = Var var; right = integer U32 7 })
          18;
      ];
    result = [ Var tested_against ];
  }

let given_joins : Core_ir.join list =
  [
    { join_parameters = [ tested ]; join_body = seven tested };
    { join_parameters = []; join_body = { bindings = []; result = [ Constant (Bool false) ] } };
  ]

let red_guard ~gives : Core_ir.guard =
  {
    test =
      {
        bindings =
          [
            bind [ red_check ]
              (Operation
                 {
                   operation = Equality Equal_to;
                   at = Datatype color;
                   left = Var k;
                   right = Constant red;
                 })
              18;
          ];
        result = [ Var red_check; integer U32 7 ];
      };
    gives;
  }

let deciding tree =
  replace_function (is_red_with [ bind [ t ] (Decide { joins = given_joins; tree }) 18 ])

let guard_giving ~pass ~fail =
  deciding
    (Guard
       {
         guard = red_guard ~gives:[ red_given ];
         pass = pass red_given;
         fail = fail red_given;
       })

let jump join arguments : Core_ir.tree = Jump { join; arguments }

(* A two-way test whose block is [red_guard]'s, resulting in [result]. *)
let red_test ~pass result =
  let { Core_ir.test; gives = _ } = red_guard ~gives:[] in
  deciding (Test { test = { test with result }; pass; fail = jump 1 [] })

let checks_out program () =
  match Core_check.check program with
  | Ok _ -> ()
  | Error failure -> Alcotest.fail failure.what

let given_accepted =
  [
    Alcotest.test_case "a guard's leaf reaches its join point where it passes" `Quick
      (checks_out
         (guard_giving
            ~pass:(fun given -> jump 0 [ Var given ])
            ~fail:(fun _ -> jump 1 [])));
    Alcotest.test_case "a two-way test of the tree" `Quick
      (checks_out (red_test ~pass:(jump 0 [ integer U32 7 ]) [ Var red_check ]));
    Alcotest.test_case "a step's leaf reaches its subtree" `Quick
      (checks_out
         (deciding
            (Step
               {
                 step = { bindings = []; result = [ integer U32 7 ] };
                 gives = [ red_given ];
                 next = jump 0 [ Var red_given ];
               })));
    Alcotest.test_case "a rule's guard gives its block a leaf" `Quick
      (checks_out
         (replace_function
            (is_red_with
               [
                 bind [ t ]
                   (Match
                      {
                        subjects = [ Var k ];
                        rules =
                          [
                            {
                              patterns = [ Pat_wildcard ];
                              guard = Some (red_guard ~gives:[ red_given ]);
                              body = seven red_given;
                            };
                            { patterns = [ Pat_wildcard ]; guard = None;
                              body = { bindings = []; result = [ Constant (Bool false) ] } };
                          ];
                      })
                   18;
               ])));
  ]

let given_refusals =
  [
    refused "a guard's leaf left out of the jump's arguments"
      (guard_giving ~pass:(fun _ -> jump 0 []) ~fail:(fun _ -> jump 1 []))
      (Exact_leaves, 18, "the jump's arguments: 0 leaves where its place takes 1");
    refused "a guard's leaf read where the guard gave false"
      (guard_giving ~pass:(fun _ -> jump 1 []) ~fail:(fun given -> jump 0 [ Var given ]))
      (Scope, 18, in_scope_message red_given);
    refused "a two-way test that results in no bool"
      (red_test ~pass:(jump 1 []) [ integer U32 7 ])
      (Operand_type, 18, "the block's result: a leaf of type u32 where bool is expected");
    refused "a leaf of a two-way test read where it passed"
      (red_test ~pass:(jump 0 [ Var red_check ]) [ Var red_check ])
      (Scope, 18, in_scope_message red_check);
    refused "a step that gives a leaf of a datatype"
      (deciding
         (Step
            {
              step = { bindings = []; result = [ Var k ] };
              gives = [ colored ];
              next = jump 1 [];
            }))
      ( Operand_type,
        18,
        Printf.sprintf "%s, given by a guard or a step, is not a scalar"
          (Core_name.var_text colored) );
  ]

(* ---- Scoped calls ---- *)

(* The program with a function more, which makes a scoped call of the operation
   of [form] with a callback of the type [interface], and gives what the call
   defines. *)
let scoping form (interface : Core_type.function_type) =
  let called : Device_kind.operation =
    { operation = "lend"; form; arguments = [ Bool ]; results = []; errors = []; price = 1 }
  in
  let device = var "device" u32 40 and flag = var "flag" Bool 40 in
  let callback = var "callback" (Function interface) 40 in
  let leaves = u32 :: u32 :: interface.results in
  let given = List.map (fun leaf -> var "given" leaf 41) leaves in
  let call =
    Core_ir.scoped_call authority
      ~operation:{ kind = "Probe.device"; number = 0; called }
      ~need:0 ~device:(Var device) ~arguments:[ Var flag ] ~callback:(Var callback)
  in
  let parameters = [ device; flag; callback ] in
  let scope =
    Core_ir.func authority ~region:None
      ~name:(Core_name.func names "scope" (at 40))
      ~captured:[] ~parameters ~results:leaves
      ~marks:(Core_type.unmarked ~parameters ~results:leaves)
      ~annotations:[]
      ~body:{ bindings = [ bind given call 41 ]; result = List.map (fun v -> Core_ir.Var v) given }
  in
  { accepted with functions = accepted.functions @ [ scope ] }

let interface ?(passes_region = false) parameters results =
  Core_type.function_type ~passes_region ~parameters ~results

let lent_bytes : (Core_type.leaf * Core_type.mark) list =
  [ (Owner, Local); (Integer I32, Local); (Integer I32, Local) ]

let scoped_calls =
  let good name form interface =
    Alcotest.test_case name `Quick (fun () ->
        match Core_check.check (scoping form interface) with
        | Ok _ -> ()
        | Error failure -> Alcotest.fail failure.what)
  in
  let bad name form interface what =
    refused name (scoping form interface)
      (Core_check.Scoped_interface, 41, "the callback of Probe.device.lend " ^ what)
  in
  [
    good "a take whose callback gives a byte string" Take
      (interface lent_bytes [ (Owner, Plain); (Integer I32, Plain); (Integer I32, Plain) ]);
    good "a take of a prefix" Take_prefix (interface lent_bytes [ (Integer I32, Plain) ]);
    good "a fill" Fill (interface [ (Writer, Local) ] [ (Datatype shape, Plain) ]);
    bad "a writer that is not local" Fill
      (interface [ (Writer, Plain) ] [ (Datatype shape, Plain) ])
      "may keep what is lent: a parameter is not local";
    bad "bytes that are not local" Take
      (interface ((Core_type.Owner, Core_type.Plain) :: List.tl lent_bytes) [])
      "may keep what is lent: a parameter is not local";
    bad "a result that is local" Take
      (interface lent_bytes [ (Owner, Local); (Integer I32, Plain); (Integer I32, Plain) ])
      "may give back what is lent: a result is local";
    bad "a callback that takes a region" Take
      (interface ~passes_region:true lent_bytes [])
      "takes a region, and the scope's has no name";
    bad "a writer where bytes are lent" Take
      (interface [ (Writer, Local) ] [])
      "takes other leaves than are lent";
    bad "a count of another type" Take_prefix (interface lent_bytes [ (u32, Plain) ])
      "gives what its close does not read";
    bad "a fill closed with no datatype" Fill (interface [ (Writer, Local) ] [ (u32, Plain) ])
      "gives what its close does not read";
    bad "a call, which lends nothing" Call (interface lent_bytes [])
      "is of an operation that lends nothing";
  ]

let () =
  Alcotest.run "core"
    [
      ( "accepted",
        [
          Alcotest.test_case "every form, printed" `Quick accepted_and_printed;
          Alcotest.test_case "the empty program" `Quick empty_program;
          Alcotest.test_case "constant objects" `Quick objects_accepted;
          Alcotest.test_case "a refused program, printed" `Quick
            refused_printed;
        ] );
      ("refused", refusals);
      ( "function values",
        Alcotest.test_case "closures, calls through them and direct calls of their code" `Quick closures_accepted
        :: Alcotest.test_case "marks of function types" `Quick marked_function_types
        :: Alcotest.test_case "a closure over a borrowing parameter" `Quick ref_closure_accepted
        :: function_refusals );
      ( "regions",
        Alcotest.test_case "a region block, placements and calls that pass a region" `Quick
          regions_accepted
        :: Alcotest.test_case "the copy of a region block renames what it defines" `Quick
             copy_renames_its_own
        :: Alcotest.test_case "the copy of a decision renames what it defines" `Quick
             copy_renames_a_decision
        :: Alcotest.test_case "a clone reads its own parameters and returns the copy's result"
             `Quick clone_returns_the_copy
        :: region_refusals );
      ( "bit data",
        Alcotest.test_case "a window load and a byte reversal, printed" `Quick window_accepted
        :: Alcotest.test_case "the widths and displacement at a window's edges" `Quick window_edges
        :: window_refusals );
      ("values a tree gives", given_accepted @ given_refusals);
      ("scoped calls", scoped_calls);
    ]
