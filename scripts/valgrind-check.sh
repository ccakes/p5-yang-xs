#!/usr/bin/env bash
# Run the YANG::XS test suite under valgrind, surfacing only real memory
# errors and ignoring well-known Perl interpreter teardown noise.
#
# "Real" errors here means:
#   * Invalid read / write / free
#   * definitely lost > 0 bytes
#   * the test itself exiting non-zero (TAP failure or crash)
#
# Deliberately ignored:
#   * "possibly lost" inside Perl_Slab_Alloc / Perl_yyparse — Perl's
#     own bookkeeping, not freed at interpreter exit.
#   * "Conditional jump or move depends on uninitialised value(s)" inside
#     Perl GC — well-known harmless Perl noise.
#
# Usage:
#   scripts/valgrind-check.sh                       # all t/*.t
#   scripts/valgrind-check.sh t/13-remove.t [...]   # specific tests
#   scripts/valgrind-check.sh -v ...                # also print full log
#   scripts/valgrind-check.sh -h                    # this help
#
# Exit codes: 0 clean, 1 real errors found, 2 setup problem.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

verbose=0
case "${1:-}" in
    -v|--verbose) verbose=1; shift ;;
    -h|--help)
        sed -n '2,/^$/p' "$0" | sed 's/^# \?//'
        exit 0
        ;;
esac

if ! command -v valgrind >/dev/null; then
    echo "valgrind not installed" >&2
    exit 2
fi

# Always (re)build — make is a no-op if nothing changed and avoids
# silently testing stale XS.so after edits.
if [ ! -f Makefile ]; then
    perl Makefile.PL >/dev/null
fi
make >/dev/null

# Bypass plenv / perlbrew shim wrappers — valgrind doesn't trace through
# them and we'd lose every error from the actual interpreter.
PERL=$(perl -MConfig -e 'print $Config{perlpath}')

if [ "$#" -eq 0 ]; then
    set -- t/*.t
fi

failures=()
for t in "$@"; do
    if [ ! -f "$t" ]; then
        echo "skip: $t (not a file)" >&2
        continue
    fi
    log=$(mktemp -t valgrind-yang-xs.XXXXXX.log)

    printf '==> %-32s ' "$t"

    # --error-exitcode=0 so the program's own exit code wins; we decide
    # pass/fail from the log content rather than valgrind's "any
    # warning" notion of error. Don't pass --quiet — it suppresses the
    # LEAK SUMMARY block we parse below.
    valgrind \
        --leak-check=full \
        --show-leak-kinds=definite \
        --errors-for-leak-kinds=definite \
        --error-exitcode=0 \
        --log-file="$log" \
        "$PERL" -Iblib/lib -Iblib/arch "$t" >/dev/null 2>&1 \
        && test_ec=0 || test_ec=$?

    invalid=$(grep -cE "Invalid (read|write|free)" "$log" || true)
    # Tolerate no-match (set -e + pipefail would otherwise kill us).
    lost=$( { grep "definitely lost:" "$log" || true; } \
        | tail -1 \
        | sed -E 's/.*definitely lost: ([0-9,]+) bytes.*/\1/' \
        | tr -d ',')
    : "${lost:=0}"

    if [ "$test_ec" -ne 0 ]; then
        printf 'FAIL (test exited %d)\n' "$test_ec"
        failures+=("$t")
        cat "$log"
    elif [ "$invalid" -gt 0 ]; then
        printf 'FAIL (%d invalid memory access)\n' "$invalid"
        failures+=("$t")
        cat "$log"
    elif [ "$lost" -gt 0 ]; then
        printf 'FAIL (%d bytes definitely lost)\n' "$lost"
        failures+=("$t")
        cat "$log"
    else
        printf 'ok\n'
        [ "$verbose" -eq 1 ] && cat "$log"
    fi

    rm -f "$log"
done

if [ "${#failures[@]}" -gt 0 ]; then
    echo >&2
    echo "FAIL: ${#failures[@]} test(s) with real memory errors:" >&2
    printf '  - %s\n' "${failures[@]}" >&2
    exit 1
fi

echo
echo "all tests clean under valgrind"
