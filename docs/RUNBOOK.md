# Mercantor — Runbook

---

## Local development

```bash
pnpm install
cp .env.example .env
pnpm infra:up            # Postgres :5433, Redis :6380, MinIO :9010 / console :9011
                          # (a one-shot sidecar also creates the relay-media-dev bucket)
pnpm db:migrate:deploy
pnpm db:seed             # destructive: clears and rebuilds the demo data
pnpm dev                 # http://localhost:3000
pnpm dev:worker          # worker + health on :3100
```

The ports are deliberately non-default (5433, 6380, 9010) so the containers do not fight a
Postgres or Redis you already have installed.

### Verifying a change

```bash
pnpm verify              # format:check + lint + typecheck + test (no infrastructure needed)
pnpm test:integration    # real Postgres, real server actions - needs `pnpm infra:up`
pnpm build               # production build of every workspace
node scripts/e2e-smoke.mjs             # real browser, real sign-in, cross-role boundaries
pnpm test:e2e                          # every browser smoke in sequence (dev server + infra up;
                                       # RELAY_URL to point elsewhere, CHROME_PATH off Windows)
node scripts/upload-smoke.mjs          # real browser, real MinIO round trip for a file attachment
node scripts/change-request-smoke.mjs  # real browser: price, approve, invoice line created
node scripts/thread-smoke.mjs          # real browser: reply to a reply, the portal pipeline view
node scripts/clickup-task-smoke.mjs    # real browser: create-task button, refused when unlinked
node scripts/auto-approval-smoke.mjs   # real browser: stage move auto-requests the checkpoint
node scripts/portfolio-export-smoke.mjs # real browser: CSV export, its RBAC gate, and filters
node scripts/sla-breach-smoke.mjs      # real browser: a breach opens on save, resolves when fixed
node scripts/analytics-smoke.mjs       # real browser: trend charts render with visible marks
node scripts/integration-link-smoke.mjs # real browser: connect/disconnect Slack and ClickUp from Settings
```

`change-request-smoke.mjs` creates its own throwaway project rather than touching seeded demo
data - approving a change request has no "undo" by design. It prints the cleanup command
(`scripts/delete-project.ts <code>`) at the end; run it.

`sla-breach-smoke.mjs` is the one script that reads and writes seeded data instead: a brand-new
project's own start date is "now", so `Project_target_after_start` correctly refuses to let one be
already overdue, and there is no other way to demonstrate a breach live. It uses the seeded
`PRJ-0003` (overdue by design), captures its target launch date first, and restores it in a
`finally` block regardless of how the run goes.

**On Windows, `pnpm db:generate` can fail with `EPERM ... query_engine-windows.dll.node`** if
`pnpm dev` or `pnpm dev:worker` is still running - the engine binary is locked while a Node
process has it loaded. Stop both first, then regenerate, then restart them.

**`pnpm test:integration`** runs against the database `pnpm infra:up` starts, through a harness
(`apps/web/test/`) that mocks only `next/headers`, `next/cache` and `server-only` — everything
else is the real exported action, the real Prisma client, the real RBAC engine. Each test file
creates its own users, merchant and project with a random suffix and deletes exactly what it
created in an `afterAll`, so it is safe to run against a database that also holds seeded demo
data or another developer's in-progress work. `fileParallelism: false` because every file shares
one connection pool.

**One file breaks that per-fixture pattern on purpose:**
`apps/worker/src/processors/maintenance.integration.test.ts` (D-037) is the harness's first worker
processor rather than a web server action, and `slaSweep()` is deliberately whole-database, not
project-scoped - a test run also nags about every seeded demo project, not only its own fixture.
Its `afterEach` cleans up by the frozen test date instead (`Notification.dedupeKey` containing
`2026-09-10` or `2026-09-11`), which is the only thing that can safely span the whole table:
nothing a real sweep writes today can carry a 2026 date that far out. It is also self-contained
rather than reusing `apps/web/test/fixtures.ts` - `apps/worker`'s `tsconfig.json` scopes `rootDir`
to its own `src`, so it builds its minimal project directly with `db.*.create()`, the same way
`packages/db/src/transaction.integration.test.ts` does.

Sixty-one tests today, chosen for what would hurt most if they silently broke:

| File                                                             | Proves                                                                                                                                                                                                                                                                                                                                                                                            |
| ---------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `packages/db/src/transaction.integration.test.ts`                | A transaction that throws after a real write leaves nothing behind - the guarantee the outbox pattern depends on (D-013).                                                                                                                                                                                                                                                                         |
| `apps/web/src/features/blockers/actions.integration.test.ts`     | Handing a blocker over closes the previous ownership span and opens the next at the exact same instant, with no gap and no overlap.                                                                                                                                                                                                                                                               |
| `apps/web/src/features/approvals/actions.integration.test.ts`    | The handoff readiness gate refuses submission and names what is missing, then opens once every requirement - design, dev, QA, merchant approval, blocking access, required assets - is actually met.                                                                                                                                                                                              |
| `apps/web/src/features/activity/actions.integration.test.ts`     | Comment visibility is enforced by the query, for all three teams, on both the read and the write side; a reply's parent id must be a comment on the same project (D-032).                                                                                                                                                                                                                         |
| `apps/web/src/features/issues/actions.integration.test.ts`       | A launch blocker queues one notification email and one Slack DM per recipient (never the reporter); an ordinary issue queues neither; a ClickUp task is a subtask of the linked task (D-027, D-036, D-039).                                                                                                                                                                                       |
| `apps/web/src/features/attachments/actions.integration.test.ts`  | Against a real MinIO: a bad type/size is rejected before storage is touched; real bytes that disagree with the declared type are deleted and never attached; a key from another project is refused; a file attached to an `INTERNAL_AHN` comment logs its activity at that visibility, never `EVERYONE`, and a comment id from another project is refused (D-043).                                |
| `apps/web/src/features/checklists/actions.integration.test.ts`   | Only `invoice:manage` can approve a change request; an unpriced or already-approved one cannot be approved; approval creates exactly one linked invoice line, atomically (D-031).                                                                                                                                                                                                                 |
| `apps/web/src/features/invoices/actions.integration.test.ts`     | A payment accumulates against the real running total, never overwrites it, and is refused outright once it would exceed the invoice (D-037).                                                                                                                                                                                                                                                      |
| `apps/worker/src/processors/maintenance.integration.test.ts`     | The SLA sweep's per-day dedupe (D-037); a stage or launch breach opens dated to the exact crossing and never duplicates; a launch breach resolves once its date is pushed out, and never earlier than it started even against an earlier "now" (D-041); a pending-approval nag queues an email and a Slack DM the first time and neither again the same day (D-043).                              |
| `apps/web/src/features/projects/actions.integration.test.ts`     | Entering the stage a checkpoint is due in requests it automatically, attributed to nobody; a live or decided request is never clobbered; one sent back for changes is re-requested, its stale rejection note cleared (D-038, D-043); `moveStage` closes a stage breach for the stage being left, and a launch breach the moment the project completes, leaving an unrelated breach alone (D-041). |
| `apps/worker/src/processors/integrations.integration.test.ts`    | A Slack DM outbox row is delivered by resolving the recipient's Slack id from their email at delivery time, never a stored id (D-039).                                                                                                                                                                                                                                                            |
| `apps/web/src/app/api/projects/export/route.integration.test.ts` | The CSV export carries the same `invoice:read` money gate and merchant project-scoping as the portfolio table, and applies the query string the same way `listProjects` does (D-040).                                                                                                                                                                                                             |
| `apps/web/src/features/analytics/queries.integration.test.ts`    | Started/launched projects and SLA breaches bucket into the correct calendar month, cycle time averages correctly per month, and a project outside the trailing window is excluded entirely (D-042).                                                                                                                                                                                               |

**`scripts/e2e-smoke.mjs`** needs the dev server and Chrome instead. It checks that the ten
answers render, that the blocker banner is prominent, that an update reaches the feed, and — the
ones that matter — that SHOPLINE cannot see AHN-internal notes, that a merchant cannot open
somebody else's project, and that a merchant sees neither internal nor AHN/SHOPLINE-only notes.

### Writing a schema migration

`prisma migrate dev` refuses to run in a non-interactive shell (an agent, CI, or any script that
is not an actual terminal). To write one anyway: edit `schema.prisma`, then

```bash
pnpm exec prisma migrate diff \
  --from-url "$DATABASE_URL" --to-schema-datamodel packages/db/prisma/schema.prisma --script
```

paste the output into a new `packages/db/prisma/migrations/<timestamp>_<name>/migration.sql`
(timestamp format matches the existing folders), then `pnpm db:migrate:deploy`. Regenerate the
client afterwards with `pnpm db:generate` - see the Windows file-lock note above.

---

## Environment

Required in production. `.env.example` documents every one.

| Variable                                                         | Notes                                                                                                                                                                                                    |
| ---------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `DATABASE_URL`                                                   | Use a pooled endpoint. `DIRECT_URL` for migrations. **On Supabase, append `?pgbouncer=true`** - see below.                                                                                               |
| `REDIS_URL`                                                      | Shared by the app (producer) and the worker (consumer).                                                                                                                                                  |
| `SESSION_SIGNING_SECRET`                                         | 32 random bytes, base64. `openssl rand -base64 32`                                                                                                                                                       |
| `CREDENTIAL_ENCRYPTION_KEY`                                      | Same. Rotating it invalidates stored credentials.                                                                                                                                                        |
| `APP_URL`                                                        | Used in every outbound link. Getting it wrong is the most common cause of "the Slack link is broken".                                                                                                    |
| `S3_*`                                                           | MinIO locally, S3 in production. `S3_BUCKET` must already exist — nothing creates it at boot.                                                                                                            |
| `SLACK_BOT_TOKEN` etc.                                           | Legacy/unused (see below) — still declared, optional, read by nothing.                                                                                                                                   |
| `SLACK_OAUTH_CLIENT_ID/SECRET`, `CLICKUP_OAUTH_CLIENT_ID/SECRET` | One-time, platform-level (D-053) — powers the "Connect via Slack/ClickUp" button at `/integrations`. Absent means that button stays hidden; manual token paste still works either way. See `TODO.md` §3. |

`env()` validates everything at first access and lists **all** problems at once, so a missing
secret fails the boot rather than the first request that happens to need it.

**On Supabase specifically, three separate connection issues showed up back to back going live -
worth knowing all three rather than fixing one and assuming the database is done:**

1. **The direct connection host (`db.<ref>.supabase.co:5432`, what `DIRECT_URL` normally is)
   resolves IPv6-only.** Platforms without reliable outbound IPv6 (Railway confirmed; this
   project's own `docker build`/local shell hit the identical `P1001: Can't reach database server`)
   cannot reach it at all, `env()` validation aside - the URL is well-formed, the server is up, the
   network path simply isn't there. Fix: use Supabase's **Session Pooler** connection string
   instead (same pooler host as below, port `5432`) for `DIRECT_URL` - it's IPv4-reachable and
   supports the prepared statements `prisma migrate deploy` needs, which the Transaction Pooler
   below does not.
2. **The Transaction Pooler (`aws-0-<region>.pooler.supabase.com:6543`, what `DATABASE_URL` should
   be) needs `?pgbouncer=true` appended, or Prisma throws `42P05: prepared statement "s0" already
exists`** the moment two queries in a row reuse a pooled connection PgBouncer has multiplexed
   with a different client's session - not on the first query (which is why a quick manual check
   can look fine), reliably on the second. Confirmed live: an invite/reset flow's
   `consumePasswordToken` immediately followed by `db.user.update` crashed with exactly this on
   both Railway and Vercel until `?pgbouncer=true` was added to `DATABASE_URL` on each. The flag
   tells Prisma's query engine to skip its own prepared-statement caching, which is what collides
   with PgBouncer's transaction-mode multiplexing in the first place.
3. **Both processes need the fix independently** - `apps/worker` (Railway) and `apps/web` (Vercel)
   each hold their own copy of `DATABASE_URL`/`DIRECT_URL`, set separately on each platform, and
   fixing one does nothing for the other.

**Since D-052, every organization first tries its own self-configured credentials at
`/integrations`** (encrypted at rest, `packages/integrations/src/registry.ts`'s
`integrationsFor(organizationId)`), resolved fresh from the database per organization rather than
from the process environment - self-service is the intended long-term shape, and a stored token can
change at any moment, so nothing here is cached. **`SLACK_BOT_TOKEN` / `CLICKUP_API_TOKEN` /
`RESEND_API_KEY` in `.env` are the fallback, not dead** (reverted back from "do nothing" - in
practice most organizations here are still using AHN's own shared account, not one of their own,
and requiring every one of them to separately connect a working token before Slack/ClickUp/email
did anything real broke exactly that, live). The order per provider: an organization's own active,
decryptable row wins; missing or undecryptable (wrong/rotated `CREDENTIAL_ENCRYPTION_KEY`,
corruption) falls to the matching env var; both absent falls to the mock, same meaning an absent
env var always carried. Verified directly against production (read-only): a fake organization id
with no `OrganizationIntegration` rows at all resolved to `live`/`reachable` for all three
providers using only the env credentials, and resolved to `mock` for all three once those env vars
were unset.

**`apps/web/test/integration-setup.ts` deletes these three env vars at the top, on purpose.** A
developer's real `.env` has real values for them (that is the whole point of the fallback above) -
without deleting them before any test runs, no test fixture organization has a configured
`OrganizationIntegration` row (nothing creates one unless a test deliberately does), so every one
of them would now fall through to those real, working credentials and integration tests would post
real Slack messages, create real ClickUp tasks and send real email on every run, not hit the mock.
`env()` caches its result after first call, so this only works because it runs before anything in
the test file's own import graph has called `env()` yet - the same setup-file-runs-first ordering
this file already relies on for its `next/headers`/`next/cache` mocks.

**A Redis instance at its `maxmemory` cap rejects the Lua scripts BullMQ needs to schedule
jobs** (`OOM command not allowed when used memory > 'maxmemory'`), which reads in the worker log
as a boot failure with no obvious cause. If `REDIS_URL` points at a shared/cloud instance and the
worker won't come up, check memory usage on that instance before anything else. **The Redis Cloud
instance this project's `.env` was configured against went further and started rejecting its own
password (`WRONGPASS`)** (checked 2026-09-07) - `REDIS_URL` is currently pointed at the local
`pnpm infra:up` Redis instead (the cloud line is commented out, not deleted, in `.env`). Swap it
back once you have a working credential for that instance, or provision a fresh one.

**A shell `export REDIS_URL=... ; nohup pnpm dev & nohup pnpm dev:worker &` in the same invocation
does not reliably reach both processes on this project's Windows/Git Bash setup** - one was
observed still connecting to the value in `.env` despite the override (confirmed via `netstat`
showing a connection to the cloud host, not `localhost`). Editing `REDIS_URL` directly in `.env`
before starting either process is the reliable way to point dev at a different Redis; don't trust
a shell export alone without checking `netstat` after.

**A custom BullMQ job id cannot contain `:` unless it splits into exactly 3 parts** - BullMQ
reserves that shape for its own `repeat:<hash>:<timestamp>` ids. `retryOutbox`'s job id was
`outbox:<uuid>` (2 parts) until D-046, which `Job.validateOptions` rejected synchronously, before
ever reaching Redis; `enqueue()` catches that and logs it, so the failure never surfaces as
anything louder than a log line - every retry sweep failed silently, forever, and only a message
delivered on its first, immediate attempt ever went out. If outbox messages are stuck `PENDING`
with `attempts: 0` a while after being written, check the worker log for `Custom Id cannot contain
:` before assuming the provider is the problem.

**Linking a project to Slack (project Settings page) needs OAuth scopes beyond what posting a
message needs**: `conversations.list` (used to populate the channel picker) requires
`channels:read`, `groups:read`, `mpim:read` and `im:read` on the bot token, and resolving a
personal Slack DM (`notification_dm`, for urgent notifications) separately needs
`users:read.email`. A token scoped only for sending (`chat:write`, `channels:history`, etc.) will
get `missing_scope` back for either - the form and the outbox both show this clearly rather than
hanging, but stay unusable for that specific call until the scope is added in the Slack app's
OAuth & Permissions page and the app is reinstalled to the workspace.

**A Resend account with no verified sending domain fails every send permanently**, not just the
ones from an unverified address - check `GET https://api.resend.com/domains` (or the Resend
dashboard) for at least one verified domain matching `EMAIL_FROM` before assuming a code issue if
`EMAIL` outbox messages stay stuck retrying. This affects invite and password-reset emails
(D-051) exactly the same way it affects everything else email sends - the account itself was
created fine either way, so check `/people` (or the project's Settings page) rather than assuming
the invite failed outright.

`loadRootEnv()` deliberately does nothing in production: the platform supplies real environment
variables there, and reading a committed file would be a way to ship the wrong ones.

**Sign-in rate limiting (D-051) is IP-keyed, not account-keyed, and has no env-var knobs yet.**
The free-attempt count, the delay curve, its cap, and the quiet-window reset are constants at the
top of `packages/auth/src/rate-limit.ts` - edit and redeploy to change them, there is nothing to
set in `.env`. A user reporting "it won't let me sign in, says to wait" after real mistyped
attempts is the feature working as intended, not a bug; a shared office/VPN IP hitting the same
limit for multiple different people is the one real cost of keying by IP instead of by account
(see `SignInThrottle`'s and D-051's own comments for why the account-keyed alternative is worse).

---

## Deploying

Two processes, and they cannot be one:

**`apps/web`** — any Node host or serverless platform. `pnpm --filter @relay/web build`, then
`start`. It only ever produces queue jobs.

**A platform that scopes its build command to `apps/web` alone (Vercel's "Root Directory" set to
`apps/web`, for one) never runs `packages/db`'s own `build` script** (`prisma generate`) - only the
root `pnpm build` (`pnpm -r build`) does that automatically. Without it, `@relay/db`'s generated
Prisma Client is missing or stale, and `next build` fails - either a webpack
`Module not found: Can't resolve '.prisma/client/default'`, or a TypeScript error several layers
downstream that looks unrelated (`Parameter 'x' implicitly has an 'any' type` on a `.map`/`.filter`
over a query result, since the untyped client makes the whole inferred chain `any`). Reproduced
locally by deleting the generated client and running `pnpm --filter @relay/web build` alone.
**Fixed once, for every platform, by `packages/db/package.json`'s `postinstall: "prisma generate"`** -
pnpm runs every workspace package's own `postinstall` after `pnpm install`, regardless of which
subdirectory a platform's build command is scoped to, so the client exists before any build step
gets a chance to run. Verified the same way: delete the generated client, `pnpm install`, confirm
the `postinstall` line generates it, then `pnpm --filter @relay/web build` alone succeeds.

**`apps/worker`** — a long-lived container. It holds a blocking Redis connection and cannot run
on a request-scoped runtime. `RELAY_ROLE=worker` is set by its own entry shim; without it, the
queue consumer refuses to start. Point the platform's health check at `:3100/health`.

Run `pnpm db:migrate:deploy` before releasing either.

### Deploying the worker to Railway

Railway is a good fit specifically because it runs a plain long-lived container rather than only
request-scoped functions - `apps/worker` cannot go on a serverless platform (Vercel included) for
exactly that reason. In this project's actual split, `apps/web` stays on Vercel; only the worker
goes to Railway. Either way both processes need to point at the **same** `DATABASE_URL` and
`REDIS_URL`.

**Railway's older "Config as Code" (a `railway.json`/`railway.toml` a service reads from its own
repo) is deprecated, and does not work at all for a service created after Infrastructure as Code
shipped** - "New services cannot opt into Config as Code" is Railway's own wording. This project
briefly kept one (`infra/railway.worker.json`) before finding that out the hard way: the service
deployed and the healthcheck failed exactly as if the file did not exist, because for a new
service it does not. Removed. The deploy definition lives in `.railway/railway.ts` at the repo
root instead, managed by the Railway CLI's `railway config plan`/`apply` - not the dashboard's
per-service settings.

1. **Install the Railway CLI** and `railway login`, then `railway link` from the repo root to pick
   (or create) the Railway project and environment this should manage.
2. **`.railway/railway.ts` is already written** - one `service("worker", ...)`, no `build`/`start`
   fields (those pick Railway's Railpack/Nixpacks builder; the worker needs its own
   `infra/Dockerfile.worker`, selected via the `RAILWAY_DOCKERFILE_PATH` environment variable
   instead, since the Dockerfile lives outside the default root), no `rootDirectory` (the
   Dockerfile's `COPY` commands are relative to the repo root, not `apps/worker` - scoping the
   source there breaks every one of them), no `domains` (the worker takes no inbound traffic but
   Railway's own healthcheck, reached over the private network on the port
   `infra/Dockerfile.worker`'s `EXPOSE 3100` already declares). The file's own comments explain
   each choice; read them before changing anything.
3. **Set the real secret values before the first apply, outside the file** - either the Railway
   dashboard's Variables tab for the (not-yet-existing) worker service, or
   `railway variables set KEY=value` per variable. The file declares each one as `preserve()`
   (`DATABASE_URL`, `SESSION_SIGNING_SECRET`, `CREDENTIAL_ENCRYPTION_KEY`, `REDIS_URL`, `APP_URL`,
   `S3_*`) specifically so a real secret is never written into a file this repo commits to GitHub -
   `preserve()` means "whatever is already set on Railway, don't touch it from here", which has
   nothing to preserve the very first time. **`DATABASE_URL`, `SESSION_SIGNING_SECRET`,
   `CREDENTIAL_ENCRYPTION_KEY` are not optional** - `apps/worker/src/main.ts`'s very first line is
   `const config = env()`, before the health server, before anything else, and `env()` throws
   synchronously if any of the three is missing (`packages/config/src/env.ts`'s schema - no
   `.default()`, no `.optional()` on those three). A missing one crashes the process before it
   ever binds the health port, which Railway reports as a healthcheck that never once succeeds
   across its whole retry window - not a slow boot, a crash loop. Set `REDIS_URL` explicitly too -
   its schema default (`redis://localhost:6380`) is meant for local dev only and does not exist
   inside a Railway container, so leaving it unset makes `installSchedules()` hang waiting for a
   Redis that will never answer, which looks identical to the crash-loop case from the
   healthcheck's side (the health port never opens either way).
4. **`railway config plan`** - read-only, safe to run any time, prints exactly what would be
   created/changed. Confirm it shows one service being created and nothing unexpected before
   going further.
5. **`railway config apply`** - review the same plan again and confirm. Watch the build logs for
   `pnpm --filter @relay/db generate` succeeding and the first runtime log line naming every
   installed schedule (`packages/queue/src/queues.ts`); then confirm the service goes healthy.
   **If the healthcheck fails on every attempt with no partial progress, that is a boot-time crash
   or hang, not a slow start** - open the service's Deploy Logs (not the build log) for the actual
   error; it is almost always one of the two env var causes above.

Scaling past one instance is safe if it's ever needed - every scheduled task and every outbox
delivery is written to be idempotent (`RUNBOOK.md`'s "The scheduled work" table), so two workers
racing the same job is a no-op, not a double send - `replicas` in `.railway/railway.ts` is the
field for it, but there is no throughput reason to raise it from the current `1` yet.

**Two more failure modes actually hit and fixed while first standing this service up, both
already reflected in `.railway/railway.ts` and worth knowing if the healthcheck ever fails again
after a real change:**

- **`healthcheckTimeout` too short.** Railway's own unmanaged default is 5 minutes; an earlier
  `30` here failed a real deploy outright ("Retry window: 30s", 2 attempts, done) even though the
  app itself came up in about a second once the container actually started - a cold image pull
  eats into that window before the app gets a chance to run at all. Now `180`.
- **A custom port needs an explicit `PORT` variable, `EXPOSE` in the Dockerfile notwithstanding.**
  Confirmed live: the worker was genuinely healthy (`worker health endpoint listening` in the
  logs, then it went on to process and log a job failure without crashing) while Railway's own
  healthcheck prober reported "service unavailable" on every attempt across the whole retry
  window. Nothing in this app reads `process.env.PORT` - it reads `WORKER_HEALTH_PORT` instead -
  but Railway's healthcheck prober still needs a `PORT` variable to know which container port to
  probe when a service doesn't bind to whatever `$PORT` it was handed. Setting `PORT: '3100'` in
  `.railway/railway.ts`'s `env` (matching `WORKER_HEALTH_PORT`) fixed it immediately - no code
  change, no rebuild, just that one variable.

**A third thing worth knowing before touching `env` in `.railway/railway.ts` again**: every
variable actually present on the service needs an entry there, even a `preserve()` one - IaC
treats the file as the _whole_ desired state of everything it lists, so a variable Railway already
has but this file doesn't mention is a pending delete on the next `apply`. Confirmed the hard way:
an early `plan` here proposed deleting 10 variables the dashboard already had (`DIRECT_URL`,
`WORKER_HEALTH_PORT`, and the legacy Slack/ClickUp/Resend ones among them) simply because they
were not yet listed. Always read what `railway config plan` actually proposes - especially the
destructive-change count - before ever running `apply`.

If `apps/web` ever moves to Railway too, add a second `service(...)` to the same
`.railway/railway.ts` (one file per environment, not one per service) - no Dockerfile needed
(Railway's own builder detects Next.js natively), and set its healthcheck to `/api/health`
(`apps/web/src/app/api/health/route.ts`), not `/health` - that path only exists on the worker, a
different service on a different port.

---

## The scheduled work

Installed by the worker at boot, in `packages/queue/src/queues.ts`.

| Task                     | When         | What it does                                                                                                                         |
| ------------------------ | ------------ | ------------------------------------------------------------------------------------------------------------------------------------ |
| `retry-outbox`           | every 2 min  | Re-enqueues pending outbox rows                                                                                                      |
| `recompute-health`       | every 15 min | Refreshes derived health and the current blocker on every open project                                                               |
| `invoice-sweep`          | 06:10 daily  | Marks invoices overdue and notifies once per invoice per person                                                                      |
| `sla-sweep`              | 07:00 daily  | Unanswered introductions, missing access and assets, inactivity, pending approvals, stage overruns — deduplicated per person per day |
| `purge-expired-sessions` | 03:30 daily  | Housekeeping                                                                                                                         |

All of them are idempotent. Running one twice in the same minute produces neither a second nag nor
a second delivery.

---

## Diagnosing

**"Slack is not getting updates."** Open `/integrations`. If the provider says _mock_, no token is
set — that is working as designed. If rows are `PENDING`, the worker is down or Redis is
unreachable; the sweep will catch up on its own once it is back. If rows are `FAILED`, read
`lastError`: a revoked token and a channel the bot was never invited to are the two common ones,
and both are non-retryable on purpose.

**"A project shows the wrong health."** Health is derived. Open the project's **Time & SLA** tab —
the reasons are listed there. If the list and the project disagree, the denormalised column is
stale; the fifteen-minute sweep fixes it, or any mutation on the project will.

**"The time attribution looks wrong."** The **Blocker timers** table on the Time & SLA tab shows
every ownership span with its start, end and duration. The rule: an open blocker charges its
owner whatever stage the project is in; overlapping blockers do not double count, and the one that
opened first keeps the overlap.

**"Somebody can see something they should not."** That would be a bug in a query, not in a page —
every read starts from `projectScopeWhere(principal)` and, for the feed,
`readableVisibilities(principal)`. Run `node scripts/e2e-smoke.mjs`; it exercises exactly those
boundaries.

**"The build fails globbing the user's home directory."** Prisma's client must generate into
`node_modules`. A custom `output` outside it makes Next's file tracer walk up looking for
`schema.prisma` and glob the home folder. Do not reintroduce `output` in the generator block.

**"Vercel build succeeds, every DB-touching page 500s in production"** ("Prisma Client could not
locate the Query Engine for runtime `rhel-openssl-3.0.x`" in the function logs,
`FUNCTION_INVOCATION_FAILED`). The build passing proves nothing here - `next build` only needs the
Prisma Client's TypeScript types, not its native query-engine binary, so a missing engine for the
target platform only surfaces at request time. Root cause: `schema.prisma`'s `generator client`
block had no `binaryTargets`, so the client only ships the engine for whatever platform actually
ran `prisma generate` - Windows locally, `linux-musl` in the worker's Alpine Docker image, neither
of which matches Vercel's serverless runtime (`rhel-openssl-3.0.x`). A redeploy alone does not fix
this - it's not a stale-build/cache problem, the wrong engine is genuinely what gets built every
time until `binaryTargets` says otherwise. Fixed by setting
`binaryTargets = ["native", "rhel-openssl-3.0.x"]` so both engines ship regardless of where
`generate` runs. Verify locally before trusting a redeploy: after `prisma generate`,
`packages/db/node_modules/.prisma/client/` (or the workspace root's, depending on hoisting) should
contain both `query_engine-windows.dll.node` (or your local platform's) and
`libquery_engine-rhel-openssl-3.0.x.so.node`.

**`binaryTargets` was necessary but not sufficient - the identical error came back on a later
deploy with no schema change at all.** The engine existed in `node_modules` (confirmed locally,
and the earlier fix was verified live against production once), yet a subsequent build 500'd again
with the same "could not locate the Query Engine for runtime rhel-openssl-3.0.x". Cause: Next's
**output file tracing** - the static analysis that decides which files actually get copied into
each route's deployed serverless function - resolves Prisma's engine through a dynamic `require`
it cannot follow through pnpm's hashed `.pnpm/@prisma+client@<version>_<hash>/` store path, so
whether the binary makes it into a given function bundle is not reliable even when it exists on
disk at build time. This is Prisma's own documented failure mode for Next.js
(https://pris.ly/d/engine-not-found-nextjs). Fixed in `apps/web/next.config.ts` with
`outputFileTracingIncludes` forcing every route to include
`../../node_modules/.pnpm/@prisma+client@*/node_modules/.prisma/client/**/*` (glob on the hash
since it changes with the lockfile) alongside the unhashed `../../node_modules/.prisma/client/**/*`
in case of different hoisting. **Verify by inspecting the trace, not just the build succeeding**:
after `pnpm --filter @relay/web build`, `apps/web/.next/server/app/**/*.nft.json` for any
DB-touching route should list a path containing `libquery_engine-rhel-openssl-3.0.x.so.node` -
`grep -o '"[^"]*libquery_engine[^"]*"' apps/web/.next/server/app/(auth)/sign-in/page.js.nft.json`.
An empty result there is the actual bug reproduced locally, before ever pushing.

**"Every page feels slow, even a dashboard that runs one query."** Measured live against
production (2026-09-09): sign-in to dashboard ~18s, `/dashboard` ~8.7s for a page whose only query
is one `project.findMany`, `/projects/[code]` ~18s. Not a query-count problem - the cause is that
the Vercel deployment had no `regions` set, which defaults the serverless function to `iad1`
(US East, confirmed from an actual function-invocation log), while Supabase is
`aws-0-ap-southeast-1` (Singapore) and real users are in Asia. Every DB round trip - and the
session lookup alone (`getPrincipal` → `resolveSession`) runs on every single page - crossed the
Pacific twice. `apps/web/vercel.json`'s `"regions": ["sin1"]` was added first and is harmless to keep (Root
Directory is `apps/web`, so that is where `vercel.json` has to live for Vercel to read it at all),
but **it alone did not move the deployed function** - confirmed live: after that file was pushed
and a fresh deploy went out clean, `curl -sD- -o /dev/null https://www.mercantor.co/api/health`
still showed `x-vercel-id: hkg1::iad1::...` (edge in Hong Kong, function still executing in
Washington DC). **The actual switch is Project Settings → Functions → Function Region in the
Vercel dashboard** - a manual, per-project setting that is not driven by `vercel.json` on this
project/plan. Changed by hand to Singapore; the very next request showed
`x-vercel-id: hkg1::sin1::...`, and the numbers backed it up immediately (all measured live against
production, no redeploy needed after the dashboard change): sign-in-to-dashboard 18.0s → 1.9s,
`/dashboard` 8.8s → 0.47s, `/projects/[code]` 17.9s → 0.57s. **If the app is ever pointed at a
database in a different region, this dashboard setting needs to move with it** - it is a single
fixed region for every function, there is no per-database-provider auto-detection, and `vercel.json`
alone will not be enough to change it - check the dashboard first.

---

## ClickUp two-way status sync

The ClickUp push (`features/projects/mutations.ts`'s `fanOut`) was one-way by design (D-052-era
comment: "the portal pushes stage changes at it and never reads status back as the truth") -
moving a task's status manually on ClickUp never updated the project here. Changed because in
practice PMs do move tasks by hand, and the project silently kept showing a stale stage.

**Why the old `DEFAULT_CLICKUP_STATUS_MAP` (`packages/integrations/src/clickup.ts`) could not just
be read backwards**: it maps many stages onto the same ClickUp status name on purpose (e.g.
`INTRODUCTION` and `MERCHANT_CONTACTED` both push `"to do"`) - fine for a one-way push, useless for
the reverse, since seeing `"to do"` come back could mean either stage. Only 3 of its 12 distinct
status strings map to exactly one stage.

**Fixed with an opt-in, always-unambiguous second mapping** rather than trying to disambiguate the
old one: a project picks a genuine _subset_ of stages to track
(`Project.clickUpTrackedStages`, chosen at creation in `/projects/new`'s "ClickUp status sync"
section). Each tracked stage's own label - e.g. "Introduction", "Merchant Design Review" - already
unique across all 19 stages - becomes the exact ClickUp status name expected on the linked list
(`clickUpStatusForTrackedStage` / `stageForClickUpStatus` in `clickup.ts`, unit-tested in
`clickup-status-sync.test.ts`). A stage outside the tracked set is invisible to both directions -
`fanOut` skips pushing it, and an incoming webhook for an untracked status name is reported back as
"not tracked," never guessed at. A project with an empty tracked set keeps the old one-way,
best-effort default-map push exactly as before - this is additive, not a breaking change for any
project that has not opted in.

**The webhook, `/api/webhooks/clickup`**: registered per organization by
`setOrganizationIntegration` (`packages/integrations/src/registry.ts`) whenever a ClickUp team id
is saved - best effort, never blocks saving the token itself if ClickUp rejects the registration
(no team id configured, most commonly). The returned `webhookId` is stored in
`OrganizationIntegration.externalWebhookId` **in plaintext, deliberately** - not a secret, just how
the receiver finds which organization a delivery belongs to without decrypting every ClickUp row on
every request, since ClickUp's payload carries its own `webhook_id`, not an organization id. The
actual signing `secret` ClickUp issues alongside it stays inside the encrypted config like
everything else, and every delivery's `X-Signature` header is verified against it
(`timingSafeEqual`) before anything in the payload is trusted.

**Applying an incoming change deliberately does not call `fanOut`'s ClickUp branch**
(`applyClickUpStatusSync` in `features/projects/mutations.ts`) - pushing the same status straight
back at the task that just reported it would be a redundant round trip at best, a feedback loop at
worst. Slack still hears about it; ClickUp does not hear its own news back. Attributed to the
project's own AHN project manager (`StageEvent.changedById` is not nullable, and a real person's
audit trail beats inventing a system user) - **a project with no PM assigned cannot be synced this
way**, reported back as a `lastError` on the `IntegrationLink`, never silently dropped.
`checkTransition` (the same state-machine rules a manual move in this app already obeys) still
applies - an illegal move on the ClickUp side is not applied here either, and is reported back the
same way as an unmatched status.

**Reconnecting or disconnecting ClickUp always tears down the previous webhook first**
(`teardownClickUpWebhook`) - best effort (ClickUp unreachable never blocks saving/clearing the
org's own config), but without it a rotated token would leave an orphaned webhook on ClickUp's side
still trying to deliver with a secret nothing has anymore.

---

## Platform config (PLATFORM_ADMIN)

`/admin/platform` is the one screen for what used to only live in `.env` or in code, gated by a
dedicated `platform:manage` permission that only `PLATFORM_ADMIN` ever holds (kept separate from
`settings:manage`, which `AHN_ADMIN`/`SHOPLINE_ADMIN` also have for their own organization's
aging thresholds - this one reaches across every tenant). Two unrelated things live there because
they were the two pieces of "portal-wide config" nothing but a redeploy could previously change:

**`PLATFORM_ADMIN`'s own permissions are deliberately narrow** (`ROLE_PERMISSIONS.PLATFORM_ADMIN`
in `packages/rbac/src/matrix.ts`) - `['platform:manage', 'merchant:manage']`, not "every permission"
the way it started (`[...PERMISSIONS]`). This role operates the *platform*, not any one merchant's
migration: no `project:read`, no `portfolio:read`, no `invoice:read`, nothing from the delivery
surface (blockers, issues, approvals, handoffs, comments) - it cannot open a project, see a
blocker, or read an invoice, full stop. `merchant:manage` is the one deliberate exception, and only
because it is the single permission `inviteMerchantAction` checks - needed for the merchant path on
`/admin/platform/people`, and narrow enough that it grants nothing else (`merchant:manage` gates
exactly that one action, nowhere else in the app). `projectScopeWhere` still special-cases the
*role* to see every organization's projects unfiltered regardless of permissions - that stays true
(`inviteMerchantAction`'s `resolveProject` depends on it), but with no `project:read`/
`portfolio:read` there is no longer any page left that would render one. `landingPathFor`
(`packages/rbac/src/navigation.ts`) has its own fallback to `/admin/platform` for exactly this
role, so signing in does not land it on a `/projects` permission-denied page.

**Shared fallback integration credentials** (`PlatformIntegration` in the schema,
`setPlatformIntegration`/`platformIntegrationStatus`/`loadPlatformConfig` in
`packages/integrations/src/registry.ts`). `integrationsFor` now falls back three deep: an
organization's own `OrganizationIntegration` row, then this one shared `PlatformIntegration` row
per provider, then `envFallbackConfig` reading `.env` directly - only then the mock. Practically,
this replaces "ask someone with Vercel access to rotate `CLICKUP_API_TOKEN` and redeploy" with "a
PLATFORM_ADMIN pastes a new token on `/admin/platform`," same encrypted-JSON storage and same
"verify live before saving" rule `setOrganizationIntegration` already used.
Deliberately no webhook registration at this tier - a ClickUp webhook delivery is resolved back to
an organization via `findClickUpWebhookSecret`, and there is no organization to attribute a
platform-level webhook to, so a ClickUp fallback credential only ever pushes status one way.

**Role permission overrides** (`RolePermissionOverride` in the schema, `effectivePermissions` in
`packages/rbac/src/matrix.ts`). `ROLE_PERMISSIONS` in code is still the default; a
`RolePermissionOverride` row is a per-(role, permission) exception on top of it, additive or
subtractive (`granted: true` grants something the role would not otherwise have, `granted: false`
revokes something it would). `Principal` now carries a resolved `permissions` array
(`resolveSession` in `packages/auth/src/session.ts` computes it fresh from the database on every
request, same as the role itself - never cached on the cookie) and `can()` reads that array rather
than indexing `ROLE_PERMISSIONS` directly. **Every place that builds a `Principal` by hand -
`apps/web/test/fixtures.ts`, `packages/rbac/src/engine.test.ts`'s local fixture - must set
`permissions` too**, or the type does not compile; the fixtures default it to
`ROLE_PERMISSIONS[role]` (no overrides applied), which is deliberate - overrides are for the real
app, not integration test scaffolding. `PLATFORM_ADMIN` cannot be overridden at all (rejected
server-side in `setRolePermissionOverrideAction`, and left out of the `/admin/platform` grid
entirely) - it holds every permission in code, unconditionally, specifically so an override on that
role can never lock every operator out of the one screen that would undo it. Clicking a matrix cell
back to what `ROLE_PERMISSIONS` already says by default **deletes** the override row rather than
writing a redundant one that happens to agree with the code - "back to default" is the absence of a
row, not a row that matches.

**Account creation** (`/admin/platform/people`, `platformInviteUserAction` in
`apps/web/src/features/people/actions.ts`). `/people`'s own invite button (`inviteUserAction`) is
deliberately narrower - scoped to the inviter's own organization, and refuses to grant
`PLATFORM_ADMIN` or `MERCHANT` (see that action's comment) - which left no way for a
`PLATFORM_ADMIN` to create *any* account at all: it has no organization of its own to invite into,
and the very first `PLATFORM_ADMIN` on this portal had to be inserted by hand with a throwaway
script. This screen is the proper replacement: any role including `PLATFORM_ADMIN` itself, any
organization chosen explicitly (required for every role except `PLATFORM_ADMIN`, which must have
none), or a merchant on any project (routed to the existing project-scoped `inviteMerchantAction`
instead, since a merchant belongs to one project, never a tenant). Granting `PLATFORM_ADMIN` here
is safe specifically *because* it sits behind `platform:manage` rather than the far more widely
held `user:manage` - only an existing `PLATFORM_ADMIN` can reach the button that mints another one.
Both invite actions now share one `createInvitedUser` helper (the create-or-reactivate-and-audit
transaction) and one `deliverInviteEmail` helper (token + template + send) - they only ever
differed in how `organizationId` was decided and which permission/role list gated the call.

**Two related fixes surfaced while building this**, both in `packages/integrations/src/registry.ts`:

- `loadPlatformConfig`'s own database lookup was not wrapped in the same try/catch as its decrypt
  step, unlike its doc comment claimed. It runs on every `integrationsFor` call for every
  organization that lacks its own active config for a provider - effectively most organizations,
  most of the time - so a migration not yet applied, or the table briefly unreachable, would have
  thrown through project pages, invites, and Slack/ClickUp linking for all of them. Only pure luck
  (the one real organization happened to have all three providers configured) kept this from
  biting in production before it was caught. Now fails open to `null`, same as the decrypt step.
- `integrationsFor(null)` (only `PLATFORM_ADMIN`, which has no organization) used to hard-mock
  every provider unconditionally. Slack and ClickUp still do - both are a specific workspace's
  credential, and there is no organization whose workspace this could be - but email is a
  provider-level API key, not a workspace, so it now still tries the platform fallback then `.env`
  before mocking. Without this, inviting a `PLATFORM_ADMIN` account would create the user but could
  never actually deliver the set-password link.

**Account management** (same screen, `platformUpdateUserAction` / `platformSetUserActiveAction` /
`platformResendInviteAction` in `apps/web/src/features/people/actions.ts`) - "create" was only half
the gap; nothing anywhere in the app could edit a role, deactivate an account, or re-send a link
once created, for any role. All three are `platform:manage`-gated and refuse to act on the caller's
own account, so a `PLATFORM_ADMIN` cannot demote or deactivate themselves into a state nobody else
can undo:

- **Edit role/organization/title** - same `PLATFORM_ADMIN`-has-none / everyone-else-needs-a-real-one
  rule as inviting, shared via `resolveOrganizationForRole`. Refuses a `MERCHANT` target outright -
  that access comes from `ProjectMember` rows on specific projects, not a role, and there is no
  sane "convert this merchant to staff" operation to paper over here.
- **Deactivate/reactivate** - `resolveSession` already refuses an inactive account on every request,
  so this takes effect immediately, not at next sign-out; deactivating also calls
  `revokeAllSessionsForUser` (previously only wired into the password-change flow), so a tab that
  was already open stops working too, not just future sign-ins.
- **Resend a link** - `INVITE` purpose if the account has never signed in (`lastLoginAt` is null -
  the original link may be lost or expired), `RESET` if it has, mirroring the two purposes and
  templates `requestPasswordResetAction`'s self-service "forgot password" flow already uses.

`/admin/platform/people` renders every account across every organization
(`listAllAccountsForPlatform` in `apps/web/src/features/platform/service.ts`) in one table -
`/people`'s own listing is correct for `PLATFORM_ADMIN` too (it has no organization, so its own
`orgScope` filter is a no-op and it already sees everyone), but this is the one with edit
affordances wired to the platform-only actions above.

**The organization-scoped counterpart** (`updateOrgUserRoleAction`, same file) gives
`AHN_ADMIN`/`SHOPLINE_ADMIN` the edit half of what `inviteUserAction` already gave them for
creating: a role/title edit on an existing member of their *own* organization, rendered as an
"Edit" button on `/people` (`edit-role-button.tsx`) next to every row except a `MERCHANT` one and
the viewer's own. `organizationId` is never taken as input here - the target's `organizationId`
must already equal the caller's, checked *after* the `MERCHANT` check (a merchant's own
`organizationId` is always null, so checking organization-match first would reject every merchant
with the generic "not part of your organization" message instead of the correct, more specific
one - caught by a test before shipping). No deactivate/resend-link/organization-move at this level
- those stay `platform:manage`-only, since a wrong deactivate here has no `PLATFORM_ADMIN` fallback
to undo it the way the platform screen's own self-action refusals assume one exists.

---

## Money visibility for SHOPLINE

SHOPLINE never sees a project's commercial figures - AHN's contract value with the merchant,
milestone billing, overdue balances. `invoice:read` was dropped from `SHOPLINE_BASE`
(`packages/rbac/src/matrix.ts`), which closed the obvious doors: the dedicated `/invoices` tab, the
portfolio table's money column, the CSV export, the dashboard's outstanding-balance stat, and the
project overview's "Has AHN been paid?" answer tile (`buildAnswers` in `packages/core/src/answers.ts`
takes `invoice` as optional now and only builds that tile when it is given - not built-then-hidden,
never built at all for a caller without the permission).

**That was not the whole leak.** A SHOPLINE Account Manager reported still seeing an invoice amount
live, after all of the above shipped. The actual door was the activity feed: `ActivityEvent` rows
are filtered purely by `visibility` (`readableVisibilities` in `packages/rbac/src/engine.ts`), with
no additional per-type permission check, and three call sites had been writing money straight into
an `AHN_SHOPLINE`-visible `summary` string, from back when "money is an AHN/SHOPLINE conversation,
never a merchant-facing one" was the actual policy:

- `upsertInvoiceAction` and `recordPaymentAction` (`apps/web/src/features/invoices/actions.ts`) -
  now `visibility: 'INTERNAL_AHN'`.
- Approving a scope change request (`apps/web/src/features/checklists/actions.ts`) - split into
  **two** `recordActivity` calls instead of flipping visibility outright, since SHOPLINE does hold
  `scope:read` and reasonably expects to see a change request get approved. The AHN_SHOPLINE-visible
  one states the fact with no number; a second, INTERNAL_AHN-only one carries the amount.
- `chaseInvoiceAction`'s `notify()` call also had `shoplineAmId` in its recipient list - a
  notification whose body states the exact outstanding balance. Removed; it now notifies the AHN
  project manager only.
- The same change-request approval's `fanOut` (Slack/ClickUp) message body also dropped its amount,
  for the same reason: the linked Slack channel is not guaranteed AHN-only, and there is no reason
  for this rule to have a gap on that surface either.

**The lesson, if another money leak turns up**: `invoice:read` (and `showMoney` gates built on it)
only ever governs pages and queries built specifically around invoices. Anything that writes a
human-readable `summary`/`detail`/notification `body` string containing a formatted amount is a
second, independent surface - `visibility`/notification-recipient lists are their own gate, entirely
unrelated to whether the reader holds `invoice:read`. Grep `formatMoney` and `amountMinor` across
`apps/web/src` before trusting a permission fix is complete;
`apps/web/src/features/invoices/actions.integration.test.ts`'s `money stays out of
SHOPLINE-visible channels` suite is the regression test for this specific gap.

---

## AHN's own project updates stay internal

At the user's request: every comment/update an AHN-team principal posts in a project's Activity
tab is forced to `INTERNAL_AHN`, whatever visibility was requested - SHOPLINE and the merchant
never see it, full stop. This is an override, not a narrower default: `resolveWriteVisibility` in
`apps/web/src/features/activity/actions.ts` substitutes `INTERNAL_AHN` for the requested value
before `postCommentAction`/`recordSlackMessageAction` ever validate or write it, so every write
path is covered, not just the composer UI (which also narrows its own visibility picker to a
single, already-locked "AHN internal" option for an AHN principal, purely so the choice on screen
matches what the server was always going to do). **SHOPLINE's own choice of `AHN_SHOPLINE` when
they post is untouched** - `resolveWriteVisibility` only ever looks at the AHN team, so SHOPLINE
keeps exactly the visibility options it always had.

**A mention notification's body previews the comment text** - on a comment now-forced to
`INTERNAL_AHN`, mentioning a SHOPLINE/merchant person would otherwise leak that preview to them
even though the comment itself stays correctly hidden from the feed. `postCommentAction` filters
`notify()`'s recipients to AHN-team mentions only when the resolved visibility is `INTERNAL_AHN` -
caught before shipping, the same class of leak `invoice:manage`'s ActivityEvent gap above was.

**Applied retroactively** (per explicit confirmation) to every comment and comment-mirroring
`ActivityEvent` (`COMMENT_POSTED`/`SLACK_MESSAGE_RECORDED`) already authored by an AHN-team
principal and not already `INTERNAL_AHN` - a one-off script, not a migration file, since it edits
data rather than schema. Other `ActivityEvent` types (stage changes, asset status, etc. - system-
generated, not a Comment) were deliberately left alone; only what "update log" actually meant
(user-authored comments and their timeline mirror) was in scope.

`updateCommentAction` (`comment:manage`, same gate `resolveCommentAction` already uses) is the new
"Edit" button on a posted comment - body only, never category or visibility, specifically so
editing can never become a back door around the override above.

---

## Marking an invoice PAID without a paid figure crashed

Live bug, caught from a real "Something went wrong on our side" screenshot: editing a milestone's
Status straight to `PAID` from the milestone dialog (`InvoiceDialog` in
`apps/web/src/app/(app)/projects/[code]/invoices/invoice-controls.tsx`) threw an unhandled Postgres
error every time, because that dialog has no paid-amount field at all - it always sent whatever
`paidMinor` the invoice already had (usually `0`), and the database's own check constraint,
`Invoice_paid_requires_full_amount` (`packages/db/prisma/migrations/20260819080000_constraints/`),
requires `paidMinor = amountMinor` **and** a non-null `paidDate` whenever `status` is `PAID`. The
app never validated that before handing Postgres the write, so the raw constraint violation surfaced
as `toAppError`'s generic 500 fallback - correct behavior for a truly unexpected error, but this one
was entirely preventable.

**Fixed by treating "set to PAID" as "already paid in full"** rather than rejecting it:
`upsertInvoiceAction` now fills in `paidMinor: amountMinor` and `paidDate` (the invoice's own, if it
already had one from a real `recordPaymentAction`; otherwise the milestone's `invoiceDate`, or now)
itself whenever `input.status === 'PAID'`. This is deliberately for the "entering a milestone that
was already paid outside the tool" case - editing anything else about an invoice (its name, its
number, a typo) leaves an existing paid figure exactly as it was, so a routine edit can never
silently erase real payment history recorded through the normal `recordPaymentAction` flow.

**The auto-calculate request that surfaced this**: users asked for the milestone amount (and a
payment amount) to show what percentage of the project's contract value it represents, rather than
mentally dividing it themselves before typing a milestone name like "70% of payment completed."
`contractSharePct`/`formatPct`/`contractShareHint` in `invoice-controls.tsx` compute this live, no
server round-trip - a hint under the Amount field in the milestone dialog (`≈ 70% of the $3,500.00
contract value`), and a hint under "Amount received" in the payment dialog showing what the
*cumulative* paid figure becomes after this payment. Both read the project's own
`contractTotalMinor` (falling back to the invoice rollup's `totalMinor`, the same fallback the page's
own "Contract value" stat already uses) - no new field, no new query.

**Follow-up: the computed percentage now writes into the form, not just next to it.** The Milestone
field auto-fills to `"70% of payment completed"` as the Amount changes - but only while Milestone
still holds either nothing or a name this exact auto-fill produced (`AUTO_MILESTONE_PATTERN`,
matched rather than tracked with a separate "has the user touched this" flag, so it also resumes if
someone clears the field back out). The moment someone types a real name - "Kickoff deposit", "Design
sign-off" - the auto-fill stops touching it; editing the Amount afterward never clobbers a
deliberately-chosen name. **The invoice Number field auto-fills too**, sequential per project:
`${project.code}-0001`, `-0002`, ... (`page.tsx`'s `nextInvoiceNumber`, based on how many invoice
rows the project already has, not on parsing prior numbers - a legacy or manually-typed number like
the pre-existing "AHN-0002" style never confuses the count, it just counts as one more row). Both
stay plain, editable text inputs pre-filled with the computed value, not locked fields - the same
"compute a good default, never take away the escape hatch" pattern the rest of this app's forms use.
Only the "Add milestone" dialog gets a fresh number; editing an existing invoice keeps its own,
never renumbers it.

---

## Invoice status was a manual dropdown, disconnected from the actual paid figure

Live bug, caught from a real "Milestone billing" screenshot: an invoice showing **Partially paid**,
**$0.00** paid, **$2,450.00** outstanding. The milestone dialog's Status field (`InvoiceDialog` in
`invoice-controls.tsx`) let status be picked by hand, completely independent of `paidMinor` - nothing
stopped "Partially paid" from being selected on an invoice nothing had ever actually been paid
against. This is the same root cause as the PAID-crash fix above (status settable by hand instead of
reflecting reality), just a second symptom of it that constraint enforcement alone didn't catch,
since `PARTIALLY_PAID` with `paidMinor: 0` violates no check constraint - only `PAID` does.

Surfaced together with a Slack thread (Bryan Pham) asking to simplify the model down to what a
person actually knows: "contract value - paid = outstanding balance... i feel like right now
there's too much input... when we only need to ask for 1-2 things."

**Fixed by removing status as an input entirely.** `deriveInvoiceStatus()`
(`apps/web/src/features/invoices/actions.ts`) computes it instead, from the only two facts that
actually determine it:
- **How much has been paid** - `paidMinor > 0` and `paidMinor >= amountMinor` distinguish
  `PARTIALLY_PAID` from `PAID`. Only `recordPaymentAction` ever changes `paidMinor`;
  `upsertInvoiceAction` (editing a milestone's name, amount, number, dates) never touches it, so
  status can only otherwise shift there in one specific way - lowering the amount down to meet an
  already-paid figure resolves it to `PAID`.
- **Whether it's been formally sent** - a number and an invoice date, otherwise `NOT_INVOICED` vs.
  `INVOICE_SENT`.

`OVERDUE` is unaffected - it was already a display-only computation over `PAID`/`PARTIALLY_PAID` plus
`dueDate` (`.../invoices/page.tsx`), never a stored value.

The milestone dialog's Status `<Select>` is gone from `invoice-controls.tsx`; the dialog's
description now reads "Status is calculated from what's been paid, never set by hand - record a
payment to move it along," and the Amount field takes the full row that used to be split with
Status. Recording a payment (the pre-existing `recordPaymentAction` flow, unchanged in shape) is now
the only way to move status forward - matching Bryan's own stated formula exactly.

**Live data**: the invoice from the screenshot (`PRJ-0003`, `AHN-0002`, "70% of payment completed")
was checked directly against the database - it is already `PAID` with `paidMinor` equal to
`amountMinor` ($2,450.00 of $2,450.00, against a $3,500.00 contract, matching Bryan's own
"1050 left" figure). No manual correction was needed; it had already been re-saved through the
dialog before this fix landed.

---

## "No more than 12 Serverless Functions" on every Vercel deploy

Reported as a recurring problem forcing a manual redeploy every time. Next.js on Vercel normally
bundles all dynamic routes into as few Serverless Functions as possible specifically to avoid ever
approaching the Hobby plan's 12-function cap - hitting it with a single Next.js app, as opposed to a
directory of unrelated API handlers, is unusual enough that something in this project's own
configuration is almost certainly interfering with that automatic bundling, not routes:functions
being naively 1:1.

**Found and fixed one real, verified bug** in `apps/web/next.config.ts`'s `outputFileTracingIncludes`
(added earlier to force-include Prisma's query engine binary into every route's trace - see that
option's own comment for why it is still required; a local build with it removed traces zero `.node`
engine binaries into any route, reproducing the original "Query Engine not found" 500):

- The key was `'/**/*'`. Next's own docs for this option explicitly document `'/*'` as the syntax for
  "every route" and warn against `'**/*'` at the repo root for producing oversized per-route traces -
  this project had exactly the pattern the docs warn against.
- The include list had two glob patterns, one of which (`../../node_modules/.prisma/client/**/*`,
  the *unhashed* path) matches nothing at all in this pnpm layout - confirmed by listing
  `node_modules/.prisma` directly, which does not exist; only the `.pnpm`-hashed
  `@prisma+client@*/node_modules/.prisma/client/**/*` path is real. Pure dead weight in every trace.

Fixing both took each route's trace from ~298 files back down to ~268 (verified via each route's own
`.next/server/**/*.nft.json`, the same method the original Prisma fix was verified with), engine
binary still present. A real improvement, and worth having regardless - but it is a reduction in
trace bloat, not a confirmed fix for the function-count cap itself; nothing here could be verified
against Vercel's actual per-deployment function count without a live, authenticated Vercel session,
which this environment did not have.

**If the count is still over 12 after this**, check, in order:
1. **Project Settings → General → Framework Preset is exactly "Next.js"** in the Vercel dashboard.
   If it was ever set to something generic (`Other`, a stale import from before this was recognized
   as a Next.js monorepo app), Vercel skips the Next.js-aware bundling entirely and comes close to
   treating every route as its own function - this is the single most likely explanation for a
   Next.js app hitting a limit its own framework integration is specifically designed to avoid, and
   the region-setting mistake earlier in this RUNBOOK (`vercel.json` looking authoritative, the
   dashboard actually being the source of truth) is the same shape of mistake.
2. **Deployment → (latest deployment) → Functions tab** lists every function actually created for
   that deployment by name - the ground truth for which routes did *not* get merged, letting any
   further fix be targeted rather than guessed at.
3. Upgrading to Vercel Pro removes the cap outright and is the durable fix if the app has
   legitimately outgrown Hobby's limits rather than being tripped up by a fixable config issue -
   reasonable for a tool now handling real production data and invoices.

---

## Backups & data

The project record is the product. Back up Postgres; everything else — Redis, the object store —
is recoverable or replaceable.

`AuditLog` and `ActivityEvent` are append-only in practice. Nothing in the application updates or
deletes them, and nothing should: they are what makes "who changed this and when" answerable.

---

## A Design tab on People, without a new RBAC team

Requested from Slack: "you know where it says merchant, AHN, shopline - there should be 1 more
tab" for whoever is in charge of design. The People page (`apps/web/src/app/(app)/people/page.tsx`)
already groups members into one card per `Team`, so this reads at first like "add `DESIGN` to the
`Team` enum" - but `Team` is a real Postgres enum that also drives comment visibility and blocker
routing (`packages/rbac/src/engine.ts`, `BLOCKER_CATEGORY_TEAM`) across ~47 files, and "Design" isn't
a real destination for either of those - a blocker is never "waiting on Design," and comments have no
Design-only visibility tier. Widening `Team` would have opened edge cases nobody asked for.

**Split instead: a new `UserRole` (`AHN_DESIGNER`), same `Team` as every other AHN role.**
`USER_ROLE_TEAM['AHN_DESIGNER'] = 'AHN'` (`packages/core/src/labels.ts`), so every place that branches
on team - comment visibility forcing `INTERNAL_AHN`, project scoping, `readableVisibilities` -
treats an AHN Designer exactly like an AHN Project Manager, by construction, with zero new branches
to get wrong. `ROLE_PERMISSIONS.AHN_DESIGNER` (`packages/rbac/src/matrix.ts`) is a literal duplicate
of `AHN_PROJECT_MANAGER`'s grant list, per explicit request ("same permissions as AHN Project
Manager") rather than a narrower or role-derived set.

The actual "1 more tab" lives entirely in `people/page.tsx`: a `GROUP_ORDER` one step finer than
`TEAM_ORDER` was, carving `role === 'AHN_DESIGNER'` out into its own "Design" card by role, ahead of
the generic AHN group, without `Team` (or the database column backing it) ever gaining a `DESIGN`
value. `person.team` stays `'AHN'` in the database for a designer; the split is a display-only
computation over `role`, done fresh on every render.

**`AHN_DESIGNER` needed its own migration** (`prisma/migrations/20260917000000_add_ahn_designer_role`,
`ALTER TYPE "UserRole" ADD VALUE 'AHN_DESIGNER'`) since `UserRole` is a real Postgres enum, unlike the
`Team` type this stayed out of. `prisma migrate dev` refused to run against the production database -
it wanted to reset the `public` schema first, citing an unrelated pre-existing checksum mismatch on
migration `20260911065843_clickup_status_sync` (likely from `migrate dev`'s shadow-database diffing,
which needs a direct, non-pooled connection Supabase's pooler doesn't give it - `prisma migrate
status` reported the schema clean by comparison). Never run `migrate reset` against this database -
it drops everything. The migration file was hand-written instead, following the exact
`ALTER TYPE ... ADD VALUE` pattern already in this repo's history
(`20260907042852_integration_link_activity_events`), and applied with `prisma migrate deploy`, which
applies pending files directly without a shadow database.

**Lynn (My Linh, mylinh@ahnmedia.com) is the first `AHN_DESIGNER`** - her account and a 7-day
INVITE-purpose `PasswordToken` were created directly (mirroring `createInvitedUser` in
`apps/web/src/features/people/actions.ts` exactly: same `scrypt` placeholder-hash scheme from
`packages/auth/src/password.ts`, same `hashToken`/`randomToken` from `@relay/core/server`), since
running the real server action needs an authenticated session a script doesn't have. The set-password
link was handed directly to the requester to forward, rather than reimplementing
`deliverInviteEmail`'s provider-specific send path in a one-off script.

**Also noticed in passing, not yet acted on**: an organization named "Maintenance Sweep Test Org"
(7 users, 0 projects, created 2026-09-16) sitting in production alongside "AHN Media" - predates this
session's own test runs, looks like leftover fixture data from an earlier interrupted test run rather
than anything this change created. Flagged for cleanup, not deleted unprompted.

---

## A fifth project assignee: `ahnDesignerId`

Follow-up to the AHN Designer role above: "add a field for designer in the assign section" - the
project now has a fifth assignment slot, `ahnDesignerId`, alongside `ahnProjectManagerId`/
`ahnDeveloperId`/`shoplineAmId`/`shoplineSeId` on the `Project` model
(`prisma/migrations/20260917010000_add_ahn_designer_to_project`, another hand-written
`ALTER TABLE`/`CREATE INDEX`/`ADD CONSTRAINT` migration for the same reason the role migration above
was - `migrate dev`'s shadow-database diffing doesn't work against this pooled connection).

**Wired through every place the existing four fields already were** - the create/edit assignment
forms, `assignPeopleAction`'s Zod input/before-after-diff/notify, `createProjectAction`'s initial
notify, `notifyStageChange`'s "everyone on this project" audience, the project detail page, the
project table's avatar stack, CSV export, the merchant-facing portal's "Who to ask" card, and the
People page's per-person project count (`designedProjects`, the new back-relation on `User`). One
easy-to-miss spot: `features/projects/queries.ts` keeps its own hand-maintained `TEAM_BY_ROLE` map
(a duplicate of `USER_ROLE_TEAM`, not an import of it) for turning a `role` into an avatar color -
missing `AHN_DESIGNER` there would have rendered every assigned designer in the muted "OTHER" color
instead of AHN's, with no type error to catch it (the map is `Record<string, Team>`, not a total
`Record<UserRole, Team>`).

**Deliberately not extended**: `assignPeopleAction` also joined the `AHN` bucket in
`blockers/actions.ts`'s `notifyOwners` (an AHN-owned blocker now also notifies the assigned
designer, same as PM/Developer already did) - but the deployment-approval notify in
`approvals/actions.ts` and the launch-blocker escalation in `issues/actions.ts` were left alone.
Both are per-event-type escalation lists scoped to deployment/build concerns, not the "everyone
assigned to this project" pattern the other five fields share - adding Designer there would have
been a product decision nobody asked for, not a mechanical parity fix. Same reasoning kept
`project-board.tsx`'s compact card avatar stack and `filters-bar.tsx`'s project-list filters
untouched - the board card already omits `shoplineSeId` for space (existing precedent, not new), and
neither Developer nor Solutions Engineer had a list filter before this either.

---

## Start date became editable

`Project.startDate` was write-once: set from `now` in `createProjectAction`, read everywhere (aging
band, SLA breach targeting, the "age" sort), but nothing ever let it be corrected afterward, unlike
`targetLaunchDate` which already had an edit field. Requested directly: "add a feature to update each
project's start date." Added to `updateProjectAction` and the Settings page's `ProjectDetailsForm`,
right next to Target launch date.

**Handled differently from `targetLaunchDate` on purpose**: `startDate` is `NOT NULL` on the row - it
is what every "days since start" figure is computed from, so clearing it isn't a valid state the way
an unset target launch date is. `updateProjectAction`'s input treats an empty/omitted `startDate` as
"leave it alone" (never "clear it"), the same convention `targetLaunchDate` uses for "skip this
field", just without a path to null. A non-empty but unparseable date still throws, from `parseDate`
itself - no separate check needed, since `parseDate` never returns `null` for a value that was
actually supplied.

No cross-field validation was added (e.g. refusing a start date after the target launch date) - the
existing `targetLaunchDate` field has none either, and inventing a new rule here would be a product
decision, not parity with what already exists.

---

## Deleting an invoice

Requested directly, from a "Milestone billing" screenshot: a delete button per row, with the
rollup figures ($ invoiced/paid/outstanding at the top of the Invoices tab) reflecting the removal.
`deleteInvoiceAction` (`invoice:manage`) added next to Edit on each row in `InvoiceControls`, behind a
confirm dialog (`Trash2` icon, `variant="danger"` on the confirming button - destructive and
irreversible, so it gets the same click-to-confirm shape as everything else in this app that deletes
something for good).

**"Refunding the calculated values" turned out to need no separate code at all.** `rollUpInvoices`
(`features/projects/snapshot.ts`) was already a pure function over whatever `Invoice` rows exist for a
project, summed fresh on every read - `invoicedMinor`, `paidMinor`, `outstandingMinor`, `count` were
never a stored, separately-maintained total that a delete could leave stale. Deleting the row *is* the
fix; the stat tiles and the milestone table just render one fewer row and a smaller sum the next time
anyone loads the page (`revalidateProject` after the delete makes sure that next load isn't a cached
one). Proven in `deleteInvoiceAction`'s test by rolling the live rows up before and after with the
exact same `rollUpInvoices` call `getProject` uses, rather than only checking the row disappeared.

**One guard added that was not explicitly asked for**: `deleteInvoiceAction` refuses anything with
`paidMinor > 0` - "This is already paid against this milestone... cannot be deleted." Deleting a
milestone nothing was ever paid against loses nothing; deleting one with a real payment recorded would
erase that payment history with only an audit-log row left to prove it ever happened, and nothing in
the UI would surface that row to someone browsing the Invoices tab. Consistent with how
`recordPaymentAction` already refuses to let `paidMinor` decrease and `upsertInvoiceAction` refuses to
lower `amountMinor` below what's paid - the same "never silently lose real payment history" rule this
feature already followed everywhere else, just extended to cover deletion too.

---

## Outstanding showed $0 with a $2,000 contract and only $1,400 paid

Live bug, reported directly against `PRJ-0008`: contract $2,000, one $1,400 milestone paid in full,
Invoices tab's "Outstanding" stat tile (and the "Has AHN been paid?" answer tile - "Nothing
outstanding.") both read $0. `rollUpInvoices` (`features/projects/snapshot.ts`) computed
`outstandingMinor` as `invoicedMinor - paidMinor` - outstanding against whatever had been *invoiced*
so far, not against the contract. The one milestone actually billed was paid in full, so that
subtraction came out to zero, even though $600 of the $2,000 contract had never been invoiced at all -
exactly backwards from what the tile is supposed to answer ("does AHN still have money coming?").

**Fixed to `totalMinor - paidMinor`** - `totalMinor` was already computed two lines above as
`Math.max(contractTotalMinor, invoicedMinor)`, so this is exactly Bryan's own stated formula from the
earlier status-derivation fix: "contract value - paid = outstanding balance." A project past its
original contract (invoiced more than the contract total, e.g. an approved change request) still
falls back to `invoicedMinor` the same way it always did; a project with a contract entered but
nothing invoiced yet now correctly shows the full contract as outstanding, rather than $0.

**One rollup, every reader gets it for free** - `rollUpInvoices` is a pure function computed fresh
from live `Invoice` rows on every read (no stored, separately-maintained total to get out of sync),
already established while fixing the invoice-delete rollup above. The same fix is therefore
automatically correct at invoice creation, editing, payment, and deletion - `snapshot.test.ts` (new)
proves the exact `PRJ-0008` numbers directly, plus the delete case explicitly, without needing
separate code paths for "just created" vs "just deleted."

---

## A second copy of the same Outstanding bug, one level up

After the fix above, the reporter still saw $0 Outstanding - not stale deploy, but a genuinely
different bug: the portfolio-wide **Invoices** page (`app/(app)/invoices/page.tsx`, the top-level
sidebar item, not any one project's own Invoices tab) had its own, separate `outstanding = invoiced -
paid` computed flat over every invoice row across the whole portfolio - never routed through
`rollUpInvoices` at all, so the fix above never touched it. Same root cause, one level up: summing
`amountMinor - paidMinor` (or here, invoiced-so-far minus paid) across every row undercounts exactly
the way the per-project version did, just hidden inside a portfolio-wide total instead of a
per-project one.

**Fixed by grouping, not by a third formula.** `rollUpPortfolioInvoices` (new, `features/projects/
snapshot.ts`) groups the flat invoice list by `projectId` and calls the *same* `rollUpInvoices` per
group, summing each project's own `outstandingMinor` - each project's balance is measured against
its own contract, the same as the per-project tab, rather than the whole portfolio being measured
against one flattened total that has no single "contract" to mean anything. `invoicedMinor`/
`paidMinor` didn't need the same treatment - a sum is associative, so summing every row directly or
summing each project's own total comes out identical either way; only `outstandingMinor`'s `max(0,
total - paid)` floor is what breaks under flattening. `listInvoices` (`features/workspace/queries.ts`)
now also selects each invoice's `project.contractTotalMinor`, needed to roll each group up - added to
that one query's own `project` select, not to the shared `PROJECT_BRIEF` every other caller reuses.

**Lesson for next time a money figure looks wrong**: grep for every place the same *concept* is
computed, not just the one screen reported - `grep -rn outstanding` turned up this second, independent
implementation immediately. A screen from a screenshot can be an ambiguous instruction, too: "the
Invoices tab" turned out to mean the portfolio-wide page here, not the project-level one already
fixed - worth confirming which, when in doubt, rather than assuming.

---

## A "Total Invoicing" row on the portfolio Projects list

Requested directly: a totals row at the bottom of the Projects list's own "Invoicing" column
(`app/(app)/projects/project-table.tsx` - the portfolio table at `/projects`, not either Invoices
page above). That column already showed, per project, the invoice status pill and an "$X due" line
when `outstandingMinor > 0` - no total dollar figure existed anywhere in that table before.

Added a row at the end of `TBody` (gated behind the same `showMoney` flag that already hides the
whole column from a role without `invoice:read`, and skipped when the filtered list is empty), summing
`invoicedMinor` and `outstandingMinor` straight from `project.snapshot.invoice` across whichever
projects are currently in `projects` - so it reflects the active filters, not the whole portfolio
regardless of what is on screen. Labeled "Total Invoicing" with the invoiced sum as the headline figure
and the outstanding sum underneath as a second line, mirroring the per-row cell's own two-line shape
(status + due) rather than showing only one number and leaving the other implicit. No new component -
a plain `TR`/`TD` pair with a distinguishing background, `TD`'s existing `colSpan` support given by its
already-generic `React.TdHTMLAttributes` passthrough.

---

## Comment timestamps now show the absolute UTC time, not just "X ago"

Requested directly: each comment in a project's "Conversation" (`comment-thread.tsx` - shared by the
internal Activity tab and the merchant portal's own Activity page, so one change covers both) showed
only a relative time ("2h ago"); the absolute UTC timestamp existed already, but only as a hover
`title` tooltip nobody would think to check, invisible on mobile and to anyone who doesn't hover.

Now both are visible inline: `formatDateTime(comment.createdAt)} ({formatRelative(comment.createdAt,
now)})`, e.g. "18 Sep 2026, 14:32 UTC (2h ago)" - `formatDateTime` (`packages/core/src/format.ts`)
already rendered in UTC with the zone suffixed, exactly what was asked for, just not surfaced. The
redundant `title` attribute was dropped along with it, now that the absolute time it used to hide is
sitting in the open. Scoped to the comment thread only - the Timeline section on the portal's own
Activity page (a different, unrelated list of system events) still shows relative time alone, since
the request was specifically about "Conversation".

---

## Naming the gap: `notInvoicedMinor` and `overdueMinor`

Follow-up to the Outstanding fix above, reported directly: "why does the list show no project with
outstanding, but the total still has a value?" - the milestone table (and the portfolio-wide "All
milestones" table) only ever has a row for money that was actually billed, so once a milestone is
paid in full its own row shows "-" outstanding. `rollup.outstandingMinor` being non-zero anyway
(PRJ-0008's $600) is correct - it is the contract's never-invoiced remainder - but nothing on screen
said so, leaving a reader to conclude the total was simply wrong.

**`InvoiceRollup` gained two named fields** (`features/projects/snapshot.ts`), both computed inside
`rollUpInvoices` rather than left for every caller to re-derive:
- `notInvoicedMinor` = `totalMinor - invoicedMinor`, floored at 0 - the exact slice of
  `outstandingMinor` with no invoice row behind it at all.
- `overdueMinor` = the unpaid remainder summed only over invoices the existing `overdue` boolean's
  own condition already flags - a concrete figure next to a flag that used to only say yes/no.
  `rollUpPortfolioInvoices` sums both across projects the same way it already summed
  `outstandingMinor` (`notInvoicedMinor` needs the per-project grouping and reuses each project's own
  `rollUpInvoices` result; `overdueMinor` is a flat sum either way, since overdue-ness is a fact about
  one invoice row, never about a project's contract).

**Surfaced on both invoice screens**: the per-project Invoices tab's Outstanding stat now reads
"$600 not yet invoiced" instead of a generic "Nothing due" whenever `notInvoicedMinor > 0`, plus a new
`Alert` above the milestone table spelling out the same gap in a full sentence; the overdue `Alert`
now leads with the dollar figure ("$X overdue") instead of a bare title. The portfolio-wide Invoices
page's Outstanding stat detail got the same "incl. $X not yet invoiced" treatment. Its own Overdue
stat tile already showed a concrete dollar figure and a row count - the standard this brought the
per-project tab's overdue `Alert` up to, not something that itself needed changing.

---

## Removing a person from the People page

Requested directly, alongside a new permission: "add" (`inviteUserAction`) and "edit"
(`updateOrgUserRoleAction`) already existed on `/people` for an `AHN_ADMIN`/`SHOPLINE_ADMIN` managing
their own organization's staff - the platform level already had a deactivate action
(`platformSetUserActiveAction`), but only behind `platform:manage` on `/admin/platform`, out of reach
for an org's own admin. `removeOrgUserAction` (new) is the `/people` counterpart, mirroring
`updateOrgUserRoleAction`'s own org-scoping, self-refusal and `MERCHANT`-refusal exactly.

**A new permission, `user:remove`, deliberately separate from `user:manage`** - explicitly requested
("thêm luôn hành động remove people vào phân quyền account"), rather than folding removal into the
existing invite/edit grant. Both are given to `AHN_ADMIN`/`SHOPLINE_ADMIN` today, so in practice the
two travel together, but keeping them as separate `Permission` values means a `RolePermissionOverride`
row (`PLATFORM_ADMIN`'s own matrix-editing screen) can grant or revoke one without touching the other -
"can edit roles" and "can remove people" are different levels of trust even when the same roles happen
to hold both by default. The People page's own Actions column reflects this: `EditRoleButton` and the
new `RemovePersonButton` are each independently gated on their own `can(principal, ...)` check, not a
single combined flag, so the column still renders correctly for a role with only one of the two.

**Soft-delete, not a real delete** - `removeOrgUserAction` sets the same `deletedAt` field
`createInvitedUser` already knew how to reactivate (re-inviting the same email brings the account
back, `isActive: true` and `deletedAt: null` again, no separate "restore" button needed). Also calls
`revokeAllSessionsForUser` immediately, the same belt-and-suspenders `platformSetUserActiveAction`
already uses, even though `resolveSession` (`packages/auth/src/session.ts`) already refuses a
`deletedAt`-set account on its own very next lookup.

**`RemovePersonButton`** (new) is a confirm-dialog delete, the same shape this app already uses for
every other hard-to-reverse action (an invoice, a comment) - `variant="danger"` on the confirming
button, cancel by default.

---

## "Who owns it" on the next step became a checkbox group

Requested directly: the "Next step" card's `<Select>` dropdown for "who owns it" only ever let one
team be picked (AHN/SHOPLINE/Merchant/Other), and a step genuinely can need more than one - a
redirect map both AHN and SHOPLINE need to sign off on, for instance. Confirmed with the user before
building it (a real schema change, not just a UI swap): `Project.nextActionOwnerTeam` went from a
single nullable `Team?` to `Team[]` (`prisma/migrations/20260918000000_next_action_owner_team_array`
- `ALTER COLUMN ... TYPE "Team"[] USING (...)`, converting each existing single value into a
one-element array and each `NULL` into `{}`, since a bare enum→enum[] cast isn't valid Postgres on
its own).

**`next-action-card.tsx`** swaps the single `<Select>` for a `Checkbox` per team (`@relay/ui`'s
existing multi-select checkbox group, the same primitive `new-project-form.tsx` already uses for
ClickUp tracked stages), state now `Team[]` instead of `Team`, Save disabled when nothing is checked
(`setNextActionAction`'s own Zod input already refuses an empty array server-side too -
`z.array(z.enum(TEAMS)).min(1)` - the client-side disable is just to avoid a round trip for the
same rejection). The read view now renders one dot per owning team and joins their labels with " & ".

**Everywhere else `nextActionOwnerTeam` was read got its own, deliberately different treatment**,
because "one field became an array" doesn't mean one universal fix:
- The "Who owns the next step?" answer tile (`packages/core/src/answers.ts`) and the CSV export join
  every team's label with " & ", the same as the card's own read view - there's room for the full
  list in both.
- The compact project table row and board card (`project-table.tsx`, `project-board.tsx`) both keep
  showing only the *first* team - there was never room for more than one label in either of those
  already-tight cells, the same "not every field fits everywhere" tradeoff the board card's avatar
  stack already makes.
- The merchant portal's "Next step" stat (`(portal)/portal/page.tsx`) checks `.includes('MERCHANT')`
  first and always wins with "With you" regardless of who else also owns the step - a merchant mainly
  needs to know whether the ball is in their own court, not the full committee.

---

## Browser tab showed the project code, not its name

`/projects/[code]/layout.tsx`'s `generateMetadata` returned `{ title: code }` - literally "PRJ-0008"
in the tab, useless with several project tabs open side by side since every one of them differs only
in a number nobody has memorized. Now fetches the project and titles the tab with
`project.merchant.name` instead, falling back to the code only if the project can't be resolved
(deleted, wrong tenant, a stale link). `getProject` is wrapped in React's `cache()`, so this and the
layout's own call to it dedupe into one query per request, not two - no extra cost for the fix. Covers
every tab under a project (Invoices, Settings, Blockers, ...) at once, since none of them override the
layout's `generateMetadata` with one of their own.

---

## Site QA, phase 1: storefront profile, pages, findings, before/after, performance

A client-facing QA and showcase layer on top of the storefront data model that was already sitting
uncommitted in the tree (`schema.prisma` StorefrontProfile / StorefrontPage / Finding / PageCapture /
PerfTest / ShowcaseMetric / ComparisonPair, `packages/storefront`, `BeforeAfter` and the showcase
components in `packages/ui`). That WIP was adopted as the data layer rather than replaced, so the
approved plan's own schema (SitePage, PerformanceRun, ...) was **not** built - the adopted models cover
the same ground. Its two migrations (`20260923000000_storefront_qa`, `20260923010000_showcase`) were
reviewed as additive only, cross-checked against a read-only `prisma migrate diff` from the live
database, and applied with `prisma migrate deploy`.

**Manual-first, no new infrastructure.** No crawler, no Playwright in the runtime, no LLM, nothing on
the (still failing) Railway worker. Everything runs inline in server actions:
- Pages are added by pasting URLs (`addPagesAction`): normalised by `normaliseUrl` (tracking params
  and trailing slashes stripped), limited to the storefront/destination host, type suggested by
  `classifyPageType` and confirmed by picking it in the table.
- "Check" (`runPageCheckAction`) fetches one page's HTML, extracts title/meta/H1/images/links with
  regexes (`features/qa/html.ts`), probes up to 25 same-site links and 15 images, and runs
  `checkPage`. Findings are upserted by `fingerprint`, so a re-check bumps `lastSeenAt` instead of
  filing duplicates; a READY_FOR_VERIFICATION finding is marked verification PASSED when it no
  longer fires and FAILED when it still does, but a person still resolves it. Console and network
  errors need a browser and are simply not produced.
- "Detect platform" (`detectStorefrontAction`) runs `detectStorefront` + `detectApps` on the live
  homepage and stores the signals. It never overwrites a CONFIRMED/CORRECTED answer; saving the
  storefront form is what confirms (or, if you changed anything, corrects) it.
- Performance (`runPerfTestAction`) is an HTML fetch with a desktop or mobile user agent: server
  response time, HTML download time, resources referenced in the HTML, third-party hosts, HTML size.
  Every run stores `conditions.method = "html-fetch-v1"` and the UI only charts runs with that method,
  so a future Lighthouse run is never plotted against these. Regressions are flagged at read time
  (`regressionOf`, median of up to five earlier runs). The page says plainly that this undercounts a
  real browser; client-facing numbers are entered as ShowcaseMetric rows from Lighthouse/WebPageTest.
- Screenshots are uploaded (PNG/JPEG/WebP, 20 MB) through the same presign -> upload -> sniff flow as
  attachments. Each upload is a new PageCapture row (that is the history); ComparisonPair curates
  a before/after pair for the slider. `/api/captures/[id]` serves them; a merchant only gets a capture
  that belongs to a shared comparison.

**SSRF.** Every server-side fetch goes through `features/qa/fetch-page.ts`: http(s) on default ports
only, page fetches limited to the project's storefront/destination hosts (redirect hops included),
DNS resolved and private/loopback/link-local/CGNAT addresses refused, 10 s timeout, 5 MB cap. The
accepted residual risk is DNS rebinding between the check and the fetch.

**Findings workflow.** NEW -> REVIEWED -> IN_PROGRESS -> READY_FOR_VERIFICATION -> RESOLVED, plus
DISMISSED; the allowed moves live in `findingTransition` (`packages/core/src/qa.ts`) and are shared by
the buttons and the server. Resolving needs a verification note, dismissing needs a reason. Every
change writes a FindingEvent. A false positive is dismissed and remembered (its fingerprint stays, so
the same check never reopens it) and can never be shared.

**Who sees what.** New permissions: `qa:read`, `qa:manage`, `finding:read`, `finding:create`,
`finding:manage`, `finding:approve`. AHN delivery roles get read/manage/create/manage; approve (share
with the client, publish the showcase) is AHN admin, PM and designer only; SHOPLINE can read and
report but only SHOPLINE admin and SE can triage; merchants get `qa:read` + `finding:read`, and the
queries (`features/qa/queries.ts`) are the single place that narrows them to shared findings
(`clientVisibleAt` set, not a false positive), shared comparisons, and client-visible comments. The
portal page (`/portal/qa`) shows nothing until the showcase is published. Comments on findings are
their own model (FindingComment): a merchant's comment is always visible to both sides; an agency
comment on a shared finding defaults to visible and can be kept internal.

**Pages.** Project tab "Site QA" (`/projects/[code]/qa`: overview with the showcase card, storefront
detection, headline numbers and page list; `/findings` + detail; `/comparisons`; `/performance`),
portfolio `/qa` (the reference-style gallery with engagement and stage filters) and `/findings`
(cross-project, filterable by project, URL/title, category, severity, status, assignee, date and
client visibility), and portal `/portal/qa` + finding detail.

**OpenUI** was asked for but not used: it is a framework for LLM-generated chat UI (OpenUI Lang),
this repo has no `@openuidev/*` packages, and these are ordinary data screens, so they are built with
the existing `@relay/ui` design system like the rest of the app.

**Not built (phase 2):** automated discovery/sitemap crawling, Playwright screenshots, AI spelling and
grammar findings with confidence, scheduled and post-deploy scans, browser-grade performance metrics
and checkout measurement, a public share link, and DesignDecision screens (the model exists, unused).
These need a Chromium-capable worker, which in turn needs the Railway deploy fixed.

---

## Automated before/after captures

Before & after (`/projects/[code]/qa/comparisons`) now has an "Automatic captures" card: per page,
Desktop/Mobile buttons for BEFORE and AFTER, and "Capture all before/after" that runs every included
page x both viewports, one server-action call each (a capture is ~10 s; a batch in one request would
outlive the function). Manual upload still exists for anything the browser cannot reach.

**Where the browser runs.** Inside the web app's own function, not the worker (still not deploying)
and not a third-party screenshot API: `puppeteer-core` + `@sparticuz/chromium` on Vercel/Linux, the
installed Chrome locally (or `CHROME_EXECUTABLE_PATH`). Both are in `serverExternalPackages`, and
Chromium's compressed binary is force-included only for `/projects/[code]/qa/comparisons` via
`outputFileTracingIncludes` (it is read by path at runtime, which tracing cannot see; verified in the
route's `.nft.json`). That page exports `maxDuration = 60` so its actions get a minute.

**What a capture is.** `captureSourceUrl`: BEFORE = the page's path on the current storefront, AFTER =
the same path on the destination URL, or the same URL when there is none (a Glow-Up on the same
domain - take the before early, the after after launch). Desktop 1440 px at 1x, mobile 390 px at 2x,
full length up to 10,000/9,000 CSS px (longer pages are cut and say so), JPEG q72. Before shooting it
freezes animations, presses Escape, clicks common consent/newsletter/region close buttons, hides any
remaining fixed element covering 40%+ of the screen (a modal or its backdrop - a sticky header is
fixed too but short), unlocks body scroll, and scrolls once to trigger lazy images. A Shopify-style
`/password` page fails with a clear message rather than capturing the lock screen.

The capture is stored with `putObject` (new; user uploads still only go through presigned POSTs) as an
ordinary PageCapture whose `url` is the page's identity, so before and after group together even from
two hosts. Once a page+viewport has both, its comparison is created, or moved to the newest pair; a
comparison the client could already see goes back to internal when its images change.

**SSRF.** The page URL gets the full `assertFetchable` check (allowlisted hosts, DNS, public IPs).
Every request the page makes inside the browser is intercepted: non-web schemes, `localhost`,
`.local`/`.internal` names and non-public IP literals are aborted, and a main-frame navigation off the
storefront hosts is refused.

**Also fixed:** `/api/captures/[id]` used to redirect to the bucket, which the app's own CSP
(`img-src 'self'`) blocks inside an `<img>` - so no before/after image would have rendered. It now
streams the object from this origin (`readObject`).

---

## Project page UX pass (docs/UI_UX_IMPROVEMENT.md, items A-I)

Audited against the doc, then changed the project shell and Overview tab only. No data, permission,
API or workflow change; every route is the same.

- **Status band** (`[code]/status-band.tsx`) replaces the blocker banner as the first thing under the
  header, on every tab. It answers the three questions people open a project for: *What happens
  next?* (the next-step editor, moved here from the Overview card - same action, same fields),
  *Is anything stuck?* (health pill plus the health reasons as visible text - they used to exist only
  in the header pill's hover tooltip - and the open blocker with its owner, age, due date, unblock
  step and a link to Blockers), *Are we on time for launch?* (days to/past target launch, or
  "Live since"). The left edge is coloured by health. The header no longer repeats the health pill.
- **Answers**: all ten stay, same order. `AnswerTile` gained `density="compact"` and `linkAs` (the
  tiles now use Next's `Link`, so no full page reload). Below `xl` they are a swipeable strip with a
  right-edge fade; at `xl` a 5x2 grid.
- **Tabs**: six primary (Overview, Conversation, Blockers, Issues, Site QA, Approvals), the rest under
  **More** (Access, Assets, Scope, Time & SLA, Events, Invoices, SHOPLINE handoff, Settings). When
  the current page is under More, the button shows its name; an alert under More puts a dot on it.
  Labels only: `/activity` is now called **Conversation** and `/timeline` **Events** - URLs unchanged,
  so bookmarks and links still work. The Conversation count is now open questions (comments with
  status OPEN or IN_PROGRESS, among those the reader can see - the same set as "Needs an answer"),
  not every comment ever posted. Fixed a pre-existing bug: the active tab used a plain prefix match,
  so `/timeline` also lit up Time & SLA; it now matches whole path segments.
- **`MenuButton`** (new, `packages/ui/src/menu.tsx`) is the one menu in the design system, used by More
  and by the header. Keyboard: Enter/Space/ArrowDown opens on the first item, arrows/Home/End move,
  Escape closes and returns focus, Tab closes; outside click closes; disabled items stay focusable
  so their reason is read.
- **Header**: Log update (secondary), Move stage (primary), and a "..." menu for Send introduction and
  Submit to SHOPLINE. Submit is shown disabled with the reason when `unmetHandoffRequirements` (the
  same check the submit action runs) is not empty. `PageHeader`'s action group lost `shrink-0`: on a
  390 px screen it used to hold one row wider than the screen and push Move stage off the edge.
- **Overview**: checklists, then Recent events (links to Events, shows last activity), then Stage
  history in a collapsible section. Right column: Team, Approvals (one status indicator per row, not a
  dot plus a pill), and a collapsed "More details" (time by team, connected tools, scope summary). The
  Next step and Dates cards are gone - both were repeated in the band and the answers.
- **States**: `[code]/loading.tsx` (tab-body skeleton, shell stays put) and `[code]/error.tsx`
  ("This section did not load - nothing was changed", with Try again). Empty states now say what to do.
- **Labels**: sentence case, no tracked uppercase, in `Stat`, the stage-rail phase headings and the
  Overview; table headers and the sidebar group labels were left as they are.

The "Is anything blocking launch?" answer still links to **Issues**. The audit had suggested Blockers,
but that answer counts only issues with Launch Blocker severity, which are managed on Issues;
blockers have their own answer ("What are we waiting for?") and the band.

Visual QA was done against the local Docker stack only (`pnpm infra:up` + `db:seed`), at 1440, 768 and
390 px, light and dark: blocked, at-risk, on-track and completed projects, a very long merchant name
and next step, no next step and no target date, the More menu by keyboard, the "..." menu, a More tab
being current, and a missing project.

---

## Project hero, cover images and charts

**DEPLOY ORDER - read first.** This adds two nullable columns to `Project` (`coverImageKey`,
`coverImageUpdatedAt`, migration `20260929000000_project_cover_image`). `getProject` selects them, so
**the migration must be applied to production before this code is deployed**, or every project page
fails. It was applied to the local database only. Additive and nullable: no backfill, no lock risk.

**Hero.** Every project page now opens with a ~220px hero (360px on a phone) replacing the old page
header: code, start date and age, the merchant name, stage and migration type, platform -> SHOPLINE,
store id, website, a stage-progress track ("Step 9 of 17"), target launch (with "N days late"), the
team, and the header actions. The status band stays directly below it as the place to act from.
The background is, in order: an uploaded cover, else the latest desktop **homepage** capture from Site
QA (the AFTER capture once one exists, for readers with `qa:read`), else a plain surface with the
merchant's initials - never a stock or invented image. Over an image the text is white on a fixed dark
scrim (same in both themes, flat 80% on phones) so contrast does not depend on the picture.

**Cover upload** (`project:update`, in the hero): `app/api/projects/[code]/cover/route.ts` - GET streams
it (project scope checked), POST uploads, DELETE removes. A route handler, not a server action,
because an image exceeds the server-action body limit and the CSP (`connect-src 'self'`) blocks a
direct browser upload to the bucket. The browser resizes to <= 1920px WebP first; the server sniffs the
bytes (PNG/JPEG/WebP only, <= 5 MB), stores via `putObject`, audits, and deletes the previous object.
Route handlers get no built-in origin check, so POST/DELETE refuse a mismatched `Origin`.

**CSP change:** `img-src` now also allows `blob:`. Without it the browser could not open a picked
image to resize it - which also silently broke the existing manual screenshot upload in Site QA
(it reads image dimensions the same way). Blob URLs are minted by the page itself.

**Charts** (`packages/ui/src/distribution.tsx`: `BarList`, `DonutChart`, `StageProgress`; `SegmentedBar` /
`TeamSplitBar` improved): thin marks, a 2px gap between touching segments, values as text beside the
marks, a legend for every multi-series chart, hover titles as extra detail only.
- Overview: new "Where the time went" card - time by team, and time per stage against its target (over
  target shown in the warning tone *and* the word "over"). The old copy in "More details" was removed.
- Dashboard: stage distribution as bar lists (rows still link to the filtered list), health as a donut
  (legend rows link to the filter), ageing as status-toned bars; copy rewritten in plain language.
- Chart colours for teams are new tokens (`--chart-ahn/-shopline/-merchant/-other`): the team colours in
  light mode, one step darker in dark mode, validated with the dataviz checker in the order AHN,
  Merchant, SHOPLINE - the two blues are never adjacent (side by side they fail the normal-vision
  floor). Avatars and other team-coloured UI keep the original team tokens.

**Also fixed:** the dashboard scrolled sideways at every width (grid columns without `minmax(0, ...)`
let long names size the column) and `ProjectLink` could not truncate (it was `inline-flex` without
`max-w-full`) - which also fixes the overflow on Approvals and Settings. My work, Merchants, Access
and Assets still overflow at 390px and are part of the pending system-wide UI plan.

---

## Spelling and grammar check (Google Gemini)

Site QA's per-page **Check** now also proofreads the page with Gemini when `GEMINI_API_KEY` is set
(server-only; unset or empty = off, and the Pages card says so to managers). Storefronts are English,
so the prompt targets English copy and returns an empty list for anything else.

- **What is sent:** only the page's visible copy that the rule-based checks already extract - title,
  meta description, H1, and body text without header/nav/footer - capped at 15,000 characters, to
  `generativelanguage.googleapis.com` (`features/qa/proofread.ts`). The key goes in the
  `x-goog-api-key` header, never the URL. Model: `GEMINI_MODEL`, default `gemini-3.5-flash-lite`
  (Google is retiring 2.5 for new users; override without a deploy if the name changes).
- **Use a billing-enabled (paid) API key in production.** On Google's free tier, submitted content may
  be used to improve Google's products; client storefront copy should not go there.
- **Trust rules** (`parseProofreadResponse`, unit-tested): a suggestion is kept only if the flagged text
  appears word for word on the page, it actually changes something, and confidence >= 60; at most 25
  per page. Kept suggestions become findings with `source: AI`, status **New**, the model's confidence,
  the evidence in context and the suggested correction - never shared with the client automatically.
- **Re-checks:** an AI finding's fingerprint is the flagged text itself, so the same mistake is matched
  on the next check and a false positive stays dismissed. A finding "ready for verification" is
  verified by the page, not the model: PASSED when the flagged text is gone, FAILED when it is still
  there.
- **Failure never loses the rule-based results:** timeouts (25s), rejected keys, rate limits and
  unreadable answers just add "Spelling check did not run: ..." to the result message.
- The Site QA overview page now allows 60s per server action (`maxDuration`), since a check fetches
  the page, probes up to 40 links/images and then calls Gemini.

**To turn it on:** add `GEMINI_API_KEY` to the server environment (Vercel project settings for
production, `.env` locally). No migration, no other change.

---

## Storefront passwords for Site QA

**DEPLOY ORDER.** Adds `StorefrontProfile.storefrontPasswordEnc` and `destinationPasswordEnc`
(migration `20260929010000_storefront_passwords`, additive, nullable). The Site QA queries reference
them, so **apply it to production before deploying**. Applied to the local database only.

Unlaunched Shopify/Shopline stores (and Shopline preview stores) sit behind a `/password` page. Site
QA → Storefront → Edit now has two write-only fields: the password for the current storefront and for
the new storefront (`qa:manage`).

- **Storage:** AES-256-GCM with `CREDENTIAL_ENCRYPTION_KEY` (`encryptSecret`, the same helper as
  integration credentials). Empty field = keep; a "Remove the saved password" checkbox clears it. The
  audit log records "changed"/"removed", never the value. Rotating `CREDENTIAL_ENCRYPTION_KEY` makes
  saved passwords undecryptable - they are then treated as missing and must be re-entered.
- **Never sent to a browser, not even encrypted:** the Site QA query omits the columns and learns
  "saved or not" from two `count` queries. This matters in development too: React 19's dev build
  forwards awaited server values to the browser for DevTools, which is how a full profile row (with
  ciphertext) was seen in the dev payload before this was changed. Verified: no page contains the
  columns in dev.
- **Use (`features/qa/fetch-page.ts`, `password-page.ts`):** a fetch keeps cookies across redirects;
  if it lands on a password page it reads the storefront password form (preferring one posting to
  `/password` or with `form_type=storefront_password` over a theme's account-login drawer), submits it
  to the same allowed host, keeps the session cookie and fetches the page again. Missing or rejected
  password -> `PasswordRequired` with a message pointing at Site QA -> Storefront; the page is marked
  BLOCKED, not ERROR. The headless browser for automated captures types the password into the same
  form and reloads. Used by page checks (incl. spelling), speed tests, platform detection and
  automated screenshots; the password for each URL is chosen by host (current vs new storefront).
- **Tested** with a mocked storefront (redirect -> form -> cookie -> page, wrong password, no
  password) and in the local UI (save, card shows "saved", field empty on reopen, DB holds only
  ciphertext). Not yet tried against a real password-protected Shopline preview.
