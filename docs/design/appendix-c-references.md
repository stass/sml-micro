# Appendix C · References

Carried over from draft 0.1 and not re-checked for this revision. Verify a link before relying on it.

## Language and execution

- **L1** · [Milner, Tofte, Harper, MacQueen · The Definition of Standard ML, Revised](https://smlfamily.github.io/sml97-defn.pdf). Baseline for elaboration and pattern semantics. Keep a tested list of dialect differences.
- **L2** · [Maranget · Compiling Pattern Matching to Good Decision Trees](https://moscova.inria.fr/~maranget/papers/ml05e-maranget.pdf). Preserve first-match semantics and short-input diagnostics when sharing binary checks.
- **L3** · [MLton · Monomorphize](https://www.mlton.org/Monomorphize.html). Static specialization; measure code expansion and sharing.
- **L4** · [Double-Ended Bit-Stealing for Algebraic Data Types · ICFP 2024](https://icfp24.sigplan.org/details/icfp-2024-papers/5/Double-Ended-Bit-Stealing-for-Algebraic-Data-Types). A more aggressive packing to compare with the simple header.
- **L5** · Figueroa · When is double rounding innocuous? ACM SIGNUM Newsletter, 1995. The result that computing a binary32 addition, subtraction, multiplication, division or square root in binary64 and rounding once to binary32 gives the correctly rounded binary32 result, on which the evaluator's `f32` arithmetic rests (section 8). Not fetched: cited from memory and unverified until read; the float vectors of section 9 test the evaluator against the runtime's binary32 hardware results.
- **L6** · [The Standard ML Basis Library · The REAL signature](https://smlfamily.github.io/Basis/real.html). What an SML programmer expects of `real` (section 4). Read at `smlfamily/smlfamily.github.io` commit `6694be795bd61e46b011409e9195a0266d0d8a30`, file `Basis/real.html` (SHA-256 `c24136c9c7b1f9b1717153d88bfdcfadc09ee1600245b0fab9a2a0dfe641942e`): `real` is not an equality type, with the reason; `/` gives infinities and NaN; comparisons are false on a NaN; `compare` raises `IEEEReal.Unordered` where `compareReal` returns `UNORDERED`; `sign` raises `Domain` on a NaN; `floor`, `ceil`, `trunc` and `round` raise `Overflow` out of range and `Domain` on a NaN; `real` is `Real.fromInt`.
- **V1** · [Shi et al. · Virtual Machine Showdown: Stack Versus Registers](https://www.usenix.org/events%2Fvee05%2Ffull_papers/p153-yunhe.pdf). Dispatch count, encoding size and memory traffic.
- **V2** · [Titzer · A Fast In-Place Interpreter for WebAssembly](https://par.nsf.gov/servlets/purl/10403756). Interpreting immutable bytes with compact side metadata; the advances of block fuel charging (section 9) are such metadata.
- **V3** · [Programming microcontrollers through high-level abstractions · OMicroB, 2023](https://www.sciencedirect.com/science/article/pii/S2590118423000382). An ML bytecode toolchain on constrained targets. The source of build-time evaluation of top-level values (sections 4 and 8).
- **V4** · [WARDuino · An embedded WebAssembly virtual machine](https://www.sciencedirect.com/science/article/pii/S259011842400011X). Remote development and debugging across a device boundary.
- **V5** · [WebAssembly on Resource-Constrained IoT Devices · 2025](https://iotw-proceedings.dsg.tuwien.ac.at/article/id/753/print/). Cross-device measurement methodology.
- **V6** · [wasm3](https://github.com/wasm3/wasm3) · MIT. A WebAssembly interpreter; a speed baseline of section 16. Its README was read at commit `28ecb9af6d2040e474a70f7cb7f43666740141fb` (SHA-256 `2c7ed0bbec5043c9e5a701c423ffc128cd5ec06d859b33cecdb275f779df4807`), lines 15 and 110 to 111; the revision measured is pinned at B1.
- **V7** · [WAMR, the WebAssembly Micro Runtime](https://github.com/wasm-micro-runtime/wasm-micro-runtime) · Apache-2.0 with the LLVM exception. Classic and fast interpreters, the speed baselines of section 16, and an ahead-of-time compiler, the reference for a native back end (section 20). Its README was read at commit `35537897430be9924dda7d1a0a39b33672fb4b1e` (SHA-256 `135f645dd89cba6f2f8f3a63598aa4bf68d1b7bda0433e737fc3e7d999c80854`), lines 31 to 49 and 126 to 128; the revision measured is pinned at B1.

## Memory and lifetimes

- **M1** · [Tofte and Talpin · Implementation of the Typed Call-by-Value Lambda Calculus Using a Stack of Regions, 1994](https://www.cs.cmu.edu/afs/cs/academic/class/15745-s06/web/handouts/tofte-popl94.pdf). Foundation of region inference.
- **M2** · [Programming with Regions in the MLKit](https://elsman.com/mlkit/pdf/mlkit-4.7.16.pdf). Accumulation through recursion and closure placement.
- **M3** · [Cheney · A Nonrecursive List Compacting Algorithm, 1970](https://bernsteinbear.com/assets/img/cheney.pdf). Forwarding and the implicit breadth-first queue.
- **M4** · [Lorenzen et al. · Oxidizing OCaml with Modal Memory Management, 2024](https://www.research.ed.ac.uk/files/475247237/LorenzenEtalPACMPL2024OxidizingOCamlWith.pdf). The basis of the locality design in section 5. See also the [OxCaml stack allocation reference](https://oxcaml.org/documentation/stack-allocation/reference/).
- **M5** · [Elsman and Hallenberg · Combining Region Inference and Generational Garbage Collection](https://elsman.com/pdf/gengc-techreport.pdf). Coexistence of regions and tracing.
- **M6** · [A Mechanically Verified Garbage Collector for OCaml · 2025](https://link.springer.com/article/10.1007/s10817-025-09721-0). Collector invariants: forwarding uniqueness, root completeness, heap separation.
- **M7** · [Regions as Continuation Marks · Scheme 2026](https://icfp26.sigplan.org/details/scheme-2026-papers/3/Regions-as-Continuation-Marks). Lexical regions and proper tail calls.
- **M8** · [Yarrow · Reconciling Effect Handlers and Region-Based Memory Management, 2026 preprint](https://arxiv.org/abs/2607.15876). Why multi-shot continuations complicate one-time reclamation.
- **M9** · [Perceus · Garbage Free Reference Counting with Reuse](https://www.microsoft.com/en-us/research/publication/perceus-garbage-free-reference-counting-with-reuse-2/). An alternative to tracing.

## Binary data and scheduling

- **B1** · [Erlang · Bit syntax](https://www.erlang.org/doc/system/bit_syntax.html). Segment notation. The checked construction and alignment rules here differ on purpose.
- **B2** · [Erlang efficiency guide · Constructing and matching binaries](https://www.erlang.org/doc/system/binaryhandling.html). Sub-binary retention and match contexts motivate scalar cursors and unique writers.
- **B3** · [Gustafsson and Sagonas · Native code compilation of Erlang's bit syntax](https://erlang.org/workshop/2002/Gustafsson.pdf). Normalized matching operations.
- **B4** · [LoCalMem · Type-Directed Adaptive Serialization, ICFP 2026](https://icfp26.sigplan.org/details/icfp-2026-icfp-papers/16/LoCalMem-Type-Directed-Adaptive-Serialization-for-Location-and-Content-Addressable-). A direction for typed message formats.
- **S1** · [Dybvig and Hieb · Engines from Continuations, 1988](https://legacy.cs.indiana.edu/~dyb/pubs/engines.pdf). Limited-time computation with resumable state.
- **S2** · [Chez Scheme User's Guide · Engines, section 6.4](https://cisco.github.io/ChezScheme/csug9.4/csug9_4.pdf). Completion, expiry and residual fuel as interface precedents.
- **S3** · [Erlang · Native implemented functions](https://www.erlang.org/doc/apps/erts/erl_nif.html). Scheduler cooperation by native code.
- **S4** · [Wasmtime · Interrupting execution](https://docs.wasmtime.dev/examples-interrupting-wasm). Deterministic fuel against time-driven interruption.
- **S5** · [Shreedhar and Varghese · Efficient Fair Queuing Using Deficit Round Robin](https://pages.cs.wisc.edu/~akella/CS740/S07/740-Papers/SV95.pdf). Deficit accounting, adapted here from packets to VM steps.

## Timing and research directions

- **T1** · [Real-time MLton, 2021](https://www.cambridge.org/core/journals/journal-of-functional-programming/article/realtime-mlton-a-standard-ml-runtime-for-realtime-functional-programs/2C7EF6A583AB68662F4DF3BF12844A53). Collection and scheduling in a real SML runtime.
- **T2** · [Bacon, Cheng, Rajan · A Real-Time Garbage Collector with Low Overhead and Consistent Utilization, 2003](https://d3ccyth396mz21.cloudfront.net/publications/a-real-time-garbage-collector-with-low-overhead-and-consistent-utilization--2). Time-based collector service and minimum mutator utilization.
- **T3** · [WCET of OCaml Bytecode on Microcontrollers, 2019](https://drops.dagstuhl.de/storage/01oasics/oasics-vol072-wcet2019/OASIcs.WCET.2019.5/OASIcs.WCET.2019.5.pdf). Bytecode paths and target cost models.
- **T4** · [Hoffmann and Wei · Toward Automatic Resource Bound Analysis for OCaml](https://www.cs.cmu.edu/~janh/papers/HoffmannW15.pdf). Amortized analysis for `@bounded`.
- **T5** · [LIR+LVM · Bounded execution of LLM-generated code on microcontrollers, 2026](https://www.sciencedirect.com/science/article/abs/pii/S1383762126003310). A comparison point for small instruction sets and step limits.

Experiments the literature suggests, all later work: compare explicit regions, automatic placement and heap-only placement on identical event streams; compare full-width slots with tagged immediates and packed datatypes, counting descriptors and maps in the size; compare fuel-only, clock-only and combined stopping on a branch loop, a memory-bound copy and a cache-cold import; drive heap survival past 75% to find where a nonmoving allocator beats the second semispace.

## Benchmark suites

The sources of the benchmark set (section 16); [`bench/README.md`](../../bench/README.md) lists the programs taken from each. Each was read on 16 December 2026 at the revision given.

- **P1** · [Are We Fast Yet](https://github.com/smarr/are-we-fast-yet), and Marr, Daloze, Mössenböck · Cross-Language Compiler Benchmarking: Are We Fast Yet?, DLS 2016, [doi:10.1145/2989225.2989232](https://doi.org/10.1145/2989225.2989232). Fourteen benchmarks under one set of porting rules (`docs/core-language.md`, `docs/guidelines.md`); ports to C++, C#, Java, JavaScript, Lua, Python, Ruby, Smalltalk dialects and Crystal, none to C. Licensed per file: MIT, Apache-2.0 and BSD-3-Clause; Richards and DeltaBlue refer to Mario Wolczko's terms. Read at commit `8443f811988b9d8774c5c164abb939cf4a8135b6` (archive SHA-256 `e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f`).
- **P2** · [Octane 2.0](https://github.com/chromium/octane), retired by its authors in 2017. BSD-3-Clause for the repository; `deltablue.js` and `pdfjs.js` are GPL-2.0 or later, `gbemu` GPL-2.0. Read at commit `570ad1ccfe86e3eecba0636c8f932ac08edec517` (archive SHA-256 `c355dd9a37df421826f3d8028d89e8c8b58faa12a49da88fa2641788f9482fe7`).
- **P3** · [SML/NJ benchmark suite](https://github.com/smlnj/benchmarks) · BSD-3-Clause. Includes the classic SML/NJ programs and CML message-passing programs. Read at commit `29ccea598f40f0fbe916457fc512cdb7e9fb0e47` (archive SHA-256 `755d23aa01de907e60cc955f505d001000499012dad17e5036cd10b3f672ca07`).
- **P4** · [MLton benchmark programs](https://github.com/MLton/mlton/tree/4906345074e3d1c494c6772ca60a0acbcb31493e/benchmark/tests) · HPND. Read at that commit (archive SHA-256 `62c50ee509a0b122121ca1c7fb3b44ef90806a61695b652f8d0c2b7846f64f36`).
- **P5** · [The Computer Language Benchmarks Game](https://benchmarksgame-team.pages.debian.net/benchmarksgame/) · revised BSD (license page SHA-256 `87645b8af7dd17b77fda7349eb9135716a5526b69bd5e52c44e6cdb493e3ce21`). The binary-trees rules (description page SHA-256 `7fff8bc4614ca1ecd42ad1d4e68838cabd5d0675ed8caf2895ba3c43ca9b15dd`) and the C program `binarytrees.gcc-1` (page SHA-256 `a1a9a49ebafe8799d078b738d9a12756c8078c28aaf737c06954e071835c9258`).
- **P6** · [Martin Richards · Bench](https://www.cl.cam.ac.uk/~mr10/Bench.html). The origin of the Richards benchmark. Its [README](https://www.cl.cam.ac.uk/users/mr/Bench/README) (SHA-256 `edc36fa4ad7aeb459825bf9ca28ebb2bae8f16d3880a4301075562f505f4be07`), line 26, invites re-implementation in any language.
- **P7** · [zlib `puff`](https://github.com/madler/zlib/tree/v1.3.1/contrib/puff) · zlib license. Mark Adler's reference inflate, version 2.3, the C version of the inflate benchmark. Read at tag v1.3.1 (`puff.c` SHA-256 `5b9d75aeb5baf3575415bc6ade3f2a02e50b6b971b3f8b4fda2b03543bc6e52f`, `puff.h` SHA-256 `969b7be2a930db0cdcb19b0e5b29ae6741f5a8f663b6dba6d647e12ec60cfa8e`).

## Platform

- **H1** · [Arm Cortex-M55 Technical Reference Manual](https://documentation-service.arm.com/static/601287a94ccc190e5e6809e1). Check TCM, cache and memory features against the exact core revision and SoC. For floating point (section 15), revision r0p2, document 101051_0002_02_en of 30 October 2020, was read (SHA-256 `7097de3480025ec9e3822292563c84da83feeb3e40fc03c795200d385ba33c45`): page 2-39, Table 2-3, the FPU as a configuration option with half, single and double precision when included; section 5.3, pages 5-113 and 5-114, the unit disabled at reset and enabled through CPACR; pages 13-247 and 13-248, FPv5 scalar operations, IEEE 754-2008 compliance without support code, the flush-to-zero and default-NaN modes and no exception traps; Tables 13-1 and 13-2, pages 13-249 and 13-250, the reset values of FPCCR, FPSCR and FPDSCR.
- **H2** · [QEMU · Arm MPS2 and MPS3 boards](https://www.qemu.org/docs/master/system/arm/mps2.html). The AN547 model for regression automation.
- **H3** · [Alif Semiconductor · E7 datasheet](https://alifsemi.com/download/ADTS0005). HP and HE memory maps differ.
- **H4** · [Zephyr · Caching basics](https://docs.zephyrproject.org/latest/hardware/cache/guide.html). Sharing memory with DMA on non-coherent targets.
- **H5** · [Zephyr · Message queues](https://docs.zephyrproject.org/latest/kernel/services/data_passing/message_queues.html). ISR restrictions and copy costs.
- **H6** · [FreeRTOS · Direct-to-task notifications](https://www.freertos.org/Documentation/02-Kernel/02-Kernel-features/03-Direct-to-task-notifications/01-Task-notifications). Wakeup only; identities stay in a ring.
- **H7** · [FreeRTOS · Running the RTOS on an Arm Cortex-M core](https://freertoswww.freertos.org/Documentation/02-Kernel/03-Supported-devices/04-Demos/ARM-Cortex/RTOS-Cortex-M3-M4). Interrupt priority rules.
- **H8** · [CMSIS-Core · Armv8.1-M PMU functions](https://arm-software.github.io/CMSIS_5/Core/html/group__pmu8__functions.html). Counter access, event support and overflow.
- **H9** · [Arm CMSIS-DSP](https://github.com/ARM-software/CMSIS-DSP). Vector padding, toolchain flags and data layout.
- **H10** · [Espressif · ESP32-S3 Series Datasheet](https://www.espressif.com/sites/default/files/documentation/esp32-s3_datasheet_en.pdf). A later target (section 3). Version 2.2 was read (SHA-256 `2d5a7cb7fd559d8d972bd88db32669c0196d23f22d7afaafb0f63d099b589a3f`), page 1: an Xtensa 32-bit LX7 dual-core microprocessor; page 3: a single-precision floating-point unit.
- **H11** · [Espressif · ESP32-P4 Series Datasheet](https://www.espressif.com/sites/default/files/documentation/esp32-p4_datasheet_en.pdf). A later target (section 3). Pre-release version 0.7 was read (SHA-256 `fb4f3e91cc2ac519ec08cdec3dac9cb62b546cf5402ead1c5b83595a21bb6bc6`), page 1: a RISC-V 32-bit dual-core high-performance microprocessor and a single-core low-power one; page 40, section 4.1.1.1: the high-performance cores are RV32IMAFC, with the single-precision F extension and not the double-precision D extension (the letters as the RISC-V ISA manual defines them, which was not fetched).
