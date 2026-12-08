# Heroku staging

This deployment runs the API and the outbox worker as separate Heroku
processes. It expects the five SQL migrations to be applied to the target
PostgreSQL database before either process handles real traffic.

## Build and processes

The repository pins Ruby to the 3.4 release line in `Gemfile` and declares
Puma explicitly. Heroku uses the root `Procfile`:

```text
web: RACK_ENV=production bundle exec puma -b tcp://0.0.0.0:$PORT server/config.ru
worker: RACK_ENV=production bundle exec ruby server/bin/outbox_worker.rb
```

Both processes must run with `RACK_ENV=production`; the Procfile sets it
explicitly so neither depends on the application's development default. The
`web` process must use Heroku's `$PORT` and bind to `0.0.0.0`. Scale the worker
separately:

```powershell
heroku ps:scale web=1 worker=1 --app <HEROKU_APP_NAME>
heroku ps --app <HEROKU_APP_NAME>
heroku logs --tail --app <HEROKU_APP_NAME>
```

## Config Vars

Required by the API and/or worker:

- `DATABASE_URL`: PostgreSQL connection URI from the Supabase Connect dialog.
  For a persistent Heroku process, use the shared pooler in session mode,
  normally on port `5432`; do not commit the URI.
- `RESEND_API_KEY`: Resend API key placeholder, for example
  `<RESEND_API_KEY>`.
- `RESEND_FROM_EMAIL`: verified sender address, for example
  `Dungeon Critters <noreply@example.invalid>`.
- `PUBLIC_API_URL`: HTTPS public API origin, for example
  `https://<HEROKU_APP_NAME>.herokuapp.com`.
- `VERIFICATION_TOKEN_SECRETS`: token-key JSON configured for the server;
  provide a secret placeholder such as `<VERIFICATION_TOKEN_SECRETS_JSON>`.
- `VERIFICATION_TOKEN_KEY_VERSION`: active verification-token key version,
  for example `v1`.
- `SAVE_REFERENCE_CATALOG_JSON`: JSON catalog accepted by the save-upload
  validator. Keep it below Heroku's combined Config Vars limit of 64 KiB.

Optional worker tuning variables:

- `OUTBOX_POLL_INTERVAL`
- `OUTBOX_BACKOFF_BASE`
- `OUTBOX_BACKOFF_MAX`
- `OUTBOX_MAX_ATTEMPTS`

The opaque cloud-save and leaderboard API is an additional opt-in feature.
Its `server/db/20261208_opaque_saves.sql` migration is not part of the five
account migrations below and must be applied only once, after a separate
staging backup and migration review. Do not apply it to a shared or production
schema as part of the ordinary account deployment. Keep
`DUNGEON_CRITTERS_OPAQUE_SAVES_ENABLED=false` (or unset) until the compatible
backend and client are ready. Enabling the routes requires
`DUNGEON_CRITTERS_OPAQUE_SAVES_ENABLED=true` and matching
`DUNGEON_CRITTERS_GAME_VERSION`, `DUNGEON_CRITTERS_PSDK_VERSION`, and
`DUNGEON_CRITTERS_COMPATIBILITY_ID` values. The client must use that same
compatibility ID.

`RACK_ENV=production` is mandatory for both Heroku processes. It enables
production HTTPS and verification-secret checks; do not replace it with the
development default. Do not put secret values in Git, a Procfile, or chat.
For a local PowerShell run, set it only in the current process, for example:

```powershell
$env:DATABASE_URL = '<DATABASE_URL>'
$env:RESEND_API_KEY = '<RESEND_API_KEY>'
$env:VERIFICATION_TOKEN_SECRETS = '<VERIFICATION_TOKEN_SECRETS_JSON>'
```

For Heroku, enter values with `heroku config:set` from a private terminal or
the Heroku dashboard; never paste them into repository files.

## Migration order and transaction safety

The five migration files were reviewed for PostgreSQL transaction
compatibility. They contain `CREATE TABLE`, `CREATE INDEX`, `ALTER TABLE`, and
one idempotent `DO` block; they do not contain top-level transaction control
statements, `CREATE INDEX CONCURRENTLY`, `VACUUM`, or another operation that
must run outside a transaction. The `BEGIN` inside the `DO` block is PL/pgSQL
block syntax, not a transaction boundary. The password-recovery migration
uses only transactional `ALTER TABLE` and `CREATE TABLE` statements.

Run this single command only after deployment/migration authorization, from
a trusted machine with the target
`DATABASE_URL`. `--single-transaction` wraps all five `-f` inputs in one
transaction, and `ON_ERROR_STOP=1` makes the first SQL error roll back the
whole batch instead of leaving later migrations unapplied:

```powershell
if ([string]::IsNullOrWhiteSpace($env:DATABASE_URL)) {
  throw 'Set the staging DATABASE_URL privately before continuing.'
}
& 'C:\Program Files\PostgreSQL\17\bin\psql.exe' $env:DATABASE_URL `
  --single-transaction --set=ON_ERROR_STOP=1 `
  -f server\db\001_sessions.sql `
  -f server\db\002_outbox_retry_state.sql `
  -f server\db\003_password_recovery.sql `
  -f server\db\20261119_34_cloud_save_versions.sql `
  -f server\db\20261120_25_public_profiles.sql
if ($LASTEXITCODE -ne 0) {
  throw 'Migration batch failed. Do not continue the deployment.'
}
```

The order is required because later migrations depend on earlier session,
outbox, recovery, save-version, and public-profile structures. A successful command
commits all five together; a failed command must be treated as a blocked
deployment and investigated before retrying. Do not rerun the files
individually as a workaround.

Transaction evidence, 2 December 2026: the five-file batch was executed with
native `psql` 17.12 against fresh disposable local PostgreSQL 17.12. Adding
`-c 'SELECT 1/0;'` after the five inputs produced the expected SQL error
(exit 1 for this `-c` invocation); a separate query found zero public tables.
The successful batch created all ten expected tables, and replaying the
complete batch succeeded. This verifies rollback after an induced SQL error,
not failure inside a particular migration or against hosted staging data.
The account integration suite also applied the five files with Ruby `pg`
and exercised the real Rack account/recovery API.

## Local checks before staging

Install dependencies and run the headless suite without real credentials:

```powershell
bundle install
bundle exec ruby test/run.rb
```

To check the API process locally with synthetic configuration, set
placeholders appropriate for the selected test path, start:

```powershell
$env:PORT = '9292'
$env:RACK_ENV = 'production'
bundle exec puma -b tcp://127.0.0.1:$env:PORT server/config.ru
```

Then use a separate terminal to request the existing verification page:

```powershell
Invoke-WebRequest http://127.0.0.1:9292/v1/accounts/verify-email
```

The application has no dedicated health endpoint. Do not start the real worker
against an unprepared database: it requires `DATABASE_URL`, the Resend and
verification settings, and the migrated outbox schema. Once those are
available in staging, start it through the Heroku `worker` process and verify
`heroku logs` contains `outbox worker started`.

Synthetic smoke validation recorded for this package: Puma and the worker
started against disposable PostgreSQL with synthetic configuration, and the
verification-page HTTP request returned `200`. This did not send real email
through Resend. The separate Node `pg` transaction check induced a SQL error
after the migrations and verified that `ROLLBACK` left zero tables; it did not
test a failure inside a migration.

The upload smoke test must use a synthetic account, token, and trainer payload
from the test fixtures or catalog. It must not use a real save or secret.

## Prepared staging update and authorization

On 3 December 2026 the user authorized committing/pushing reviewed Hito 1
changes and migrations/deployment exclusively to staging. This supersedes
the earlier review/preparation-only authorization. It does not authorize
using production, discarding unrelated changes, or bypassing backup and
target-identification gates.

Read-only observations on 2 December 2026:

- The latest GitHub-recorded deployment for `dungeon-critters-service` is
  `7990120370`, SHA `533e91ac615835519c010db29780b358319a085f`, with recorded
  status `success` on 23 November. The active Heroku release/configuration was
  not independently retrieved.
- HTTPS GET of the verification page returned 200; GET of the recovery page
  returned 400. Recovery is therefore not currently usable through that page.
- No Heroku CLI was found locally. The GitHub workflow list contains
  PostgreSQL checks and Pages deployment, but no API deployment workflow.
  The actual publication method still needs to be confirmed; a commit/push
  must not be assumed authorized.

Before applying an update, confirm that the database is exclusively staging,
obtain separate migration/deployment authorization, and prepare its backup
and rollback procedure. Pause both web and worker while applying the
five-file transaction and replacing both processes with the same reviewed
code. Resume only with matching code/schema and the required production-mode
configuration. The previous worker does not understand recovery outbox
purposes: do not roll it back while recovery messages remain pending without
a reviewed queue-preservation plan.

For the manual mail check, inspect Resend **Domains** and confirm the sender
domain is **Verified**; do not share Config Var values, API keys, mail bodies,
or account credentials. If the sender is `onboarding@resend.dev`, Resend
[restricts recipients](https://resend.com/docs/knowledge-base/403-error-resend-dev-domain)
to the email associated with the Resend account. Other recipients require a
verified own domain and a sender on that domain.

After the approved update, use a controlled test account for:

1. Registration, delivery and consumption of the verification link.
2. Restricted login, resend and verification check before profile access.
3. Alias creation, logout, relaunch and protected-session renewal.
4. Recovery email, link consumption, rejection of old sessions and login
   with the replacement password.
5. Title/pause navigation with the new verification options.

DPAPI under another Windows user remains unverified because no second test
user is available. The different-entropy check does not satisfy that case.
The Hito 1 completion gate remains open.

## Heroku, Supabase and Resend: current staging configuration

The original [operation plan](operacion-prueba-gratuita.md) describes Render.
The existing staging app is hosted on Heroku, uses Supabase only as PostgreSQL,
and sends mail through Resend HTTPS. This records the observed staging
configuration; it does not change the approved production architecture.

On 3 December 2026 the user reported GitHub publication from `main` with
automatic deployments disabled. The Heroku Deploy panel also exposed
`Enable Automatic Deploys`, consistent with that setting. Publishing code
and deploying it are therefore separate actions; keep automatic deployments
disabled throughout the migration.

The user reported these Config Var names, without sharing their values:

| Variable | Consumer and purpose | Handling |
| --- | --- | --- |
| `DATABASE_URL` | API and worker; Supabase PostgreSQL connection | Secret; verify the project and staging-only use privately |
| `RACK_ENV` | API and worker; must be `production` on Heroku | Non-secret; enables production validation |
| `PUBLIC_API_URL` | Worker; origin used in email links | HTTPS staging origin, not the database URL |
| `RESEND_API_KEY` | Worker; Resend HTTPS authorization | Secret; never copy to game scripts or logs |
| `RESEND_FROM_EMAIL` | Worker; authorized sender | Currently the Resend testing sender `onboarding@resend.dev` |
| `VERIFICATION_TOKEN_SECRETS` | API and worker; versioned HMAC keys | Secret; preserve existing keys during this release |
| `VERIFICATION_TOKEN_KEY_VERSION` | API and worker; active HMAC key | Must name a key present in the secret map |
| `SAVE_REFERENCE_CATALOG_JSON` | API; accepted trainer/save reference catalog | Do not replace with an empty/example catalog |
| `CLOUD_STATE_CATALOG_JSON` | No consumer in this reviewed backend | Existing configuration; preserve unchanged, do not assume it enables full-state restore |

Presence is user-reported, not proof that values, scope or permissions are
correct. No Config Vars were revealed or changed during this review.
The client uses separate local `DUNGEON_CRITTERS_API_URL` and
`DUNGEON_CRITTERS_CA_FILE` variables; it must never receive server secrets.

### Supabase verification and backup gate

A read-only query through the configured Supabase connector returned the
eight existing public tables: `users`, `sessions`, `email_verifications`,
`email_outbox`, `public_profiles`, `public_alias_reservations`, `cloud_slots`,
and `save_versions`. Recovery tables were absent. This is compatible with
the old schema, but table names alone do not prove that the connector and
Heroku `DATABASE_URL` target the same project.

Before any remote write:

1. Privately match the project reference in the Heroku connection username/host
   with the intended Supabase project. Confirm it is not shared with production.
2. Record the current Heroku release/SHA and web/worker quantities without
   changing dyno plans or creating paid resources.
3. Use a protected connection environment and an encrypted location outside
   the repository for [the export script](../scripts/operations/export-database.sh).
   Do not paste the connection string into chat or a command transcript.
4. Verify the dump with `pg_restore --list` and rehearse restoring it into an
   empty isolated local database. A file listing alone is not a restore test.
5. Only then pause both processes and execute the reviewed five-file batch.

No hosted migration or deployment has been executed by this preflight.
Local headless revalidation on 3 December: **219 tests, 1217 assertions,
0 failures, 0 errors, 24 skips**. PostgreSQL integration and TLS fixtures were
not configured for this repeat run; the earlier isolated-database evidence
is recorded in [the account client documentation](online-auth-client.md).

### Free mail testing without a domain

The user has no own domain and does not want to buy one. Resend's
`onboarding@resend.dev` sender can test delivery only to the address associated
with the Resend account. No domain registration, DNS changes, API-key creation
or sender change is required for that limited test. This does not satisfy
delivery to arbitrary testers or the verified-domain prerequisite of #23.

The existing Resend email detail showed `Sent`, `Delivered`, and `Clicked`
for an earlier verification message. A click event is not evidence that the
API consumed the token, and an old link must not be reused to validate this
release. After staging is updated, the user must open a fresh test link and
confirm login/verification in the game. Do not copy email bodies or link
tokens into documentation.
