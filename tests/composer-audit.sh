#!/usr/bin/env bash
# DE: Tests für den Schritt composer-audit — Fake-composer im PATH; FAKE_AUDIT steuert den Ausgang (ok, vuln, http5xx,
#     transport, flaky = erst 502, dann ok, other, abandoned). FAKE_OLD=1 spielt ein Composer vor 2.9.0 ohne
#     --ignore-unreachable (Ausfall = Abbruch mit Exit 100). Jeder Audit-Aufruf wird mit Argumenten in $WORK/calls notiert.
#     Wortlaute aus Composer 2.11.2 (Advisory/Auditor.php, Util/Http/CurlDownloader.php, Console/Application.php).
# EN: Tests for the composer-audit step: fake composer on PATH; FAKE_AUDIT selects the outcome, FAKE_OLD=1 plays a
#     Composer before 2.9.0 without --ignore-unreachable. Every audit call is logged with its arguments in $WORK/calls.
set -uo pipefail

BIN="$(cd "$(dirname "$0")/.." && pwd)/bin/symfony-standards"
WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
mkdir -p "$WORK/fakebin" "$WORK/project/bin" && echo '{}' > "$WORK/project/composer.json"
# DE: check verlangt eine bin/console im Projekt. EN: check requires a bin/console in the project.
printf '<?php exit(1);\n' > "$WORK/project/bin/console"
cat > "$WORK/fakebin/composer" <<'SH'
#!/usr/bin/env bash
# DE: Minimal-composer für den Test. EN: Minimal composer for the test.
[[ ${1:-} == audit ]] || exit 1
if [[ ${2:-} == --help ]]; then
    printf 'Usage:\n  audit [options]\n\nOptions:\n      --no-dev\n      --locked\n'
    [[ ${FAKE_OLD:-0} == 1 ]] || printf '      --ignore-unreachable  Ignore repositories and dependency policy sources that are unreachable or return a non-200 status code.\n'
    exit 0
fi
echo "$*" >> "$FAKE_CALLS"
calls=$(wc -l < "$FAKE_CALLS")
mode=${FAKE_AUDIT:-ok}
[[ $mode == flaky ]] && { [[ $calls -eq 1 ]] && mode=http5xx || mode=ok; }
ignore=0
[[ " $* " == *" --ignore-unreachable "* ]] && ignore=1
case $mode in
    vuln)
        echo "Found 1 security vulnerability advisory affecting 1 package:"
        exit 1
        ;;
    http5xx|transport)
        if [[ $mode == http5xx ]]; then
            msg='The "https://packagist.org/api/security-advisories/" file could not be downloaded (HTTP/2 502 )'
        else
            msg='curl error 28 while downloading https://packagist.org/api/security-advisories/: Operation timed out after 300001 milliseconds'
        fi
        if [[ $ignore -eq 1 ]]; then
            echo "No security vulnerability advisories found."
            printf 'The following repositories were unreachable:\n  - %s\n' "$msg" >&2
            exit 0
        fi
        printf '\nIn CurlDownloader.php line 1027:\n\n  %s\n\n' "$msg" >&2
        exit 100
        ;;
    other)
        echo "Valid composer.json and composer.lock files are required to run this command with --locked" >&2
        exit 1
        ;;
    abandoned)
        echo "No security vulnerability advisories found."
        printf 'Found 1 abandoned package:\n  acme/old  No replacement was suggested\n'
        exit 0
        ;;
    *)
        echo "No security vulnerability advisories found."
        exit 0
        ;;
esac
SH
chmod +x "$WORK/fakebin/composer"
fails=0

# DE: run_case <name> <erwartet: ok|fail|outage> <Aufrufe> [Umgebung…]
# EN: run_case <name> <expected: ok|fail|outage> <calls> [env…]
run_case() {
    local name=$1 expect=$2 calls_expected=$3 out rc calls ok=1
    shift 3
    rm -f "$WORK/calls" && touch "$WORK/calls"
    out=$(cd "$WORK/project" && env PATH="$WORK/fakebin:$PATH" FAKE_CALLS="$WORK/calls" GITHUB_ACTIONS='' \
        SYMFONY_STANDARDS_STRICT='' SYMFONY_STANDARDS_AUDIT_RETRY_DELAY=0 "$@" "$BIN" check composer-audit 2>&1)
    rc=$?
    calls=$(wc -l < "$WORK/calls")
    case $expect in
        ok) [[ $rc -eq 0 && $out == *"all checks passed"* && $out != *"warning"* ]] || ok=0 ;;
        fail) [[ $rc -ne 0 && $out == *"failed: composer-audit"* ]] || ok=0 ;;
        outage) [[ $rc -eq 0 && $out == *"could not reach the advisory source"* && $out == *"warnings: composer-audit"* ]] || ok=0 ;;
    esac
    [[ $calls -eq $calls_expected ]] || ok=0
    if [[ $ok -eq 1 ]]; then echo "ok   $name"; else echo "FAIL $name (rc=$rc, calls=$calls)"; printf '     %s\n' "${out//$'\n'/$'\n'     }"; fails=$((fails + 1)); fi
}

run_case "no findings"                         ok     1
run_case "vulnerability fails"                 fail   1 FAKE_AUDIT=vuln
run_case "abandoned is only reported"          ok     1 FAKE_AUDIT=abandoned
run_case "other error fails"                   fail   1 FAKE_AUDIT=other
run_case "HTTP 5xx warns after one retry"      outage 2 FAKE_AUDIT=http5xx
run_case "HTTP 5xx fails in strict"            fail   2 FAKE_AUDIT=http5xx SYMFONY_STANDARDS_STRICT=1
run_case "network error warns after retry"     outage 2 FAKE_AUDIT=transport
run_case "network error fails in strict"       fail   2 FAKE_AUDIT=transport SYMFONY_STANDARDS_STRICT=1
run_case "outage, retry succeeds"              ok     2 FAKE_AUDIT=flaky
run_case "Composer < 2.9: no findings"         ok     1 FAKE_OLD=1
run_case "Composer < 2.9: outage still fails"  fail   1 FAKE_OLD=1 FAKE_AUDIT=http5xx

# DE: Der Schalter muss ankommen — sonst bricht ein Ausfall mit Exit 100 ab. EN: The flag must be passed on.
rm -f "$WORK/calls" && touch "$WORK/calls"
(cd "$WORK/project" && env PATH="$WORK/fakebin:$PATH" FAKE_CALLS="$WORK/calls" GITHUB_ACTIONS='' "$BIN" check composer-audit >/dev/null 2>&1)
if grep -qx 'audit --locked --abandoned=report --ignore-unreachable' "$WORK/calls"; then
    echo "ok   passes --ignore-unreachable"
else
    echo "FAIL passes --ignore-unreachable: $(cat "$WORK/calls")"; fails=$((fails + 1))
fi
echo
if [[ $fails -gt 0 ]]; then echo "❌ $fails case(s) failed"; exit 1; fi
echo "✅ all cases passed"
