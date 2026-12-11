# xt/demo: master-built databases

Internal tooling, never shipped (`dist.ini` excludes `^xt/demo`). It checks
that this checkout opens databases that master built, using the logs in
`demo/` as data. The golden comparison of every JSON route against master's
output verified the QuickORM migration and was removed afterward. The
`quickorm-golden` branch keeps it.

```
# Open the master-built databases with this checkout (about 20 seconds)
~/projects/Agents/bin/agent-test-lock --jobs 1 -- prove -v xt/demo/existing.t

# Rebuild the master-built database dumps
perl xt/demo/make-fixtures.pl --code ../master-ref --db postgresql --out xt/demo/fixtures
```

`--db` takes `<engine>-<version>` for an install under `~/dbs` or a bare
engine name for the server on `$PATH`. The engine name sets the QuickDB driver
(`mysql` is MySQLCom, so a system MariaDB is never used in its place).

## Files

- `existing.t`: loads each `fixtures/<db>.sql.bz2` and opens it with this
  checkout. It finds every run, job, and event in `fixtures/<db>.json` by
  master's id (on MySQL through the legacy lookup) through the ORM and the
  routes, uploads with master's API key, imports `t/import.jsonl.bz2` and
  compares the run with `t/import.json`, creates a new API key (on MySQL after
  `share/schema/changes/api_key_value/MySQL.sql`), and sweeps every run.
  Needs `AUTHOR_TESTING`, the system PostgreSQL 18 (the dump needs
  `uuid-ossp`, which the `~/dbs` builds lack), and `~/dbs/mysql-8.4`.
- `make-fixtures.pl`: builds a database with master, adds a user with an API
  key and a project, and writes `fixtures/<db>.sql.bz2` (schema and data) and
  `fixtures/<db>.json` (ids as master printed them and the row each finds).
- `lib/DemoGolden.pm`: the driver, which imports the demo logs through an
  adapter. Nothing in it depends on the code under test.
- `lib/DemoGolden/Master.pm`: the adapter for master's DBIx::Class code.
- `lib/DemoGolden/QuickORM.pm`: the adapter for the QuickORM code.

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
so the ids are the same in every build. It creates each run in a later second
than the one before, because MySQL stores run timestamps to the second and the
run lists sort by them.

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
