# DBIx::Class to DBIx::QuickORM migration

Date: 2026-12-02 to 2026-12-03. Branch: `quickorm`.

## Trigger

The owner asked to move all database code from DBIx::Class to DBIx::QuickORM,
defined in an ORM namespace with the DSL and schema (not a swap of calls), to
drop the per-dialect generated result classes, and to audit the database code
for efficiency. The decisions walked with the owner up front are recorded in
`RULINGS.md` (2026-12-02 entries). Bugs and items left for the owner are in
`AI_DOCS/quickorm-migration-findings.md`.

## Shape of the result

- `Test2::Harness::UI::ORM` is the ORM class (enums, PostgreSQL `citext`). One
  table class per table lives under `Test2::Harness::UI::ORM::Table::*`, each
  with its DSL schema (on MySQL and MariaDB every table but binaries,
  reporting, and coverage_exports adds `ROW_FORMAT=COMPRESSED` through
  `table_options`), scan overrides, and the row methods that used to live in
  `Schema/Overlay/`.
- `share/schema/{postgresql,mysql,mariadb,sqlite}.sql` are generated from the
  DSL (`author_tools/generate_schema_sql.sh`), committed, and checked by
  `t/schema_sql.t`. `share/schema/changes/` stays hand-written, optional,
  additive upgrade SQL.
- `Config->orm()` replaced `Config->schema()`. No compatibility shim. The
  upgrade guide (`Test2::Harness::UI::Manual::Upgrading`) and the AI skill
  (`share/skills/yath-ui-quickorm-upgrade/SKILL.md`) cover callers.
- UUIDs are plain strings stored in plain byte order. The old MySQL reorder
  survives only as `uuid_legacy_bin()`/`uuid_legacy_string()` plus
  `uuid_lookup()`, a fallback for ids from outside, behind
  `legacy_uuid_lookup`. New ids are v7.
- Times follow `Config->time_zone()` (the host's zone, UTC on SQLite) so
  stored and shown values match what the DBIx::Class code did.
- Connections use QuickORM's `ping_after`, `reconnect()` and `disconnect()`
  (added to QuickORM for this, owner ruling 2026-12-03 in QuickORM's
  RULINGS.md).

## Roads not taken

- Keeping the MySQL byte reorder as the storage format, a mapping table for
  old ids, or a data migration: rejected in the UUID ruling.
- Hand-written SQL as the schema source with the ORM only scanning: rejected,
  the owner wants the DSL as the source and committed generated SQL.
- A DBIx::Class compatibility shim: rejected, guide plus skill instead.
- Remapping `dbi:mysql:` DSNs to DBD::MariaDB: rejected, installs change their
  configuration.
- Single-statement subquery deletes in the sweeper: blocked by QuickORM (no
  handle as a subquery, untyped `sql()` binds), so grouped `IN` lists are used.
- A UI-side reconnect helper: the owner chose to put reconnect in QuickORM.

## Verification

- `t/` runs every test against every database set (SQLite, PostgreSQL 10+,
  MySQL, Percona, MariaDB from `~/dbs`).
- `xt/demo/golden.t` compares every JSON route against master's captured
  output on PostgreSQL and MySQL 8.4. Intended differences are listed with
  reasons in `xt/demo/lib/DemoGolden/Expected.pm`.
- `xt/demo/existing.t` opens master-built PostgreSQL and MySQL databases with
  the new code, including legacy id and API key lookups and databases built
  before the ON DELETE rules.
- `author_tools/bench/` compares master and branch on a real database (read
  only) and on scratch databases it creates. Its README is the instruction set
  for measuring on the owner's large Percona install.
