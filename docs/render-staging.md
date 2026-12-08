# Render staging

Render hosts the API as a web service. The application also defines an outbox
worker command; Render requires a separate Background Worker service to run it.
Confirm whether that service exists and uses the same reviewed source revision
and compatible environment before relying on account email delivery. Apply the
five SQL migrations to the target PostgreSQL database before the backend
handles real traffic.

## Build and processes

The repository pins Ruby to the 3.4 release line in `Gemfile` and declares
Puma explicitly. Configure the Render services with these commands:

```text
web: RACK_ENV=production bundle exec puma -b tcp://0.0.0.0:$PORT server/config.ru
worker: RACK_ENV=production bundle exec ruby server/bin/outbox_worker.rb
```

Set `RACK_ENV=production` for both services. The web service must use Render's
`$PORT` and bind to `0.0.0.0`. Configure and scale the Background Worker
separately in Render; a `Procfile` does not create a second Render service.

Use the Render dashboard to inspect service health, instance counts, logs and
the deployed commit. Do not assume a Git push deploys automatically; verify the
service's Auto-Deploy setting before publishing a revision.

## Config Vars

Required by the API and/or worker:

- `DATABASE_URL`: PostgreSQL connection URI from the Supabase Connect dialog.
  For a persistent Render service, use the shared pooler in session mode,
  normally on port `5432`; do not commit the URI.
- `RESEND_API_KEY`: Resend API key placeholder, for example
  `<RESEND_API_KEY>`.
- `RESEND_FROM_EMAIL`: verified sender address, for example
  `Dungeon Critters <noreply@example.invalid>`.
- `PUBLIC_API_URL`: HTTPS public API origin shown for the Render web service.
- `VERIFICATION_TOKEN_SECRETS`: token-key JSON configured for the server;
  provide a secret placeholder such as `<VERIFICATION_TOKEN_SECRETS_JSON>`.
- `VERIFICATION_TOKEN_KEY_VERSION`: active verification-token key version,
  for example `v1`.
- `SAVE_REFERENCE_CATALOG_JSON`: JSON catalog accepted by the save-upload
  validator. Keep it within Render's supported environment-variable limits.

Optional worker tuning variables:

- `OUTBOX_POLL_INTERVAL`
- `OUTBOX_BACKOFF_BASE`
- `OUTBOX_BACKOFF_MAX`
- `OUTBOX_MAX_ATTEMPTS`

The opaque cloud-save and leaderboard API is an additional opt-in feature.
Its `server/db/20261208_opaque_saves.sql` migration is not part of the five
account migrations below and must be reviewed and applied separately, only
once, after a backup of the target and explicit authorization. Do not apply it
as part of an ordinary account deployment. Keep
`DUNGEON_CRITTERS_OPAQUE_SAVES_ENABLED=false` (or unset) until the compatible
backend and client are ready. Enabling the routes requires
`DUNGEON_CRITTERS_OPAQUE_SAVES_ENABLED=true` and matching
`DUNGEON_CRITTERS_GAME_VERSION`, `DUNGEON_CRITTERS_PSDK_VERSION`, and
`DUNGEON_CRITTERS_COMPATIBILITY_ID` values. The client must use that same
compatibility ID.

`RACK_ENV=production` is mandatory for both Render services. It enables
production HTTPS and verification-secret checks; do not replace it with the
development default. Do not put secret values in Git, a Procfile, or chat.
For a local PowerShell run, set it only in the current process, for example:

```powershell
$env:DATABASE_URL = '<DATABASE_URL>'
$env:RESEND_API_KEY = '<RESEND_API_KEY>'
$env:VERIFICATION_TOKEN_SECRETS = '<VERIFICATION_TOKEN_SECRETS_JSON>'
```

Enter values in the Render dashboard's Environment settings; never paste
secret values into repository files, issues, logs or chat.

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
available in staging, start it through the Render Background Worker and verify
its logs contain `outbox worker started`.

Synthetic smoke validation recorded for this package: Puma and the worker
started against disposable PostgreSQL with synthetic configuration, and the
verification-page HTTP request returned `200`. This did not send real email
through Resend. The separate Node `pg` transaction check induced a SQL error
after the migrations and verified that `ROLLBACK` left zero tables; it did not
test a failure inside a migration.

The upload smoke test must use a synthetic account, token, and trainer payload
from the test fixtures or catalog. It must not use a real save or secret.

## Deployment status and authorization

On 8 December 2026 the user authorized preparing a direct production update
without a restore rehearsal. This does not mean a migration or deployment has
already happened. The active Render service revision and configuration still
need confirmation in its dashboard.

Read-only observations on 2 December 2026:

- A previous GitHub-recorded deployment for `dungeon-critters-service` is
  `7990120370`, SHA `533e91ac615835519c010db29780b358319a085f`, with recorded
  status `success` on 23 November. This historical deployment does not identify
  the currently active Render service revision.
- HTTPS GET of the verification page returned 200; GET of the recovery page
  returned 400. Recovery is therefore not currently usable through that page.
- No Render CLI was available locally. The GitHub workflow list contains
  PostgreSQL checks and Pages deployment, but no API deployment workflow.
  Deployments must be verified and initiated from the Render dashboard.

The user created a production database backup on 8 December 2026. Its
509,472-byte custom-format file passed `pg_restore --list` and was verified as
EFS-encrypted. A full restore was not rehearsed; the user explicitly accepted
proceeding without that test. No production migration or deployment has been
run. Before proceeding, verify the Render service and its database target,
then coordinate the web and worker update against the reviewed schema. The
previous worker does not understand recovery outbox purposes: do not roll it
back while recovery messages remain pending without a reviewed queue-preservation
plan.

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

## Render, Supabase and Resend: current staging configuration

The API is hosted on Render, uses Supabase as PostgreSQL, and sends mail
through Resend HTTPS. Verify the active Render service and database target in
their dashboards before changing either one.

Publishing a Git revision and deploying it are separate actions. Confirm the
Render service's Auto-Deploy setting before publishing or deploying a revision.

The application expects these Config Var names. Their presence and values in
the current Render services have not been independently verified:

| Variable | Consumer and purpose | Handling |
| --- | --- | --- |
| `DATABASE_URL` | API and worker; Supabase PostgreSQL connection | Secret; verify the project and intended environment privately |
| `RACK_ENV` | API and worker; must be `production` on Render | Non-secret; enables production validation |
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
the old schema, but table names alone do not prove that the connector and the
Render `DATABASE_URL` target the same project.

Before any remote write:

1. Privately match the project reference in the Render database connection
   username/host with the intended Supabase project.
2. Record the current Render commit/SHA and web/worker instance counts without
   changing service plans or creating paid resources.
3. Use a protected connection environment and an encrypted location outside
   the repository for [the export script](../scripts/operations/export-database.sh).
   Do not paste the connection string into chat or a command transcript.
4. The current backup passed `pg_restore --list`, but no full restore rehearsal
   was performed; this residual recovery risk was explicitly accepted by the
   user for this production update.
5. Confirm the Render web service and any Background Worker, then coordinate
   the reviewed migration batch with the matching backend release and rollback
   plan.

No hosted migration or deployment has been executed as of this update.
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
