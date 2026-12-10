# AGENTS_OVERRIDE.md

This project's answers to the choices the universal agent rules deliberately
leave open, plus every deliberate departure from them.

Universal rules live in `~/projects/Agents` (see `AGENTS.md` for the clone
URL). Every project-local document already takes priority over shared rules;
this file keeps declarations and explicit overrides easy to find.

---

## Declarations

### Minimum Perl version

> **Minimum: 5.014000**

`dist.ini` declares `perl = 5.014`.

Reason: DBIx::QuickORM, the database layer, requires Perl 5.14.

### Subroutine signatures

> **Policy: disabled**

> **Enabling pragma: not applicable**

Argument handling follows the surrounding code using `@_`.

Reason: Perl 5.14 cannot express signatures.

### POD placement

> **Layout: all at bottom (default)**

One continuous POD document under `__END__`.

Reason: matches every module in `lib/`.

### Test layout and provenance

> **Scheme: neither shared scheme — flat `t/` with origin headers**

Tests sit directly under `t/` (plus `t/integration/` and its fixtures), with
helpers in `t/lib/`. Every `.t` carries `# Test origin: human|AI|mixed` as the
shared default describes. There are no category directories.

> **Layout audit: not run — `agent_scripts/audit-test-layout` is not copied
> into this project.**

Reason: the categories and per-module unit mirrors would move every test and
add a test file for most modules, for organization alone. New tests go in
`t/` with an origin header. See the override below.

### perltidy

> **Config: shared**

`.perltidyrc` at the project root is a copy of
`~/projects/Agents/templates/perltidyrc`.

Reason: one config across the owner's projects.

---

## Overrides

### Test layout

Universal: category directories plus `# Test origin:` headers for new
projects, or a `t/AI/` mirror tree.

Here: the origin headers without the category directories.

Reason: a released distribution whose tests already sit in a flat `t/`.
Moving them buys nothing an installer or a reviewer sees.
