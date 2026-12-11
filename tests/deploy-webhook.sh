#!/usr/bin/env bash
# DE: Tests für den Schritt „Trigger deploy webhook“ der wiederverwendbaren Workflow. Liest die env-Zuordnung und das
#     run-Skript aus symfony-ci.yml, setzt die Secrets wie GitHub ein und führt das Skript mit einem Fake-curl aus.
#     Kern: ein master-Push ohne Live-Secret darf nie den Beta-Webhook rufen (coole-hufe Lauf 48584947183, 10.12.2026).
# EN: Tests for the "Trigger deploy webhook" step of the reusable workflow. Reads the env mapping and the run script from
#     symfony-ci.yml, fills in the secrets like GitHub does and runs the script with a fake curl.
#     Core case: a master push without a live secret must never call the beta webhook.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REUSABLE="$ROOT/.github/workflows/symfony-ci.yml"
WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
fails=0

# DE: Schritt von „- name: Trigger deploy webhook“ bis zum nächsten Schritt bzw. Dateiende.
# EN: Step from "- name: Trigger deploy webhook" to the next step or end of file.
step=$(awk '/^      - name: Trigger deploy webhook/{f=1; next} f && /^      - /{exit} f' "$REUSABLE")
env_block=$(awk '/^        env:/{f=1; next} f && /^        [a-z]/{exit} f' <<<"$step")
awk '/^        run: \|/{f=1; next} f && /^        [a-z]/{exit} f { sub(/^          /, ""); print }' <<<"$step" > "$WORK/run.sh"
if [[ ! -s $WORK/run.sh || -z $env_block ]]; then echo "FAIL could not read the deploy step from $REUSABLE"; exit 1; fi

# DE: Jede env-Zeile, die ein Secret liest, muss genau ein Secret ohne Ausdruck drumherum sein — sonst kann ein
#     `&& … ||` wieder auf das andere Secret zurückfallen. Zuordnung Variable → Secret merken.
# EN: Every env line that reads a secret must be exactly one secret without an expression around it, otherwise an
#     `&& … ||` could fall back to the other secret again. Remember the variable → secret mapping.
declare -A secret_of=()
bad=0
re_plain='^[[:space:]]+([A-Z_]+):[[:space:]]+\$\{\{[[:space:]]*secrets\.([a-z-]+)[[:space:]]*\}\}[[:space:]]*$'
while IFS= read -r line; do
    [[ $line == *secrets.* ]] || continue
    if [[ $line =~ $re_plain ]]; then secret_of[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}; else bad=1; echo "     not a plain secret: $line"; fi
done <<<"$env_block"
if [[ $bad -eq 0 && ${secret_of[WEBHOOK_LIVE]:-} == deploy-webhook-live && ${secret_of[WEBHOOK_BETA]:-} == deploy-webhook-beta ]]; then
    echo "ok   env: each webhook secret is passed on its own (no && / || fallback)"
else
    echo "FAIL env: each webhook secret is passed on its own (no && / || fallback)"; fails=$((fails + 1))
fi

# DE: Fake-curl: schreibt jeden Aufruf mit, antwortet leer (GitHub-API → keine Deployment-ID → Warnung, kein Abbruch).
# EN: Fake curl: logs every call, answers empty (GitHub API → no deployment id → warning, no stop).
mkdir -p "$WORK/fake"
cat > "$WORK/fake/curl" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$WORK/curl.log"
SH
chmod +x "$WORK/fake/curl"

# DE: run_case <name> <TARGET> <Live-Secret> <Beta-Secret> <erwartet: none|URL des gerufenen Webhooks>
# EN: run_case <name> <TARGET> <live secret> <beta secret> <expected: none|URL of the called webhook>
run_case() {
    local name=$1 target=$2 live=$3 beta=$4 expect=$5 out rc called ok=1
    rm -f "$WORK/curl.log"
    out=$(env PATH="$WORK/fake:$PATH" TARGET="$target" WEBHOOK_LIVE="$live" WEBHOOK_BETA="$beta" GH_TOKEN=test \
        GITHUB_API_URL=https://api.example.test GITHUB_REPOSITORY=o/r GITHUB_SHA=0123456789abcdef \
        GITHUB_SERVER_URL=https://example.test GITHUB_RUN_ID=1 bash --noprofile --norc -eo pipefail "$WORK/run.sh" 2>&1)
    rc=$?
    called=$(grep -o 'https://hook\.example\.test/[a-z]*' "$WORK/curl.log" 2>/dev/null | sort -u | paste -sd, -)
    if [[ $expect == none ]]; then
        [[ $rc -eq 0 && -z $called && $out == *"No $target webhook secret set — nothing deployed."* ]] || ok=0
    else
        [[ $rc -eq 0 && $called == "$expect" && $out == *"$target deploy triggered for 0123456"* ]] || ok=0
    fi
    if [[ $ok -eq 1 ]]; then echo "ok   $name"; else echo "FAIL $name (rc=$rc, called=${called:-none})"; printf '     %s\n' "${out//$'\n'/$'\n'     }"; fails=$((fails + 1)); fi
}

L=https://hook.example.test/live
B=https://hook.example.test/beta
run_case "live without live secret deploys nothing (beta secret set)" live "" "$B" none
run_case "live with both secrets calls the live webhook"              live "$L" "$B" "$L"
run_case "beta calls the beta webhook"                                beta "$L" "$B" "$B"
run_case "beta without beta secret deploys nothing (live secret set)" beta "$L" "" none

echo
if [[ $fails -gt 0 ]]; then echo "❌ $fails case(s) failed"; exit 1; fi
echo "✅ all cases passed"
