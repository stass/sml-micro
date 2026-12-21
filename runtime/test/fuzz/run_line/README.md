# Findings of the runner's line reader's fuzz target

Inputs that once broke a promise of the reader of the runner's line (`runtime/test/fuzz_run_line.h`), one file each, as `make soak` found them. `test_run_line` reads every file here on every run of the runtime's tests.
