# Regions and locality

A reference note for programmers who know SML. It explains `region`, `at`,
the `local` mark and the rules the compiler applies to them, with examples
of accepted and refused code. The precise source is
[`spec/locality`](../../spec/locality/README.md) (the rules and the accept
and reject cases the compiler is tested against) and
[design section 5](../design/05-regions-and-locality.md); where this note
and they differ, they win. Diagnostics are described by what they say, not
by their exact words.

## The idea

Most values live on the collected heap, as in any ML. A **region** is a
second place for values: a short-lived area with one reclamation point.
Entering a region block opens it; leaving the block frees every object in it
at once. Nothing is traced or finalized, and nothing is collected while the
block runs. You use a region for scratch data whose lifetime you know: a
copy of a frame you parse, a work array, a temporary list.

The price is one rule: **no reference may outlive its region.** The compiler
proves this for every program it accepts. There is no runtime check to fall
back on and no way to get a dangling reference. The rest of this note is how
the proof works from the programmer's side, so that a refusal makes sense
and you know the fix.

## Opening a region

```sml
region r limit 256 in
  e
end
```

- `r` is a name for the region. It is used only after `at` and as an
  argument of a call (below).
- `limit 256` is an upper bound in bytes, headers and padding included. It
  reserves nothing. It must be a constant. A region that would grow past
  its limit faults with `RegionLimit`, which ends the process; there is no
  silent fallback to the heap. A nested region gets the smaller of its
  parent's ceiling and its own.
- A process has a fixed number of open regions at once, set by the host's
  engine configuration. Opening one more is a `RegionLimit` fault.
- The value of the block is the value of `e`. That value is the only thing
  that may leave the block, and it may not point into the region (see
  "What is refused").

## Placing an allocation

Nothing is placed in a region unless you say so. There are two ways.

**`e at r`** allocates the object that `e` builds in region `r`. The
expressions that build an object are a constructor of a boxed datatype, `ref`
and `fn`:

```sml
val cell  = ref 0 at r
val items = (first :: rest) at r
val k     = (fn n => n + 1) at r        (* a closure in the region *)
```

A tuple or record is not an object, and neither is a constructor that fills
slots (a nullary constructor, a constructor of a flat datatype or of a
nullable reference). Such a value has no storage of its own, so `at` on it
is an error that says the expression needs no placement; write it without
`at`. If you want a group of values placed as one object, declare a boxed
datatype for it. A polymorphic function that writes `at` on such a
constructor can be accepted at one instance and refused at another; the
message names the instance.

A datatype that reaches itself is boxed, and so is one that reaches itself
through a `ref` and has a constructor with two words or more to hold, as in
`datatype node = End | Node of u32 * node ref`. Each `Node (n, next)` is
then one object, held by one reference wherever it lies, and it follows
the rules of a list's cell. A `@noheap` function may build one in a
region only and a `@noalloc` function nowhere, and around a `ref` of a
region, or anything else that is local, it is written
`Node (n, next) at r`.

**`...In` functions** take a region as their first argument and allocate
their result there:

```sml
val buf = Bytes.copyIn (r, view)       (* a copy of view, in r *)
val arr = Array.newIn (r, 16, 0)       (* a 16-element array, in r *)
```

An allocation past the region's limit faults with `RegionLimit`. A
`tryNewIn` variant returns `NONE` instead, and a failed allocation leaves
the region as it was.

## The innermost rule

The region named in an allocation, or passed in a call, must be the
**innermost region open at that point**: the nearest enclosing `region`
block in the same function body, or, if no block is open there, the
function's region parameter.

Why: scratch memory is one stack. An object placed in an outer region while
an inner one is open would sit above the inner region's mark and be freed
with it. Refused:

```sml
region outer limit 256 in
  region inner limit 64 in
    case Quad (1, 2, 3, 4) at outer of Quad (x, _, _, _) => x
  end
end
```

The diagnostic says `outer` is not the innermost region here. Close
`inner` first, or allocate `at inner` (or without `at`, on the heap).

Two consequences you will notice:

- The body of a `fn` is a function body of its own. It does not see the
  regions of the function around it. A closure that needs to allocate takes
  a region parameter.
- A function has at most one region parameter, and a call may pass only the
  caller's innermost region.

### A region is not a value

A region name has no runtime form. It may appear as the type of a region
parameter, `(r : region, n : int)`, and as the region argument of a call. It
cannot be stored, returned, captured by a closure or put in a datatype or a
type variable's instance. A parameter pattern binds the region of an
argument tuple to its own name; a variable bound to the whole tuple would
have a type holding a region and is refused.

One surprise for ML programmers: partial application is a closure, so for
`fun copy r x = ...` the expression `copy r` stands for `fn x => copy r x`,
which captures a region and is refused. `copy r input` is one call and is
accepted. The diagnostic advises passing the region at the call that
allocates.

## Local and global values

The compiler tracks, for every value that can hold a reference, where its
storage lives. That is its **provenance**: the set of places the value may
point into.

- A value that can only reach the heap and the program image is **global**.
- A value that may point into a region block, into the function's region
  parameter, or into something a caller marked `local` is **local**.

Only values whose type can hold a reference are tracked: byte strings and
views, arrays, vectors, refs, functions, boxed datatypes, and tuples,
records and flat datatypes that contain one. Integers, bools, enums,
`unit` and the like are plain data and are never local, whatever they were
computed from. `local` written on such a type has no effect. A tuple's
components are tracked separately; a datatype value counts as one value
with every field's provenance.

The rule that follows is the heart of the matter: **a local value may not
be put anywhere that outlives it.** Specifically, a local value may not be

- stored in a `ref`, in an array element or in any mutable field;
- stored in a heap object, or captured by a heap closure;
- passed to a parameter the callee retains;
- left in the result of the `region` block it points into.

Everything else is allowed: local values can be read, passed to functions
that do not keep them, allocated into younger objects of the same region,
and sent in a message.

### The `local` mark

You write `local` on a function's parameter or result, or on a tuple or
record component of one, to say a value there may be local. It stands
nowhere else: not on a value's annotation, a type argument, a constructor
field or an abbreviation's definition. A value's origin is inferred, and a
value has one origin for all its parts, so a mark in those places would
check nothing or promise tracking of single elements that does not exist.
Spell the intent at the function instead:

```sml
fun count (items : local (string list)) = List.length items
type t = string                     (* then write `local t` in a function type *)
type handler = local string -> unit (* an abbreviation of a marked function type *)
```

```sml
fun length (input : local bytes) = Bytes.length input
```

On a **parameter of a function you define**, `local` is a promise, checked
against the body, that the function does not retain the parameter. In
return, callers may pass local values there. If the body stores the
parameter, the definition is refused:

```sml
fun note (last : bytes ref, x : local bytes) = last := x   (* refused *)
```

Drop the mark and the same body is accepted: the compiler records that
`note` retains `x`, and from then on callers may pass only global values
there. You rarely need to guess. The compiler infers, for every function, which
parameters it retains and what each part of its result may point into; the
marks matter at function types and at signatures (below).

## What is refused, and the fix

Each case below is a program that breaks the one invariant above. The
diagnostic names the value, where it lives, the operation that would let it
escape and, where one fits, a copy to write. Copying is always explicit:
`Bytes.copyHeap view` copies to the heap and `Bytes.copyIn (r, view)` into a
region. Nothing is promoted for you.

**A block returns something that lives in it.**

```sml
fun head (input : local bytes) =
  let
    val s = region r limit 64 in
      let val buf = Bytes.copyIn (r, input) in Bytes.slice (buf, 0, 4) end
    end
  in
    Bytes.length s
  end
```

The result of the block points into `r`, which ends at `end`. Copy to the
heap before leaving: `Bytes.copyHeap (Bytes.slice (buf, 0, 4))`, or do the
work that needs the slice inside the block and return a plain value.

**A region value is stored in the heap.**

```sml
fun f (cell : bytes ref, input : local bytes) =
  region r limit 64 in
    let val tmp = Bytes.copyIn (r, input) in cell := tmp end
  end
```

`cell` lives longer than `tmp`. Store `Bytes.copyHeap tmp` instead. The same
holds for an array element: `Array.update (table, 0, tmp)` is refused for
`tmp` in a region, and an array in a region refuses it too, because an array
may hold global values only, wherever it lives.

**A heap closure captures a region value.**

```sml
fun f (input : local bytes) =
  region r limit 64 in
    let
      val tmp = Bytes.copyIn (r, input)
      val k = fn () => Bytes.length tmp     (* a heap closure *)
    in
      k ()
    end
  end
```

Capture what you need, not the region value: compute `Bytes.length tmp`
first and capture the integer, or build the closure in the region with
`(fn () => ...) at r`. A closure in a region may capture local values, and
it is local itself.

**A local value goes through a function type that retains.**

```sml
fun feed (k : bytes -> unit, input : local bytes) =
  region r limit 64 in
    let val tmp = Bytes.copyIn (r, input) in k tmp end
  end
```

An unmarked parameter in a function type is taken as retained, because the
compiler cannot see what `k` does. Write the type `local bytes -> unit` to
say `k` keeps nothing; then `k tmp` is accepted, and every function passed
as `k` is checked against that promise.

**A call passes a region that is not the innermost.**

```sml
fun mk (rp : region, n : int) = Array.newIn (rp, n, 0)

fun f (frp : region) =
  region inner limit 64 in
    let val a = mk (frp, 4) in Array.length a end   (* refused *)
  end
```

`frp` is not the innermost region while `inner` is open. Pass `inner`
instead.

**A recursion that never leaves its region.**

```sml
fun pump (n : int) =
  region r limit 64 in
    let val tmp = Array.newIn (r, 4, 0) in
      if n = 0 then 0 else pump (n - 1)
    end
  end
```

A call inside a `region` block is not a tail call, because the block must
still be left; here every iteration would keep one more region open. The
build refuses a cycle in which the recursive call is the last thing a block
does and the block is the last thing the function does, and prints the
rewrite: end the block, then call. The check is syntactic, so it also
refuses a recursion that would have ended. Recursion through a function
value, or non-tail recursion inside a block, is not found at build time and
ends in a `RegionLimit` or `StackLimit` fault.

## What marks do on function types and signatures

A function type carries a `local` mark at each position that can borrow, and
a call through it follows the marks:

- A marked parameter is not retained, so a local argument may be passed.
- A marked result may borrow from every marked argument, from the closure
  and from the region argument. An unmarked result is global.

A function may be used at a function type only if it is at least as strict:
it retains no parameter the type marks, and it marks any result that can
borrow. A function that accepts local arguments can stand in for one that
expects global ones, never the reverse. So `fn x => x` fits `bytes -> bytes`
and does not fit `local bytes -> bytes`.

A type written on a parameter or a result gives the value's type, not its
mark: `app (fn (s : bytes) => 0)` takes the marks `app` expects, as
`app (fn s => 0)` does. A written function type without `local`, such as
`bytes -> int`, is unmarked.

A mark that nothing written determines is unmarked. A `fn` whose result may
be local needs the mark written, or it is refused where it is built.
Between two function types the marks must be equal in 0.1; there is no
subtyping on marks.

A call to a **known function** (one bound by `fun`, or by `val` directly to
a `fn`) is read through its inferred summary, so a function that returns one
of its arguments is precise:

```sml
fun first (a : bytes, b : bytes) = a

fun pick (outer : local bytes) =
  region r limit 128 in
    let val tmp = Bytes.copyIn (r, outer) in first (outer, tmp) end
  end
```

This is accepted: the result of `first` can point only into its first
argument, and `outer` outlives the block. Through a signature, or through
a function value, the marks written are all that is known, so there the
compiler is conservative. In a signature used for opaque ascription an
unmarked parameter is taken as retained and an unmarked result as global,
and the implementation is checked against the marks.

## Common patterns

**Copy out of a region.** Do the temporary work inside the block, then copy
only what must live on, to the heap:

```sml
fun header (input : local bytes) : bytes =
  region r limit 128 in
    let
      val tmp = Bytes.copyIn (r, input)
      val h = Bytes.slice (tmp, 0, 4)
    in
      Bytes.copyHeap h
    end
  end
```

Returning a scalar computed from region data needs no copy at all.

**Build into a region.** A function that builds its result for its caller
takes the caller's region as its one region parameter and allocates there.
Its result is local to that region:

```sml
fun makeTable (r : region, n : int) = Array.newIn (r, n, 0)

fun total () =
  region r limit 256 in
    let val t = makeTable (r, 16) in Array.length t end
  end
```

Because the function may allocate in the region it was handed, the caller
passes its innermost region (the innermost rule), and everything the function
builds lives as long as that region.

**Loops.** A `while` that allocates in a region open around it keeps that
memory until the region closes, because each pass adds to it. If what one
pass allocates is dead by the next, the memory report flags the loop (it is
a report line, not a diagnostic) and the fix is a `region` block inside the
body, which reclaims on every pass:

```sml
fun sumBlocks (input : local bytes, n : int) =
  let
    val total = ref 0
    val i = ref 0
  in
    (while !i < n do
       ( region r limit 64 in
           let val tmp = Bytes.copyIn (r, input)
           in total := !total + Bytes.length tmp end
         end
       ; i := !i + 1 ));
    !total
  end
```

Loop state lives in refs and arrays, which hold global values, so integers
carry across passes and region data cannot.

**Process loops.** `Process.serve (mailbox, state, handler)` receives one
message at a time and opens one region for each, so the standard loop of a
process cannot leak a region. The state it carries to the next message must
be global.

**Sending.** `send` copies a message in one step, and its message parameter
is `local`, so a local value may be sent: `send (peer, tmp)` is accepted with
`tmp` in a region.

**Loans and writers.** A loaned driver buffer, and the writer a scoped
operation hands to its callback, are local values: parameters marked `local`
of the callback. Nothing in the callback may store them, capture them in a
heap closure or return them, so they cannot outlive the callback.
`cell := w`, `saved := SOME w` and a heap closure that captures `w` are each
refused for the same reasons as above. A loan callback must also not wait
(`@nosuspend`), and takes no region.

## Reading a refusal

When the compiler refuses a program, work from the value:

1. Which value is local, and where does it live (a `region` block, the
   region parameter, a `local` parameter)?
2. What does the program do with it that outlives that place: store it,
   capture it in a heap closure, pass it to a retained parameter, or return
   it out of the block?
3. Either copy it (`Bytes.copyHeap`, `Bytes.copyIn`), keep the data and
   return a scalar, move the operation inside the block, or mark the
   parameter `local` if the function really does not keep it.

A value that has several origins, such as a copy made from a local view, is
reported once for each.

## Not in 0.1, and limits to know

- A region is never a value: it cannot be stored, returned or captured, and
  no type variable is instantiated with it.
- A vector cannot hold local values, such as views into a loan, even in a
  region, because a vector's elements are global wherever it lives. A list
  or a boxed datatype built `at r` holds them instead.
- Copies are of flat data only. A boxed datatype is not copied for you.
- Marks cannot say that a result lives in the region argument without also
  borrowing from the other local arguments, so a call through a signature
  is conservative there. There is no notation yet for writing a summary in a
  signature.
- Recursion through a function value is not detected at build time.
- The guarantee is a promise of the compiler. The image verifier does not
  re-establish it, so only images built by the compiler are admitted until a
  verifier enforces region lifetimes itself.
- The limit of the region that `Process.serve` opens for each message is
  not settled.
- A region held open across a `receive` keeps its heap references alive
  until it exits; the tools report how many bytes each region retains.
