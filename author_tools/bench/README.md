# yath-ui database benchmark kit (agent instructions)

You are measuring whether the QuickORM branch of yath-ui is as fast as master
on a large Percona (MySQL family) database. The kit runs the same paths with
both codes against the same server and prints them side by side.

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
- `read` sessions run `SET SESSION TRANSACTION READ ONLY` on connect, so the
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

Both codes connect to the same server. Master uses DBD::mysql, the branch uses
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
A quick check that both codes load:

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
- `--only REGEX`: run only the paths whose name matches, for a path that is too slow to repeat.
- `--log FILE` (repeatable, `write` only): import these logs instead of `demo/large` and `demo/moose`.
- `--out DIR`: where results go (default `./bench-results-<date>`).

The read paths are POST `/project/<p>/stats` for every stat type (n=25 and a
30-day range), `/durations/<p>` and its median, `/recent/<p>/<user>`,
`/stream`, `/stream/<run>`, `/stream/<run>/<job>`, `/coverage/<p>`, `/run`,
`/job`, `/event`, `/lookup/data/<run>`, `/files/<run>/json`, `/rerun/<run>`,
and `vague_run_search()`. Each request builds a new Config and connection, as
master's psgi files do. Sessions are switched off, since a session INSERTs
a row. Stream routes are timed to their last data line, so the 0.2 second poll
wait is not counted.

The index candidates include the queries a job page polls with, run on the
run with the most jobs: its biggest job's events by `insert_ord` with no
cursor (a running job's first poll) and after an `insert_ord` cursor (its
later polls), its top level events by `event_ord` (a finished job), each
with `LIMIT 1001`, and the job fields of every job in the run in one `IN`
list. Watch their plans for MySQL walking the `(insert_ord, job_key)` unique
index instead of `event_job`, or scanning `job_fields` for the long `IN` list.
`share/schema/changes/event_poll_indexes/` holds optional indexes for the
event queries, to apply only if these measurements show the problem.

The index candidates also include the run list filter queries. The kit
takes the newest machine (run field `sys`) and branch (`git`) among the
newest 500 runs, and the picked user, and measures the newest page of runs
for each. It also measures the type-ahead searches, the suggestions read from
the newest 500 runs, and the two `added` lookups that turn a date filter into
`run_ord` bounds. Watch the machine and branch plans
for MySQL reading every `sys` or `git` row through `run_fields_name`, and the
user plan for a filesort over all of the user's runs.
`share/schema/changes/run_field_filter_indexes/` holds optional
`run_fields (name, raw(191))` and `runs (user_id, run_ord)` indexes, to apply
only if these measurements show the need. On PostgreSQL the first is
`(name, raw text_pattern_ops)` for `sys` and `git` only, so the prefix search
uses it under any collation.

The write paths are the import of each log, the sync of each `large` run
(`sync export`, writing the run to a JSONL file, and `sync import`, loading
that file into the second scratch database), and the sweep of all runs.

The branch side also repeats `/recent` and `/stream` with one Config kept for
all requests, as the branch's psgi files do. That compares a connection per
request with a connection kept per worker.

## What to send back

The `--out` directory of every run: `report.txt`, `results.json`, and the two
`*.log` files. Paste `report.txt` into your reply. Say which server version,
host, and load the runs had, and whether anything else used the database at
the time.

`report.txt` has one row per path: median milliseconds, rate (ops/s, log
lines/s for imports, runs/s for the sweep), statements sent, and branch time
divided by master time. Rows that failed are listed under `Errors`. Some
master failures are known bugs the branch fixes (master's sweeper fails on
runs with job-level coverage, for example).

## Files

- `bench.pl`: picks ids, creates and drops scratch databases, runs each side, writes the report.
- `side.pl`: runs the paths with one checkout's code and writes JSON. It reuses the import adapters in `xt/demo/lib/DemoGolden/`.
- `smoke-2026-12-03.txt`: a local smoke run of the kit on a small Percona 8.0 database. It shows what the output looks like. It predates later commits on the branch, so its numbers are not current.
