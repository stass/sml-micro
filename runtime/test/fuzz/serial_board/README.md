# Findings of fuzz_serial_board

Inputs that once broke a promise of what `smlm` does with what a board on a serial port says (`runtime/test/fuzz_serial_board.h`), one file each, as `make soak` found them; the first byte is the flags. `test_serial_board` replays each.
