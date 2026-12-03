# Password recovery API (#24)

## Contract

- `POST /v1/accounts/password-recovery` accepts `{"email":"..."}` and always
  returns `200 {"recovery_requested":true}` for syntactically valid addresses.
  Existing, missing, and unverified accounts have the same public response.
- `GET /v1/accounts/password-recovery` serves the link page. The token is read
  from the URL fragment and is not included in the HTTP request for the page.
- `POST /v1/accounts/password-recovery/complete` accepts `{"token":"...",
  "password":"..."}`. A valid token can be used once for 30 minutes. On success
  the password is replaced, prior sessions are revoked, and one new session is
  returned.

Passwords must be at least 12 characters. Recovery tokens are opaque HMAC
values; only their SHA-256 digests are stored. The outbox retains the nonce,
expiry, key version, purpose, and token digest so pending email can be retried
without storing the raw token. Request limits and progressive backoff are
stored in PostgreSQL under HMAC fingerprints of normalized email addresses and
IP addresses; those values are not stored in clear text.

## Limits

- 3 requests per account and 20 requests per IP address in a one-hour window.
- Exceeding either limit starts a 1-minute delay. Further requests during or
  after the delay double the delay up to 24 hours.
- The account and IP checks both run for each syntactically valid request,
  including requests for accounts that do not exist.
- The oldest configured verification-token key is also used to fingerprint
  rate-limit keys. Keep it configured during key rotation so existing limits
  remain effective.

The IP key uses Rack's `REMOTE_ADDR`; forwarded headers are intentionally not
trusted by the application. Before deployment behind a proxy, verify that the
hosting ingress supplies the actual client address in `REMOTE_ADDR`, or
configure a trusted proxy layer to do so. This has not been validated against
the hosted service.

## Database

Apply `server/db/003_password_recovery.sql` after `001_sessions.sql` and
`002_outbox_retry_state.sql`, and before the save/profile migrations. Startup
rejects a schema that lacks the recovery tables or outbox purpose column.

## Verification

Local tests use in-memory and disposable PostgreSQL stores, synthetic
addresses, and a fake mailer.
They cover response equivalence, per-account/IP thresholds, progressive
backoff, token expiry and single use, session revocation, and the HTTP link
flow. The 2 December 2026 run also executed migration `003_password_recovery.sql`
on local PostgreSQL 17.12 and verified limits after application restart,
recovery/session revocation through the real Rack API, and a DPAPI-backed
client lifecycle. The full suite passed with 219 tests and 1542 assertions;
three real PostgreSQL TLS cases were skipped because their certificate
environment was not configured. No hosted migrations or real email delivery
were performed.
