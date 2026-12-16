# 8 Compiler

The compiler, `smlmc`, is written in OCaml. It compiles one app at a time as a closed program: the app's modules plus the parts of the Basis it uses. Every process class of the app is compiled into the same image and shares its code.

## Pipeline

1. **Parse.** Tokenize and parse the module graph. Keep a source span for every segment, allocation and function. Read the board import manifest and present it as a signature.
2. **Elaborate.** Check signatures and types, including the marks on function types, and check exhaustiveness and redundancy. The result is a typed tree.
3. **Lower.** Monomorphize into the core IR. The result, before any optimization, is the core program of section 5: every function value is built by a `fn` expression, tuples and records are spread into leaves, every value has one definition, and every binder carries its type with its marks and a source span. A type with more leaves than a frame has slots, or with more nodes than the compiler's limit, is reported before it is walked. Validate the core program, then check locality on it, where a diagnostic can still point at source structure. The locality verdict is this one, and nothing below changes it. The check can print the facts that `spec/locality` takes as input, and is tested against it. Compile patterns and bit patterns to decision trees over scalar cursors [L2] [L3]. Remove unreachable declarations, inline small wrappers, raise the arity of known functions, lift closed functions and closure-convert the rest. Flatten tuples and flat sums. Generate an encoder and a decoder for each message type. Observable evaluation order, overflow faults and ownership are preserved. An allocation in a region and a call that passes a region are effects: they keep the region they name as an operand that no pass makes or changes, and they are not removed, duplicated or reordered.
4. **Analyze.** Convert to typed SSA blocks with explicit effects, allocation sites and fault edges. Fuse cursor operations and remove dominated range checks. Select tail calls before frames are laid out. Then validate the lowered program for what lowering must keep (section 5, "After the verdict"): the region each operation names is the innermost one open where it stands, every allocation is in the heap exactly when the allocation of the core program it comes from is, the extent of every region, and no tail call under an open region. The locality rules are not run again. A failure of this validation is a compiler error and never a diagnostic about the program. Compute effect summaries and check annotations. Assign typed slots and derive root maps.
5. **Emit.** Write the image, a listing, the placement and size reports, a source map and a build ID. Run the verifier of section 10 over the emitted bytes. Signing, if any, happens outside the compiler.

Specialization and inlining are capped per app. When a cap is exceeded the compiler reports the instantiation paths and estimated bytes and fails. It never falls back to a boxed representation that would silently change allocation or timing.

## Reference evaluator

A separate, slow evaluator runs the typed tree with mathematical integers and explicit width checks. It shares the parser and type checker with the compiler and nothing after that. Every compiled program can be run both ways, and the two must agree under the differential contract of section 5: on results, language faults and output bytes, unless the VM stops earlier with a resource fault. The evaluator is the oracle for differential tests (section 18). It runs without resource limits (section 5) and in logical time: it models processes, mailboxes and events and is driven by the same schedule as the VM (section 11).

## Development loop

`smlmc build` produces an image from an app manifest. `smlmc dis` prints a listing from an image using the same opcode table as the emitter. `smlm-sim` loads a catalog of images into the POSIX host and drives it from a scripted event trace, so a session can be replayed exactly. Iteration is rebuild, reload, replay. `smlmc plan` reads the manifests of a firmware build and the board description and prints the planning report of section 16.

Releases of `smlmc`, the verifier, the simulator and `smlm-inspect` are standalone binaries for the supported development hosts, with a CMake module, dependency files for incremental builds and machine-readable diagnostics. A firmware build from a release needs neither OCaml nor Ruby, because the release carries the sources generated from the specifications. A build from a checkout runs the Ruby generators.

Later: a host session that keeps types and symbol IDs, links immutable snippets into a session namespace on the device and reconciles generations on disconnect. It is a development feature and is disabled in production builds.

