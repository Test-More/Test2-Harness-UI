-- Migration: run list filter indexes for PostgreSQL
-- Optional. Apply only if the bench kit's measurement shows the run list filters are slow on
-- your database, as when EXPLAIN shows a machine or branch filter reading every sys or git
-- run field, or a user filter sorting the user's runs.

-- 1. Runs by machine (run field sys) or branch (run field git), and the values offered for them.
--    Only those two fields are indexed: a btree entry cannot hold a long raw value, which other
--    run fields may have, and inserting one would fail. text_pattern_ops lets the type-ahead
--    search (raw LIKE 'prefix%') use the index under any collation.
CREATE INDEX IF NOT EXISTS run_fields_name_raw ON run_fields(name, raw text_pattern_ops) WHERE name IN ('sys', 'git');

-- 2. A user's runs, newest first
CREATE INDEX IF NOT EXISTS run_user_ord ON runs(user_id, run_ord);
