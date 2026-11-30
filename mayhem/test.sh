#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

# extract-xiso ships no test suite, so this is a known-answer suite over its four modes, run on the
# normal-flags upstream CMake build (mayhem/build/test/extract-xiso, built by build.sh): create an
# image from a fixed tree (-c), list it (-l) against the expected listing, extract it (-x) and diff
# against the tree, rewrite it (-r) and check the rewritten image (including the .xbe media patch),
# and extract a truncated image (upstream fix ac4566eb5b: the cut file is truncated, not padded).
X="$SRC/mayhem/build/test/extract-xiso"
[ -x "$X" ] || { echo "missing $X — mayhem/build.sh did not build the test binary" >&2; emit_ctrf extract-xiso-kat 0 1; exit 1; }

W="$(mktemp -d "${TMPDIR:-/tmp}/xiso-test.XXXXXX")"
trap 'rm -rf "$W"' EXIT
cd "$W"

pass=0 fail=0
check() {  # check <name> <command...>
  local name="$1"; shift
  if ( "$@" ) >"$W/$name.log" 2>&1; then pass=$((pass+1)); echo "PASS $name"
  else fail=$((fail+1)); echo "FAIL $name"; sed 's/^/    /' "$W/$name.log"; fi
}

mkdir -p src/sub/deeper src/emptydir
printf 'hello\n' > src/a.txt
printf 'world\n' > src/sub/b.txt
{ echo CTXT-BEGIN; seq 1 1000; } > src/sub/deeper/c.txt
# an .xbe holding the media-check byte pattern extract-xiso patches (e8 ca fd ff ff 85 c0 7d -> ...eb)
printf 'MZ\350\312\375\377\377\205\300\175tail' > src/default.xbe

t_create() { "$X" -Q -c src img.iso && [ "$(stat -c %s img.iso)" -eq 589824 ]; }

t_list() {
  "$X" -l img.iso > list.out || return 1
  cat > list.exp <<'EXP'
/a.txt (6 bytes)
/default.xbe (14 bytes)
/emptydir/ (0 bytes)
/sub/ (0 bytes)
/sub/b.txt (6 bytes)
/sub/deeper/ (0 bytes)
/sub/deeper/c.txt (3904 bytes)
EXP
  grep '^/' list.out | diff list.exp - && grep -q '^4 files in img.iso total 3930 bytes$' list.out
}

# -c (and -r) apply the media patch to .xbe files: byte 9 (offset 2+7 of the pattern) 0x7d -> 0xeb
XBE_PATCHED=4d5ae8cafdffff85c0eb7461696c
xbe_hex() { od -An -tx1 -v "$1" | tr -d ' \n'; }

t_extract() {
  "$X" -Q -x -d ext img.iso || return 1
  diff src/a.txt ext/a.txt && diff -r src/sub ext/sub && [ -d ext/emptydir ] && [ -z "$(ls -A ext/emptydir)" ] &&
    [ "$(xbe_hex ext/default.xbe)" = "$XBE_PATCHED" ] && [ "$(ls -A ext | wc -l)" -eq 4 ]
}

t_rewrite() {
  cp img.iso r.iso
  printf '\0\0\0\0\0\0\0\0' | dd of=r.iso bs=1 seek=31337 conv=notrunc 2>/dev/null   # drop the "optimized" tag
  mkdir rw && "$X" -Q -r -d rw r.iso || return 1
  [ -f r.iso.old ] && [ -f rw/r.iso ] || return 1
  "$X" -Q -x -d rwx rw/r.iso || return 1
  diff src/a.txt rwx/a.txt && diff -r src/sub rwx/sub && [ -d rwx/emptydir ] || return 1
  [ "$(xbe_hex rwx/default.xbe)" = "$XBE_PATCHED" ]
}

t_skip_optimized() { "$X" -r -d rw2 img.iso > skip.out 2>&1; grep -q 'already optimized, skipping' skip.out && [ ! -e img.iso.old ]; }

t_truncated() {
  local off; off="$(LC_ALL=C grep -obUa CTXT-BEGIN img.iso | head -1 | cut -d: -f1)"
  [ -n "$off" ] || return 1
  head -c $((off + 1000)) img.iso > trunc.iso
  "$X" -x -d tx trunc.iso > trunc.out 2>&1 || return 1
  grep -q 'WARNING: File c.txt is truncated. Reported size: 3904 bytes, read size: 1000 bytes!' trunc.out &&
    [ "$(stat -c %s tx/sub/deeper/c.txt)" -eq 1000 ] && cmp -n 1000 src/sub/deeper/c.txt tx/sub/deeper/c.txt &&
    diff src/a.txt tx/a.txt
}

t_bad_image() { head -c 70000 /dev/zero > zero.iso; ! "$X" -l zero.iso > bad.out 2>&1 && grep -q 'failed to list xbox iso image zero.iso' bad.out && ! grep -q 'files in' bad.out; }

check create t_create
check list t_list
check extract t_extract
check rewrite t_rewrite
check skip_optimized t_skip_optimized
check extract_truncated t_truncated
check reject_invalid t_bad_image

cd "$SRC"
emit_ctrf extract-xiso-kat "$pass" "$fail" 0
