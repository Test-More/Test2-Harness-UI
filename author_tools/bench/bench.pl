use strict;
use warnings;

# Agent Note: the yath-ui database benchmark kit. It runs the same paths with master's code and with this checkout's
# code against the same MySQL-family server and prints the two side by side. author_tools/bench/README.md (AI/agent
# document) covers usage, the read, write, and setup modes, and the placeholders that replace names and ids in the
# output, under "Hard rules", "Running", and "Anonymized output".

use Cwd qw/abs_path/;
use File::Path qw/make_path/;
use File::Temp qw/tempdir/;
use FindBin;
use Getopt::Long;
use JSON::PP;
use POSIX qw/strftime/;
use Time::HiRes qw/time/;

use DBI;

my $JSON = JSON::PP->new->utf8->canonical(1)->pretty(1);

# The errors MySQL and MariaDB give a statement stopped by --cap.
my $CAPPED = qr/maximum statement execution time exceeded|max_statement_time exceeded/i;
my $SIDE   = "$FindBin::Bin/side.pl";

my ($mode, @args) = @ARGV;
die "Usage: $0 read|write|setup --dsn DSN --master DIR [options]\n" unless $mode && $mode =~ m/^(?:read|write|setup)$/;
local @ARGV = @args;

my %opt = (
    branch => abs_path("$FindBin::Bin/../.."),
    user   => '',
    pass   => '',
    out    => 'bench-results-' . strftime('%Y%m%d-%H%M%S', localtime),
);
GetOptions(
    'dsn=s'        => \$opt{dsn},
    'user=s'       => \$opt{user},
    'pass=s'       => \$opt{pass},
    'master=s'     => \$opt{master},
    'branch=s'     => \$opt{branch},
    'iterations=i' => \$opt{iterations},
    'only=s'       => \$opt{only},
    'skip=s'       => \$opt{skip},
    'cap=f'        => \$opt{cap},
    'project=s'    => \$opt{project},
    'log=s@'       => \$opt{logs},
    'out=s'        => \$opt{out},
) or die "Invalid options\n";

die "--dsn is required\n"                                                            unless $opt{dsn};
die "--dsn must be a dbi:MariaDB: DSN, master's dbi:mysql: DSN is derived from it\n" unless $opt{dsn} =~ m/^dbi:MariaDB:/i;
die "--master must be a checkout of master\n"                                        unless $opt{master} && -e "$opt{master}/lib/Test2/Harness/UI/Schema.pm";
die "--branch must be a checkout of the QuickORM branch\n"                           unless -e "$opt{branch}/lib/Test2/Harness/UI/ORM.pm";
$opt{$_} = abs_path($opt{$_}) for qw/master branch/;
$opt{iterations} //= $mode eq 'read' ? 5 : 3;
$opt{logs}       //= [map { "$opt{branch}/demo/$_.jsonl.bz2" } qw/large moose/];
$opt{logs} = [map { abs_path($_) // die "No such log '$_'\n" } @{$opt{logs}}];

# Printed as given, since the absolute path names the home directory.
my $OUT_SHOWN = $opt{out};
make_path($opt{out});
$opt{out} = abs_path($opt{out});

# The sides' specs hold the password, so they stay out of --out.
my $TMP = tempdir(CLEANUP => 1);

# Each name or id that must not reach the output, lower-cased, and its placeholder.
my (%ANON, %ANON_COUNT);
anon_dsn();

my %meta = (
    mode       => $mode,
    date       => strftime('%Y-%m-%d %H:%M:%S %Z', localtime),
    iterations => $opt{iterations},
    cap        => $opt{cap},
    master     => commit($opt{master}),
    branch     => commit($opt{branch}),
);

# Scratch databases this process created: name => token.
my %CREATED;
my $SERVER;

my %RUN = (read => \&run_read, write => \&run_write, setup => \&run_setup);
my $ok  = eval { $RUN{$mode}->(); 1 };
my $err = $@;
drop_scratch()  unless $mode eq 'setup';
die scrub($err) unless $ok;
exit 0;

sub commit {
    my ($dir) = @_;
    my $sha = `git -C '$dir' rev-parse --short HEAD 2>/dev/null` // '';
    chomp($sha);
    return $sha || 'unknown';
}

# Returns the placeholder for $value, such as project-1, the same one each time.
sub anon {
    my ($kind, $value) = @_;
    return $value unless defined($value) && length($value);
    return $ANON{lc $value} //= $kind . '-' . ++$ANON_COUNT{$kind};
}

# Gives more values the placeholder of the first.
sub alias {
    my ($kind, $value, @more) = @_;
    my $placeholder = anon($kind, $value);
    $ANON{lc $_} = $placeholder for grep { defined($_) && length($_) } @more;
    return $placeholder;
}

# An id read as hex, under the hex and both string forms the two checkouts print.
sub anon_id {
    my ($kind, $hex) = @_;
    return alias($kind, $hex, plain_string($hex), legacy_string($hex));
}

sub anon_dsn {
    anon(host     => $1) if $opt{dsn} =~ m/[:;]host=([^;]+)/i;
    anon(database => $1) if $opt{dsn} =~ m/[:;](?:database|dbname|db)=([^;]+)/i;
    anon(dbuser   => $opt{user});
    anon(password => $opt{pass});
}

# Replaces every value anon() gave a placeholder, then anything left that looks
# like an id, a sha, an email address, an IP address, or an absolute path.
sub scrub {
    my ($text) = @_;
    return $text unless defined($text) && length($text);

    for my $value (sort { length($b) <=> length($a) || $a cmp $b } keys %ANON) {
        $text =~ s/(?<![\w-])\Q$value\E(?![\w-])/$ANON{$value}/gi;
    }

    $text =~ s/\b[0-9a-f]{8}-?[0-9a-f]{4}-?[0-9a-f]{4}-?[0-9a-f]{4}-?[0-9a-f]{12}\b/uuid/gi;
    $text =~ s/\b[0-9a-f]{40}(?:[0-9a-f]{24})?\b/sha/gi;
    $text =~ s/[\w.+-]+\@[\w-]+(?:\.[\w-]+)+/email/g;
    $text =~ s/\b\d{1,3}(?:\.\d{1,3}){3}\b/ip/g;
    $text =~ s{(?<![\w.])(?:/[\w.+-]+)+/([\w.+-]+)}{.../$1}g;
    return $text;
}

# Scrubs the error of every path a side measured.
sub scrub_side {
    my ($result) = @_;
    for my $path (@{$result->{paths} // []}, @{$result->{persistent} // []}) {
        $path->{error} = scrub($path->{error}) if $path->{error};
    }
    $result->{error} = scrub($result->{error}) if $result->{error};
    return $result;
}

sub scrub_file {
    my ($file) = @_;
    return unless -e $file;
    my $text = do { local (@ARGV, $/) = ($file); <> };
    open(my $fh, '>', $file) or die "Could not write '$file': $!";
    print $fh scrub($text);
    close($fh) or die "Could not write '$file': $!";
}

sub db_name {
    my ($dsn)  = @_;
    my ($name) = $dsn =~ m/[:;](?:database|dbname|db)=([^;]+)/i;
    return $name;
}

sub add_attr {
    my ($dsn, $attr) = @_;
    return $dsn =~ m/:$/ ? "$dsn$attr" : "$dsn;$attr";
}

# Master connects through DBD::mysql, the branch through DBD::MariaDB.
sub master_dsn {
    my ($dsn) = @_;
    $dsn =~ s/^dbi:MariaDB:/dbi:mysql:/i;
    $dsn =~ s/(^|[:;])mariadb_/$1mysql_/gi;
    return $dsn;
}

sub connect_db {
    my ($dsn) = @_;
    return DBI->connect($dsn, $opt{user}, $opt{pass}, {RaiseError => 1, PrintError => 0, AutoCommit => 1});
}

sub run_side {
    my ($code, %spec) = @_;

    my $kind = $code eq $opt{master} ? 'master' : 'branch';
    my $file = "$TMP/$kind-$mode";
    my $log  = "$opt{out}/$kind-$mode.log";

    %spec = (
        %spec,
        mode       => $mode,
        code       => $code,
        user       => $opt{user},
        pass       => $opt{pass},
        iterations => $opt{iterations},
        only       => $opt{only},
        skip       => $opt{skip},
        logs       => $opt{logs},
        result     => "$file.json",
    );

    open(my $fh, '>', "$file.spec") or die "Could not write '$file.spec': $!";
    print $fh $JSON->encode(\%spec);
    close($fh);

    print "\n== $kind ($meta{$kind}), output in $OUT_SHOWN/$kind-$mode.log\n";

    # The side's progress lines are scrubbed on their way to the terminal. A
    # path's name is the kit's own text, so only what follows it is scrubbed.
    pipe(my $err_r, my $err_w) or die "Could not open a pipe: $!";
    my $pid = fork // die "Could not fork: $!";
    unless ($pid) {
        close($err_r);
        open(STDOUT, '>',  $log)   or die "Could not open '$log': $!";
        open(STDERR, '>&', $err_w) or die "Could not redirect STDERR: $!";
        exec($^X, $SIDE, "$file.spec") or die "Could not run $SIDE: $!";
    }
    close($err_w);
    print STDERR m/^(  .{40} )(.*)$/s ? $1 . scrub($2) : scrub($_) while <$err_r>;
    waitpid($pid, 0);
    my $exit = $? >> 8;
    scrub_file($log);

    my $result = -s "$file.json"
        ? $JSON->decode(
        do { local (@ARGV, $/) = ("$file.json"); <> }
        )
        : undef;

    if ($result && $result->{refused}) {
        print STDERR "\n" . ('*' x 72) . "\n";
        print STDERR "*** THE KIT REFUSED A STATEMENT FROM THE $kind CODE. NOTHING WAS SENT.\n";
        print STDERR "*** " . scrub($_) . "\n" for @{$result->{refused}};
        print STDERR "*** STOP HERE AND REPORT THIS OUTPUT. DO NOT WORK AROUND IT.\n";
        print STDERR ('*' x 72) . "\n";
        die "The kit refused a statement, stopped.\n";
    }

    die "The $kind side failed (exit $exit), see $OUT_SHOWN/$kind-$mode.log\n" if $exit || !$result;
    return scrub_side($result);
}

sub run_read {
    my $name = db_name($opt{dsn}) or die "read mode needs the database name in --dsn (database=...)\n";

    # A read-only session on top of the statement check in side.pl: the server
    # itself rejects any write.
    my $ro  = 'SET SESSION TRANSACTION READ ONLY';
    my $dbh = connect_db(add_attr($opt{dsn}, "mariadb_init_command=$ro"));
    server_info($dbh);

    # The init command is one statement, so with --cap read-only is set as a variable beside the cap.
    $ro = 'SET SESSION transaction_read_only = ON, ' . cap_setting() if $opt{cap};

    my $branch = add_attr($opt{dsn}, "mariadb_init_command=$ro");
    my $master = master_dsn($branch);

    $meta{tables} = table_sizes($dbh, $name);

    my $pick = pick_ids($dbh);
    $meta{picked} = {
        project          => anon(project => $pick->{project}),
        coverage_project => anon(project => $pick->{coverage_project}),
        username         => anon(user    => $pick->{username}),
        runs_in_project  => $pick->{runs_in_project},
    };

    my %ids = (map { $_ => $pick->{$_} } qw/project coverage_project username start_date end_date/);
    my $m   = run_side($opt{master}, dsn => $master, ids => {%ids, map { $_ => legacy_string($pick->{hex}->{$_}) } keys %{$pick->{hex}}});
    my $b   = run_side($opt{branch}, dsn => $branch, ids => {%ids, map { $_ => plain_string($pick->{hex}->{$_}) } keys %{$pick->{hex}}});

    my $indexes = $opt{only} ? [] : explain_candidates($dbh, $pick, 0);
    $dbh->disconnect;

    report($m, $b, $indexes);
}

sub server_info {
    my ($dbh) = @_;
    @meta{qw/server buffer_pool max_packet/} = $dbh->selectrow_array('SELECT VERSION(), @@innodb_buffer_pool_size, @@max_allowed_packet');
}

# The session variable that stops a statement after --cap seconds.
sub cap_setting {
    return "max_statement_time = $opt{cap}" if $meta{server} =~ m/MariaDB/i;
    return "max_execution_time = " . int($opt{cap} * 1000);
}

# Estimated rows and data and index sizes of each table, from the server's statistics.
sub table_sizes {
    my ($dbh, $name) = @_;
    return $dbh->selectall_arrayref('SELECT TABLE_NAME AS name, TABLE_ROWS AS est_rows, DATA_LENGTH AS data, INDEX_LENGTH AS idx FROM information_schema.TABLES WHERE TABLE_SCHEMA = ? ORDER BY TABLE_NAME', {Slice => {}}, $name);
}

# Picks the project with the most runs (or --project), its newest complete
# run, that run's first failing job (else its first job), and the job's
# first event.
sub pick_ids {
    my ($dbh) = @_;

    print "Picking ids from the database ...\n";

    my ($project_id, $project) =
          $opt{project}
        ? $dbh->selectrow_array('SELECT HEX(project_id), name FROM projects WHERE name = ?', undef, $opt{project})
        : $dbh->selectrow_array('SELECT HEX(p.project_id), p.name FROM runs r JOIN projects p ON p.project_id = r.project_id GROUP BY p.project_id, p.name ORDER BY COUNT(*) DESC LIMIT 1');
    die "No project found\n" unless $project_id;

    my ($runs) = $dbh->selectrow_array('SELECT COUNT(*) FROM runs WHERE project_id = UNHEX(?)', undef, $project_id);
    my ($run_id, $user_id, $added) = $dbh->selectrow_array(q{SELECT HEX(run_id), HEX(user_id), DATE_FORMAT(added, '%Y-%m-%d') FROM runs WHERE project_id = UNHEX(?) AND status = 'complete' ORDER BY run_ord DESC LIMIT 1}, undef, $project_id);
    die "Project '$project' has no complete run\n" unless $run_id;

    # /coverage shows a project's newest covered run, so it gets the project of the newest run with coverage.
    my $in_project = $opt{project} ? 'AND r.project_id = UNHEX(?)' : '';
    my ($coverage_project) = $dbh->selectrow_array("SELECT p.name FROM runs r JOIN projects p ON p.project_id = r.project_id WHERE r.has_coverage = 1 $in_project ORDER BY r.run_ord DESC LIMIT 1", undef, $opt{project} ? $project_id : ());

    my ($username) = $dbh->selectrow_array('SELECT username FROM users WHERE user_id = UNHEX(?)',                                           undef, $user_id);
    my ($job_key)  = $dbh->selectrow_array('SELECT HEX(job_key) FROM jobs WHERE run_id = UNHEX(?) ORDER BY fail DESC, job_ord ASC LIMIT 1', undef, $run_id);
    my ($event_id) = $dbh->selectrow_array('SELECT HEX(event_id) FROM events WHERE job_key = UNHEX(?) ORDER BY event_ord ASC LIMIT 1',      undef, $job_key);
    my ($ord25)    = $dbh->selectrow_array('SELECT run_ord FROM runs WHERE project_id = UNHEX(?) ORDER BY run_ord DESC LIMIT 1 OFFSET 24',  undef, $project_id);

    # The stats date range: the 30 days up to the newest run.
    my ($y, $mo, $d) = split /-/, $added;
    my $end   = POSIX::mktime(0, 0, 12, $d, $mo - 1, $y - 1900);
    my $start = $end - 30 * 86400;

    die "Run has no jobs or events to look up\n" unless $job_key && $event_id;

    alias(project => $project,  $project_id);
    alias(user    => $username, $user_id);
    anon_id(run   => $run_id);
    anon_id(job   => $job_key);
    anon_id(event => $event_id);

    return {
        project          => $project,
        coverage_project => $coverage_project // $project,
        username         => $username,
        runs_in_project  => $runs,
        start_date       => strftime('%m/%d/%Y',          localtime($start)),
        start_day        => strftime('%Y-%m-%d 00:00:00', localtime($start)),
        end_day          => strftime('%Y-%m-%d 00:00:00', localtime($end + 86400)),
        end_date         => strftime('%m/%d/%Y',          localtime($end)),
        ord25            => $ord25 // 0,
        week_ago         => strftime('%Y-%m-%d %H:%M:%S', gmtime(time - 7 * 86400)),
        project_id       => $project_id,
        user_id          => $user_id,
        hex              => {run_id => $run_id, job_key => $job_key, event_id => $event_id},
    };
}

# The run with the most jobs, its job keys, and its job with the most events,
# for the event poll and job field queries.
sub pick_large {
    my ($dbh) = @_;

    my ($run_id) = $dbh->selectrow_array('SELECT HEX(run_id) FROM jobs GROUP BY run_id ORDER BY COUNT(*) DESC LIMIT 1');
    my $job_keys = $dbh->selectcol_arrayref('SELECT HEX(job_key) FROM jobs WHERE run_id = UNHEX(?)', undef, $run_id);
    my ($job_key, $events, $first) = $dbh->selectrow_array('SELECT HEX(e.job_key), COUNT(*), MIN(e.insert_ord) FROM events e JOIN jobs j ON j.job_key = e.job_key WHERE j.run_id = UNHEX(?) GROUP BY e.job_key ORDER BY COUNT(*) DESC LIMIT 1', undef, $run_id);

    print "Largest run: " . anon_id(run => $run_id) . ", " . scalar(@$job_keys) . " jobs, biggest job " . anon_id(job => $job_key) . " with $events events\n";

    return {run_id => $run_id, job_keys => $job_keys, job_key => $job_key, first_insert_ord => $first};
}

# For the run list filters: the newest 500 runs (where the filter bar's suggestions come from), and the
# newest machine and branch among them.
sub pick_filters {
    my ($dbh) = @_;

    my $recent = $dbh->selectcol_arrayref('SELECT HEX(run_id) FROM runs ORDER BY run_ord DESC LIMIT 500');
    my $in     = join ', ' => ('UNHEX(?)') x @$recent;

    my %raw;
    my %kind = (sys => 'machine', git => 'branch');
    for my $name (qw/sys git/) {
        my $rows = $dbh->selectall_arrayref("SELECT r.run_ord, f.raw, f.details FROM run_fields f JOIN runs r ON r.run_id = f.run_id WHERE f.name = ? AND f.run_id IN ($in)", undef, $name, @$recent);
        my ($newest) = sort { $b->[0] <=> $a->[0] } @$rows;
        $raw{$name} = $newest ? $newest->[1] : '';
        alias($kind{$name}, $raw{$name}, $name eq 'sys' && $newest ? $newest->[2] : ());
    }

    print "Filters: machine " . anon(machine => $raw{sys}) . ", branch " . anon(branch => $raw{git}) . "\n";

    return {recent => $recent, machine => $raw{sys}, branch => $raw{git}};
}

sub plain_string {
    my ($hex) = @_;
    $hex = lc $hex;
    return join '-' => map { substr($hex, $_->[0], $_->[1]) } [0, 8], [8, 4], [12, 4], [16, 4], [20, 12];
}

# Master stores MySQL ids with the byte reorder of uuid_to_bin($id, 1).
sub legacy_string {
    my ($hex) = @_;
    return plain_string(substr($hex, 8, 8) . substr($hex, 4, 4) . substr($hex, 0, 4) . substr($hex, 16, 16));
}

# The project statistics, durations, and event poll queries, in the shape the
# branch sends. Ids are bound as hex, since DBD::MariaDB would send binary
# strings as UTF-8. A query with no index is measured as it is.
sub candidates {
    my ($pick) = @_;

    my @p     = ($pick->{project_id});
    my $large = $pick->{large};
    my $event = 'SELECT event_id, event_ord, facets, facets_line, has_binary, insert_ord, is_diag, is_harness, is_subtest, is_time, job_key, nested, orphan_line, parent_id, stamp, trace_id FROM events';
    my $in    = join ', ' => ('UNHEX(?)') x @{$large->{job_keys}};
    return (
        {
            item  => 'C4',
            name  => 'stats expensive_files n=25',
            binds => [@p, @p, $pick->{ord25}],
            sql   => 'SELECT test_files.filename, SUM(reporting.duration), AVG(reporting.duration), COUNT(DISTINCT(reporting.run_id)), COUNT(reporting.duration), COUNT(DISTINCT(reporting.user_id)), SUM(reporting.pass), SUM(reporting.fail), SUM(reporting.retry), SUM(reporting.abort) FROM reporting LEFT JOIN test_files ON test_files.test_file_id = reporting.test_file_id WHERE reporting.project_id = UNHEX(?) AND reporting.subtest IS NULL AND reporting.test_file_id IS NOT NULL AND reporting.run_id IN (SELECT run_id FROM runs WHERE project_id = UNHEX(?) AND run_ord >= ?) GROUP BY test_files.filename',
        },
        {
            item  => 'C4',
            name  => 'stats run_list n=25',
            binds => [@p, @p, $pick->{ord25}],
            sql   => 'SELECT run_id FROM reporting WHERE project_id = UNHEX(?) AND run_id IN (SELECT run_id FROM runs WHERE project_id = UNHEX(?) AND run_ord >= ?) GROUP BY run_id',
        },
        {
            item  => 'report',
            name  => 'stats run_list n=25 for a user',
            binds => [@p, $pick->{user_id}, @p, $pick->{user_id}, $pick->{ord25}],
            sql   => 'SELECT run_id FROM reporting WHERE project_id = UNHEX(?) AND user_id IN (UNHEX(?)) AND run_id IN (SELECT run_id FROM runs WHERE project_id = UNHEX(?) AND user_id IN (UNHEX(?)) AND run_ord >= ?) GROUP BY run_id',
        },
        {
            item  => 'report',
            index => [runs => 'project_id, added'],
            name  => 'stats run_list for a date range',
            binds => [@p, @p, $pick->{start_day}, $pick->{end_day}],
            sql   => 'SELECT run_id FROM reporting WHERE project_id = UNHEX(?) AND run_id IN (SELECT run_id FROM runs WHERE project_id = UNHEX(?) AND added >= ? AND added < ?) GROUP BY run_id',
        },
        {
            item  => 'report',
            index => [runs => 'project_id, user_id, run_ord'],
            name  => "stats: the oldest of a user's last 25 runs",
            binds => [@p, $pick->{user_id}],
            sql   => 'SELECT run_ord FROM runs WHERE project_id = UNHEX(?) AND user_id IN (UNHEX(?)) ORDER BY run_ord DESC LIMIT 1 OFFSET 24',
        },
        {
            item  => 'durations',
            index => [jobs => 'run_id, duration, test_file_id'],
            name  => 'durations: longest time per file over the last 7 days',
            binds => [@p, $pick->{week_ago}],
            sql   => 'SELECT test_files.filename, MAX(jobs.duration) FROM jobs JOIN runs ON runs.run_id = jobs.run_id JOIN test_files ON test_files.test_file_id = jobs.test_file_id WHERE runs.project_id = UNHEX(?) AND runs.added >= ? AND jobs.duration IS NOT NULL GROUP BY test_files.filename',
        },
        {
            item  => 'poll',
            index => [events => 'job_key, insert_ord'],
            name  => 'running job events, first poll',
            binds => [$large->{job_key}],
            sql   => "$event WHERE job_key = UNHEX(?) ORDER BY insert_ord ASC LIMIT 1001",
        },
        {
            item  => 'poll',
            index => [events => 'job_key, insert_ord'],
            name  => 'running job events after a cursor',
            binds => [$large->{job_key}, $large->{first_insert_ord}],
            sql   => "$event WHERE job_key = UNHEX(?) AND insert_ord > ? ORDER BY insert_ord ASC LIMIT 1001",
        },
        {
            item  => 'poll',
            index => [events => 'job_key, nested, event_ord'],
            name  => 'finished job top level events',
            binds => [$large->{job_key}],
            sql   => "$event WHERE job_key = UNHEX(?) AND nested = 0 ORDER BY event_ord ASC LIMIT 1001",
        },
        {
            item  => 'poll',
            name  => 'job fields of every job in the run',
            binds => $large->{job_keys},
            sql   => "SELECT job_field_id, job_key, name, details, raw, link, data IS NOT NULL AS has_data FROM job_fields WHERE job_key IN ($in) ORDER BY name, job_field_id",
        },
        {
            item  => 'C6',
            index => [runs => 'user_id, run_ord'],
            name  => 'vague_run_search by user',
            binds => [$pick->{user_id}],
            sql   => q{SELECT * FROM runs WHERE user_id = UNHEX(?) AND status = 'complete' ORDER BY run_ord DESC LIMIT 1},
        },
        {
            item  => 'C6',
            index => [runs => 'project_id, run_ord'],
            name  => 'project run list first page',
            binds => [@p],
            sql   => 'SELECT * FROM runs WHERE project_id = UNHEX(?) ORDER BY run_ord DESC LIMIT 100',
        },
        {
            item  => 'sweep',
            name  => 'sweeper binaries of every job in the run',
            binds => $large->{job_keys},
            sql   => "SELECT binaries.binary_id FROM binaries JOIN events ON events.event_id = binaries.event_id WHERE events.job_key IN ($in)",
        },
        filter_candidates($pick),
    );
}

# The run list filters and the filter bar's suggestions. The run_field_filter_indexes
# upgrade SQL adds the indexes named here.
sub filter_candidates {
    my ($pick) = @_;

    my $f      = $pick->{filters};
    my $runs   = 'SELECT added, buffer, concurrency, duration, error, failed, has_coverage, log_file_id, mode, passed, pinned, project_id, retried, run_id, run_ord, status, user_id, worker_id FROM runs';
    my $recent = join ', ' => ('UNHEX(?)') x @{$f->{recent}};
    my %field  = (machine => ['sys', 'system info'], branch => ['git', 'HEAD']);

    my @out;
    for my $kind (qw/machine branch/) {
        my ($name, $none) = @{$field{$kind}};
        my $raw = $f->{$kind};
        push @out => (
            {
                item  => 'filter',
                index => [run_fields => 'name, raw(191)'],
                name  => "run list by $kind",
                binds => [$name, $raw],
                sql   => "$runs WHERE run_id IN (SELECT run_id FROM run_fields WHERE name = ? AND raw = ?) ORDER BY run_ord DESC LIMIT 100",
            },
            {
                item  => 'filter',
                name  => "run list by $kind, partial match",
                binds => [$name, $none, ('%' . lc(substr($raw, 1, 3)) . '%') x ($kind eq 'machine' ? 2 : 1)],
                sql   => "$runs WHERE run_id IN (SELECT run_id FROM run_fields WHERE name = ? AND raw != ? AND (LOWER(raw) LIKE ? ESCAPE '!'" . ($kind eq 'machine' ? q{ OR LOWER(details) LIKE ? ESCAPE '!'} : '') . ")) ORDER BY run_ord DESC LIMIT 100",
            },
            {
                item  => 'filter',
                index => [run_fields => 'name, raw(191)'],
                name  => "$kind search",
                binds => [$name, $none, substr($raw, 0, 3) . '%'],
                sql   => q{SELECT MAX(details) AS details, raw FROM run_fields WHERE name = ? AND raw != ? AND raw LIKE ? ESCAPE '!' GROUP BY raw ORDER BY raw LIMIT } . ($kind eq 'branch' ? 60 : 20),
            },
            {
                item  => 'filter',
                name  => "$kind suggestions from the newest runs",
                binds => [$name, $none, @{$f->{recent}}],
                sql   => "SELECT run_id, raw, details, run_field_id FROM run_fields WHERE name = ? AND raw != ? AND run_id IN ($recent)",
            },
        );
    }

    my $user = $pick->{username};
    push @out => (
        {
            item  => 'filter',
            index => [runs => 'user_id, run_ord'],
            name  => 'run list by user',
            binds => [$user],
            sql   => "$runs WHERE user_id IN (SELECT user_id FROM users WHERE username = ?) ORDER BY run_ord DESC LIMIT 100",
        },
        {
            item  => 'filter',
            index => [runs => 'pinned, run_ord'],
            name  => 'run list of pinned runs',
            binds => [],
            sql   => "$runs WHERE pinned = TRUE ORDER BY run_ord DESC LIMIT 100",
        },
        {
            item  => 'filter',
            name  => 'user search',
            binds => ['%' . substr($user, 1, 2) . '%'],
            sql   => q{SELECT username, user_id FROM users WHERE username LIKE ? ESCAPE '!' ORDER BY username LIMIT 20},
        },
        {
            item  => 'filter',
            name  => 'newest runs for suggestions',
            binds => [],
            sql   => 'SELECT run_id, user_id, project_id FROM runs ORDER BY run_ord DESC LIMIT 500',
        },
        {
            item  => 'filter',
            name  => 'from date to run_ord',
            binds => [$pick->{start_day}],
            sql   => 'SELECT run_ord, run_id FROM runs WHERE added >= ? ORDER BY added ASC LIMIT 1',
        },
        {
            item  => 'filter',
            name  => 'to date to run_ord',
            binds => [$pick->{start_day}],
            sql   => 'SELECT run_ord, run_id FROM runs WHERE added < ? ORDER BY added DESC LIMIT 1',
        },
    );

    return @out;
}

# EXPLAIN and a timed run of each candidate query. With $scratch (a kit-created
# database) each one is measured again with the candidate index added.
sub explain_candidates {
    my ($dbh, $pick, $scratch) = @_;

    print "\nIndex candidates ...\n";

    $pick->{large}   //= pick_large($dbh);
    $pick->{filters} //= pick_filters($dbh);

    # Picking ids is not capped, only the candidates are.
    $dbh->do('SET SESSION ' . cap_setting()) if $opt{cap};

    my @out;
    for my $c (candidates($pick)) {
        my %row = (%$c, without => measure_query($dbh, $c));
        delete $row{binds};

        if ($scratch && $c->{index}) {
            my ($table, $cols) = @{$c->{index}};
            assert_scratch($dbh, $scratch);
            $dbh->do("CREATE INDEX bench_candidate ON $table($cols)");
            $row{with} = measure_query($dbh, $c);
            $dbh->do("DROP INDEX bench_candidate ON $table");
        }

        push @out => \%row;
    }

    return \@out;
}

sub measure_query {
    my ($dbh, $c) = @_;

    my $sth = $dbh->prepare("EXPLAIN $c->{sql}");
    $sth->execute(@{$c->{binds}});
    my @plan;
    while (my $r = $sth->fetchrow_hashref) {
        push @plan => scrub(join ' ', map { "$_=" . ($r->{$_} // 'NULL') } grep { exists $r->{$_} } qw/table type key rows filtered Extra/);
    }

    my @ms;
    for my $i (0 .. $opt{iterations}) {
        my $t0 = time;
        my $ok = eval {
            my $q = $dbh->prepare($c->{sql});
            $q->execute(@{$c->{binds}});
            1 while $q->fetchrow_arrayref;
            1;
        };
        my $err = $@;
        return {plan => \@plan, capped => 1} if !$ok && $err =~ $CAPPED;
        die $err unless $ok;
        push @ms => (time - $t0) * 1000 if $i;    # the first run warms the cache
    }

    return {plan => \@plan, ms => median(@ms)};
}

sub median {
    my @s = sort { $a <=> $b } grep { defined } @_;
    return undef unless @s;
    return $s[$#s / 2] if @s % 2;
    return ($s[@s / 2 - 1] + $s[@s / 2]) / 2;
}

sub server {
    die "write and setup take a server DSN without a database (no database=...), the kit creates its own\n" if db_name($opt{dsn});
    return $SERVER //= connect_db($opt{dsn});
}

sub new_scratch {
    my $dbh   = server();
    my $token = join '' => map { sprintf('%04x', int(rand(65536))) } 1 .. 8;
    my $name  = 'bench_' . substr($token, 0, 16);

    # Fails if the name exists, so an existing database is never touched.
    $dbh->do("CREATE DATABASE `$name`");
    $CREATED{$name} = $token;
    $dbh->do("CREATE TABLE `$name`.bench_kit_marker (token VARCHAR(64) NOT NULL)");
    $dbh->do("INSERT INTO `$name`.bench_kit_marker (token) VALUES (?)", undef, $token);

    my $dsn = add_attr($opt{dsn}, "database=$name");
    print "Created scratch database $name\n";
    return {name => $name, token => $token, dsn => $dsn};
}

sub assert_scratch {
    my ($dbh, $db) = @_;
    my ($current) = $dbh->selectrow_array('SELECT DATABASE()');
    my ($token)   = eval { $dbh->selectrow_array('SELECT token FROM bench_kit_marker') };
    return if ($current // '') eq $db->{name} && ($CREATED{$db->{name}} // '') eq ($token // '-');
    die "\n*** REFUSING TO WRITE: '" . ($current // 'undef') . "' is not a scratch database this run created. STOP AND REPORT THIS.\n\n";
}

sub drop_scratch {
    return unless %CREATED;
    my $dbh = server();
    for my $name (sort keys %CREATED) {
        my ($token) = eval { $dbh->selectrow_array("SELECT token FROM `$name`.bench_kit_marker") };
        if (($token // '') ne $CREATED{$name}) {
            print STDERR "*** NOT dropping '$name': its marker does not match this run. Report this.\n";
            next;
        }
        $dbh->do("DROP DATABASE `$name`");
        print "Dropped scratch database $name\n";
    }
    %CREATED = ();
}

sub scratch_pair {
    my ($code) = @_;
    my ($db, $sync) = (new_scratch(), new_scratch());
    my $dsn = $code eq $opt{master} ? \&master_dsn : sub { $_[0] };
    $_->{dsn} = $dsn->($_->{dsn}) for $db, $sync;
    return (db => $db, sync_db => $sync);
}

sub run_write {
    server_info(server());
    $meta{logs} = [map { m{([^/]+)$} } @{$opt{logs}}];

    my $m = run_side($opt{master}, scratch_pair($opt{master}));
    my $b = run_side($opt{branch}, scratch_pair($opt{branch}));

    report($m, $b, []);
}

sub run_setup {
    server_info(server());
    $meta{logs} = [map { m{([^/]+)$} } @{$opt{logs}}];

    my $db = new_scratch();
    my $r  = run_side($opt{master}, db => {%$db, dsn => master_dsn($db->{dsn})});

    my $dbh  = connect_db($db->{dsn});
    my $pick = pick_ids($dbh);
    my $idx  = explain_candidates($dbh, $pick, $db);
    $dbh->disconnect;

    report($r, undef, $idx);
    print "\nKept $db->{name} for read mode:\n  --dsn '$db->{dsn}'\n";
}

sub fmt_ms { $_[1] && $_[1]->{capped} ? 'CAPPED' : defined $_[0] ? sprintf('%.1f', $_[0]) : '-' }
sub fmt_rate { defined $_[0] && $_[0] > 0 ? sprintf('%.1f', $_[0]) : '-' }

sub stats {
    my ($p) = @_;
    return {} unless $p && !$p->{error} && @{$p->{ms} // []};
    my $ms    = median(@{$p->{ms}});
    my $units = $p->{lines} // $p->{runs} // 1;
    return {ms => $ms, rate => $ms ? $units * 1000 / $ms : undef, q => median(@{$p->{queries}})};
}

sub report {
    my ($m, $b, $indexes) = @_;

    my $mb    = sub { defined $_[0] ? sprintf('%.0f MB', $_[0] / 1048576) : '-' };
    my @lines = (
        "yath-ui bench, $meta{mode} mode, $meta{date}",
        "server $meta{server}, innodb_buffer_pool_size " . $mb->($meta{buffer_pool}) . ", max_allowed_packet " . $mb->($meta{max_packet}),
        "master $meta{master}, branch $meta{branch}, $meta{iterations} iterations (medians)" . ($meta{cap} ? ", statements capped at $meta{cap} s" : ''),
    );
    push @lines => "picked: " . join(', ' => map { "$_=$meta{picked}->{$_}" } sort keys %{$meta{picked}}) if $meta{picked};
    push @lines => 'rates are ops/s, except import (log lines/s) and sweep (runs/s). b/m is branch time / master time.', '';

    my %bp = map { $_->{name} => $_ } @{$b ? $b->{paths} : []};

    push @lines => sprintf('%-34s | %10s %9s %7s | %10s %9s %7s | %5s', 'path', 'master ms', 'rate', 'queries', 'branch ms', 'rate', 'queries', 'b/m');
    push @lines => '-' x 107;

    my @errors;
    for my $mp (@{$m->{paths}}) {
        my $bp = $bp{$mp->{name}};
        my ($ms, $bs) = (stats($mp), stats($bp));
        next unless defined($ms->{ms}) || defined($bs->{ms}) || $mp->{error} || $mp->{capped} || ($bp && ($bp->{error} || $bp->{capped}));

        my $ratio = $ms->{ms} && defined($bs->{ms}) ? sprintf('%.2f', $bs->{ms} / $ms->{ms}) : '-';
        push @lines => sprintf('%-34s | %10s %9s %7s | %10s %9s %7s | %5s', $mp->{name}, fmt_ms($ms->{ms}, $mp), fmt_rate($ms->{rate}), $ms->{q} // '-', fmt_ms($bs->{ms}, $bp), fmt_rate($bs->{rate}), $bs->{q} // '-', $ratio);

        push @errors => "  master $mp->{name}: $mp->{error}" if $mp->{error};
        push @errors => "  branch $mp->{name}: $bp->{error}" if $bp && $bp->{error};

        if ($mp->{name_selects}) {
            push @lines => sprintf('%-34s   name lookups per import: master %s, branch %s', '', median(@{$mp->{name_selects}}) // '-', $bp ? median(@{$bp->{name_selects} // []}) // '-' : '-');
        }
    }

    push @lines => '', 'Errors:', @errors if @errors;

    if (my $pers = $b && $b->{persistent}) {
        push @lines => '', 'Connection per request (as master\'s psgi files do) vs one connection kept (branch code, req/s):';
        for my $p (@$pers) {
            (my $base = $p->{name}) =~ s/ \(persistent\)$//;
            my ($per, $keep) = (stats($bp{$base}), stats($p));
            push @lines => sprintf('  %-32s per request %9s   kept %9s   queries %s vs %s', $base, fmt_rate($per->{rate}), fmt_rate($keep->{rate}), $per->{q} // '-', $keep->{q} // '-');
        }
    }

    if (my $tables = $meta{tables}) {
        push @lines => '', 'Tables (estimated rows, data and index size):';
        push @lines => map { sprintf('  %-26s %14s rows %10s data %10s index', $_->{name}, $_->{est_rows} // '-', $mb->($_->{data}), $mb->($_->{idx})) } @$tables;
    }

    if (@$indexes) {
        push @lines => '', 'Index candidates (raw SQL in the branch shape; EXPLAIN plan and median ms):';
        for my $c (@$indexes) {
            my $index = $c->{index} ? "$c->{index}->[0]($c->{index}->[1])" : 'no index';
            push @lines => "  $c->{item} $index for $c->{name}";
            for my $k (grep { $c->{$_} } qw/without with/) {
                push @lines => sprintf('    %-8s %10s ms', $k, fmt_ms($c->{$k}->{ms}, $c->{$k}));
                push @lines => map { "      $_" } @{$c->{$k}->{plan}};
            }
        }
    }

    my $text = join("\n" => @lines) . "\n";
    print "\n$text";

    open(my $fh, '>', "$opt{out}/report.txt") or die "Could not write report: $!";
    print $fh $text;
    close($fh);

    open($fh, '>', "$opt{out}/results.json") or die "Could not write results: $!";
    print $fh $JSON->encode({meta => \%meta, master => $m, branch => $b, indexes => $indexes});
    close($fh);

    print "\nSaved $OUT_SHOWN/report.txt and results.json\n";
}
