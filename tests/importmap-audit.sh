#!/usr/bin/env bash
# DE: Tests für den Schritt importmap-audit — Fake-Konsole; FAKE_AUDIT steuert den Ausgang (ok, vuln, ratelimit, other,
#     server5xx, transport, flaky = erst 502, dann ok). Jeder Aufruf wird in $WORK/calls gezählt.
# EN: Tests for the importmap-audit step: fake console; FAKE_AUDIT selects the outcome (ok, vuln, ratelimit, other,
#     server5xx, transport, flaky = 502 first, then ok). Every call is counted in $WORK/calls.
set -uo pipefail

BIN="$(cd "$(dirname "$0")/.." && pwd)/bin/symfony-standards"
WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
mkdir -p "$WORK/bin" && echo '{}' > "$WORK/composer.json"
cat > "$WORK/bin/console" <<'PHP'
<?php
// DE: Minimal-Konsole für den Test. EN: Minimal console for the test.
$args = array_slice($argv, 1);
if ($args === ['list', '--raw']) {
    echo "about\nimportmap:audit\n";
    exit(0);
}
if (($args[0] ?? '') === 'importmap:audit') {
    $calls = (int) @file_get_contents('calls') + 1;
    file_put_contents('calls', (string) $calls);
    $mode = getenv('FAKE_AUDIT') ?: 'ok';
    if ($mode === 'flaky') {
        $mode = $calls === 1 ? 'server5xx' : 'ok';
    }
    switch ($mode) {
        case 'vuln':
            echo "1 vulnerability found\n";
            exit(1);
        case 'ratelimit':
            fwrite(STDERR, "In ImportMapAuditor.php line 68:\n  Error 403 auditing packages. Response: {\"message\":\"API rate limit exceeded for 1.2.3.4.\"}\n");
            exit(1);
        case 'other':
            fwrite(STDERR, "  Error 422 auditing packages. Response: {}\n");
            exit(1);
        case 'server5xx':
            // DE: Wortlaut aus sso-eurip-com, Lauf 48582423143. EN: Wording from sso-eurip-com, run 48582423143.
            fwrite(STDERR, "In ImportMapAuditor.php line 69:\n\n  Error 502 auditing packages. Response: { \"message\": \"Server Error\" }\n");
            exit(1);
        case 'transport':
            // DE: curl-Meldung von symfony/http-client, von der Konsole bei 80 Spalten hart umbrochen (Host zerteilt).
            // EN: curl message from symfony/http-client, hard-wrapped by the console at 80 columns (host split).
            fwrite(STDERR, "In CurlResponse.php line 337:\n\n  OpenSSL SSL_read: Connection reset by peer, errno 104 for \"https://api.gith\n  ub.com/advisories?affects=bootstrap%405.3.3\".\n");
            exit(1);
        default:
            echo "No vulnerabilities found.\n";
            exit(0);
    }
}
exit(1);
PHP
echo '<?php return [];' > "$WORK/importmap.php"
fails=0

# DE: run_case <name> <erwartet: ok|fail|warn|outage> <Aufrufe> [Umgebung…]
# EN: run_case <name> <expected: ok|fail|warn|outage> <calls> [env…]
run_case() {
    local name=$1 expect=$2 calls_expected=$3 out rc calls ok=1
    shift 3
    rm -f "$WORK/calls"
    out=$(cd "$WORK" && env GITHUB_ACTIONS='' SYMFONY_STANDARDS_STRICT='' SYMFONY_STANDARDS_AUDIT_RETRY_DELAY=0 "$@" "$BIN" check importmap-audit 2>&1)
    rc=$?
    calls=$(cat "$WORK/calls" 2>/dev/null || echo 0)
    case $expect in
        ok) [[ $rc -eq 0 && $out == *"all checks passed"* && $out != *"warning"* ]] || ok=0 ;;
        fail) [[ $rc -ne 0 && $out == *"failed: importmap-audit"* ]] || ok=0 ;;
        warn) [[ $rc -eq 0 && $out == *"rate limit"* && $out == *"warnings: importmap-audit"* ]] || ok=0 ;;
        outage) [[ $rc -eq 0 && $out == *"could not reach the GitHub advisory API"* && $out == *"warnings: importmap-audit"* ]] || ok=0 ;;
    esac
    [[ $calls -eq $calls_expected ]] || ok=0
    if [[ $ok -eq 1 ]]; then echo "ok   $name"; else echo "FAIL $name (rc=$rc, calls=$calls)"; printf '     %s\n' "${out//$'\n'/$'\n'     }"; fails=$((fails + 1)); fi
}

run_case "no findings"                     ok     1
run_case "vulnerability fails"             fail   1 FAKE_AUDIT=vuln
run_case "rate limit warns, no retry"      warn   1 FAKE_AUDIT=ratelimit
run_case "rate limit fails in strict"      fail   1 FAKE_AUDIT=ratelimit SYMFONY_STANDARDS_STRICT=1
run_case "other API error fails"           fail   1 FAKE_AUDIT=other
run_case "HTTP 5xx warns after one retry"  outage 2 FAKE_AUDIT=server5xx
run_case "HTTP 5xx fails in strict"        fail   2 FAKE_AUDIT=server5xx SYMFONY_STANDARDS_STRICT=1
run_case "network error warns after retry" outage 2 FAKE_AUDIT=transport
run_case "network error fails in strict"   fail   2 FAKE_AUDIT=transport SYMFONY_STANDARDS_STRICT=1
run_case "outage, retry succeeds"          ok     2 FAKE_AUDIT=flaky
echo
if [[ $fails -gt 0 ]]; then echo "❌ $fails case(s) failed"; exit 1; fi
echo "✅ all cases passed"
