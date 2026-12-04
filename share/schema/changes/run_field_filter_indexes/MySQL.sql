-- Migration: run list filter indexes for MySQL and MariaDB
-- Optional. Apply only if the bench kit's measurement shows the run list filters are slow on
-- your database, as when EXPLAIN shows a machine or branch filter reading every sys or git
-- run field, or a user filter sorting the user's runs.

-- 1. Runs by machine (run field sys) or branch (run field git), and the values offered for them.
--    raw is text, so the index takes its first 191 characters.
CREATE INDEX run_fields_name_raw ON run_fields(name, raw(191));

-- 2. A user's runs, newest first
CREATE INDEX run_user_ord ON runs(user_id, run_ord);
