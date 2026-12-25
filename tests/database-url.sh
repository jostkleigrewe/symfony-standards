#!/usr/bin/env bash
# DE: Liest den Schritt „Database URL“ aus dem wiederverwendbaren Workflow und führt ihn aus: ohne Runner-Datenbank ein
#     klarer Abbruch statt „connection refused“, mit ihr eine eigene Datenbank je Lauf, bei GitHub der MySQL-Dienst.
# EN: Runs the "Database URL" step of the reusable workflow: a clear failure without a runner database, one database per
#     run with it, the MySQL service on GitHub-hosted runners.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fails=0

check() {
    local name=$1 ok=$2
    if [[ $ok -eq 0 ]]; then echo "ok   $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi
}

awk '/- name: Database URL/{s=1} s && /^        run: \|/{f=1; next} f && /^      - /{exit} f && NF{sub(/^          /, ""); print}' \
    "$ROOT/.github/workflows/symfony-ci.yml" > "$TMP/step.sh"
[[ -s "$TMP/step.sh" ]]
check "step found in the workflow" $?

run_step() { # <case> <runner environment> <database host>
    : > "$TMP/$1.env"
    env -u CI_DATABASE_VERSION GITHUB_ENV="$TMP/$1.env" RUNNER_ENVIRONMENT="$2" CI_DATABASE_HOST="$3" CI_DATABASE_USER=ci \
        CI_DATABASE_PASSWORD=fake MYSQL_VERSION=8.4 GITHUB_REPOSITORY=o/my-app GITHUB_RUN_ID=7 GITHUB_RUN_ATTEMPT=1 \
        bash -e "$TMP/step.sh" > "$TMP/$1.out" 2>&1
}

run_step none self-hosted ""
check "self-hosted without database: fails" $((! $?))
grep -q '^::error::mysql-version is set' "$TMP/none.out"
check "self-hosted without database: says why" $?
[[ ! -s "$TMP/none.env" ]]
check "self-hosted without database: no DATABASE_URL" $?

run_step own self-hosted ci-db
check "self-hosted with database: passes" $?
grep -q '^DATABASE_URL=mysql://ci:fake@ci-db:3306/ci_my_app_7_1?serverVersion=8.4' "$TMP/own.env"
check "self-hosted with database: one database per run" $?

run_step github github-hosted ""
check "GitHub-hosted: passes" $?
grep -q '^DATABASE_URL=mysql://root:root@127.0.0.1:3306/app?serverVersion=8.4' "$TMP/github.env"
check "GitHub-hosted: MySQL service" $?

if [[ $fails -gt 0 ]]; then echo; echo "❌ $fails case(s) failed"; exit 1; fi
