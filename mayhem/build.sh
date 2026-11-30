#!/usr/bin/env bash
#
# mayhem/build.sh — build extract-xiso's fuzz targets and the functional-test binary.
#
# extract-xiso is one C file (extract-xiso.c); upstream's CMakeLists.txt only adds -D__LINUX__ and
# builds it as an executable. Outputs (all under mayhem/build/, gitignored by mayhem/.gitignore):
#   build/fuzz/extract-xiso   the CLI with ASan+UBSan   (target extract-xiso: `-l @@`, list mode)
#   build/fuzz/xiso_extract   launcher + CLI, ASan+UBSan (target extract-xiso-extract: `-x`)
#   build/fuzz/xiso_rewrite   launcher + CLI, UBSan only (target extract-xiso-rewrite: `-r`; see below)
#   build/test/extract-xiso   upstream's own CMake build with normal flags (the oracle mayhem/test.sh runs)
#
# The targets are file-input CLIs (extract-xiso calls exit() on malformed images and keeps global
# state, so it is not an in-process libFuzzer harness); each is its own reproducer, so there are no
# -standalone binaries.
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"
B="$SRC/mayhem/build"
mkdir -p "$B/fuzz"

# 1) Functional-test binary: upstream's own CMake build, normal (unsanitized) flags.
cmake -S "$SRC" -B "$B/test" -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_C_FLAGS="$COVERAGE_FLAGS" -DCMAKE_EXE_LINKER_FLAGS="$COVERAGE_FLAGS"
cmake --build "$B/test" -j"$MAYHEM_JOBS"

# 2) Fuzz builds: the project source itself compiled with the sanitizers + DWARF 3, the way
#    CMakeLists.txt compiles it (-D__LINUX__).
# shellcheck disable=SC2086
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -D__LINUX__ \
    "$SRC/extract-xiso.c" "$SRC/mayhem/lsan_off.c" -o "$B/fuzz/extract-xiso"
# shellcheck disable=SC2086
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -D__LINUX__ -Dmain=xiso_main -c "$SRC/extract-xiso.c" -o "$B/fuzz/xiso_main.o"
# shellcheck disable=SC2086
$CC $SANITIZER_FLAGS $DEBUG_FLAGS "$SRC/mayhem/harnesses/xiso_launcher.c" "$B/fuzz/xiso_main.o" \
    "$SRC/mayhem/lsan_off.c" -o "$B/fuzz/xiso_extract"

# Rewrite mode (-r, and -c) calls boyer_moore_init() before reading any input, and that function
# reads one long past its s_gs_table allocation (extract-xiso.c, `k = backup[ j ]` with
# j == pat_len + 1) on EVERY run — ASan aborts there, input-independently, so an ASan rewrite target
# never reaches the rewrite code. Build this one target with the same flags minus AddressSanitizer
# (UBSan stays on and halting). The other two targets keep ASan.
# Also relaxed for this target only, because each fires on EVERY image the rewrite path handles:
#  - `function`: rewrite walks its AVL tree through avl_traverse_depth_first(), which calls each
#    callback (calculate_total_files_and_bytes, write_tree, ...) through the generic
#    traversal_callback type, so -fsanitize=function aborts at extract-xiso.c:1536 before any
#    input-dependent code runs;
#  - `shift`: write_volume_descriptors() byte-swaps the sector count in a signed int
#    (big32(big) -> swap32, `n << 24`), which overflows for any image of 128+ sectors (the smallest
#    valid image has 288), so every successful rewrite would end in the same report.
# All other UBSan checks stay on and halting.
REWRITE_SAN_FLAGS="$(printf '%s' "$SANITIZER_FLAGS" | sed -E 's/-fsanitize=address(,|( |$))/-fsanitize=\2/; s/,address//; s/-fsanitize= / /; s/-fsanitize=$//')"
case "$REWRITE_SAN_FLAGS" in *undefined*) REWRITE_SAN_FLAGS="$REWRITE_SAN_FLAGS -fno-sanitize=function,shift" ;; esac
# shellcheck disable=SC2086
$CC $REWRITE_SAN_FLAGS $DEBUG_FLAGS -D__LINUX__ -Dmain=xiso_main -c "$SRC/extract-xiso.c" -o "$B/fuzz/xiso_main_rw.o"
# shellcheck disable=SC2086
$CC $REWRITE_SAN_FLAGS $DEBUG_FLAGS -DXISO_REWRITE "$SRC/mayhem/harnesses/xiso_launcher.c" \
    "$B/fuzz/xiso_main_rw.o" -o "$B/fuzz/xiso_rewrite"

ls -l "$B/fuzz/extract-xiso" "$B/fuzz/xiso_extract" "$B/fuzz/xiso_rewrite" "$B/test/extract-xiso"
