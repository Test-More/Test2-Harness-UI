use strict;
use warnings;

# Agent Note: runs the benchmark paths with ONE checkout's code (master's DBIx::Class code or the QuickORM code) and
# writes the timings as JSON. bench.pl starts it once per checkout, so the two checkouts never share a process. Usage:
# author_tools/bench/README.md (AI/agent document), "Running". Every statement goes through the DBI hooks below,
# which count statements and refuse (die, and fail the run) a write in read mode, or a statement to any database other
# than the kit's scratch databases in write and setup mode.

use FindBin;
use lib "$FindBin::Bin/../../xt/demo/lib";

use HTTP::Request;
use IO::Uncompress::Bunzip2 qw/$Bunzip2Error/;
use JSON::PP;
use Plack::Test;
use Plack::Util;
use Time::HiRes qw/time sleep/;
use URI::Escape qw/uri_escape/;

use DBI;

my $JSON = JSON::PP->new->utf8->canonical(1);

my @STAT_TYPES = qw/run_list coverage uncovered user_summary expensive_users expensive_files expensive_subtests/;

# Statements read mode lets through, unless they match $NOT_READ. Anything else is refused.
my $READ_ONLY = qr/^\s*(?:SELECT|WITH|SHOW|EXPLAIN|DESCRIBE|SET|BEGIN|START\s+TRANSACTION|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)\b/i;
my $NOT_READ  = qr/^\s*(?:SET\b.*\b(?:GLOBAL|PERSIST|PERSIST_ONLY|transaction_read_only|tx_read_only)\b|(?:SET|START)\b.*\bREAD\s+WRITE\b)/is;

# The errors MySQL and MariaDB give a statement stopped by bench.pl's --cap.
my $CAPPED = qr/maximum statement execution time exceeded|max_statement_time exceeded/i;

# Lookups of file, source, and sub names (the importer's per-process id cache).
my $NAME_SELECT = qr/^\s*SELECT\b.*\bFROM\s+[`"]?(?:test_files|source_files|source_subs)\b/is;

our ($QUERIES, $NAME_SELECTS, $DEPTH, @REFUSED) = (0, 0, 0);

my ($spec_file) = @ARGV or die "Usage: $0 SPEC.json\n";
my $spec = $JSON->decode(slurp($spec_file));

my $code = $spec->{code};
my $kind = -e "$code/lib/Test2/Harness/UI/Schema.pm" ? 'master' : 'branch';

$ENV{TZ}                = 'UTC';
$ENV{T2_HARNESS_UI_ENV} = 'dev';
chdir($code) or die "Could not chdir to '$code': $!";
unshift @INC => "$code/lib";

install_hooks($spec->{mode} eq 'read' ? \&check_read : \&check_scratch);

my $adapter_class = $kind eq 'master' ? 'DemoGolden::Master' : 'DemoGolden::QuickORM';
eval "require $adapter_class; 1" or die $@;

my %MODE = (
    read  => \&run_read,
    write => \&run_write,
    setup => \&run_setup,
);

my $result = eval { $MODE{$spec->{mode}}->() } || {error => $@};
$result->{kind}    = $kind;
$result->{refused} = \@REFUSED if @REFUSED;

open(my $fh, '>', $spec->{result}) or die "Could not open '$spec->{result}': $!";
print $fh $JSON->encode($result);
close($fh) or die "Could not write '$spec->{result}': $!";

die $result->{error} if $result->{error} && !@REFUSED;
exit(@REFUSED ? 2 : 0);

sub slurp {
    my ($file) = @_;
    open(my $fh, '<', $file) or die "Could not open '$file': $!";
    local $/;
    return scalar <$fh>;
}

sub install_hooks {
    my ($check) = @_;

    no strict 'refs';
    no warnings 'redefine';

    my %how = (
        'DBI::st::execute' => sub { ($_[0]->{Database}, $_[0]->{Statement}) },
        map {
            ("DBI::db::$_" => sub { ($_[0], ref($_[1]) ? $_[1]->{Statement} : $_[1]) })
        } qw/do selectrow_array selectrow_arrayref selectrow_hashref selectall_arrayref selectall_hashref selectcol_arrayref/,
    );

    for my $name (keys %how) {
        my $orig = \&{$name};
        my $find = $how{$name};

        *{$name} = sub {
            # Driver methods built on other DBI methods count once.
            return $orig->(@_) if $DEPTH;
            local $DEPTH = 1;

            my ($dbh, $sql) = $find->(@_);
            $sql //= '';

            if (my $why = $check->($dbh, $sql)) {
                push @REFUSED => $why;
                print STDERR "\n*** BENCH KIT REFUSED A STATEMENT: $why\n*** STOP AND REPORT THIS. NOTHING WAS SENT.\n\n";
                die "BENCH KIT REFUSED A STATEMENT: $why\n";
            }

            $QUERIES++;
            $NAME_SELECTS++ if $sql =~ $NAME_SELECT;

            return $orig->(@_) if wantarray;
            return scalar $orig->(@_);
        };
    }
}

sub check_read {
    my ($dbh, $sql) = @_;
    return undef if $sql =~ $READ_ONLY && $sql !~ $NOT_READ;
    return "read mode allows only reads, got: " . substr($sql, 0, 300);
}

sub check_scratch {
    my ($dbh, $sql) = @_;

    my $name = ($dbh && $dbh->{Name}) // '';
    my ($db) = $name =~ m/(?:^|;)(?:database|dbname|db)=([^;]+)/;

    return "connection '$name' is not to one of the kit's scratch databases"
        unless $db && $db =~ m/^bench_[0-9a-f]{16}$/ && grep { $_->{name} eq $db } scratch_dbs();

    return "USE is not allowed: $sql" if $sql =~ m/^\s*USE\b/i;
    return undef;
}

sub scratch_dbs {
    grep { $_ } @{$spec}{qw/db sync_db/};
}

# Dies unless the database is one bench.pl created: a bench_ name and the
# marker row holding this run's token.
sub assert_scratch {
    my ($db) = @_;

    my $dbh       = DBI->connect($db->{dsn}, $spec->{user}, $spec->{pass}, {RaiseError => 1, PrintError => 0, AutoCommit => 1});
    my ($current) = $dbh->selectrow_array('SELECT DATABASE()');
    my ($token)   = eval { $dbh->selectrow_array('SELECT token FROM bench_kit_marker') };
    $dbh->disconnect;

    return if ($current // '') eq $db->{name} && $db->{name} =~ m/^bench_[0-9a-f]{16}$/ && ($token // '') eq $db->{token};

    die "\n*** REFUSING TO WRITE: '" . ($current // 'undef') . "' is not a scratch database this bench run created.\n*** STOP AND REPORT THIS.\n\n";
}

sub new_config {
    my ($dsn) = @_;

    require Test2::Harness::UI::Config;
    return Test2::Harness::UI::Config->new(
        dbi_dsn     => $dsn,
        dbi_user    => $spec->{user},
        dbi_pass    => $spec->{pass},
        single_user => 1,
        show_user   => 1,
    );
}

sub new_adapter {
    my ($config) = @_;
    my $adapter = $adapter_class->new(code => $code, family => 'mysql', qdb_driver => 'none');
    $adapter->{config} = $config;
    return $adapter;
}

sub new_uuid {
    my $hex = join '' => map { sprintf('%04x', int(rand(65536))) } 1 .. 8;
    substr($hex, 12, 1, '4');
    substr($hex, 16, 1, (qw/8 9 a b/)[int(rand(4))]);
    return join '-' => map { substr($hex, $_->[0], $_->[1]) } [0, 8], [8, 4], [12, 4], [16, 4], [20, 12];
}

sub median {
    my @s = sort { $a <=> $b } @_;
    return undef unless @s;
    return $s[$#s / 2] if @s % 2;
    return ($s[@s / 2 - 1] + $s[@s / 2]) / 2;
}

# Runs $code once untimed and then $n times, each returning
# {ms, queries, status}. Never dies: a failure is recorded on the path. A path
# stopped by the statement cap is marked capped and not tried again.
sub measure {
    my ($name, $n, $code, %extra) = @_;

    my $path = {name => $name, %extra, ms => [], queries => []};
    return $path if $spec->{only} && $name !~ m/$spec->{only}/;
    return $path if $spec->{skip} && $name =~ m/$spec->{skip}/;

    for my $i (0 .. $n) {
        my $r;
        unless (eval { $r = $code->(); 1 }) {
            my $err = $@;
            if ($err =~ $CAPPED) { $path->{capped} = 1 }
            else                 { ($path->{error} = $err) =~ s/\n.*//s }
            last;
        }

        if ($r->{status} && $r->{status} ne '200' && ($r->{body} // '') =~ $CAPPED) {
            $path->{capped} = 1;
            last;
        }

        $path->{status} //= $r->{status};
        $path->{error}  //= "status $r->{status}" if $r->{status} && $r->{status} ne '200';
        next unless $i;    # warm-up

        push @{$path->{ms}}      => $r->{ms};
        push @{$path->{queries}} => $r->{queries};
        die "Refused statement, stopping\n" if @REFUSED;
    }

    print STDERR sprintf("  %-40s %s\n", $name, $path->{capped} ? 'CAPPED' : $path->{error} // sprintf('%.1f ms', median(@{$path->{ms}}) // 0));
    return $path;
}

sub timed {
    my ($code) = @_;
    my ($t0, $q0, $n0) = (time, $QUERIES, $NAME_SELECTS);
    my $status = $code->();
    return {ms => (time - $t0) * 1000, queries => $QUERIES - $q0, name_selects => $NAME_SELECTS - $n0, status => $status};
}

# Master's stream routes poll every 0.2 seconds until they are done, and the
# ones that never finish (all runs) send a keep-alive newline after a second
# with nothing new. The stream ends at that newline. Time and statement count
# are taken at the last data line, so neither wait counts.
our ($LAST_T, $LAST_Q);

sub wrap_app {
    my ($app) = @_;

    return sub {
        my $env = shift;

        my $connected = 1;
        $env->{'psgix.io'} = Plack::Util::inline_object(connected => sub { $connected });

        return Plack::Util::response_cb(
            $app->($env),
            sub {
                return sub {
                    my $chunk = shift;
                    if (defined $chunk) {
                        if ($chunk eq "\n") { $connected = 0 }
                        else                { ($LAST_T, $LAST_Q) = (time, $QUERIES) }
                    }
                    return $chunk;
                };
            },
        );
    };
}

sub request {
    my ($app, $method, $path, $content) = @_;

    return poll_view($app, $path) if $method eq 'POLL';

    my $req = HTTP::Request->new($method => "http://localhost$path");
    $req->header('User-Agent' => 'yath-ui-bench');
    if (defined $content) {
        $req->header('Content-Type' => 'application/json');
        $req->content($content);
    }

    local ($LAST_T, $LAST_Q);
    my ($t0, $q0) = (time, $QUERIES);

    my $res = Plack::Test->create(wrap_app($app))->request($req);

    my ($t1, $q1) = $LAST_T ? ($LAST_T, $LAST_Q) : (time, $QUERIES);
    return {ms => ($t1 - $t0) * 1000, queries => $q1 - $q0, status => $res->code, body => $res->content};
}

# The branch's live views poll instead of streaming. This loads one as the browser does: a POST with the empty
# cursor, then, while a run's jobs or a job's events come in pages, a POST at once with the cursor the last answer gave.
sub poll_view {
    my ($app, $path) = @_;

    my (%cursor, %sum);
    while (1) {
        my $r = request($app, POST => $path, $JSON->encode(\%cursor));
        $sum{$_} += $r->{$_} for qw/ms queries/;
        $sum{status} = $r->{status};
        return {%sum, body => $r->{body}} unless $r->{status} eq '200';

        my $data = $JSON->decode($r->{body});
        my ($job, $event) = @{$data}{qw/job event/};
        return \%sum unless ($job && $job->{more}) || ($event && $event->{more});

        $cursor{$_}    = {since => $data->{$_}->{since}, track => $data->{$_}->{track}, offset => $data->{$_}->{offset}} for grep { $data->{$_} } qw/run job/;
        $cursor{event} = {since => $event->{since}, top => $event->{top}} if $event;
    }
}

sub read_paths {
    my ($ids) = @_;

    my ($p, $u) = map { uri_escape($_) } @{$ids}{qw/project username/};
    my ($run, $job, $event) = @{$ids}{qw/run_id job_key event_id/};
    my $json = '?content-type=application/json';

    my @paths;
    for my $type (@STAT_TYPES) {
        push @paths => ["stats $type n=25", POST => "/project/$p/stats", [{type => $type, n => 25}]];
        push @paths => ["stats $type range", POST => "/project/$p/stats", [{type => $type, start_date => $ids->{start_date}, end_date => $ids->{end_date}}]];
    }

    push @paths => (
        ['durations',        GET => "/durations/$p$json"],
        ['durations median', GET => "/durations/$p/median$json"],
        ['recent',           GET => "/recent/$p/$u"],
        live_paths($run, $job),
        ['coverage newest', GET => '/coverage/' . uri_escape($ids->{coverage_project})],
        ['run',             GET => "/run/$run"],
        ['job',             GET => "/job/$job"],
        ['event',           GET => "/event/$event"],
        ['lookup run',      GET => "/lookup/data/$run"],
        ['files',           GET => "/files/$run/json"],
        ['rerun',           GET => "/rerun/$run"],
    );

    return @paths;
}

# The live views: master streams them, the branch polls (see poll_view()).
sub live_paths {
    my ($run, $job) = @_;

    my ($method, $base) = $kind eq 'master' ? (GET => '/stream') : (POLL => '/poll');
    return (
        ['live: run list first page', $method => $base],
        ['live: run view',            $method => "$base/$run"],
        ['live: job view',            $method => "$base/$run/$job"],
    );
}

sub run_read {
    require Test2::Harness::UI;
    require Test2::Harness::UI::Controller;

    # Every request without a session cookie INSERTs a session row. Turning
    # sessions off keeps the requests read-only. Single-user mode needs none.
    {
        no warnings qw/once redefine/;
        *Test2::Harness::UI::Controller::uses_session = sub { 0 };
    }

    my $n   = $spec->{iterations};
    my $ids = $spec->{ids};

    new_adapter(new_config($spec->{dsn}));    # loads the code

    # A new Config (and connection) per request, as master's psgi files do.
    my $per_request = sub {
        my ($method, $path, $content) = @_;
        my $config = new_config($spec->{dsn});
        my $r      = request(Test2::Harness::UI->new(config => $config)->to_app, $method, $path, $content);
        $config->disconnect;
        return $r;
    };

    my @paths;
    for my $route (read_paths($ids)) {
        my ($name, $method, $path, $content) = @$route;
        $content = $JSON->encode($content) if ref $content;
        push @paths => measure($name, $n, sub { $per_request->($method, $path, $content) });
    }

    my ($project, $username) = @{$ids}{qw/project username/};
    push @paths => measure(
        'vague_run_search', $n,
        sub {
            my $config = new_config($spec->{dsn});
            my $r      = timed(
                sub {
                    my $run =
                          $kind eq 'master'
                        ? $config->schema->vague_run_search(project_name => $project, username => $username)
                        : $config->orm->vague_run_search(project_name => $project, username => $username, legacy_uuid_lookup => $config->legacy_uuid_lookup);
                    return $run ? 200 : 404;
                }
            );
            $config->disconnect;
            return $r;
        }
    );

    my $out = {paths => \@paths};
    $out->{persistent} = persistent_connection($ids) if $kind eq 'branch';
    return $out;
}

# The same requests with one Config (one connection) for all of them, as a worker that keeps its connection would.
sub persistent_connection {
    my ($ids) = @_;

    my $config = new_config($spec->{dsn});
    my $app    = Test2::Harness::UI->new(config => $config)->to_app;

    my $p = uri_escape($ids->{project});
    my $u = uri_escape($ids->{username});

    my @paths = map {
        my ($name, $method, $path) = @$_;
        measure("$name (persistent)", $spec->{iterations} * 2, sub { request($app, $method, $path) })
    } ['recent', GET => "/recent/$p/$u"], (live_paths(@{$ids}{qw/run_id job_key/}))[0];

    $config->disconnect;
    return \@paths;
}

sub load_schema {
    my ($db) = @_;

    assert_scratch($db);

    if ($kind eq 'branch') {
        require Test2::Harness::UI::ORM;
        Test2::Harness::UI::ORM->build_schema(credentials => {dsn => $db->{dsn}, user => $spec->{user}, pass => $spec->{pass}});
        return;
    }

    my $dbh = DBI->connect($db->{dsn}, $spec->{user}, $spec->{pass}, {RaiseError => 1, PrintError => 0, AutoCommit => 1});
    $dbh->do($_) for grep { m/\S/ } split /;\s*$/m, slurp('share/schema/MySQL.sql');
    $dbh->disconnect;
}

# Writes the log uncompressed with every UUID in it replaced by a new one, so
# the same log can be imported again into one database. Returns the line count.
sub fresh_copy {
    my ($log, $dest) = @_;

    my $in = $log =~ m/\.bz2$/ ? IO::Uncompress::Bunzip2->new($log) : do { open(my $fh, '<', $log) or die "Could not open '$log': $!"; $fh };
    die "Could not open '$log': $Bunzip2Error" unless $in;
    open(my $out, '>', $dest) or die "Could not open '$dest': $!";

    my (%map, $n);
    while (my $line = <$in>) {
        $line =~ s{([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})}{$map{lc $1} //= new_uuid()}ge;
        print $out $line;
        $n++;
    }

    close($out) or die "Could not write '$dest': $!";
    return $n;
}

# Loads the schema into the scratch database and imports every log
# $iterations times, each a new run. Returns the import paths and the
# imported runs.
sub import_logs {
    my ($n) = @_;

    load_schema($spec->{db});

    my $config  = new_config($spec->{db}->{dsn});
    my $adapter = new_adapter($config);

    my $user_id = $adapter->create_user(new_uuid(), 'bench');

    my (@paths, %runs);
    for my $log (@{$spec->{logs}}) {
        my ($base) = $log =~ m{([^/]+?)\.jsonl(?:\.bz2)?$};
        my $project_id = $adapter->create_project(new_uuid(), $base);

        my $path = {name => "import $base", ms => [], queries => [], name_selects => []};
        push @paths => $path;

        my $copy = "$spec->{result}.import.jsonl";
        for (1 .. $n) {
            $path->{lines} = fresh_copy($log, $copy);

            my $run_id = new_uuid();
            my $import = sub {
                my $res = $adapter->import_log(name => "$base.jsonl", file => $copy, run_id => $run_id, user_id => $user_id, project_id => $project_id);
                die "import status $res->{status}: " . ($res->{error} // '') . "\n" unless $res->{status} eq 'complete';
                return 200;
            };

            my $r;
            my $ok  = eval { $r = timed($import); 1 };
            my $err = $@;
            die "Refused statement, stopping\n" if @REFUSED;
            unless ($ok) {
                ($path->{error} = $err) =~ s/\n.*//s;
                last;
            }

            push @{$path->{ms}}           => $r->{ms};
            push @{$path->{queries}}      => $r->{queries};
            push @{$path->{name_selects}} => $r->{name_selects};
            push @{$runs{$base}}          => $run_id;
            print STDERR sprintf("  %-40s %.1f ms\n", $path->{name}, $r->{ms});
        }
        unlink($copy);
    }

    return ($config, \@paths, \%runs);
}

sub run_setup {
    my (undef, $paths) = import_logs($spec->{iterations});
    return {paths => $paths};
}

sub run_write {
    my ($config, $paths, $runs) = import_logs($spec->{iterations});

    # Each iteration syncs a different run of the first log.
    my ($log) = sort keys %$runs;
    push @$paths => sync_runs($config, $log, $runs->{$log});

    my $total = 0;
    $total += @$_ for values %$runs;
    push @$paths => sweep_runs($config, $total);

    $config->disconnect;
    return {paths => $paths};
}

# Exports each run to a file and imports it into the sync scratch database,
# timing the two halves separately.
sub sync_runs {
    my ($config, $log, $ids) = @_;

    load_schema($spec->{sync_db});
    my $to = new_config($spec->{sync_db}->{dsn});

    require Test2::Harness::UI::Sync;
    my $sync = Test2::Harness::UI::Sync->new;

    my $file = "$spec->{result}.sync.jsonl";
    my %from = $kind eq 'master' ? (dbh => $config->connect) : (orm => $config->orm);
    my %into = $kind eq 'master' ? (dbh => $to->connect)     : (orm => $to->orm);

    my %export = (name => "sync export ($log run)", ms => [], queries => []);
    my %import = (name => "sync import ($log run)", ms => [], queries => []);

    my $write = sub {
        my ($run_id) = @_;
        open(my $wh, '>', $file) or die "Could not open '$file': $!";
        $sync->write_sync(%from, run_ids => [$run_id], wh => $wh);
        close($wh) or die "Could not write '$file': $!";
        return 200;
    };

    my $read = sub {
        my ($run_id) = @_;
        open(my $rh, '<', $file) or die "Could not open '$file': $!";
        $sync->read_sync(%into, run_ids => [$run_id], rh => $rh);
        return 200;
    };

    for my $run_id (@$ids) {
        my ($out, $in);
        my $ok = eval {
            $out = timed(sub { $write->($run_id) });
            $in  = timed(sub { $read->($run_id) });
            1;
        };
        my $err = $@;
        unless ($ok) {
            ($export{error} = $err) =~ s/\n.*//s;
            last;
        }
        push @{$export{$_}} => $out->{$_} for qw/ms queries/;
        push @{$import{$_}} => $in->{$_}  for qw/ms queries/;
    }
    unlink($file);

    my ($synced) = $to->connect->selectrow_array('SELECT COUNT(*) FROM runs');
    $import{error} //= "$synced of " . scalar(@$ids) . " runs arrived" unless $synced == @$ids;
    $to->disconnect;

    return (\%export, \%import);
}

sub sweep_runs {
    my ($config, $total) = @_;

    # MySQL keeps run timestamps to the second, and the sweep takes runs added
    # before now.
    sleep 1.1;

    my %sweep = (name => "sweep all runs", runs => $total);
    require Test2::Harness::UI::Sweeper;

    my $r;
    my $ok = eval {
        $r = timed(sub { Test2::Harness::UI::Sweeper->new(config => $config, interval => '0 day')->sweep; 200 });
        1;
    };
    my $err = $@;
    if ($ok) {
        @sweep{qw/ms queries/} = ([$r->{ms}], [$r->{queries}]);
        my ($left) = $config->connect->selectrow_array('SELECT COUNT(*) FROM runs');
        $sweep{error} = "$left runs left after the sweep" if $left;
    }
    else {
        ($sweep{error} = $err) =~ s/\n.*//s;
    }

    return \%sweep;
}
