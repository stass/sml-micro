# Findings of the fuzz target of the schema section's reader

Inputs that once broke a promise of the reader of the schema section (`runtime/test/fuzz_schemas.h`), one file each, as `make soak` found them. `test_schema_text` reads every file here on every run of the runtime's tests.
