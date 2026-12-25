# Findings of the serial loader's fuzz target

Inputs that once broke a promise of what a board reads from its serial port (`runtime/test/fuzz_loader.h`), one file each, as `make soak` found them; the first byte chooses the reader. `test_loader` reads every file here on every run of the runtime's tests.
