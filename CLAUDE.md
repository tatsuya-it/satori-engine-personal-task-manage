# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project status

This repository currently contains **only planning documents** — no application code has been written yet
(no `package.json`, no `src/`). Treat any work here as either (a) refining the docs under `docs/`, or
(b) scaffolding the application described by those docs for the first time. Do not assume a Next.js app,
Prisma schema, or test suite exists until you've verified it with `ls`/`find` — these instructions describe
the *planned* architecture, not code you can currently run.

## Repository layout

- `docs/requirements/manage_app_req.md` — requirements definition (v1.0, confirmed/確定). Why/What/How
  structure: background & KPIs, MoSCoW user stories, MVP feature scope, non-functional requirement
  checklist, open decisions log with a full history of what's been confirmed.
- `docs/design/data_model_and_screen_flow.md` — design doc (v0.1) derived from the requirements: ER diagram,
  constraints/indexes, derived (non-stored) values, state transitions (Mermaid), screen list, and navigation
  flow (Mermaid).
- `Dockerfile` / `compose.yaml` — a sandbox container (Node 20 + Claude Code CLI) that bind-mounts the repo
  at `/workspace` and exposes port 5173. This is for local development only; it is not the production
  hosting target (see below).

When asked to work on "the app," read both docs under `docs/` first — the design doc supersedes the
requirements doc on data-model/schema details, but the requirements doc is the source of truth for product
scope (MoSCoW priorities, non-goals in §2.5) and confirmed decisions (§6).

## Planned architecture (not yet implemented)

The requirements doc (§3) specifies the intended stack — use this when scaffolding:

- **Next.js (App Router) + TypeScript (strict)**, React Server Components with Client Components only
  where interactivity is needed (habit checks, counters).
- **Auth.js (NextAuth)** with the Google provider — Google Workspace OIDC only, no password auth.
- **PostgreSQL** via **Prisma**.
- **Zod** for all server-side validation.
- Styling: Tailwind CSS + shadcn/ui. Data fetching: Server Actions + TanStack Query with optimistic updates.
- Tests: Vitest + Testing Library (unit), Playwright (E2E). Hosting target: Vercel (the Docker setup here is
  local-dev-only, per §6 of the requirements doc).
- PWA: Web App Manifest + Service Worker (e.g. Serwist).

## Domain rules that must hold in any implementation

These are confirmed decisions (not open questions) from the design docs — violating them is a correctness
bug, not a style choice:

- **Auth is domain-restricted**: verify the ID token's `hd` (hosted domain) claim and `email_verified`
  **server-side** on every login; the `hd` OAuth param is a UI hint only and must not be trusted alone.
  Identify users by Google's `sub` (via `Account(provider, provider_account_id)`), never by email.
- **Owner checks are mandatory on every query.** `Habit`, `Task`, `RecurrenceRule` carry `user_id` directly.
  `HabitLog` deliberately has **no `user_id` column** — ownership must be checked by joining through
  `Habit.user_id`. Any query touching `HabitLog` without that join is an IDOR bug.
  (See data model design doc §1.2/§4, decision #2.)
- **Dates are user-timezone-local, not UTC.** `Task.due_date` and `HabitLog.log_date` are stored as `date`
  (no time/zone conversion) in the user's timezone; only `created_at`/`updated_at`-style timestamps are UTC.
  "Today" boundaries, streaks, and overdue checks must use the user's TZ, never server UTC (R4 in the
  requirements doc).
- **`HabitLog` is idempotent per day**: `UNIQUE(habit_id, log_date)`, upserted — check-type habits toggle
  0/1, count-type habits accumulate (never below 0). Don't model this as an append-only log.
- **No history table for habit config changes.** Changing a habit's target/frequency recalculates past
  completion rates under the *current* settings; there is no `HabitRevision`. Don't add one speculatively.
- **Recurring tasks regenerate on completion**, not on a schedule — the next `Task` instance is created in
  the same transaction as marking the current one `done`. An overdue, never-completed task does not spawn a
  successor.
- **Habits and Tasks are presented as fully separate concerns**: no streaks/completion-rate UI for tasks,
  and no shared "progress" semantics beyond the Home screen's combined daily view.
- **No admin/operator data access.** There is intentionally no admin UI and no "view any user's data" path
  — don't add one. Employee offboarding deletion is a manual, logged, out-of-band script (`DeletionLog`),
  not an in-app admin action, and `DeletionLog` has no FK to `User` (it must survive the user's deletion and
  must not retain personal data — only a salted hash of `sub`).
- **Phase boundaries matter**: `ReminderSetting`, `PushSubscription`, `Tag`/`TaskTag` are in the ER diagram
  for forward-reference but are explicitly **out of the Phase 1 (MVP) migration**. Don't implement or
  migrate them unless the task is scoped to Phase 2/3.
- Out-of-scope for the foreseeable future (requirements §2.5): team/sharing features, native mobile apps,
  external calendar/health integrations, non-Google auth, gamification, AI-driven scheduling, i18n (beyond
  keeping strings externalizable), billing.
