#!/usr/bin/env bash
# DE: Prüft zwei Workflow-Eigenschaften, auf die sich der Senior-Merge-Lauf verlässt: die ci.yml-Vorlage hat den
#     Auslöser workflow_dispatch, und der Deploy-Job der wiederverwendbaren Workflow läuft nur bei push.
# EN: Checks two workflow properties the senior merge run relies on: the ci.yml template has the workflow_dispatch
#     trigger, and the deploy job of the reusable workflow only runs on push.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATE="$ROOT/templates/.github/workflows/ci.yml"
REUSABLE="$ROOT/.github/workflows/symfony-ci.yml"
fails=0

check() {
    local name=$1 ok=$2
    if [[ $ok -eq 0 ]]; then echo "ok   $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi
}

# DE: Block unter `on:` bis zur nächsten Zeile ohne Einrückung. EN: Block under `on:` up to the next unindented line.
on_block=$(awk '/^on:/{f=1; next} f && /^[^[:space:]#]/{exit} f' "$TEMPLATE")
grep -qE '^[[:space:]]+workflow_dispatch:' <<<"$on_block"
check "template: on.workflow_dispatch" $?
grep -qE '^[[:space:]]+push:' <<<"$on_block"
check "template: on.push" $?

# DE: Deploy-Job von `  deploy:` bis zum nächsten Job bzw. Dateiende; seine if-Bedingung muss push verlangen.
# EN: Deploy job from `  deploy:` to the next job or end of file; its if condition must require push.
deploy_block=$(awk '/^  deploy:/{f=1; print; next} f && /^  [a-z][a-z0-9_-]*:/{exit} f' "$REUSABLE")
if_cond=$(awk '/^    if:/{f=1; sub(/^    if:[[:space:]]*>?-?/, ""); print; next} f && /^    [a-z#-]/{exit} f' <<<"$deploy_block" \
    | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//')
# DE: Die Bedingung muss mit `push &&` beginnen (alles Weitere schränkt nur ein) und darf das Ereignis nirgends sonst
#     prüfen — sonst könnte ein `|| github.event_name == 'workflow_dispatch'` den Deploy wieder öffnen.
# EN: The condition must start with `push &&` (everything after only narrows it) and must not test the event anywhere
#     else — otherwise an `|| github.event_name == 'workflow_dispatch'` could open the deploy again.
[[ $if_cond == "github.event_name == 'push' && "* ]]
check "reusable: deploy condition starts with push &&" $?
rest=${if_cond#"github.event_name == 'push' && "}
[[ $rest != *event_name* && $rest == "("*")" ]]
check "reusable: rest of the deploy condition only narrows (one parenthesised group, no event test)" $?

if [[ $fails -gt 0 ]]; then echo; echo "❌ $fails case(s) failed"; exit 1; fi
echo; echo "✅ all cases passed"
