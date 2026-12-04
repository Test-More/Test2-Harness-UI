package Test2::Harness::UI::Manual::Upgrading;
use strict;
use warnings;

our $VERSION = '0.000151';

1;

__END__

=pod

=encoding UTF-8

=head1 NAME

Test2::Harness::UI::Manual::Upgrading - Upgrading an install, and code written for the DBIx::Class schema.

=head1 DESCRIPTION

What to change when you move from a release built on DBIx::Class to one built
on L<DBIx::QuickORM>. L</UPGRADING AN INSTALL> is for people who run the UI.
L</UPDATING CODE> is for code that used the old database API.

=head1 SYNOPSIS

=for highlighter language=perl

    # Before
    my $config = Test2::Harness::UI::Config->new(
        dbi_dsn  => 'dbi:mysql:database=yath_ui;host=db.example.com',
        dbi_user => 'yath',
        dbi_pass => $pass,
    );

    my $run     = $config->schema->resultset('Run')->find($run_id);
    my $project = $run->project->name;
    my @failed  = $run->jobs->search({fail => 1})->all;

    # Now
    my $config = Test2::Harness::UI::Config->new(
        dbi_dsn  => 'dbi:MariaDB:database=yath_ui;host=db.example.com',
        dbi_user => 'yath',
        dbi_pass => $pass,
    );

    my $run     = $config->orm->find(runs => $run_id);
    my $project = $run->follow_fk('projects')->only->field('name');
    my @failed  = $run->follow_fk('jobs')->and({fail => 1})->all;

=head1 UPGRADING AN INSTALL

=for highlighter language=bash

    cpanm DBD::MariaDB    # MySQL, MariaDB, and Percona
    cpanm DBD::Pg         # PostgreSQL
    cpanm DBD::SQLite     # SQLite

=over 4

=item 1.

Use Perl 5.14 or newer.

=item 2.

On MySQL, MariaDB, or Percona, change the DSN to C<dbi:MariaDB:>
(L</MySQL, MariaDB, and Percona>).

=item 3.

Remove C<YATH_UI_SCHEMA> from the environment. The UI now detects the kind of
database from the DSN.

=item 4.

In your PSGI file, build the app once per worker process and remove
C<enable "DBIx::DisconnectAll"> (L</PSGI files>).

=item 5.

On MySQL, MariaDB, or Percona, decide how long to keep C<legacy_uuid_lookup>
on (L</UUIDs on MySQL and MariaDB>).

=item 6.

Optionally, apply the upgrade SQL for your database (L</Upgrade SQL>).

=back

=head2 MySQL, MariaDB, and Percona

=for highlighter language=perl

    # Before
    dbi_dsn => 'dbi:mysql:database=yath_ui;mysql_socket=/run/mysqld/mysqld.sock;mysql_enable_utf8mb4=1',

    # Now
    dbi_dsn => 'dbi:MariaDB:database=yath_ui;mariadb_socket=/run/mysqld/mysqld.sock',

=for highlighter language=bash

    yath test -pYathUIDB --yathui-db-driver MariaDB --yathui-db-name yath_ui ...

The UI connects to all three through L<DBD::MariaDB>, and no longer uses
DBD::mysql. Rename C<mysql_> attributes in the DSN to C<mariadb_>. Drop
C<mysql_enable_utf8> and C<mysql_enable_utf8mb4>, because DBD::MariaDB always
handles Unicode.

If the DSN still starts with C<dbi:mysql:>, C<< Test2::Harness::UI::Config->new >> croaks:

=for highlighter language=text

    The UI connects to MySQL through DBD::MariaDB only. Start the DSN with 'dbi:MariaDB:' instead of 'dbi:mysql:'

=head2 PSGI files

=for highlighter language=perl

    # Before
    builder {
        enable "DBIx::DisconnectAll";
        mount '/' => sub {
            my $config = Test2::Harness::UI::Config->new(...);
            Test2::Harness::UI->new(config => $config)->to_app->(@_);
        };
    };

    # Now
    my $app;
    builder {
        mount '/' => sub {
            $app //= Test2::Harness::UI->new(config => Test2::Harness::UI::Config->new(...))->to_app;
            $app->(@_);
        };
    };

Each worker process keeps one database connection for all its requests. The
files under C<share/psgi/> do this. The UI no longer needs or installs
Plack::Middleware::DBIx::DisconnectAll.

See L<Test2::Harness::UI::Config> for what happens when the database drops a
connection.

=head2 Choosing a database

=for highlighter language=bash

    yath ui --schema sqlite path/to/log.jsonl
    yath test -pYathUIDB --yathui-render --yathui-schema mariadb

=for highlighter language=perl

    my $config = Test2::Harness::UI::Config->new(
        dbi_dsn  => 'dbi:SQLite:dbname=/var/lib/yath-ui/ui.sqlite',
        dbi_user => '',
        dbi_pass => '',
    );

The UI supports PostgreSQL, MySQL, MariaDB, and SQLite. The options that start
a temporary database take C<postgresql>, C<mysql>, C<mariadb>, or C<sqlite>.

=head2 Creating a database

    use Test2::Harness::UI::ORM;

    Test2::Harness::UI::ORM->build_schema(
        credentials => {
            dsn  => $dsn,
            user => $user,
            pass => $pass,
        },
    );

To create the tables by hand, load the SQL for your database from the
distribution's share directory. F<schema/postgresql.sql>,
F<schema/mysql.sql>, F<schema/mariadb.sql>, and F<schema/sqlite.sql> replace
F<schema/PostgreSQL.sql> and F<schema/MySQL.sql>. They are generated from
L<Test2::Harness::UI::ORM>. F<mariadb.sql> uses MariaDB's C<uuid> type, so it
needs MariaDB 10.7 or newer.

=for highlighter language=bash

    SHARE=$(perl -MFile::ShareDir=dist_dir -e 'print dist_dir(q{Test2-Harness-UI})')
    psql yath_ui < "$SHARE/schema/postgresql.sql"

=head2 Upgrade SQL

=for highlighter language=bash

    mysql yath_ui < "$SHARE/schema/changes/analytics_indexes/MySQL.sql"
    mysql yath_ui < "$SHARE/schema/changes/api_key_value/MySQL.sql"
    mysql yath_ui < "$SHARE/schema/changes/lookup_indexes/MySQL.sql"

    psql yath_ui < "$SHARE/schema/changes/analytics_indexes/PostgreSQL.sql"
    psql yath_ui < "$SHARE/schema/changes/lookup_indexes/PostgreSQL.sql"

F<schema/changes/> in the share directory holds upgrade SQL for databases
built by older releases, with a file for each kind of database. It adds the
indexes and column changes that newer databases have.

=over 4

=item * F<PostgreSQL.sql> and F<MySQL.sql> directly in F<schema/changes/> update databases built before 0.000146. Apply them first.

=item * F<analytics_indexes/> speeds up project reports.

=item * F<api_key_value/> (MySQL and MariaDB only) lets the API key column hold new keys. Apply it before creating API keys.

=item * F<event_poll_indexes/> adds C<(job_key, insert_ord)> and C<(job_key, event_ord)> indexes on C<events>. Apply it only if job pages load events slowly on a large database, as when C<EXPLAIN> shows the event poll walking another index or sorting a big job. New databases do not get these indexes.

=for highlighter language=bash

    mysql yath_ui < "$SHARE/schema/changes/event_poll_indexes/MySQL.sql"
    psql  yath_ui < "$SHARE/schema/changes/event_poll_indexes/PostgreSQL.sql"

=item * F<lookup_indexes/> speeds up run lists, the sweeper, deleting runs, and finding a project's latest runs.

=item * F<run_field_filter_indexes/> adds a C<run_fields (name, raw)> index, for the machine and branch filters of run lists and the values offered for them, and a C<runs (user_id, run_ord)> index, for the user filter. Apply it only if those filters are slow on a large database, as when C<EXPLAIN> shows a machine or branch filter reading every C<sys> or C<git> run field. New databases do not get these indexes. On MySQL and MariaDB the index covers the first 191 characters of C<raw>. On PostgreSQL it covers only the C<sys> and C<git> fields, and serves the prefix search of offered values under any collation.

=for highlighter language=bash

    mysql yath_ui < "$SHARE/schema/changes/run_field_filter_indexes/MySQL.sql"
    psql  yath_ui < "$SHARE/schema/changes/run_field_filter_indexes/PostgreSQL.sql"

=back

The UI works without the index changes, only slower.

=head2 UUIDs on MySQL and MariaDB

=for highlighter language=perl

    # Find rows by the ids older releases showed. This is the default for dbi:MariaDB: DSNs.
    my $config = Test2::Harness::UI::Config->new(%db, legacy_uuid_lookup => 1);

    # Once the rows stored by older releases are gone
    my $config = Test2::Harness::UI::Config->new(%db, legacy_uuid_lookup => 0);

=for highlighter language=bash

    yath test -pYathUIDB --no-yathui-db-legacy-uuid-lookup ...

Older releases stored UUIDs on MySQL with their bytes reordered, and showed
them in the original order. The UI now reads the stored bytes in plain order,
so a row stored by an older release shows a different id than it did. The
stored bytes are not changed, and nothing needs migrating.

With C<legacy_uuid_lookup> on, an id that matches no row is tried again the
way an older release stored it. Old URLs, ids printed by yath, old API keys,
and old login sessions still find their rows. Turn it off once your sweeper has
removed every run stored by an older release, or right away on a new database,
to skip the second query on a miss.

Once it is off, ids from before the upgrade stop working:

=over 4

=item 1.

Uploads with an API key created before the upgrade fail with a 401. Create new
keys for their users before you turn it off.

=item 2.

Login sessions from before the upgrade end, and their users log in again.

=item 3.

Old URLs and ids printed by yath find nothing.

=back

New ids are UUID version 7 on every database. Ids stored on PostgreSQL show as before.

=head2 Times

=for highlighter language=json

    {"run_id": "...", "added": "2026-12-03T15:19:07Z"}

The UI stores every new time in UTC on every database, and the JSON routes
send times as UTC ISO 8601 text. Pages show them in the viewer's own zone,
with the zone's name. No database change is needed.

=over 4

=item 1.

On PostgreSQL the database session runs in UTC, so column defaults such as
C<runs.added> are UTC. Older releases wrote the server's or the importing
host's wall clock. Those rows are read as UTC now, so they show off by that
zone's offset.

=item 2.

On MySQL and MariaDB the session runs in UTC, which needs no time zone tables.
C<TIMESTAMP> columns hold instants, so older rows show correctly.

=item 3.

Imported times come from yath's epoch stamps, so the zone of the machine that
ran yath or the importer does not matter.

=item 4.

C<added> in the C</recent/...> JSON is UTC ISO 8601 text too. Older releases
sent C<2026-12-03 03:19pm>. C<yath recent> shows it in the local zone, and
prints the older format as it comes from an older server. C<last_run_stamp> in
the C</files/...> and C</failed/...> JSON is the run's epoch time.

=back

=head2 Sync and dump files

Files written by L<Test2::Harness::UI::Sync> and L<Test2::Harness::UI::Dumper>
hold UUIDs as strings. Files written by older releases are not read. Write
them again with this release, which reads databases built by older releases.

If two installs sync with each other, upgrade both at the same time, or pause
the sync until both run this release. Neither end reads what the other writes
while their releases differ.

=head2 The sweeper script

=for highlighter language=bash

    yath-ui-sweeper.pl 'dbi:Pg:dbname=yath' '' '' '30 days'

F<yath-ui-sweeper.pl> takes its arguments by position: DSN, USER, PASSWORD,
INTERVAL. Pass C<''> for a USER or PASSWORD you do not need. Older releases
took the last argument as the interval. If no fourth argument is given and a
USER or PASSWORD starts with a number followed by a letter, as an interval
does, the script refuses to run rather than sweep with the default interval.

=head1 UPDATING CODE

There is no compatibility layer. The C<Test2::Harness::UI::Schema> tree is
gone, and code uses L<Test2::Harness::UI::ORM>, a L<DBIx::QuickORM> ORM.
L<DBIx::QuickORM::Manual::DBIC> maps DBIx::Class to QuickORM in general. This
section covers what is specific to the UI.

=head2 Common code

=for highlighter language=perl

    # Before
    my $schema = $config->schema;
    my $run    = $schema->resultset('Run')->find($run_id);
    my $status = $run->status;
    my @jobs   = $schema->resultset('Job')->search({run_id => $run_id}, {order_by => 'job_ord'})->all;
    my $user   = $schema->resultset('User')->create({username => 'bob', password => $password});
    my %data   = $run->get_all_fields;
    my $dbh    = $schema->storage->dbh;

    $schema->txn_do(sub {
        my $run = $schema->resultset('Run')->find($run_id);
        $run->update({pinned => 1});
    });

    # Now
    my $orm    = $config->orm;
    my $run    = $orm->find(runs => $run_id);
    my $status = $run->field('status');
    my @jobs   = $orm->handle('jobs')->where({run_id => $run_id})->order_by('job_ord')->all;
    my $user   = $orm->insert(users => {username => 'bob', Test2::Harness::UI::ORM::Table::User->password_fields($password)});
    my $data   = $run->TO_JSON;
    my $dbh    = $config->connect;

    $orm->txn(sub {
        my $run = $orm->find(runs => $run_id);    # rows read before the transaction croak on update
        $run->update({pinned => 1});
    });

=head2 Tables and relationships

Result class names became table names:

=for highlighter language=text

    ApiKey                  api_keys
    Binary                  binaries
    Coverage                coverage
    CoverageManager         coverage_manager
    Email                   email
    EmailVerificationCode   email_verification_codes
    Event                   events
    Host                    hosts
    Job                     jobs
    JobField                job_fields
    LogFile                 log_files
    Permission              permissions
    PrimaryEmail            primary_email
    Project                 projects
    Reporting               reporting
    Resource                resources
    ResourceBatch           resource_batch
    Run                     runs
    RunField                run_fields
    Session                 sessions
    SessionHost             session_hosts
    SourceFile              source_files
    SourceSub               source_subs
    Sweep                   sweeps
    TestFile                test_files
    User                    users

Relationship accessors became C<follow_fk()> with the other table's name. It
returns a handle.

    # Before                          # Now
    $run->user                        $run->follow_fk('users')->only
    $run->jobs                        $run->follow_fk('jobs')
    $job->run                         $job->follow_fk('runs')->only
    $event->job_key                   $event->follow_fk('jobs')->only
    $project->owner                   $project->follow_fk('users')->only
    $event->run                       $event->follow_fk('jobs')->only->follow_fk('runs')->only
    $event->children                  $orm->handle('events')->where({parent_id => $event->field('event_id')})

The row methods the old schema added keep their names, on the table classes
under C<Test2::Harness::UI::ORM::Table::>. C<expanded_coverages()> returns
join rows:

=for highlighter language=perl

    # Before
    my $test = $coverage->get_column('test_file');

    # Now
    my $test = $coverage->row('test_file')->field('filename');

C<get_all_fields()> is replaced by C<TO_JSON()>, which returns a hashref of
the row's fields with UUIDs as strings, JSON decoded, and timestamps in ISO
8601. Runs, jobs, and events add the values their pages need, such as a run's
C<user> and C<project> and an event's C<lines>. For values as the database
returned them, use C<export_data()> (L<Test2::Harness::UI::ORM::Row>).

C<vague_run_search()> moved to L<Test2::Harness::UI::ORM>. It takes
C<order_by> and C<limit> in place of C<attrs>, and with C<list> returns a
handle.

=head2 UUIDs

    # Before
    use Test2::Harness::UI::UUID qw/gen_uuid uuid_inflate/;

    my $id  = gen_uuid();
    my $run = $schema->resultset('Run')->find({run_id => uuid_inflate($string)});
    print $run->run_id->string;

    # Now
    use Test2::Util::UUID qw/gen_uuid/;
    use Test2::Harness::UI::UUID qw/uuid_lookup/;

    my $id  = gen_uuid();    # or leave the primary key out, and insert() makes one
    my $run = uuid_lookup($string, $config->legacy_uuid_lookup, sub { $orm->find(runs => $_[0]) });
    print $run->field('run_id');

UUIDs are plain strings everywhere. The UUID object class is gone, along with
C<gen_uuid()>, C<gen_deflated_uuid()>, C<uuid_inflate()>, C<uuid_deflate()>,
C<uuid_mass_inflate()>, C<uuid_mass_deflate()>, and
C<looks_like_uuid_36_or_16()>. Use C<looks_like_uuid()> from
L<Test2::Harness::Util> to check a string.

=head2 Sync

    # Before
    $sync->sync(
        from_dbh => $from_dbh,
        to_dbh   => $to_dbh,
        run_ids  => \@run_ids,
    );

    # Now
    $sync->sync(
        from_orm => $from_config->orm,
        to_orm   => $to_config->orm,
        run_ids  => \@run_ids,
    );

Every method of L<Test2::Harness::UI::Sync> that took a database handle takes
an ORM. The UUID format arguments are gone.

=head2 Removed

=over 4

=item * C<Test2::Harness::UI::Schema> and every module under it.

=item * C<schema()>, C<guess_db_driver()>, and C<db_driver()> in L<Test2::Harness::UI::Config>. C<orm()> replaces C<schema()>.

=item * The UUID object class and its exports (L</UUIDs>).

=item * The C<YATH_UI_SCHEMA> environment variable.

=item * C<find_job()> in L<Test2::Harness::UI::Util>. Controllers call C<< $self->find_job($id, $try) >> (L<Test2::Harness::UI::Controller>).

=item * C<schema()> in L<App::Yath::Tester::UI>. C<orm()> replaces it. The C<schema> argument to C<start_yathui_server()> still names the kind of database.

=item * C<Test2::Harness::UI::Util::Errors>, which nothing used.

=item * C<Test2::Harness::UI::Util::DateTimeFormat>. C<utc_datetime()> in L<Test2::Harness::UI::ORM::Row> returns a field as a UTC L<DateTime>.

=back

=head1 SEE ALSO

L<DBIx::QuickORM::Manual::DBIC>, L<Test2::Harness::UI::ORM>,
L<Test2::Harness::UI::Config>, L<Test2::Harness::UI::UUID>.

=head1 SOURCE

The source code repository for Test2-Harness-UI can be found at
L<https://github.com/Test-More/Test2-Harness-UI/>.

=head1 MAINTAINERS

=over 4

=item Chad Granum E<lt>exodist7@gmail.comE<gt>

=back

=head1 AUTHORS

=over 4

=item Chad Granum E<lt>exodist7@gmail.comE<gt>

=back

=head1 COPYRIGHT

Copyright Chad Granum E<lt>exodist7@gmail.comE<gt>.

This program is free software; you can redistribute it and/or
modify it under the same terms as Perl itself.

See L<https://dev.perl.org/licenses/>

=cut
