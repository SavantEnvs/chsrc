#!/usr/bin/env bash
# mayhem/build.sh — build chsrc's fuzz targets and its normal (oracle) build.
#
# chsrc is one translation unit (src/chsrc-main.c #includes the framework, every recipe and the
# header libraries lib/xy.h + lib/mikachu-toml.h), so "the project" is that one object:
#   1. chsrc-cli      — src/chsrc-main.c (main renamed) + mayhem/chsrc_cli_main.c, built with
#                       afl-clang-fast + ASan/UBSan. AFL file-input target (Mayhemfiles uv_toml,
#                       cargo_config, cli_argv). chsrc exit()s on error paths, so it runs one process
#                       per input rather than in-process.
#   2. fuzz_xy_string — libFuzzer harness over lib/xy.h (+ fuzz_xy_string-standalone).
#   3. Oracle build   — upstream's own `make` (./chsrc) and its test programs test/xy.c, test/fw.c
#                       (./xy, ./fw), with upstream's normal flags; mayhem/test.sh runs them.
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
# UBSan's `function` check is relaxed (docs: c.md, selective relaxation). Most recipes define
# `xxx_prepare ()` with an empty identifier list while Dish.preparefn is `void (*)(void)`
# (src/framework/struct.h); C17 treats those types as compatible, but -fsanitize=function halts in
# find_dish (src/framework/waiter.c) on every such dish, so their recipes would never be reached.
# ASan and the rest of UBSan stay on and halting.
UBSAN_RELAX="-fno-sanitize=function"
: "${SRC:=/mayhem}"
cd "$SRC"

OUT="$SRC/mayhem/out"
mkdir -p "$OUT"
INC=(-Iinclude -Ilib -Isrc)

# lsan_off object (one per compiler so it links in both builds)
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c mayhem/lsan_off.c -o "$OUT/lsan_off.o"

# 1) chsrc CLI under AFL (instrumented + sanitized). main() renamed in the project object only.
AFL_QUIET=1 afl-clang-fast $SANITIZER_FLAGS $UBSAN_RELAX $DEBUG_FLAGS "${INC[@]}" -Dmain=chsrc_original_main \
  -c src/chsrc-main.c -o "$OUT/chsrc-main.afl.o"
AFL_QUIET=1 afl-clang-fast $SANITIZER_FLAGS $UBSAN_RELAX $DEBUG_FLAGS -c mayhem/chsrc_cli_main.c -o "$OUT/chsrc_cli_main.afl.o"
AFL_QUIET=1 afl-clang-fast $SANITIZER_FLAGS $UBSAN_RELAX $DEBUG_FLAGS "$OUT/chsrc_cli_main.afl.o" "$OUT/chsrc-main.afl.o" \
  "$OUT/lsan_off.o" -o "$SRC/chsrc-cli"

# 2) lib/xy.h libFuzzer harness + standalone reproducer
#    (the fuzzer build compiles xy.h with SanCov via $LIB_FUZZING_ENGINE; the standalone one without)
$CC $SANITIZER_FLAGS $UBSAN_RELAX $DEBUG_FLAGS $LIB_FUZZING_ENGINE "${INC[@]}" mayhem/fuzz_xy_string.c "$OUT/lsan_off.o" \
  -o "$SRC/fuzz_xy_string"
$CC $SANITIZER_FLAGS $UBSAN_RELAX $DEBUG_FLAGS "${INC[@]}" "$STANDALONE_FUZZ_MAIN" mayhem/fuzz_xy_string.c "$OUT/lsan_off.o" \
  -o "$SRC/fuzz_xy_string-standalone"

# 3) Oracle: upstream's normal build and its own test programs (normal flags, no sanitizers).
env -u CFLAGS make CC=cc build CFLAGS="-Iinclude -Ilib $COVERAGE_FLAGS"
cc test/xy.c -Iinclude -Ilib -g -DXY_DEBUG $COVERAGE_FLAGS -o xy
cc test/fw.c -Iinclude -Ilib -g -DXY_DEBUG $COVERAGE_FLAGS -o fw
echo "build.sh: done"
