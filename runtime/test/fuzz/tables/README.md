# Findings of the fuzz target of the schema section's admission

Inputs that once broke a promise of the admission of a schema section (`runtime/test/fuzz_tables.h`), one file each, as `make soak` found them. `test_schemas` reads every file here on every run of the runtime's tests.
