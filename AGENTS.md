# AGENTS.md

## MANDATORY: read the universal agent rules first

This project opts into shared agent guidance while keeping its own documents
authoritative for project-specific rules and design.

- Repository: `git@github.com:exodist/Agents.git`
- Default location: `~/projects/Agents`
- This project's location: as declared in `AGENTS_OVERRIDE.md` under "Agents
  repository location", when that section is present.
- Last synced: bbb598a73e2ad5c43ddb96bcb7fca9b1e88516ce (2026-12-10)

Use the declared location when there is one, otherwise the default. If no
checkout is there, **stop and ask the user** whether to clone it and where.
Never clone it for them, and never guess a location.

Shared documents spell their paths against the default location. When this
project declares another, read every such path against the declared one.

Check for pending syncs once, at the start of the session:

    git -C <location> log --oneline <last-synced-sha>..HEAD -- \
        AI_AND_LLM_POLICY.md templates/ agent_scripts/ SYNC.md

No output means nothing to apply. Otherwise follow "Staying in sync" in the
shared `AGENTS.md`: show the user what is pending and let them sync now or
skip it and carry on with what they came here to do. Never sync unasked.

Then read `AGENTS.md` in that checkout and follow the shared guidance this
project has adopted. It points at task-specific guides and procedures.

All documents in THIS repository take priority over the shared repository.
Read the project documents named below; `AGENTS_OVERRIDE.md` records
declarations and explicit shared-rule overrides when present.

<!--
  Everything above is verbatim boilerplate -- do not edit it.
  Everything below is this project's own content.

  Follow ~/projects/Agents/DOCUMENTATION.md. Keep only project-specific
  context here; record deliberate shared-rule differences in
  AGENTS_OVERRIDE.md.
-->

---

## What this project is

Test2-Harness-UI is the web interface and database for yath (Test2::Harness)
test results: an importer, a PSGI web app, yath commands and renderers that
write to the database, and the sweeper, sync, dumper, and loader tools. The
database layer is DBIx::QuickORM (`Test2::Harness::UI::ORM` and one class per
table under `Test2::Harness::UI::ORM::Table::*`).

CPAN distribution name: `Test2-Harness-UI` (CPAN Testers: see
`~/projects/Agents/CPAN_TESTERS.md`).

---

## Canonical sources of truth

1. **`AGENTS_OVERRIDE.md`** — this project's declarations and overrides.
2. **This file** — project context and conventions.

---

## Related repositories

| Repository | Relation |
|---|---|
| `~/projects/exodist/DBIx-QuickORM` | The ORM. This project is its proving ground: a gap the UI finds is fixed in QuickORM, released, and then used here. Raise `DBIx::QuickORM` in `dist.ini` to the release that holds the fix. |
| `~/projects/exodist/DBIx-QuickDB` | Starts the throwaway databases the tests run on. |
| `~/projects/Test-More/Test2-Harness` | yath. The commands and renderers here subclass its classes and keep its `Test2::Harness::Util::HashBase`. |
| `~/projects/Test-More/Test2-Plugin-UUID` | UUID generation for imported runs. |

Releases go in dependency order: a change that needs a new QuickORM, QuickDB,
Test2-Harness, or Test2-Plugin-UUID waits for that release.

---

## Schema SQL

`share/schema/<dialect>.sql` is generated from the ORM. After changing a table
class, run `author_tools/generate_schema_sql.sh` from the repository root with
QuickORM's `scripts/` on `PATH`, and commit the result. `t/schema_sql.t` fails
while they differ.

---

## Testing

```
YATH_UI_TEST_SETS=sqlite,postgresql-18,mysql-8.4,percona-8.4,mariadb-11.8 \
    ~/projects/Agents/bin/agent-test-lock --memory-max 16G -- prove -Ilib -It/lib -j6 -r t/
```

- `YATH_UI_TEST_SETS` picks the database sets by name or family
  (`t/lib/Test2/Harness/UI/Test.pm`). Unset, every set found under `~/dbs`
  runs, which takes far longer and more memory.
- `xt/demo/` holds author tests that open databases built by the previous
  release; `xt/demo/README.md` says what each needs. They run from the
  repository at `dzil release`, never from the built distribution.
