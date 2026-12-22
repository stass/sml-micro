(* DeltaBlue, ported from the Are We Fast Yet suite's version (its Java
   port).  The notice of that version:

   This benchmark is derived from Mario Wolczko's Java and Smalltalk version
   of DeltaBlue.
   It is modified to use the SOM class library and Java 8 features.
   License details:
   http://web.archive.org/web/20050825101121/http://www.sunlabs.com/people/mario/java_benchmarking/index.html

   The notice of its growable vector:

   This code is based on the SOM class library.

   Copyright (c) 2001-2016 see AUTHORS.md file

   Permission is hereby granted, free of charge, to any person obtaining a copy
   of this software and associated documentation files (the 'Software'), to deal
   in the Software without restriction, including without limitation the rights
   to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
   copies of the Software, and to permit persons to whom the Software is
   furnished to do so, subject to the following conditions:

   The above copyright notice and this permission notice shall be included in
   all copies or substantial portions of the Software.

   THE SOFTWARE IS PROVIDED 'AS IS', WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
   IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
   FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
   AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
   LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
   OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
   THE SOFTWARE.

   DeltaBlue is an incremental solver of one-way dataflow constraints.
   main () runs the suite's two tests [iterations] times and returns 224775,
   the sum of the projection test's results, when every run gave it, or the
   first result that differs from it; a run that fails a check of the suite
   gives ~1. *)

val iterations = 1

(* The number of constraints in the chain and of scaled variables in the
   projection. *)
val size = 100

(* The suite's growable vector.  Taking the first element off leaves its
   place empty; the storage is made by the first append, with [capacity]
   places, and doubles when full. *)
type 'a growable = {capacity : int, storage : 'a array ref, first : int ref,
                    last : int ref}

val defaultCapacity = 10

fun newGrowable capacity : 'a growable =
  {capacity = capacity, storage = ref (Array.fromList []), first = ref 0,
   last = ref 0}

fun append ({capacity, storage, last, ...} : 'a growable, x) =
  let
    val old = !storage
    val places = Array.length old
  in
    if !last < places then ()
    else
      let
        val new = Array.array (if places = 0 then capacity else 2 * places, x)
      in
        Array.copy {src = old, dst = new, di = 0};
        storage := new
      end;
    Array.update (!storage, !last, x);
    last := !last + 1
  end

fun growableWith x =
  let val v = newGrowable 1 in append (v, x); v end

fun removeFirst ({storage, first, last, ...} : 'a growable) =
  if !first = !last then NONE
  else
    let val x = Array.sub (!storage, !first)
    in first := !first + 1; SOME x end

fun forEach f ({storage, first, last, ...} : 'a growable) =
  let
    fun loop i =
      if i < !last then (f (Array.sub (!storage, i)); loop (i + 1)) else ()
  in loop (!first) end

(* Removes the elements that satisfy p, keeping the others in order. *)
fun removeIf p (v as {storage, first, last, ...} : 'a growable) =
  if !first = !last then ()
  else
    let
      val new = Array.array (Array.length (!storage),
                             Array.sub (!storage, !first))
      val kept = ref 0
    in
      forEach (fn x => if p x then ()
                       else (Array.update (new, !kept, x);
                             kept := !kept + 1)) v;
      storage := new;
      first := 0;
      last := !kept
    end

(* Sorts by insertion; precedes (x, y) says that x must precede y. *)
fun sort precedes ({storage, first, last, ...} : 'a growable) =
  let
    val a = !storage
    fun sink (i, x) =
      if i > !first andalso precedes (x, Array.sub (a, i - 1)) then
        (Array.update (a, i, Array.sub (a, i - 1)); sink (i - 1, x))
      else Array.update (a, i, x)
    fun loop i =
      if i < !last then (sink (i, Array.sub (a, i)); loop (i + 1)) else ()
  in loop (!first + 1) end

(* The strengths of constraints, strongest first. *)
datatype strength =
    AbsoluteStrongest | Required | StrongPreferred | Preferred
  | StrongDefault | Default | WeakDefault | AbsoluteWeakest

fun arithmeticValue strength =
  case strength of
    AbsoluteStrongest => ~10000
  | Required => ~800
  | StrongPreferred => ~600
  | Preferred => ~400
  | StrongDefault => ~200
  | Default => 0
  | WeakDefault => 500
  | AbsoluteWeakest => 10000

fun stronger (s, t) = arithmeticValue s < arithmeticValue t
fun weaker (s, t) = arithmeticValue s > arithmeticValue t
fun weakest (s, t) = if weaker (t, s) then t else s

(* Which way a binary constraint determines its variables, if it does. *)
datatype direction = Unsatisfied | Forward | Backward

(* A constrained variable: its value, the constraints that refer to it, the
   one that determines it in the current dataflow graph, the planner's mark,
   its walkabout strength, and whether it is constant when a plan runs. *)
datatype variable =
    Variable of {value : int ref, constraints : constraint growable,
                 determinedBy : constraint option ref, mark : int ref,
                 walkStrength : strength ref, stay : bool ref}

(* A constraint; its id gives it an identity. *)
and constraint =
    Constraint of {id : int, strength : strength, relation : relation}

(* A unary constraint has one possible output, a binary one two, [v1] and
   [v2]. *)
and relation =
    Unary of {output : variable, satisfied : bool ref, kind : unary}
  | Binary of {v1 : variable, v2 : variable, direction : direction ref,
               kind : binary}

(* A stay constraint keeps a variable as it is; an edit constraint marks one
   that the client changes. *)
and unary = Stay | Edit

(* v2 = v1, or v2 = v1 * scale + offset, where only v1 and v2 may change to
   maintain the relation. *)
and binary = Equality | Scale of {scale : variable, offset : variable}

(* [failed] is set where the original raises an error, which never happens
   in these tests. *)
type planner = {currentMark : int ref, nextId : int ref, failed : bool ref}

fun newVariable value =
  Variable {value = ref value, constraints = newGrowable 2,
            determinedBy = ref NONE, mark = ref 0,
            walkStrength = ref AbsoluteWeakest, stay = ref true}

fun valueOf (Variable {value, ...}) = !value
fun setValue (Variable {value, ...}, new) = value := new
fun isStay (Variable {stay, ...}) = !stay
fun markOf (Variable {mark, ...}) = !mark
fun setMark (Variable {mark, ...}, new) = mark := new

fun same (Constraint {id = a, ...}, Constraint {id = b, ...}) = a = b

fun determines (c, Variable {determinedBy, ...}) =
  case !determinedBy of NONE => false | SOME d => same (c, d)

fun isInput (Constraint {relation = Unary {kind = Edit, ...}, ...}) = true
  | isInput _ = false

fun isSatisfied (Constraint {relation, ...}) =
  case relation of
    Unary {satisfied, ...} => !satisfied
  | Binary {direction, ...} =>
      (case !direction of Unsatisfied => false | _ => true)

fun markUnsatisfied (Constraint {relation, ...}) =
  case relation of
    Unary {satisfied, ...} => satisfied := false
  | Binary {direction, ...} => direction := Unsatisfied

(* Applies f to each variable that c refers to. *)
fun forVariables f (Constraint {relation, ...}) =
  case relation of
    Unary {output, ...} => f output
  | Binary {v1, v2, kind, ...} =>
      (f v1;
       f v2;
       case kind of
         Equality => ()
       | Scale {scale, offset} => (f scale; f offset))

fun addToGraph c =
  (forVariables (fn Variable {constraints, ...} => append (constraints, c)) c;
   markUnsatisfied c)

fun removeFromGraph c =
  (forVariables (fn v as Variable {constraints, determinedBy, ...} =>
       (removeIf (fn d => same (c, d)) constraints;
        if determines (c, v) then determinedBy := NONE else ())) c;
   markUnsatisfied c)

(* Decides whether c can be satisfied, and which way it flows, by the
   strengths of its variables, and records it.  The output must not have the
   given mark and must have a walkabout strength below that of c. *)
fun chooseMethod (Constraint {strength, relation, ...}, mark) =
  let
    fun yields (Variable {walkStrength, ...}) =
      stronger (strength, !walkStrength)
  in
    case relation of
      Unary {output, satisfied, ...} =>
        satisfied := (markOf output <> mark andalso yields output)
    | Binary {v1 as Variable {walkStrength = walk1, ...},
              v2 as Variable {walkStrength = walk2, ...}, direction, ...} =>
        direction :=
          (if markOf v1 = mark then
             if markOf v2 <> mark andalso yields v2 then Forward
             else Unsatisfied
           else if markOf v2 = mark then
             if yields v1 then Backward else Unsatisfied
           (* Neither is marked, so there is a choice. *)
           else if weaker (!walk1, !walk2) then
             if yields v1 then Backward else Unsatisfied
           else if yields v2 then Forward
           else Unsatisfied)
  end

(* Enforces c, which is satisfied. *)
fun execute (Constraint {relation, ...}) =
  case relation of
    Unary _ => ()
  | Binary {v1, v2, direction, kind} =>
      case (kind, !direction) of
        (Equality, Forward) => setValue (v2, valueOf v1)
      | (Equality, _) => setValue (v1, valueOf v2)
      | (Scale {scale, offset}, Forward) =>
          setValue (v2, valueOf v1 * valueOf scale + valueOf offset)
      | (Scale {scale, offset}, _) =>
          setValue (v1, Int.quot (valueOf v2 - valueOf offset, valueOf scale))

(* The input and the output among the two variables of a binary constraint
   that is satisfied. *)
fun flow (v1, v2, direction) =
  case !direction of Forward => (v1, v2) | _ => (v2, v1)

fun outputOf (Constraint {relation, ...}) =
  case relation of
    Unary {output, ...} => output
  | Binary {v1, v2, direction, ...} => #2 (flow (v1, v2, direction))

fun markInputs (Constraint {relation, ...}, mark) =
  case relation of
    Unary _ => ()
  | Binary {v1, v2, direction, kind} =>
      (setMark (#1 (flow (v1, v2, direction)), mark);
       case kind of
         Equality => ()
       | Scale {scale, offset} =>
           (setMark (scale, mark); setMark (offset, mark)))

(* Whether the inputs of c, which is satisfied, are known: a variable is when
   it is constant, when an earlier constraint of the plan computes it and so
   gave it the mark, or when no constraint determines it.  As in the
   original, only the variable that c relates its output to is asked. *)
fun inputsKnown (Constraint {relation, ...}, mark) =
  case relation of
    Unary _ => true
  | Binary {v1, v2, direction, ...} =>
      let
        val (input as Variable {determinedBy, ...}, _) =
          flow (v1, v2, direction)
      in
        markOf input = mark orelse isStay input
        orelse not (Option.isSome (!determinedBy))
      end

(* Computes the walkabout strength of the output of c, which is satisfied,
   whether it is constant, and then its value. *)
fun recalculate (c as Constraint {strength, relation, ...}) =
  case relation of
    Unary {output = Variable {walkStrength, stay, ...}, ...} =>
      (walkStrength := strength;
       stay := not (isInput c);
       if !stay then execute c else ())
  | Binary {v1, v2, direction, kind} =>
      let
        val (input as Variable {walkStrength = inputStrength, ...},
             Variable {walkStrength, stay, ...}) = flow (v1, v2, direction)
      in
        walkStrength := weakest (strength, !inputStrength);
        stay := (isStay input
                 andalso (case kind of
                            Equality => true
                          | Scale {scale, offset} =>
                              isStay scale andalso isStay offset));
        if !stay then execute c else ()
      end

fun newMark ({currentMark, ...} : planner) =
  (currentMark := !currentMark + 1;
   !currentMark)

(* Applies f to each satisfied constraint that reads v. *)
fun constraintsConsuming f (v as Variable {constraints, ...}) =
  forEach (fn c => if not (determines (c, v)) andalso isSatisfied c then f c
                   else ()) constraints

fun addConstraintsConsumingTo (v, todo) =
  constraintsConsuming (fn c => append (todo, c)) v

(* Updates the walkabout strengths and the stay flags downstream of out,
   which no constraint determines any longer.  The answer is the unsatisfied
   constraints found there, strongest first. *)
fun removePropagateFrom (out as Variable {determinedBy, walkStrength, stay,
                                          ...}) =
  let
    val unsatisfied = newGrowable defaultCapacity
    val todo = growableWith out
    fun loop () =
      case removeFirst todo of
        NONE => ()
      | SOME (v as Variable {constraints, ...}) =>
          (forEach (fn c => if isSatisfied c then ()
                            else append (unsatisfied, c)) constraints;
           constraintsConsuming
             (fn c => (recalculate c; append (todo, outputOf c))) v;
           loop ())
  in
    determinedBy := NONE;
    walkStrength := AbsoluteWeakest;
    stay := true;
    loop ();
    sort (fn (Constraint {strength = s, ...}, Constraint {strength = t, ...}) =>
              stronger (s, t)) unsatisfied;
    unsatisfied
  end

(* Tries to satisfy c and updates the dataflow graph.  That may override a
   weaker constraint on its output, which is then satisfied another way, and
   so on, until a variable that no constraint determined is reached or a
   constraint too weak to be satisfied.  The variables of the constraints
   processed get a new mark, so a cycle ends too. *)
fun incrementalAdd (planner, c) =
  let
    val mark = newMark planner
    fun loop NONE = ()
      | loop (SOME c) = loop (satisfy (planner, c, mark))
  in loop (SOME c) end

(* Enforces c if it can be, and gives the constraint that it overrides. *)
and satisfy (planner : planner, c as Constraint {strength, ...}, mark) =
  (chooseMethod (c, mark);
   if isSatisfied c then
     let
       (* The marks on the inputs let addPropagate find a cycle. *)
       val () = markInputs (c, mark)
       val out as Variable {determinedBy, ...} = outputOf c
       val overridden = !determinedBy
     in
       Option.app markUnsatisfied overridden;
       determinedBy := SOME c;
       if addPropagate (planner, c, mark) then ()
       else #failed planner := true;
       setMark (out, mark);
       overridden
     end
   else
     (case strength of
        Required => #failed planner := true
      | _ => ();
      NONE))

(* Recomputes the strengths, the stay flags and the constant values
   downstream of c.  A marked variable there means a cycle: c is removed and
   the answer is false. *)
and addPropagate (planner, c, mark) =
  let
    val todo = growableWith c
    fun loop () =
      case removeFirst todo of
        NONE => true
      | SOME d =>
          if markOf (outputOf d) = mark then
            (incrementalRemove (planner, c); false)
          else
            (recalculate d;
             addConstraintsConsumingTo (outputOf d, todo);
             loop ())
  in loop () end

(* Takes c, which is satisfied, out of the graph, and tries to satisfy the
   constraints downstream that it kept from being so, strongest first. *)
and incrementalRemove (planner, c) =
  let val out = outputOf c in
    markUnsatisfied c;
    removeFromGraph c;
    forEach (fn u => incrementalAdd (planner, u)) (removePropagateFrom out)
  end

fun addConstraint (planner as {nextId, ...} : planner, strength, relation) =
  let
    val c = Constraint {id = !nextId, strength = strength, relation = relation}
  in
    nextId := !nextId + 1;
    addToGraph c;
    incrementalAdd (planner, c);
    c
  end

fun addUnary (planner, kind, v, strength) =
  addConstraint (planner, strength,
                 Unary {output = v, satisfied = ref false, kind = kind})

fun addBinary (planner, kind, v1, v2, strength) =
  ignore (addConstraint (planner, strength,
                         Binary {v1 = v1, v2 = v2,
                                 direction = ref Unsatisfied, kind = kind}))

fun destroyConstraint (planner, c) =
  (if isSatisfied c then incrementalRemove (planner, c) else ();
   removeFromGraph c)

(* The plan, in the order of its execution, that computes what depends on
   the sources, which are satisfied.  A constraint joins it once its inputs
   are known, and one whose output is constant is left out. *)
fun makePlan (planner, sources) =
  let
    val mark = newMark planner
    val plan = newGrowable 15
    fun loop () =
      case removeFirst sources of
        NONE => plan
      | SOME c =>
          let val out = outputOf c in
            if markOf out <> mark andalso inputsKnown (c, mark) then
              (append (plan, c);
               setMark (out, mark);
               addConstraintsConsumingTo (out, sources))
            else ();
            loop ()
          end
  in loop () end

fun extractPlanFromConstraints (planner, constraints) =
  let val sources = newGrowable defaultCapacity in
    forEach (fn c => if isInput c andalso isSatisfied c then
                       append (sources, c)
                     else ()) constraints;
    makePlan (planner, sources)
  end

fun executePlan plan = forEach execute plan

fun newPlanner () : planner =
  {currentMark = ref 1, nextId = ref 0, failed = ref false}

(* Applies f to the integers from i to n - 1 in turn. *)
fun upTo (i, n, f) = if i < n then (f i; upTo (i + 1, n, f)) else ()

(* Whether p holds of every integer from i to n - 1. *)
fun allUpTo (i, n, p) = i >= n orelse p i andalso allUpTo (i + 1, n, p)

(* A chain of n equality constraints with a stay constraint at one end; an
   edit constraint is added at the other, and a plan carries a hundred
   values down the chain.  The answer is whether all arrived. *)
fun chainTest n =
  let
    val planner = newPlanner ()
    val vars = Array.tabulate (n + 1, fn _ => newVariable 0)
    val first = Array.sub (vars, 0)
    val last = Array.sub (vars, n)
    val () = upTo (0, n, fn i =>
      addBinary (planner, Equality, Array.sub (vars, i),
                 Array.sub (vars, i + 1), Required))
    val _ = addUnary (planner, Stay, last, StrongDefault)
    val edit = addUnary (planner, Edit, first, Preferred)
    val plan = extractPlanFromConstraints (planner, growableWith edit)
    val arrived = allUpTo (0, 100, fn i =>
      (setValue (first, i);
       executePlan plan;
       valueOf last = i))
  in
    destroyConstraint (planner, edit);
    arrived andalso not (!(#failed planner))
  end

(* Sets v to value through an edit constraint. *)
fun change (planner, v, value) =
  let
    val edit = addUnary (planner, Edit, v, Preferred)
    val plan = extractPlanFromConstraints (planner, growableWith edit)
  in
    upTo (0, 10, fn _ => (setValue (v, value); executePlan plan));
    destroyConstraint (planner, edit)
  end

(* Two sets of n variables, each pair related by one scale and one offset;
   a variable on either side is changed, then the scale and the offset.  The
   answer is the sum of the second set, or ~1 when a value is wrong. *)
fun projectionTest n =
  let
    val planner = newPlanner ()
    val scale = newVariable 10
    val offset = newVariable 1000
    fun pair i =
      let
        val src = newVariable i
        val dst = newVariable i
      in
        ignore (addUnary (planner, Stay, src, Default));
        addBinary (planner, Scale {scale = scale, offset = offset}, src, dst,
                   Required);
        (src, dst)
      end
    val pairs = Array.tabulate (n, fn i => pair (i + 1))
    val (src, dst) = Array.sub (pairs, n - 1)
    (* Whether every pair but the last has the value of the relation. *)
    fun scaled (factor, term) =
      allUpTo (0, n - 1, fn i =>
        valueOf (#2 (Array.sub (pairs, i))) = (i + 1) * factor + term)
    val () = change (planner, src, 17)
    val test1 = valueOf dst = 1170
    val () = change (planner, dst, 1050)
    val test2 = valueOf src = 5
    val () = change (planner, scale, 5)
    val test3 = scaled (5, 1000)
    val () = change (planner, offset, 2000)
    val test4 = scaled (5, 2000)
  in
    if test1 andalso test2 andalso test3 andalso test4
       andalso not (!(#failed planner))
    then Array.foldl (fn ((_, dst), sum) => valueOf dst + sum) 0 pairs
    else ~1
  end

fun benchmark () = if chainTest size then projectionTest size else ~1

val check = 224775

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
