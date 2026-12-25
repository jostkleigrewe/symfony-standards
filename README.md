# symfony-standards

Shared quality and deploy standards for Symfony apps — one place for the tool configs, one command that runs
the same checks locally and in CI, a reusable GitHub workflow with a test gate before the deploy, and a deploy
script template.

```bash
composer require --dev jostkleigrewe/symfony-standards
vendor/bin/symfony-standards init     # copies missing templates, never overwrites
vendor/bin/symfony-standards fix      # php-cs-fixer + rector, once for existing code
vendor/bin/symfony-standards check    # what CI runs
```

## What you get

| Part | Where | Purpose |
|---|---|---|
| Tool configs | `config/` (used via one-line project files) | php-cs-fixer (PER-CS 3.0 + `declare_strict_types`, ordered imports, blank line before `return`, aligned PHPDoc), PHPStan (level 6, Symfony/Doctrine/PHPUnit/deprecation extensions), Rector (PHP and framework sets from your installed versions) |
| `check` | `bin/symfony-standards` | `APP_SECRET` in `.env` must be empty (warning), `composer validate`/`audit`, `importmap:install` (fetches `assets/vendor/` early, names a missing network/jsDelivr as the cause), php-cs-fixer, PHPStan, Rector dry-run, `lint:container`/`yaml`/`twig`, `doctrine:schema:validate --skip-sync`, `importmap:audit`, PHPUnit (all test suites, also with a `defaultTestSuite`). Steps the project does not use (no Doctrine, no importmap, no tests) are skipped. |
| Reusable workflow | `.github/workflows/symfony-ci.yml` | Runs `check`; after green checks a push to `develop`/`master` calls the beta/live deploy webhook. |
| Deploy script | `templates/deploy/post-deploy.sh` | prod guard (stops unless Symfony boots `APP_ENV=prod` without debug), composer install, assets, fresh cache, migrations, project hook, worker restart, self-test |

The package requires the tools (php-cs-fixer pinned exactly, the others with `^`), so one `require --dev` is enough.

## Project files after `init`

```
.php-cs-fixer.dist.php     one line → config/php-cs-fixer.php (extra rules as 2nd argument)
phpstan.neon               includes config/phpstan.neon; paths, level, baseline live here
rector.php                 one line → config/rector.php (chain ->withSkip()/->withRules())
.github/workflows/ci.yml   calls the reusable workflow at a pinned tag (@vX.Y.Z) — set php-version
.github/dependabot.yml     composer + github-actions, monthly, grouped, no majors, symfony/* patches only — raises the pinned workflow tag
deploy/post-deploy.sh      keep identical to the template
deploy/deploy.env          versioned deploy settings (PHP binary, PATH, required vars) — no secrets
```

Symfony Flex recipes may already have created `.php-cs-fixer.dist.php`; `init` warns when an existing file does
not use the standard. Replace it with the template.

## Warnings and strict mode

Some steps only warn: the run stays green and ends with `✅ all checks passed (1 warning)`.
`check --strict` or `SYMFONY_STANDARDS_STRICT=1` turns warnings into failures.

| Step | Warns when | Fix |
|---|---|---|
| `app-secret` (`app-secret-in-env`) | an `APP_SECRET` line in `.env` has a value (`.env` is committed). `.env.local*`, `.env.dev` and `.env.test` are not checked; the value is never printed. | Put the secret into `.env.local` on the server first, then leave `APP_SECRET=` empty in `.env`. |
| `composer-audit` | the advisory source gives no answer — Packagist or GitHub unreachable, HTTP status other than 200, timeout (`composer audit --ignore-unreachable` reports `The following repositories were unreachable:`), warned only after one retry (`SYMFONY_STANDARDS_AUDIT_RETRY_DELAY`, default 10 s). No result about the packages; findings and every other error still fail. Needs Composer 2.9.0 or later, older versions keep failing on an outage. | Run the check again later. |
| `importmap-audit` | the GitHub advisory API gives no answer: rate limit for unauthenticated requests (HTTP 403, no retry), or an outage — HTTP 5xx or a network error, warned only after one retry (`SYMFONY_STANDARDS_AUDIT_RETRY_DELAY`, default 10 s). No result about the packages; findings and every other error still fail. | Run the check again later. |

Existing projects: run `fix` once, then create a PHPStan baseline
(`vendor/bin/phpstan analyse --generate-baseline`, add it to `phpstan.neon`). New code must not add entries.

## Deploy with test gate

```
push develop/master → CI checks → green → POST deploy webhook → hosting pulls → deploy/post-deploy.sh
```

1. Repository secrets `DEPLOY_WEBHOOK_BETA` / `DEPLOY_WEBHOOK_LIVE` = the hosting's webhook URL
   (Plesk: Websites & Domains → Git → Repository settings). Without the secret for the pushed branch the deploy job
   only logs a notice — a `master` push without `DEPLOY_WEBHOOK_LIVE` never falls back to the beta webhook.
2. Remove the hosting's push webhook from the GitHub repository — otherwise it deploys before CI.
3. Hosting runs `bash deploy/post-deploy.sh` after the pull (Plesk: "Additional deployment actions").
4. Server-only values in `.env.local`: `APP_ENV`, secrets, optional `DEPLOY_HEALTH_URL` (must answer 2xx).

**Manual runs.** The `ci.yml` template has `on: workflow_dispatch`, so a run can be started by hand (Actions tab,
`gh workflow run ci.yml --ref develop`) or by API — e.g. when a GitHub Actions outage swallowed the push event and the
commit never got a check run. The senior merge run does this automatically when the merge commit on the beta branch has
no CI. A manual run only runs the checks; the deploy job requires `github.event_name == 'push'` and is skipped. To roll
out such a commit, push again (or call the hosting webhook yourself). Projects with an older `ci.yml` add the line
`workflow_dispatch:` under `on:`; GitHub only offers the trigger once the file with it is on the default branch.

Project-specific deploy steps (seeds, imports) go into `deploy/post-deploy.local.sh`; it runs after the migrations.

Before it changes anything, the script asks Symfony itself (`Dotenv::bootEnv()` from `vendor/`, the logic of
`symfony/runtime`) which `APP_ENV`/`APP_DEBUG` the app would boot with — `.env.local.php` from `composer dump-env`,
the `.env*` files in Symfony's order and real environment variables included. It stops with an error unless the
result is `APP_ENV=prod` and `APP_DEBUG=0`: a dev environment on a server exposes the profiler and
`/_profiler/phpinfo`. On the first deploy (`vendor/` missing) the check runs right after `composer install`.
Not visible to the script: variables that only the web server (PHP-FPM) sets, and custom `extra.runtime` options.

Optional settings in `deploy/deploy.env` (all off by default):

| Setting | Effect |
|---|---|
| `WORKER_STOP_CMD` / `WORKER_START_CMD` | Stop the workers (e.g. `sudo -n /usr/bin/supervisorctl stop 'app:*'`) before the migrations, start them again at the end — also when the deploy fails. Without it the script sends `messenger:stop-workers`. |
| `FPM_RELOAD_CMD` | Reload PHP-FPM after the deploy so the OPcache drops old code (e.g. `sudo -n /usr/bin/systemctl reload plesk-php85-fpm`). |
| `ALLOW_NON_PROD_ENV` | `1` deploys even when `APP_ENV` is not `prod` or `APP_DEBUG` is on (warning instead of stop). Only for an intended exception such as a demo server, never beta/live. |
| `DEPLOY_LOG` / `DEPLOY_LOG_KEEP_LINES` | The hosting action appends the output to `var/log/deploy.log`; the script keeps the last 5000 lines. |

The sudo commands need a sudoers rule for the hosting user that allows exactly these commands.

### Deployments on GitHub

With `deployments: write` in the project's `ci.yml` (the template sets it), the deploy job records a GitHub deployment
per environment (`beta`, `live`) with the commit and the webhook result. The repository page then shows what runs where;
the senior hub reads the same data. Without the permission the deploy still runs and the job logs a warning.

Branches: `master` = live, `develop` = beta (inputs `live-branch`/`beta-branch` to change).

## Workflow inputs

| Input | Default | |
|---|---|---|
| `runs-on` | `'"ubuntu-latest"'` | runner as JSON, e.g. `'["self-hosted","senior-ci"]'` |
| `timeout-minutes` | `20` | |
| `php-version` | — (required) | same as production |
| `php-extensions` | `intl, pdo_mysql, zip` | |
| `mysql-version` | `''` | e.g. `8.4` starts a MySQL service and sets `DATABASE_URL` |
| `beta-branch` / `live-branch` | `develop` / `master` | |

## Self-hosted runner

Private repositories pay for GitHub-hosted minutes. The template therefore targets a self-hosted runner with the labels
`self-hosted, senior-ci` and lets the repository variable `CI_RUNS_ON` switch back (`"ubuntu-latest"`, as JSON string).
The workflow adapts to the runner:

- `setup-php` gets `runner: self-hosted`, so it uses the PHP versions installed on the runner.
- No Docker is assumed: instead of the MySQL service, the runner provides `CI_DATABASE_HOST`, `CI_DATABASE_USER`,
  `CI_DATABASE_PASSWORD` (and optionally `CI_DATABASE_VERSION`); each run gets its own database
  `ci_<repo>_<run id>_<attempt>`. The runner is responsible for dropping leftovers.
  Without `CI_DATABASE_HOST` a workflow that sets `mysql-version` fails with a clear message.

Never use a self-hosted runner for a public repository: anyone could run code on it through a pull request.

## Versioning

Semver. Projects reference the workflow with a **pinned release tag** (`symfony-ci.yml@v1.6.0`), and Dependabot
(`package-ecosystem: github-actions` in `.github/dependabot.yml`, part of the templates: monthly, minor and patch
grouped, no target-branch so pull requests go to the default branch `develop`) raises it by pull request.
Major releases are ignored there on purpose — they can turn a green project red and need their own change.
That way a new package release reaches a project only through a pull request whose CI passed, never silently on the
next run. Configs follow the Composer version. Each release updates the tag in `templates/.github/workflows/ci.yml`.
A rule change that needs hand-written code changes in projects is a major version. A pure formatting rule that
`symfony-standards fix` applies automatically (such as house style B in 1.5.0) is a minor version: the Dependabot pull
request turns red until one `fix` commit is added to it — put that commit into `.git-blame-ignore-revs`. The
CHANGELOG marks such releases. See [CHANGELOG.md](CHANGELOG.md).

The moving major tag `v1` still exists for projects that reference `@v1`; it is deprecated and no longer documented
for new projects. Switch such projects to a pinned tag and add the Dependabot file (`init` creates it if missing).
