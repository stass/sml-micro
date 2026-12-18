# Findings of the trace reader's fuzz target

Inputs that once broke a promise of the trace reader (`runtime/test/fuzz_trace.h`), one file each, as `make soak` found them. `test_trace_reader` reads every file here as a trace and as a schedule on every run of the runtime's tests.
