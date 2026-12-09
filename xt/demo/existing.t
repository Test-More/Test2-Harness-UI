# Test origin: AI
use Test2::V0;

# Opens the databases master built (xt/demo/fixtures/) with this checkout's code: reads rows by the ids master
# printed, through the ORM and the web routes, uploads with master's API key, imports a new log into the old
# schema, and sweeps every run.

use File::Temp qw/tempdir/;
use FindBin;
use HTTP::Request::Common qw/GET POST/;
use IO::Compress::Gzip();
use IO::Uncompress::Bunzip2 qw/bunzip2 $Bunzip2Error/;
use JSON::PP;
use Plack::Test;
use UUID qw/unparse_lower/;

skip_all 'Set AUTHOR_TESTING to run the existing-database tests' unless $ENV{AUTHOR_TESTING};

my $ROOT     = "$FindBin::Bin/../..";
my $FIXTURES = "$FindBin::Bin/fixtures";

my %SERVERS = (
    postgresql  => {driver => 'PostgreSQL', bin => undef},
    'mysql-8.4' => {driver => 'MySQLCom',   bin => "$ENV{HOME}/dbs/mysql-8.4/bin", dbd_driver => 'DBD::MariaDB'},
);

# A log neither fixture holds, and the run master's importer made of it.
my $IMPORT = "$ROOT/t/import.jsonl.bz2";
my $MASTER = do {
    open(my $fh, '<', "$ROOT/t/import.json") or die "Could not open t/import.json: $!";
    local $/;
    JSON::PP->new->decode(<$fh>)->{complete}->{run}->[0];
};

# QuickDB finds its server programs when it loads.
$ENV{PATH} = join ':' => (grep { $_ && -d $_ } map { $_->{bin} } values %SERVERS), $ENV{PATH};
$ENV{TZ}   = 'UTC';

require DBIx::QuickDB;
require Test2::Harness::UI;
require Test2::Harness::UI::Config;
require Test2::Harness::UI::Importer;
require Test2::Harness::UI::Sweeper;
require Test2::Harness::UI::UUID;

my $JSON = JSON::PP->new->utf8;
my $tmp  = tempdir(CLEANUP => 1);

for my $name (sort keys %SERVERS) {
    subtest $name => sub {
        my $spec = $SERVERS{$name};
        skip_all "No $name install in ~/dbs" if $spec->{bin} && !-d $spec->{bin};
        skip_all "No PostgreSQL on PATH" if $spec->{driver} eq 'PostgreSQL' && !grep { -x "$_/initdb" } split /:/, $ENV{PATH};

        my $expect = $JSON->decode(read_file("$FIXTURES/$name.json"));
        my $mysql  = $spec->{driver} ne 'PostgreSQL';

        my $db = DBIx::QuickDB->build_db(
            "existing_$name" => {
                driver => $spec->{driver},
                $spec->{dbd_driver} ? (dbd_driver => $spec->{dbd_driver}) : (),
            }
        );

        my $sql = "$tmp/$name.sql";
        bunzip2("$FIXTURES/$name.sql.bz2" => $sql) or die "bunzip2 failed: $Bunzip2Error";
        $db->connect('quickdb')->do('CREATE DATABASE harness_ui');
        $db->load_sql(harness_ui => $sql);

        my %creds  = (dbi_dsn => $db->connect_string('harness_ui'), dbi_user => $db->username // '', dbi_pass => $db->password // '');
        my $config = Test2::Harness::UI::Config->new(%creds, single_user => 1);
        is($config->legacy_uuid_lookup, $mysql ? 1 : 0, "legacy lookup defaults to " . ($mysql ? 'on' : 'off'));

        # The id now held by the row that master showed as $id.
        my $now = sub {
            my ($id) = @_;
            return $id unless $mysql && defined $id;
            unparse_lower(Test2::Harness::UI::UUID::uuid_legacy_bin($id), my $string);
            return $string;
        };

        # What a run, job, or event master printed looks like now.
        my %ids   = (run => [qw/run_id/], job => [qw/job_key job_id run_id/], event => [qw/event_id job_key parent_id/]);
        my $check = {
            map {
                my $kind = $_;
                (
                    $kind => sub {
                        my ($e) = @_;
                        my %out = (%$e, map { ($_ => $now->($e->{$_})) } @{$ids{$kind}});

                        # Times are UTC ISO 8601 now. Master showed the same wall clock without the Z.
                        $out{$_} .= 'Z' for grep { defined($out{$_}) && $out{$_} =~ m/^\d{4}-\d\d-\d\dT[\d:]+$/ } qw/stamp launch start ended/;

                        return \%out;
                    }
                );
            } keys %ids
        };

        delete $_->{log} for map { @{$expect->{"${_}s"}} } keys %ids;

        subtest orm => sub { check_orm($config, $expect, $check, $mysql) };

        my $app  = Test2::Harness::UI->new(config => $config)->to_app;
        my $test = Plack::Test->create($app);
        subtest routes => sub { check_routes($test, $expect, $check) };

        my $upload_config = Test2::Harness::UI::Config->new(%creds);
        my $upload        = Plack::Test->create(Test2::Harness::UI->new(config => $upload_config)->to_app);
        my $run_id;
        subtest upload => sub { $run_id = check_upload($upload, $expect) };

        subtest import => sub { check_import($config, $test, $run_id) };

        subtest api_keys => sub { check_new_key($db, $config, $upload, $expect, $mysql) };

        subtest sweep => sub { check_sweep($config, $mysql) };
    };
}

done_testing;

sub check_orm {
    my ($config, $expect, $check, $mysql) = @_;

    my $orm    = $config->orm;
    my $legacy = $config->legacy_uuid_lookup;
    my $lookup = sub {
        my ($table, $id) = @_;
        return Test2::Harness::UI::UUID::uuid_lookup($id, $legacy, sub { $orm->find($table => $_[0]) });
    };

    for my $run (@{$expect->{runs}}) {
        my $direct = $orm->find(runs => $run->{run_id});
        if   ($mysql) { ok(!$direct, "run $run->{run_id}: master's id alone finds nothing") }
        else          { ok($direct,  "run $run->{run_id}: found by master's id") }

        my $row = $lookup->(runs => $run->{run_id});
        like($row ? $row->TO_JSON : undef, $check->{run}->($run), "run $run->{run_id}");
    }

    for my $job (@{$expect->{jobs}}) {
        my $row  = $lookup->(jobs => $job->{job_key});
        my %want = %{$check->{job}->($job)};
        my %file = (name => delete $want{name}, file => delete $want{file});
        like($row ? $row->TO_JSON : undef, \%want, "job $job->{job_key}");
        is($row   ? $row->file    : undef, $file{file}, "job $job->{job_key}: file") if defined $file{file};
    }

    for my $event (@{$expect->{events}}) {
        my $row = $lookup->(events => $event->{event_id});
        like($row ? $row->TO_JSON : undef, $check->{event}->($event), "event $event->{event_id}");
    }
}

sub check_routes {
    my ($test, $expect, $check) = @_;

    my %jobs_of;
    push @{$jobs_of{$_->{run_id}}} => $_ for @{$expect->{jobs}};

    for my $run (@{$expect->{runs}}) {
        like(get_json($test, "/run/$run->{run_id}"), $check->{run}->($run), "GET /run/$run->{run_id}");

        my @jobs = @{get_json($test, "/poll/$run->{run_id}")->{job}->{items} // []};
        is(scalar(@jobs), scalar(@{$jobs_of{$run->{run_id}}}), "GET /poll/$run->{run_id}: every job");
    }

    for my $job (@{$expect->{jobs}}) {
        like(get_json($test, "/job/$job->{job_key}"),                $check->{job}->($job), "GET /job/$job->{job_key}");
        like(get_json($test, "/job/$job->{job_id}/$job->{job_try}"), $check->{job}->($job), "GET /job/$job->{job_id}/$job->{job_try}");

        my @events = @{get_json($test, "/poll/$job->{run_id}/$job->{job_key}")->{event}->{items} // []};
        ok(scalar(@events), "GET /poll/$job->{run_id}/$job->{job_key}: events");
    }

    for my $event (@{$expect->{events}}) {
        like(get_json($test, "/event/$event->{event_id}"), $check->{event}->($event), "GET /event/$event->{event_id}");
    }
}

sub check_upload {
    my ($upload, $expect) = @_;

    my $key = $expect->{api_key}->{value};

    my $res = $upload->request(upload_request($key, $IMPORT));
    is($res->code, 200, "upload with master's API key") or diag($res->decoded_content);
    my $run_id = eval { $JSON->decode($res->content)->{run_id} };
    ok($run_id, "the upload queued a run");

    is($upload->request(upload_request('00000000-0000-0000-0000-000000000000'))->code, 401, "An unknown API key is refused");

    return $run_id;
}

sub check_import {
    my ($config, $test, $run_id) = @_;

    quietly(sub { Test2::Harness::UI::Importer->new(config => $config)->run(1) });

    my $run = get_json($test, "/run/$run_id");
    is($run->{status},                                           'complete',                                                "imported") or return diag($run->{error});
    is($run->{user},                                             'legacy',                                                  "the run belongs to the API key's user");
    is({map { ($_ => "$run->{$_}") } qw/passed failed retried/}, {map { ($_ => $MASTER->{$_}) } qw/passed failed retried/}, "the counts master's importer had");
    is($run->{has_coverage} ? 1 : 0,                             1,                                                         "coverage");

    my @jobs = @{get_json($test, "/poll/$run_id")->{job}->{items} // []};
    ok(scalar(@jobs), "the run has jobs");
}

sub check_new_key {
    my ($db, $config, $upload, $expect, $mysql) = @_;

    my $user = $config->orm->handle('users')->where({username => 'legacy'})->first;

    if ($mysql) {
        # Installs that could store master's keys likely kept the bytes in a latin1 VARCHAR(16). The new code finds
        # them there only after the upgrade SQL makes the column binary.
        $config->connect->do('ALTER TABLE api_keys MODIFY value VARCHAR(16) CHARACTER SET latin1 NOT NULL');

        ok(dies { $user->gen_api_key('new key') }, "An old MySQL api_keys.value is too short for a new key");
        $db->load_sql(harness_ui => "$ROOT/share/schema/changes/api_key_value/MySQL.sql");
    }

    my $key = $user->gen_api_key('new key');
    ok($key, "A new API key");

    is($upload->request(upload_request($_))->code, 200, "upload with API key $_") for $key->field('value'), $expect->{api_key}->{value};
}

# Sweeps with the foreign keys put back in the form they had before the schema gave them ON DELETE rules, as a
# database built from an older schema has them.
sub check_sweep {
    my ($config, $mysql) = @_;

    my $orm = $config->orm;
    my $dbh = $orm->connection->dbh;
    for my $fk (qw{binaries/event_id/events events/job_key/jobs job_fields/job_key/jobs reporting/event_id/events resources/resource_batch_id/resource_batch run_fields/run_id/runs sweeps/run_id/runs}) {
        my ($table, $field, $parent) = split m{/}, $fk;
        my $schema = $mysql ? 'DATABASE()' : 'current_schema()';
        my ($name) = $dbh->selectrow_array(<<"        EOT", undef, $table, $field) or die "No foreign key on $table.$field";
            SELECT tc.constraint_name
              FROM information_schema.table_constraints tc
              JOIN information_schema.key_column_usage kcu
                ON kcu.constraint_name = tc.constraint_name AND kcu.table_schema = tc.table_schema AND kcu.table_name = tc.table_name
             WHERE tc.constraint_type = 'FOREIGN KEY' AND tc.table_schema = $schema AND tc.table_name = ? AND kcu.column_name = ?
        EOT
        $dbh->do("ALTER TABLE $table DROP " . ($mysql ? 'FOREIGN KEY' : 'CONSTRAINT') . ' ' . $dbh->quote_identifier($name));
        $dbh->do("ALTER TABLE $table ADD FOREIGN KEY ($field) REFERENCES $parent ($field)");
    }

    $orm->handle('runs')->where({pinned => 0})->update({added => '2020-01-01 00:00:00'});

    quietly(sub { Test2::Harness::UI::Sweeper->new(config => $config, interval => '1 day')->sweep });

    is($orm->handle($_)->count, 0, "every row of $_ is swept") for qw/runs run_fields jobs job_fields events binaries reporting coverage resource_batch resources/;
}

# Without a log, sends one whose header names no run, so each upload queues a new run.
sub upload_request {
    my ($key, $log) = @_;

    $log //= do {
        my $file = "$tmp/empty.jsonl.gz";
        IO::Compress::Gzip::gzip(\"{}\n" => $file) or die "gzip failed: $IO::Compress::Gzip::GzipError";
        $file;
    };

    return POST(
        'http://localhost/upload',
        Content_Type => 'form-data',
        Content      => [
            action   => 'Upload Log',
            json     => 1,
            project  => 'legacy',
            mode     => 'complete',
            api_key  => $key,
            log_file => [$log],
        ],
    );
}

sub get_json {
    my ($test, $path) = @_;

    my $res = $test->request(GET("http://localhost$path"));
    unless ($res->code == 200) {
        fail("GET $path: " . $res->code);
        diag($res->decoded_content);
        return {};
    }

    return $JSON->decode($res->content) unless ($res->header('Content-Type') // '') =~ m/jsonl/;
    return [map { $JSON->decode($_) } grep { m/\S/ } split m/\n/, $res->content];
}

sub quietly {
    my ($code) = @_;

    open(my $orig, '>&', \*STDOUT)    or die "Could not dup STDOUT: $!";
    open(STDOUT,   '>',  '/dev/null') or die "Could not redirect STDOUT: $!";

    my $ok  = eval { $code->(); 1 };
    my $err = $@;

    open(STDOUT, '>&', $orig) or die "Could not restore STDOUT: $!";
    die $err unless $ok;
}

sub read_file {
    my ($file) = @_;
    open(my $fh, '<', $file) or die "Could not open '$file': $!";
    local $/;
    return <$fh>;
}
