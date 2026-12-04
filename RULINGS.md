# RULINGS.md

Decisions this project's owner has already made. A recorded ruling stands
until the owner changes it.

Read this file when a decision is in front of you, not for general context.
When new evidence suggests a ruling needs revisiting, flag it for the owner
rather than acting against it.

Newest first. Each entry gives the date, what was ruled, and enough evidence
for the next reader to judge whether the situation has changed.

---

## 2026-12-02 — UUIDs: plain storage, v7 everywhere, legacy lookup fallback

**Ruling: stored UUID bytes are never rewritten and the MySQL byte reorder is
dropped. Every UUID is stored and read in plain order (QuickORM's UUID type).
Old MySQL rows therefore show a different id string than before. Lookups by an
id from outside (URLs, yath output, API keys) that miss retry with the legacy
reorder transform, behind a config toggle that installs turn off once their
retention window has passed. No mapping table and no data migration.**

New ids are v7. The whole Test2 chain the owner maintains prefers v7:
Test2::Util::UUID (Test2-Plugin-UUID) and Test2::Harness::Util::UUID use the
`UUID` module's v7 generator whenever it is installed. Test2-Plugin-UUID has a
built-in pure-Perl v7 generator it uses otherwise, depends on no UUID module,
and only recommends the others. yath and yath-ui require `UUID` (with the right
version) for the faster v7 generation.

Evidence: the reorder existed for InnoDB key locality with v1 ids, which v7
gives on its own. Reading old bytes in plain order keeps them in their stored
order, so old rows keep their locality. yath 1.x generated run, job, and event
ids with Data::UUID (v1), which stored plain would scatter inserts, hence the
chain-wide move to v7.

Rules out: a migration rewriting UUID columns, a legacy-id mapping table, and
keeping the reorder as the storage format.

Revisit if: an install needs old id strings to stay canonical, or old v1
clients degrade a large MySQL install (then consider UI-generated v7 keys
with the client id in a separate column).

---

## 2026-12-02 — the DSL defines the schema, generated SQL is committed

**Ruling: the ORM's DSL is the only definition of the schema. The SQL for
each dialect is generated from it with `qorm-generate-sql --pretty` and
committed under `share/schema/`, and a test fails when a committed file
drifts from the DSL. `share/schema/changes/` stays hand-written upgrade SQL.**

Evidence: admins create databases by hand, reviewers see schema changes as
SQL diffs, and metacpan shows the generated files.

Rules out: deleting the generated files, and hand-editing them.

---

## 2026-12-02 — supported databases and drivers

**Ruling: the UI supports PostgreSQL, MySQL, MariaDB, and SQLite. A Percona
8.x install is a known target, so Percona 8.x is tested as MySQL. The MySQL
family connects only through DBD::MariaDB. DBD::mysql is no longer used, and
existing `dbi:mysql:` DSNs are not remapped: upgrading installs change their
configuration to `dbi:MariaDB:`.**

Rules out: DBD::mysql, remapping old DSNs, and dropping SQLite or Percona
from the test matrix.

The upgrade comes with a migration guide covering every change an install
must make, including moving its configuration to DBD::MariaDB. QuickDB's
MySQL-family drivers are fixed upstream (DBIx-QuickDB) so any of DBD::MariaDB
and DBD::mysql works where asked, rather than worked around only here.

---

## 2026-12-02 — ORM layout, no compatibility shim

**Ruling: the ORM is `Test2::Harness::UI::ORM`, with one table class per
table under `Test2::Harness::UI::ORM::Table::*` (each holding its schema,
scan overrides, and row methods). The DBIx::Class `Schema` tree is removed and
`Config->orm` replaces `Config->schema`, with no compatibility shim. Instead
the dist ships an upgrade guide for people and a skill for AI agents that
must update code written against the old database API.**

Rules out: a DBIC-emulating shim, and tables directly under the ORM
namespace.

---

## 2026-12-02 — raw-DBI paths move to the ORM, measured on a large database

**Ruling: Sync, Dumper/Loader, the controller aggregates, bulk inserts, and
the other raw-DBI paths move onto QuickORM. Sync writes string UUIDs only and
old sync and dump files are not read. Paths that were moved to raw DBI for
speed (Controller/Project.pm aggregates in 742e532e, RunProcessor
populate_bulk in de122847) must keep the same SQL shape, or stay as portable
raw SQL with the reason given, and are measured against a large Percona
database with a benchmark kit and agent instructions shipped in the branch.
The kit only reads from a real database and writes only to scratch databases
it creates.**

Rules out: reading old sync or dump files, and porting the speed-critical
paths without measuring them on a large Percona dataset.

---

## 2026-12-02 — efficiency audit limits

**Ruling: the audit changes code freely as long as the HTTP and JSON
interface to browsers and yath clients stays the same. Schema changes are
additive only (indexes, widened columns): they go into the DSL for new
databases and into optional per-dialect upgrade SQL under
`share/schema/changes/`, and the code must still work, only slower, without
them. Destructive schema changes and user-visible behavior changes are
implemented only when they fix a clear bug, and are otherwise listed for the
owner.**

Rules out: required schema migrations, and silent behavior changes made in
the name of efficiency.

---

## 2026-12-02 — verification for the QuickORM migration

**Ruling: the migration is verified against every database set (SQLite,
PostgreSQL 10+, MySQL 8.0/8.4/9.7, Percona 8.0/8.4, MariaDB 11.8+) with schema,
drift, import, route smoke, existing-database (master-built MySQL and
PostgreSQL databases opened by the new code, including legacy id lookups), and
a golden comparison of every JSON route against master's output for the same
data. The demo logs under `demo/` drive an internal `xt/demo/` set that is
never distributed. Shipped tests use small fixtures of their own.**

Rules out: treating new tests that only agree with the new code as proof of
the migration.

---

## 2026-12-02 — the UI builds against DBIx::QuickORM master

**Ruling: the new UI code depends on DBIx::QuickORM master, and QuickORM is
released before the UI. QuickORM bugs and small missing features found along
the way are fixed in QuickORM itself (on a branch that follows that
repository's rules, merged to its master once its suite passes) rather than
worked around here. New QuickORM features that are design calls are listed
for the owner, with a UI-side workaround meanwhile.**

Rules out: building against the CPAN release, and long-lived workarounds for
QuickORM bugs.

---

## 2026-12-03 — destructive web actions stay unguarded for now

**Ruling: any logged-in user may still delete, cancel, or pin runs, delete
fields and coverage, and trigger the sweeper (including through `GET
/sweeper/:count/:units`), as on master. This is a known situation to be fixed
later, not part of the QuickORM migration.**

Rules out: adding role, ownership, or permission checks, or making the sweeper
POST-only, in this branch.

Revisit if: the owner schedules the authorization work, or an install reports
an accidental or malicious delete.

---

## 2026-12-03 — importer: claims, duplicate uploads, and failed polls

**Ruling: `RunProcessor` does not set an already-claimed run back to
`pending`, so two importers cannot both import one run. Uploading a log whose
run already exists answers 409 ("run already exists") without creating a
broken run. The importer warns and keeps polling after a failed poll, but dies
after 30 consecutive failures, so a lost connection recovers within one poll
while a persistent fault still stops the process.**

Rules out: the importer dying on its first failed poll, and warning forever.

Revisit if: 30 polls (about 30 seconds) proves too short for real database
failovers, or too long for operators.

---

## 2026-12-03 — sweeper commits per job group

**Ruling: the sweeper commits after deleting each job group's events, before
deleting the jobs, instead of holding one transaction per run. A failed sweep
can leave a run partly swept, and the next sweep finishes it (master had no
transaction at all). Event rows with binaries are found from `binaries` with a
join instead of reading every event. An `events (job_key, has_binary)` index is
left to the large-database measurement.**

Evidence (Percona 8.0, 6 large runs): in one transaction the jobs DELETE's FK
check walked every delete-marked event, 10.3 s against master's 0.4 s on a
20 MB buffer pool. Committing first made it 12 ms. Letting the jobs delete
cascade instead was rejected because databases built before the 2026-04 ON
DELETE rules lack the cascade.

Rules out: per-run sweep atomicity, and relying on the events cascade.

---

## 2026-12-03 — times are stored in UTC and shown in the viewer's zone

**Ruling: every new time is stored as UTC on every database: MySQL and
MariaDB sessions run in UTC (their columns are TIMESTAMP instants), PostgreSQL
sessions and written times are UTC, SQLite is UTC. Times are built from yath's
epoch stamps, so the writing machine's zone never matters. The JSON carries
times as unambiguous UTC, and the browser shows them in the viewer's own zone
with a zone label. No database changes are made. Old rows stay as they were
written: on MySQL they are the instants master produced, on PostgreSQL they are
read as UTC from now on.**

Evidence: the owner's install has viewers and test machines in ET, PT, CT, and
Japan, a database server that may not be in UTC, and realtime uploads. Master
wrote each machine's local wall clock and showed every viewer one zone, so
times were wrong for most people. With UTC everywhere, cross-dialect Sync and
dump copies of new data line up without a format change.

Rules out: storing the UI host's zone (the 2026-12-02 time zone work),
converting columns to zone-aware types, a one-time data migration, and a
timestamp format change in sync and dump files.

Revisit if: old PostgreSQL rows written in a non-UTC server zone need to show
correctly.

---

## 2026-12-03 — web output changes, failure APIs, and a run pager

**Ruling: the owner confirmed the web output changes of the migration (the
removed `/query/{versions,categories,tiers,builds}` routes, orphan events as
master showed them with a correct flag, the project stats query shapes, field
`data` flags, and 400/404 in place of several 500s). The coverage route's 405
for an unknown run becomes 404. The routes used to debug nightly failures
(`/failed/...`, `/files/...` with `:idx` offsets, `/rerun/...`, `/recent/...`)
must keep their paths, parameters, and output shape. Run views (all runs,
project, user) gain a pager: the run stream takes `before=<run_ord>` (and
`count`) for one page of older runs without live polling, and the run table
gets Older and Newer controls, live updates only on the newest page.** (The
later entry "paged event polls, resource polls stop, run pages in the URL"
changes how the pages are named.)

Rules out: changing the failure API routes or their output shape.

---

## 2026-12-03 — live views poll instead of holding a stream open

**Ruling: the long-lived streaming responses (`/stream/...` held open up to 30
minutes, polling the database every 0.2 s in the server) are replaced by short
JSON requests that return what changed since a cursor (new items, changed
tracked items, and the new cursor). The browser polls: run lists and a run's
job list every 15 seconds, the live output of one running test every 2
seconds, and it stops polling once everything shown is complete. There is no
30-minute limit. The old streaming endpoints are removed (nothing outside the
UI's own code uses them). The web durations route and the coverage stat keep
their current unbounded defaults until real data says otherwise.**

Evidence: each open view held a Starman worker for up to 30 minutes, so ten
open tabs used every worker of `yath ui`, and kept per-tab state in a process.

Rules out: server-held streaming connections, and server-side polling loops.

---

## 2026-12-03 — Sync copies the summary, by design

**Ruling: Sync copies the run, its jobs, top-level subtest results, fields,
reporting, and coverage, and nothing else (no other events, job output, log
files, `pinned`, or resources). That is the design: it keeps two datacenters'
databases in step every few minutes with what the next test runs and the
summary views need, while the full detail stays on the server that took the
upload. `skip` is the only toggle, and opt-in extras wait for a real need.
Sync's speed matters and is part of the large-database measurement. Both ends
must be upgraded together (or sync paused), since old sync files are not
read.**

Evidence: the owner's workplace runs dual-master Percona in two datacenters,
uploads locally because cross-datacenter yath uploads are slow, and syncs
every 10 minutes or so.

Rules out: copying full events, output, logs, or resources by default.

---

## 2026-12-03 — no per-thread reseed in Test2-Plugin-UUID

**Ruling: the built-in generator's `rand()` fallback gets no thread-id
reseed. A test (`t/uuid7_threads.t`) guards that threads make distinct ids,
and the POD says perl reseeds `rand()` in each new thread.**

Evidence: perl's `threads` module has reseeded `rand()` in every new thread
since threads 1.00 (perl 5.8.1), checked on 12 threaded perls. The walk's
premise, that threads share PRNG state, was wrong.

Rules out: adding the pid plus thread-id reseed.

Revisit if: a perl stops reseeding per thread (the test fails).

---

## 2026-12-03 — session hosts record their last day of use

**Ruling: a request writes its `session_hosts.accessed` time only when the
stored time is from an earlier day (UTC), so a session host is written at
most once a day and most requests write nothing.**

Evidence: the sweeper deletes sessions whose hosts were all last accessed
before its cutoff. Master never wrote `accessed` after the insert, so a sweep
logged out users whose session was older than the interval, even if they used
it that day. A write on every request was rejected for its cost.

Rules out: writing `accessed` on every request, and sweeping sessions by
creation time.

---

## 2026-12-03 — only full sweeps delete sessions

**Ruling: `sweep()` takes a `sessions` option. It defaults on for a full
sweep and off for a partial or named one (any kind of row kept, or a
`sweep_name`), which deletes sessions only when it asks for them.**

Evidence: partial and named sweeps can run with short intervals to trim run
detail, and deleting sessions on that interval would log users out.

Rules out: deleting sessions on every sweep.

The shipped `yath-ui-sweeper.pl` keeps coverage, so its sweep is partial. It
asks for sessions (`sessions => 1`), since it is the scheduled sweeper most
installs run.

---

## 2026-12-03 — a duplicate upload writes nothing

**Ruling: the upload checks for an existing run before it writes anything,
including the project the upload names, and answers 409 "run already
exists".**

The check runs before the insert, not as a lock. If two uploads of one run
race, the loser gets a 500 and its transaction rolls back, so no broken run
is left either way.

Rules out: creating the project of an upload that is then refused.

---

## 2026-12-03 — browsers see an error id, not the error

**Ruling: in a multi-user install outside dev mode, an unhandled error shows
the browser "Internal error (see server log, id ID)" and warns the full error
under that id. Rerun lookup errors and project stat errors keep the first line
of their message, without perl's " at FILE line N." and ", <FH> line N"
suffixes, since those messages are meant for the user. Single-user installs
and `T2_HARNESS_UI_ENV=dev` show the full error.**

Evidence: the full text exposed file paths, line numbers, and sometimes SQL.

Rules out: sending full error text to browsers of a multi-user install.

---

## 2026-12-03 — UIDB marks unfinished runs at program end

**Ruling: the UIDB renderer writes the run's status at `finish()`, which
yath 1.x calls at the end of every run that ends normally. For a run that
started but never reached `finish()`, as when an exception ends yath, an END
block marks it broken while the renderer is still whole, on a new
connection, and never from a forked child.**

Evidence: yath 1.x has no renderer hook for a run that ends with an
exception. DESTROY ran during global destruction, after the ORM could be
gone, and DBI's own END block can close the handle first.

Rules out: writing the run status from DESTROY.

---

## 2026-12-03 — field lists are ordered by name

**Ruling: run and job field lists (fetched with an IN list of run ids or job
keys) are ordered by name, then by field id, on every database. The poll
renders each set of runs or jobs in one batch.**

Evidence: the lists had no ORDER BY, so their order followed the query plan.
MySQL returned a job's fields by name through the `(job_key, name)` index only
while the key list was short, which is why the poll rendered 50 rows at a
time. Names are unique per run and per job, so the id only makes the order
total.

Rules out: leaving the order to the database, and batching to steer the plan.

---

## 2026-12-03 — /recent sends ISO times, yath recent shows local ones

**Ruling: `/recent` sends `added` as UTC ISO 8601 text like every other route.
`yath recent` formats it with one helper for both its HTTP and database modes:
the local zone with the zone's name, such as `2026-12-03 07:19am PST`. Text
that is not ISO 8601, from an older server, is printed unchanged.**

Rules out: keeping the old `added` format in `/recent`, and a second zone code
path in `yath recent`.

---

## 2026-12-03 — paged event polls, resource polls stop, run pages in the URL

**Ruling: event polls send at most 1000 events, with `more` set while events
are waiting, and the browser asks again at once until it has caught up. A
finished job's later pages keep to its top level events (`top`). A resources
poll whose `since` batch is gone (deleted by the sweeper) answers 404, and the
page stops and shows "This resource data was removed." The run pager
puts the page in the URL (`?before=<run_ord>` or `?after=<run_ord>`). The
server answers `after` with the page just newer than that run, newest first,
and `newer` says whether newer runs exist. A page with nothing newer is the
newest page, which polls live. The browser keeps no page history.**

Implementation: a finished job's later pages follow event order, since events
can be inserted out of event order. That was the implementer's choice, which
the owner confirmed on 2026-12-04.

Unchanged: resources poll every 2 seconds, a job view every 2 seconds while
the job runs and every 15 seconds otherwise, tables start unsorted, and the
run list's cursor.

Evidence: a job with many events was sent in one response. A resources page
whose batches were swept got a 400 on every poll and retried forever. The
pager kept its pages in the browser, so a reload or a link lost them.

Rules out: unbounded event responses, and a browser-side page stack.

---

## 2026-12-03 — project stats days in the viewer's zone, and two small calls

**Ruling: the project statistics request carries `tz_offset`, the browser's
`Date.getTimezoneOffset()` (minutes behind UTC), and a date range's days start
at midnight in that zone. Without it days are UTC days. The server refuses an
offset unless it is whole minutes from -1440 to 1440.**

Evidence: date ranges used UTC days, so a viewer west of UTC lost the evening
runs of the end day and gained the previous evening's.

Rules out: UTC-only day boundaries.

Revisit if: ranges across a daylight saving change matter. The offset is the
browser's current one, so the far end of such a range is off by an hour. An
IANA zone name would fix that.

Also ruled:

- The Loader writing into a SQLite database built with the old `run_ord` and
  `insert_ord` triggers is accepted with no fallback, since only unreleased
  builds made such databases.
- `Poll::_id` keeps its `lc`.

---

## 2026-12-03 — project stats end dates stay inclusive

**Ruling: a project statistics date range includes its end date, and the page
labels the end date "(inclusive)". No code change.**

Evidence: master's end date was exclusive. The migration's stats fix made it
inclusive, which is what the label already says.

Rules out: going back to master's exclusive end date.

---

## 2026-12-03 — event poll query plans are measured before adding indexes

**Ruling: the event poll queries (a running job's events after an
`insert_ord` cursor, a finished job's top level events after an `event_ord`
cursor, each with `LIMIT 1001`) and the job field query with one `IN` list
over every job of a large run are measured on the large Percona database with
the bench kit, with `EXPLAIN` and timing. Optional upgrade SQL
(`share/schema/changes/event_poll_indexes/`) adds `(job_key, insert_ord)` and
`(job_key, event_ord)` indexes on `events`, to apply only if the measurement
shows the problem. The default schema does not change.**

Evidence: MySQL may use the UNIQUE `(insert_ord, job_key)` index to avoid the
sort and walk the tail of the table, or scan `job_fields` for a long `IN`
list. Neither has been seen on real data yet.

Rules out: adding these indexes to the default schema before the
measurement.

Revisit if: the measurement shows a bad plan on real data.

---

## 2026-12-03 — QuickORM rulings the UI follows

**Ruling: these were decided for DBIx::QuickORM and are recorded in its
RULINGS.md. The UI follows them as listed.**

- `first()`, `last()`, and `all()` stay iterator reads. `one()` sends
  `LIMIT 1`. The UI calls `one()` where it wants one row.
- A `txn()` block whose transaction a disconnect ended croaks at its end, a
  refused rollback still ends the transaction, and `ping_after` costs about
  15 ns per `connection()` call. A failed ping on DuckDB or in-memory SQLite
  croaks, as documented.
- The UUID type writes text UUIDs in lower case, so the UI sets no format
  hint of its own.
- Arrays in `where()` render as `IN`, a handle as a `where()` value is a
  subquery, and binds deflate through `qorm_deflate()`. Untrusted nested
  structures must never reach `where()`.
- `insert_many()` splits statements by MySQL's packet size and takes
  `savepoint => 0`, which the UI's bulk insert uses inside its transaction.
  The finished map is not cached per process.

---

## 2026-12-03 — deletes run in a transaction, and the primary email stays

**Ruling: deleting a run and verifying an email each run in one `txn()`.
Deleting a run, by hand or by the sweeper, also deletes its `log_files` row.
Deleting an email first deletes its verification codes. Deleting the primary
email is refused with "Make another email primary first."** The owner
confirmed the primary email refusal again on 2026-12-04.

Evidence: master left a run's `log_files` row behind, and deleting a primary
email, or one with a verification code, failed on its foreign key.

Rules out: deleting the primary email and leaving the user without one.

---

## 2026-12-03 — cookie-less requests still create sessions

**Ruling: a request without the session cookie still creates a session row
and a session host row, as on master. The sweeper deletes sessions whose hosts
were all last used before its interval (see "only full sweeps delete
sessions"). There is no lazy session creation.** The owner confirmed this
again on 2026-12-04.

Evidence: a scripted call without a cookie, such as a yath upload, makes
about 2 rows. A CI that uploads 1000 logs a day adds about 2000 rows a day,
which the scheduled sweeper deletes once they are older than its interval.

Rules out: creating sessions only on login.

Revisit if: the session tables grow faster than the sweeper interval keeps
them.

---

## 2026-12-03 — legacy API keys need no upgrade

**Ruling: no install has API keys from an old MySQL release, and the known
deployments are single-user. Nothing is upgraded, and there is no
binary-bound legacy key lookup. The optional
`share/schema/changes/api_key_value/MySQL.sql` stays as it is, documented in
the upgrade guide.**

Evidence: legacy keys in a latin1 `VARCHAR(16)` column are found only after
that SQL widens the column.

Rules out: a binary-bound lookup for legacy keys.

Revisit if: an install reports old API keys failing after the upgrade.

---

## 2026-12-03 — job status order, and run numbers on SQLite

**Ruling: the job list orders status with a CASE in the enum's declared
order on every database. `run_ord` and `insert_ord` use QuickORM's plain
identity, which on SQLite numbers the column with a trigger from an
AUTOINCREMENT helper table, so a deleted run's number is never reused.**

Evidence: SQLite sorted the status enum alphabetically, and filled `run_ord`
from the rowid, which it reuses after the newest run is deleted.

Rules out: database-specific status order.

---

## 2026-12-03 — smaller calls

**Ruling: the owner settled these together.**

1. Each PSGI worker keeps one database connection for all its requests. Tests
   cover a connection lost between requests, inside and after the ping window
   and on the polling routes, and check one live connection per worker after.
   The owner confirmed this again on 2026-12-04. Measured on the smoke data,
   `/recent` went from 184 to 396 requests a second.
2. QuickORM gives a plain identity on a SQLite non-key column trigger
   numbering that never reuses a number. The per-dialect hash form, and its
   croak for a dialect with no entry, stay.
3. `yath-ui-sweeper.pl` keeps positional arguments.
4. Redundant indexes stay (`run_projects` is a prefix of `run_project_ord`,
   and `session_hosts_session` repeats its UNIQUE), since dropping them is
   destructive.
5. Test2-Plugin-UUID was to add the thread id to its `rand()` reseed key.
   This was superseded by "no per-thread reseed in Test2-Plugin-UUID".
6. `yath recent` over HTTP passes the count in the URL.
7. Resources no longer take the `global` id, and the 404 names the right
   ids.
8. The unused `:count` of `/project/:id/:n/:count` is dropped.
9. `Util::Errors` and Response `no_wrap()` are deleted. CPANImporter stays.
10. The UIDB renderer writes the run status at the end of the run, not from
    DESTROY (see "UIDB marks unfinished runs at program end").
11. Release order: DBIx::QuickORM, DBIx::QuickDB 0.000067, and
    Test2-Plugin-UUID 0.002012 are released before the UI, and
    Test2-Plugin-UUID before Test2-Harness. Test2-Harness keeps Data::UUID as
    a prerequisite until the new UI is released, since the released UI calls
    `UG()`.

---

## 2026-12-04 — run list filters

**Ruling: the run lists (all runs, a project's, a user's) get a filter bar
with four type-ahead multi-selects, user, project, machine, and branch, and
two dates, from and to. An empty selector means any value. Machine is the run
field `sys`, matched on `raw` (the full hostname) and shown by `details` (the
short name), and branch is the run field `git`, matched on `raw`. The values
the plugins write when they find nothing (`system info`, `HEAD`) are never
offered. Dates are days in the viewer's zone, sent as `tz_offset` as project
stats does, the end date is inclusive, and either date works alone. Every
filter is in the query string, and changing one goes to the newest page.**

Design:

- A project or user page has its own name in that selector.
- Clicking an empty selector offers up to 20 values from the newest 500 runs,
  newest first. Typing asks `/filter/options/:kind?q=` for up to 20 matches:
  user and project names anywhere in the name, ignoring case, machines and
  branches at the start of `raw`.
- The server side is a generic run field filter (name, raw in a list), used
  only for machine and branch.
- Dates become `run_ord` bounds through two lookups on `runs.added` (the first
  run added on or after the start of the from day, the last added before the
  end of the to day), and the list pages by `run_ord` as before.
- The widgets are the shipped jQuery UI autocomplete and a small chip widget,
  with no new dependencies.
- Optional upgrade SQL (`share/schema/changes/run_field_filter_indexes/`)
  adds a `run_fields (name, raw)` index (`raw(191)` on MySQL and MariaDB) and a
  `runs (user_id, run_ord)` index, to apply only if the bench kit's
  measurement shows the need.

Implementation: the PostgreSQL index is partial (`WHERE name IN ('sys',
'git')`), since a btree entry cannot hold a long `raw` of another field. That
was the implementer's choice, which the owner then adopted (below).

Added the same day, after review:

- The bar collects changes. An Apply button shows once anything changed and
  applies them with one reload. Enter in an empty selector or a date box also
  applies. Dates no longer reload on their own.
- While a machine or branch filter is set, each poll checks the newest 50
  matching runs at or below the cursor again, so a run whose `sys` or `git`
  field arrived late shows within one poll. The browser updates rows by id,
  so nothing is shown twice.
- The PostgreSQL index is `(name, raw text_pattern_ops) WHERE name IN ('sys',
  'git')`, so the prefix search uses it under any collation.
- Branch suggestions and searches leave out values of exactly 40 or 64 hex
  digits (shas). The server reads three times the limit to still offer up to
  20. A sha in the URL still filters.
- In a selector, Enter with typed text picks the exact match, or else the
  first suggestion. Tab never picks, and the first suggestion is not
  highlighted on its own (the autocomplete's `autoFocus` stays off).
- The exact match ignores case, but an exact-case match wins when both
  exist: `bob` picks `Bob`, and with both `bob` and `Bob` it picks `bob`.
- Apply resolves text typed but not picked in a selector by the same rule,
  fetching the suggestions for that text. If nothing matches, Apply stops, does
  not reload, and the box says "No match for '<text>'". Typed text is never
  dropped silently.
- If the suggestions cannot be fetched (a network error or a 400), the box
  says "Could not check '<text>', try again". If every match is already a
  chip, it says "'<text>' is already selected". The PostgreSQL machine and
  branch search stays case-sensitive.

Rules out: a commit or sha filter (the owner dropped it), new JavaScript
dependencies, and these indexes in the default schema before the
measurement.

Revisit if: the measurement shows the filter queries are slow, or the date
bounds prove wrong on an install whose runs are added out of `run_ord` order.
