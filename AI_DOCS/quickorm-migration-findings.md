# QuickORM migration findings ledger

Bugs found while migrating Test2-Harness-UI (and the companion branches) to
DBIx::QuickORM, what happened to each, and what waits on the owner. See
`AI_DOCS/2026-12-02-quickorm-migration.md` for the shape of the work and
`RULINGS.md` for the decisions.

Branches: Test2-Harness-UI `quickorm`, Test2-Harness `quickorm` (1.x),
Test2-Plugin-UUID `uuid7`, DBIx-QuickDB `dbd-interchange`, DBIx-QuickORM
`yathui`.

## Owner decisions pending

None.

## Ruled

Closed on 2026-12-09, when the owner ended the Percona site investigation:

- The event poll indexes: new databases get the site's
  `events (job_key, nested, event_ord)`, and `(job_key, insert_ord)` stays
  optional. RULINGS.md, "job page and run filter indexes follow the Percona
  site".
- The run list filter indexes: `runs (user_id, run_ord)` and
  `runs (pinned, run_ord)` are in the default schema, `run_fields (name, raw)`
  stays optional (the common machine tradeoff). Same ruling.
- The sweeper's `events (job_key, has_binary)` index is not added. Revisit if
  sweeps are slow.
- Date range statistics rely on `runs (project_id, added)`, which new
  databases have and `report_indexes/` adds. The site confirms after it
  migrates.

The items this ledger listed as pending, by their old number, and where each
was settled. Titles are RULINGS.md entries unless a repository is named.

- 1, 2: "destructive web actions stay unguarded for now".
- 3: "cookie-less requests still create sessions" and "only full sweeps
  delete sessions".
- 4: "deletes run in a transaction, and the primary email stays".
- 5, 7, 35, 36: "web output changes, failure APIs, and a run pager".
- 6: "browsers see an error id, not the error".
- 8: "a duplicate upload writes nothing" and "importer: claims, duplicate
  uploads, and failed polls".
- 9: "legacy API keys need no upgrade".
- 10, 11, 31: "times are stored in UTC and shown in the viewer's zone".
  DBIx-QuickORM also documents that a MySQL session always runs in an explicit
  zone (yathui flag walk, 2026-12-04).
- 12: "Sync copies the summary, by design".
- 13: "live views poll instead of holding a stream open".
- 14, 15, 19, 20, 39: "smaller calls" (items 1, 4, and 11).
- 16, 17: "sweeper commits per job group". The index is not added (see "Ruled" above).
- 18: "no per-thread reseed in Test2-Plugin-UUID".
- 21 to 30, 32, 41: "QuickORM rulings the UI follows", recorded in full in
  DBIx-QuickORM's RULINGS.md. Item 24 is "smaller calls" item 2.
- 33, 34: DBIx-QuickDB flag walk (2026-12-04), commits a0c0d95 and 7ad39bd on
  its `dbd-interchange` branch.
- 37, 38: "job status order, and run numbers on SQLite".
- 40: "importer: claims, duplicate uploads, and failed polls".

## Pre-existing, noted

- CPANImporter has no caller, and stays ("smaller calls" item 9).
- QuickORM: `audit-test-layout` TLY200 for `Map/Table.pm`, and
  `audit-methods-not-functions` flags `_query_raw` in Connection.pm.

## Fixed (master bugs and migration regressions)

Each is its own commit on the named branch unless it fell out of the move.

- Sweeper SQL injection through the interval. Cutoff now bound.
- Sweeper deleted jobs before the coverage that refers to them.
- Sweeper on databases built before the ON DELETE rules (regression of the
  migration, now explicit deletes on one path). `subtests => 0` never cleared
  `reporting.event_id` on nested subtest events.
- `yath-ui-sweeper.pl` took the password as the interval.
- Sync: `jobs.fields` on PostgreSQL, inner joins dropping jobs without a test
  file, run-level reporting, coverage without a manager, reporting `run_ord`
  from the source, column names from input JSON, rolled-back id caches,
  swallowed import errors.
- Dumper paged without ORDER BY. Loader duplicate detection matched MySQL text
  only, loaded email in parallel with users, and left PostgreSQL identity and
  SQLite rowid counters behind.
- Relationship-name collisions (`job_key`, `owner`) that crashed Lookup,
  Interactions and Project on MySQL and fetched rows per call on PostgreSQL.
- `get_all_fields` dropped every extra selected column (field `data` flags,
  orphan flags, prefetch).
- MySQL inserts that omitted the primary key failed (email, verification
  codes, projects, log files, CPAN importer).
- MySQL retry coverage cleanup bound a UUID object and matched nothing.
- `Stream.pm` precedence bug ignored the job stream's order. Stream cursor
  re-sent items about n²/2 times, missed runs added in the same second, and
  died when a stream started empty. A closed client kept the stream polling.
- `/event/:id/events` 500 on PostgreSQL, last subtest of a job 404, wrong
  subtest range at a shallower level.
- Project stats: global "last N runs", end date excluded, average time per
  job used the run total, user summary assumed three ordered groups, selected
  users with no runs showed every user.
- `durations` and "last N runs" were not limited to the project.
- `/coverage/<p>/<user>` 500 on PostgreSQL (reserved alias), interactions 500
  on PostgreSQL (INTERVAL syntax), requests without a User-Agent 500, uploads
  without a run id failed, a failed email insert still sent a code,
  `is_primary`/`address` methods that never existed.
- Resources: stale run status kept the stream open 10 minutes, batches not
  scoped to their run or host.
- `/files` `last_run_stamp` off by the UTC offset.
- `find_job` dropped its limit. `vague_run_search` died on undef project and
  mutated the caller's query. `Job::normalize_to_mode` called a relationship
  on a result set.
- Help text: `yath recent --max`, `duration_limit` default. ImportModes had no
  `$VERSION`.
- Migration regressions caught by the golden comparison: runs by id required
  `complete`, lost 404 messages, fractional job times.
- Test2-Plugin-UUID: swapped SYNOPSIS, `:` backend prefix, wrong env var name,
  undocumented exports, Data::UUID::MT converters needing UUID::Tiny.
- DBIx-QuickDB: requested `dbd_driver` ignored, `QDB_PERCONA_DBD` ignored.
- DBIx-QuickORM: temp table collate hashref in SQL, SQLite `bind_limit` 999,
  a refused rollback leaving a dead frame, a cancelled async statement left
  active, `rollback()` clearing `$@` (introduced and fixed on the branch).
- `yath recent` over HTTP ignored `--max`. The unused
  `/project/:id/:n/:count` route is gone. Resources accepted `global`, which
  listed every run's batches, with a 404 naming the wrong ids.
  `Util::Errors` (unused) is deleted. UIDB wrote the run status from DESTROY
  during global destruction, now from an END block for unfinished runs.
- The upload's duplicate run check missed a run an old MySQL install stored,
  named by the id it showed then. It now retries with the legacy id like the
  other lookups.
- Walk 3 (2026-12-03, see `RULINGS.md`): field lists had no ORDER BY, so
  their order differed by database (now name, then id). `/recent` still sent
  the old `added` format (now ISO, and `yath recent` shows local time). A job
  view sent every event in one response (now pages of 1000). A resources page
  whose batches were swept got a 400 and polled forever (now 404, and it
  stops). The run pager lost its page on reload (now in the URL). Project
  stats date ranges used UTC days (now the viewer's zone).
