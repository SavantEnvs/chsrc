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

# chsrc's own test programs (test/xy.c, test/fw.c — assert-based, built by build.sh) plus known-answer
# probes through the real ./chsrc binary: each asserts a parsed or rewritten value.
passed=0; failed=0
check() { # check <name> <expected-substring> <actual>
  if printf '%s' "$3" | grep -qF -- "$2"; then passed=$((passed+1)); echo "PASS $1";
  else failed=$((failed+1)); echo "FAIL $1: expected [$2] in:"; printf '%s\n' "$3" | head -20; fi
}
for b in ./xy ./fw ./chsrc; do [ -x "$b" ] || { echo "missing $b (build.sh must build it)"; emit_ctrf chsrc-kat 0 1; exit 1; }; done
CHSRC="$SRC/chsrc"

check xy-suite "xy.h 测试全部通过" "$(./xy 2>&1)"
check fw-suite "chsrc-framework-tester test pass!" "$(./fw 2>&1)"

W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
cd "$W"
printf '[[index]]\nname = "a"\nurl = "https://x.y/simple"\n\n[[index]]\nurl = "https://def.example/\\u00e9"\ndefault = true\n' > uv.toml
out=$("$CHSRC" get -no-color -scope=project uv-pypi-index 2>&1 </dev/null)
check uv-get-default-index "https://def.example/é" "$out"

"$CHSRC" set -no-color -scope=project uv-pypi-index https://e.x/simple >/dev/null 2>&1 </dev/null
check uv-set-index-rewrite 'url = "https://e.x/simple"' "$(cat uv.toml)"
check uv-set-index-keeps-other 'url = "https://x.y/simple"' "$(cat uv.toml)"
rm -f uv.toml*

printf '[project]\nname = "demo"\n\n[tool.uv]\npython-install-mirror = "https://pbs.example/m"\n\n[[tool.uv.index]]\nurl = "https://ustc.example/pypi"\ndefault = true\n' > pyproject.toml
out=$("$CHSRC" get -no-color -scope=project uv 2>&1 </dev/null)
check pyproject-get-index "https://ustc.example/pypi" "$out"
check pyproject-get-pbs "https://pbs.example/m" "$out"
printf '[project]\nname = "demo"\n' > pyproject.toml
"$CHSRC" set -no-color -scope=project uv-python-build https://e.x/pbs >/dev/null 2>&1 </dev/null
check pyproject-set-pbs-append "$(printf '[tool.uv]\npython-install-mirror = "https://e.x/pbs"')" "$(cat pyproject.toml)"
rm -f pyproject.toml*

mkdir cargo
printf "[source.crates-io]\nreplace-with = 'mirror'\n\n[source.mirror]\nregistry = \"sparse+https://crates.example/index/\"\n" > cargo/config.toml
out=$(CARGO_HOME="$W/cargo" "$CHSRC" get -no-color cargo 2>&1 </dev/null)
check cargo-get-mirror "https://crates.example/index/ (sparse)" "$out"

out=$("$CHSRC" frobnicate -no-color 2>&1 </dev/null)
check unknown-command-msg "frobnicate" "$out"

# Upstream's own CLI suite: the `fastcheck` part of test/cli.pl (run by `make fastcheck`), ported
# assertion for assertion. cli.pl itself is not run because it says `use v5.42` and the base image's
# perl is older. Same commands, same stdout/stderr capture, same patterns (PCRE via grep -zP, so the
# multi-line ones match across lines). HOME points into the temp dir so nothing touches real config.
# `measure -no-color js` is kept: for a combo dish it only lists the sub-dishes, no speed test.
check_re() { # check_re <name> <pcre> <actual>
  if printf '%s' "$3" | grep -qzP -- "$2"; then passed=$((passed+1)); echo "PASS $1";
  else failed=$((failed+1)); echo "FAIL $1: expected /$2/ in:"; printf '%s\n' "$3" | head -20; fi
}
mkdir -p "$W/home"
cli() { HOME="$W/home" "$CHSRC" "$@" </dev/null; }
ver_cn='chsrc .*\n\nCopyright .*\n许可证 GPLv3\+：GNU GPL 第 3 版或更高版本'
check_re 'cli: chsrc -v'         "$ver_cn" "$(cli -v)"
check_re 'cli: chsrc --version'  "$ver_cn" "$(cli --version)"
check_re 'cli: chsrc version'    "$ver_cn" "$(cli version)"
ver_en='chsrc .*\n\nCopyright .*\nLicense GPLv3\+: GNU GPL version 3 or later'
check_re 'cli: chsrc -v -en'          "$ver_en" "$(cli -v -en)"
check_re 'cli: chsrc -en -v'          "$ver_en" "$(cli -en -v)"
check_re 'cli: chsrc --version -en'   "$ver_en" "$(cli --version -en)"
check_re 'cli: chsrc version -en'     "$ver_en" "$(cli version -en)"
help_re='(?m)^   (help|list|get|set|reset)'
check_re 'cli: chsrc -h'      "$help_re" "$(cli -h)"
check_re 'cli: chsrc --help'  "$help_re" "$(cli --help)"
check_re 'cli: chsrc help'    "$help_re" "$(cli help)"
check_re 'cli: chsrc'         "$help_re" "$(cli)"
list_re='mirrorz\s*MirrorZ\s*.*\n\s*tuna\s*TUNA'
check_re 'cli: chsrc ls'            "$list_re" "$(cli ls)"
check_re 'cli: chsrc list mirrors'  "$list_re" "$(cli list mirrors)"
check_re 'cli: chsrc list os'    'netbsd\s*openbsd' "$(cli list os)"
check_re 'cli: chsrc list ware'  'brew\s*homebrew'  "$(cli list ware)"
check_re 'cli: chsrc get -no-color'      'chsrc: 请提供想要查看源的菜品名' "$(cli get -no-color 2>&1)"
check_re 'cli: chsrc get fake_dish_name' '暂不支持的换源菜品'             "$(cli get fake_dish_name 2>&1)"
check_re 'cli: chsrc set uv abcd'        '该套餐的所有子菜品都不支持你指定的镜像站' "$(cli set uv abcd 2>&1)"
check_re 'cli: chsrc set uv https://abc.com/' '该套餐不支持用户自定义源' "$(cli set uv https://abc.com/ 2>&1)"
check_re 'cli: chsrc measure -no-color js' 'js 由以下3个子菜品组成.*\nnpm\nyarn\npnpm' "$(cli measure -no-color js)"
check_re 'cli: chsrc list -no-color js'    '(?s)食谱创建.*食谱创建.*食谱创建.*' "$(cli list -no-color js)"
cd "$SRC"

emit_ctrf "chsrc-kat" "$passed" "$failed" 0
