# yath-ui database benchmark kit (agent instructions)

You are measuring whether the QuickORM branch of yath-ui is as fast as master
on a large Percona (MySQL family) database. The kit runs the same paths with
both checkouts against the same server and prints them side by side.

```
perl author_tools/bench/bench.pl read  --dsn 'dbi:MariaDB:database=YATHUI;host=HOST;port=3306' --user READER --pass PW --master ../yathui-master
perl author_tools/bench/bench.pl write --dsn 'dbi:MariaDB:host=HOST;port=3306'                 --user BENCH  --pass PW --master ../yathui-master
```

## Hard rules

1. Never write to the real database. `read` is the only mode that touches it,
   and it only reads.
2. Run `write` only with a server DSN that names no database. The kit creates
   `bench_<random>` scratch databases, writes only to those, and drops them.
3. If the kit prints `REFUSED` or `REFUSING TO WRITE`, stop. Send the whole
   output to the owner. Do not edit the kit, rerun with other options, or work
   around it in any other way.
4. Never use `setup` against the owner's server. It is for a local smoke run
   without a real database.

The database users below are what really enforce rules 1 and 2. The kit adds
these checks on top:

- In `read` mode every statement either code sends must be a read. Statements
  that change server settings or switch a transaction to read-write, such as
  `SET GLOBAL` or `START TRANSACTION READ WRITE`, are refused.
- `read` sessions run `SET SESSION TRANSACTION READ ONLY` on connect (with
  `--cap`, `SET SESSION transaction_read_only = ON` and the cap), so the
  server rejects writes too.
- In `write` mode every statement must go through a connection opened on one
  of the kit's scratch databases. The check looks at the database the
  connection was opened on, not at the tables a statement names, so a
  statement naming another database is stopped only by the `bench\_%` grant.
- A scratch database must have the `bench_` name and the marker row this run
  created before the kit writes to it or drops it.

## Database users

Use two users. The reader cannot write anywhere, and the bench user can only
touch `bench_*` databases.

```sql
CREATE USER 'yathui_reader'@'%' IDENTIFIED BY '...';
GRANT SELECT ON YATHUI.* TO 'yathui_reader'@'%';

CREATE USER 'yathui_bench'@'%' IDENTIFIED BY '...';
GRANT ALL ON `bench\_%`.* TO 'yathui_bench'@'%';
```

If only a privileged user exists, ask the owner before using it.

## Setup

Both checkouts connect to the same server. Master uses DBD::mysql, the branch uses
DBD::MariaDB, so both drivers must be installed. Give `--dsn` in the
DBD::MariaDB form. The kit derives master's `dbi:mysql:` DSN from it.

```
mkdir yathui-bench && cd yathui-bench

git clone -b quickorm https://github.com/Test-More/Test2-Harness-UI.git yathui
git clone -b master   https://github.com/Test-More/Test2-Harness-UI.git yathui-master
git clone -b yathui   https://github.com/exodist/DBIx-QuickORM.git
git clone -b quickorm https://github.com/Test-More/Test2-Harness.git
git clone -b uuid7    https://github.com/Test-More/Test2-Plugin-UUID.git
git clone -b dbd-interchange https://github.com/exodist/DBIx-QuickDB.git

export PERL5LIB=$PWD/DBIx-QuickORM/lib:$PWD/Test2-Harness/lib:$PWD/Test2-Plugin-UUID/lib:$PWD/DBIx-QuickDB/lib

cpanm -n DBD::mysql DBD::MariaDB Plack::Test HTTP::Request URI::Escape
(cd yathui-master && cpanm -n --installdeps .)
```

Then install whatever else either side reports missing (`cpanm -n MODULE`).
A quick check that both checkouts load:

```
cd yathui
perl -Ilib -e 'require Test2::Harness::UI::ORM; require Test2::Harness::UI; print "branch ok\n"'
(cd ../yathui-master && perl -Ilib -e 'require Test2::Harness::UI; print "master ok\n"')
```

Run the kit from the `yathui` checkout. Its own code is the branch side.

## Running

On a shared host, run each command when the database is quiet, and run `read`
twice. The kit runs master first, then the branch, one at a time.

| Command | Does | Time (estimate) |
|---|---|---|
| `read` | Picks the project with the most runs and its newest complete run, and for `/coverage` the project of the newest run with coverage. Then requests each path with each code: 1 warm-up and 5 timed passes. Then EXPLAINs and times the index candidate queries, including the event poll queries (see below). | Minutes on a small database. Durations, stats, and coverage scale with the project, so expect much longer on a large one. |
| `write` | Imports `demo/large` and `demo/moose` 3 times each with each code (every import gets fresh UUIDs), syncs each `large` run to a second scratch database, then sweeps all runs. | About 5 minutes plus the import speed of the server. |

Options:

- `--iterations N`: timed passes (default 5 for `read`, 3 for `write`).
- `--project NAME`: measure this project instead of the one with the most runs. `/coverage` then uses this project too.
- `--only REGEX`: run only the paths whose name matches, for a path that is too slow to repeat. The index candidates are skipped too.
- `--skip REGEX`: leave out the paths whose name matches. The index candidates are still measured.
- `--cap SECONDS`: stop each statement of the `read` paths and the index candidates after this long (`max_execution_time` on MySQL and Percona, `max_statement_time` on MariaDB). A path or candidate stopped by it shows as `CAPPED` and is not tried again. Picking the ids is not capped.
- `--log FILE` (repeatable, `write` only): import these logs instead of `demo/large` and `demo/moose`.
- `--out DIR`: where results go (default `./bench-results-<date>`).

The read paths are POST `/project/<p>/stats` for every stat type (n=25 and a
30-day range), `/durations/<p>` and its median, `/recent/<p>/<user>`, the
live views, `/coverage/<p>`, `/run`, `/job`, `/event`, `/lookup/data/<run>`,
`/files/<run>/json`, `/rerun/<run>`, and `vague_run_search()`. Each request
builds a new Config and connection, as master's psgi files do. Sessions are
switched off, since a session INSERTs a row.

The live views are the rows named `live:`. Master streams them, and the
branch polls instead:

| Row | Master | Branch |
|---|---|---|
| `live: run list first page` | GET `/stream` | POST `/poll` |
| `live: run view` | GET `/stream/<run>` | POST `/poll/<run>` |
| `live: job view` | GET `/stream/<run>/<job>` | POST `/poll/<run>/<job>`, again at once while the job's events come in pages |

Each branch row is what the browser sends to load the view: the empty cursor,
then the next page's cursor while `more` is set. Master's streams are timed to
their last data line, so the 0.2 second poll wait is not counted.

The index candidates include the job page poll queries, measured on the run
with the most jobs:

- Its biggest job's events by `insert_ord`, with no cursor (a running job's
  first poll).
- The same after an `insert_ord` cursor (later polls).
- Its top level events by `event_ord` (a finished job).
- The job fields of every job in the run, in one `IN` list.

Each event query has `LIMIT 1001`. Watch their plans for MySQL walking the `(insert_ord, job_key)` unique
index instead of `event_job_nested_ord`, or scanning `job_fields` for the long
`IN` list. `share/schema/changes/event_poll_indexes/` adds
`event_job_nested_ord` to older databases, and holds an optional
`(job_key, insert_ord)` index for running jobs, to apply only if these
measurements show the problem.

The index candidates also include the project statistics and durations
queries. The statistics candidates read the reporting rows of the last 25
runs, with and without a user filter, and of a date range's runs, each picked
by `run_id` from the runs of the window. The report indexes serve:

- The date range.
- The oldest of the picked user's last 25 runs in the project, the start of a
  user-filtered "last N runs" statistic.
- The durations query, which takes each test file's longest job time over the
  project's runs added in the last 7 days.
 New databases have these indexes.
`share/schema/changes/report_indexes/` adds them to older ones.

The sweeper's binaries lookup for every job of that run is measured too, as
the sweeper sends it. If it is slow, an `events (job_key, has_binary)` index
is the candidate.

The index candidates also include the run list filter queries. The kit
takes the newest machine (run field `sys`) and branch (`git`) among the
newest 500 runs, and the picked user, and measures the newest page of runs
for each, with an exact and a partial match, and the newest page of pinned runs. A partial (or postfix) match cannot use an index and reads every `sys` or `git` row, so its time says whether those modes are fast enough on that database. It also measures the type-ahead
searches, the suggestions read from the newest 500 runs, and the two `added` lookups that turn a date filter into
`run_ord` bounds. Watch the machine and branch plans
for MySQL reading every `sys` or `git` row through `run_fields_name`, and the
user plan for a filesort over all of the user's runs.
`share/schema/changes/run_field_filter_indexes/` adds `runs (user_id,
run_ord)` and `runs (pinned, run_ord)`, which new databases have, to older
ones, and holds an optional `run_fields (name, raw(191))` index, to apply only
if these measurements show the need. On PostgreSQL that one is
`(name, raw text_pattern_ops)` for `sys` and `git` only, so the prefix search
uses it under any collation.

The write paths are the import of each log, the sync of each `large` run
(`sync export`, writing the run to a JSONL file, and `sync import`, loading
that file into the second scratch database), and the sweep of all runs.

The branch side also repeats `/recent` and `live: run list first page` with
one Config kept for all requests, as the branch's psgi files do. That compares
a connection per request with a connection kept per worker.

## Anonymized output

The output never holds a name or id read from the database, or the connection
details. The kit replaces each with a placeholder that stays the same through
one run of the kit:

| Value | Placeholder |
|---|---|
| project names | `project-1`, `project-2` |
| user names | `user-1` |
| machines (run field `sys`) | `machine-1` |
| branches (run field `git`) | `branch-1` |
| run, job, and event ids | `run-1`, `job-1`, `event-1` |
| DSN host, database name, user, and password | `host-1`, `database-1`, `dbuser-1`, `password-1` |

The DSN is not written at all. Anything else in errors, plans, and logs that
looks like a UUID, a sha, an email address, an IP address, or an absolute path
becomes `uuid`, `sha`, `email`, `ip`, or `.../<last part>`. Timings, statement
counts, row counts, table sizes, plans, and the server version and settings
stay as they are. The commits named in the report header are the two kit
checkouts, not anything from the database.

`--log` files keep their file names in the report.

## What to send back

The `--out` directory of every run: `report.txt`, `results.json`, and the two
`*.log` files. Paste `report.txt` into your reply. Say what load the runs had,
and whether anything else used the database at the time. Read the files
before sending them, and remove anything that names the site.

`report.txt` starts with the server version, `innodb_buffer_pool_size`, and
`max_allowed_packet`. It has one row per path: median milliseconds, rate
(ops/s, log lines/s for imports, runs/s for the sweep), statements sent, and
branch time divided by master time. Rows that failed are listed under
`Errors`. Some master failures are known bugs the branch fixes (master's
sweeper fails on runs with job-level coverage, for example). In `read` mode
it also lists each table's estimated row count and data and index sizes.

## Files

- `bench.pl`: picks ids, creates and drops scratch databases, runs each side, writes the report.
- `side.pl`: runs the paths with one checkout's code and writes JSON. It reuses the import adapters in `xt/demo/lib/DemoGolden/`.
- `smoke-2026-12-04.txt`: a local smoke run of the kit on a small Percona 8.4 database. It shows what the output looks like. Later commits on the branch can change its numbers.
