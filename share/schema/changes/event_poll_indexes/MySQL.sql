-- Migration: event poll indexes for MySQL and MariaDB
-- Optional. Apply only if the event poll queries are slow on your database, as when
-- EXPLAIN shows them walking the (insert_ord, job_key) index or sorting a large job.

-- 1. A running job's events after its insert_ord cursor
CREATE INDEX event_job_insert_ord ON events(job_key, insert_ord);

-- 2. A finished job's events after its event_ord cursor
CREATE INDEX event_job_event_ord ON events(job_key, event_ord);
