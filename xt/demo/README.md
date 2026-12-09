# xt/demo: golden route comparison and master-built databases

Internal tooling, never shipped (`dist.ini` excludes `^xt/demo`). It proves
that a code change keeps the JSON every route returns, using the logs in
`demo/` as data.

```
# Compare this checkout against the saved master output (about 5 minutes per database)
~/projects/Agents/bin/agent-test-lock --jobs 16 --timeout 1800 -- prove -v xt/demo/golden.t

# Capture the routes of any checkout
perl xt/demo/capture.pl --code ../master-ref --db mysql-8.4 --out /tmp/mysql-8.4.json.bz2

# Open the master-built databases with this checkout (about 20 seconds)
~/projects/Agents/bin/agent-test-lock --jobs 1 -- prove -v xt/demo/existing.t

# Rebuild the master-built database dumps
perl xt/demo/make-fixtures.pl --code ../master-ref --db postgresql --out xt/demo/fixtures
```

`--db` takes `<engine>-<version>` for an install under `~/dbs` or a bare
engine name for the server on `$PATH`. The engine name sets the QuickDB driver
(`mysql` is MySQLCom, so a system MariaDB is never used in its place).
The PostgreSQL golden file was captured on the system server (`postgresql`,
PostgreSQL 18).

## Files

- `capture.pl`: imports every `demo/*.jsonl.bz2` log with the code in
  `--code`, requests every JSON route through Plack::Test in single-user mode,
  and writes the responses as JSON (bzip2 when the name ends in `.bz2`).
- `golden.t`: runs `capture.pl` on this checkout for each file in `golden/`
  and compares. Needs `AUTHOR_TESTING`. Skips when `golden/` is empty or the
  database is not installed.
- `existing.t`: loads each `fixtures/<db>.sql.bz2` and opens it with this
  checkout. It finds every run, job, and event in `fixtures/<db>.json` by
  master's id (on MySQL through the legacy lookup) through the ORM and the
  routes, uploads with master's API key, imports `t/import.jsonl.bz2` and
  compares the run with `t/import.json`, creates a new API key (on MySQL after
  `share/schema/changes/api_key_value/MySQL.sql`), and sweeps every run.
  Needs `AUTHOR_TESTING`, the system PostgreSQL 18 (the dump needs
  `uuid-ossp`, which the `~/dbs` builds lack), and `~/dbs/mysql-8.4`.
- `golden/<db>.json.bz2`: master's output (commit in `fixtures/*.json`).
- `make-fixtures.pl`: builds a database with master, adds a user with an API
  key and a project, and writes `fixtures/<db>.sql.bz2` (schema and data) and
  `fixtures/<db>.json` (ids as master printed them and the row each finds).
- `lib/DemoGolden.pm`: the driver. Nothing in it depends on the code under
  test.
- `lib/DemoGolden/Master.pm`: the adapter for master's DBIx::Class code.
- `lib/DemoGolden/QuickORM.pm`: the adapter for the QuickORM code.
- `lib/DemoGolden/Normalize.pm`: normalizes and compares captures.
- `lib/DemoGolden/Expected.pm`: the intended differences from master's
  output, each with its reason.

## What is code-specific

Only the adapter. `DemoGolden->adapter_class()` chooses it from the
code directory (master has `lib/Test2/Harness/UI/Schema.pm`, the QuickORM
code has `lib/Test2/Harness/UI/ORM.pm`). A new adapter
for different code implements:

| Method | Does |
|---|---|
| `new(code => $dir, family => 'postgresql' or 'mysql', qdb_driver => $name)` | loads the code's modules (the driver has already put `$dir/lib` first in `@INC` and chdir'd into `$dir`) |
| `start_db()` | builds a DBIx::QuickDB server with the `qdb_driver` it was given, creates the database, and loads the schema the way the code does |
| `db()`, `db_name()` | the QuickDB object and the database name, for dumps |
| `create_user($uuid, $username)` | inserts a user with that id, returns the id as the code prints it |
| `create_project($uuid, $name)` | same for a project |
| `import_log(name =>, file =>, run_id =>, user_id =>, project_id =>)` | queues the log as a pending run with that run id and imports it through the code's normal import path, returns `{status => ..., error => ...}` |
| `create_api_key($user_id, $name)` | returns the new key's value |
| `app()` | the PSGI app, configured single-user |

The driver chooses the user, project, and run ids (fixed, derived from names),
so route paths are the same in every capture.

## Fixtures

`fixtures/<db>.sql.bz2` is a `pg_dump` or `mysqldump --hex-blob` of a
database master built from every demo log except `large` and `moose`, plus
the user `legacy` with one API key and the project `legacy`. Load the
PostgreSQL dump with `psql` from PostgreSQL 18 (it uses `\restrict` and
`transaction_timeout`). `fixtures/<db>.json` holds the master commit, the
API key value, and the run, job, and event ids of five logs as master printed
them, each with the fields of the row it should find.

On MySQL the stored UUID bytes are master's reordered form, so new code that
reads them in plain order prints different strings, and only a legacy lookup
finds a row by the strings recorded here. Master cannot store an API key on a
fresh MySQL 8 database (`api_keys.value` is a utf8mb4 `VARCHAR(16)` that gets
16 raw bytes), so the MySQL fixture changes that column to `VARBINARY(16)`
before creating the key. The JSON file's `notes` says so.

## Normalization

A capture records each response under a label built from its path, with
every UUID the driver knows replaced by a name: `GET /job/{job fail_once.jsonl.bz2 fail_once/pass.t try 0}`.
The driver names runs, projects, and users it created, and jobs, job ids,
events, fields, binaries, and resource batches as it finds them in responses,
in a fixed walk order. A field is named by its run or job and its name, never
its place in the list, so a change in field order does not rename it. Every event a job stream lists is named before its
child routes are requested, so a route that fails on one side cannot shift
the names of later events. Comparison replaces those UUIDs in bodies with the same
names, so it does not depend on which string the code prints for a row
(MySQL master prints its reordered binary ids back in original form, the
QuickORM branch prints the stored bytes in plain order). Any other UUID
becomes `<uuid-N>` by first appearance within its route.

Keys whose values the database sets at insert time become `<key>`: `added`,
`created`, `accessed`, `updated`, `run_ord`, `insert_ord`, `last_run_stamp`.
The code directory in error messages becomes `<code>`. On MySQL master
writes the raw stored job key into the `harness_job` facet text ("Removed, see
job with job_key ..."), which becomes `<binary>`. The median durations list is
re-sorted by time then name, since master leaves files with equal times in
hash order. Error pages keep only their HTML title.

The driver creates each run in a later second than the one before, because
MySQL stores run timestamps to the second and the run lists sort by them.

Routes for the `large` and `moose` logs are stored as a SHA-256 of the
normalized body (plus an item count), and their per-event routes are skipped.
A digest mismatch cannot say which item differs, so capture that log with
`--log moose.jsonl.bz2` on both sides and compare the full output.

Changing the normalizer or `Expected.pm` changes those digests, so recapture
master's golden files afterward.

## Live views

Master streamed the live views from `/stream/...` routes. The new code
answers short polls under `/poll/...` instead. For code that polls (the
adapter's `polls()` is true), the driver sends two `POST /poll/...` requests,
the second with the cursors the first returned, and records both. When the
first says more events are waiting, it asks for each further page before the
second poll, as the browser does, and records those too. It also
records their items in master's stream form (`{type, update, data}` lines) under the
old `GET /stream/...` label. Those compare with master's stream output, so the
same items must come back in the same order over the two polls.

## Intended differences

`lib/DemoGolden/Expected.pm` lists every difference from master's output that
is intended: master bugs the new code fixes (routes that answered 500, lost
flags, wrong statistics) and rulings that change output. Each entry gives the
reason and covers only the routes its pattern matches, in one of these ways:

- The new code must not fail where master failed.
- A route master never reached may appear.
- A list compares as sorted.
- Named comparison lines are dropped.
- The new code's body is put back into master's form, or master's into the new
  code's.
- The route compares against another golden route.

Everything else still has to match.

## Routes covered

Global: `/query/projects`, `/stream`, `/stream/<user name and id>`,
`/resources/data/global`.

Per project (by name and id where both work): `/query/{versions,categories,tiers,builds}/<p>`,
`/stream/<p>`, `/recent/<p>/root[/2]`, `/durations/<p>[/median[/root]|/1/2]`,
`/coverage/<p>[/root]`, `/{failed,files}/<p>[/json|/1|/root/0]`,
`/rerun/<p>/root`, and `POST /project/<p>/stats` with every stat type under
five filters (none, `n`, `users`, both, date range) plus an invalid type.

Per run: `/run/<id>[/parameters]`, `/run/field/<id>`, `/stream/<id>`,
`/stream/run/<id>`, `/coverage/<id>`, `/{failed,files}/<id>[/json]`,
`/rerun/<id>`, `/lookup/data/<id>`, `/download/<id>` (digest),
`/resources/data/<id>[/<batch>]`.

Per job: `/job/<job_key>`, `/job/<job_id>/<try>`, `/job/field/<id>`,
`/stream/<run>/<job_key>`, `/lookup/data/<job_key>`.

Per event (small logs): `/event/<id>`, `/event/<id>/events[?load_subtests=1]`
for parents (recursing into children), `/binary/<id>` (digest and filename
header), and for each job's first event and every failing assertion
`/interactions/data/<id>/1` and `/lookup/data/<id>`.

Errors: unknown and malformed ids on the main routes, bad query names.

Changes, run last: pin on and off, cancel, run delete, run and job field
delete, coverage delete, `/sweeper/1/days` (which removes nothing, since every run is less than a day old).

Not covered: the HTML pages, `/upload` and `/user` (absent in single-user
mode).
