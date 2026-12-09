#!/bin/sh
# Writes share/schema/<dialect>.sql from Test2::Harness::UI::ORM. Run it from the repository root
# after changing a table class, and commit the result. t/schema_sql.t fails while the committed files differ from the ORM.
set -e
for dialect in postgresql mysql mariadb sqlite; do
    qorm-generate-sql -I lib --pretty --dialect "$dialect" Test2::Harness::UI::ORM > "share/schema/$dialect.sql"
done
