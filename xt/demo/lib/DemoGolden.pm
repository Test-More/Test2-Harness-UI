package DemoGolden;
use strict;
use warnings;

# Agent Note: the code-independent half of the golden capture. It imports the
# demo logs through an adapter (DemoGolden::Master for the DBIx::Class code),
# then requests every JSON route through Plack::Test and records the
# responses. Only the adapter knows how the code under test is built.

use Carp qw/croak/;
use Cwd qw/abs_path/;
use Digest::MD5 qw/md5_hex/;
use Digest::SHA qw/sha256_hex/;
use Encode ();
use File::Spec;
use HTTP::Request;
use JSON::PP;
use Plack::Test;
use Plack::Util;
use Time::HiRes ();

use DemoGolden::Normalize;

use Object::HashBase qw{
    <code <db <family <qdb_driver <logs <digest_logs
    <adapter <test <routes <names <ids <walked
};

# Logs too big to keep whole. Their routes are stored as digests of the
# normalized body, and their per-event routes are skipped.
our @DIGEST_LOGS = qw/large.jsonl.bz2 moose.jsonl.bz2/;

our $JSON = JSON::PP->new->utf8->canonical(1)->allow_nonref(1);

# Engine => [schema family, DBIx::QuickDB driver]. The generic QuickDB 'MySQL'
# driver picks whichever MySQL-family server it finds first, so each engine
# names its own.
my %ENGINE = (
    postgresql => ['postgresql', 'PostgreSQL'],
    mysql      => ['mysql',      'MySQLCom'],
    percona    => ['mysql',      'Percona'],
    mariadb    => ['mysql',      'MariaDB'],
);

my @STAT_TYPES = qw/run_list coverage uncovered user_summary expensive_users expensive_files expensive_subtests/;

sub init {
    my $self = shift;

    croak "'code' is a required attribute" unless $self->{+CODE};
    croak "'db' is a required attribute"   unless $self->{+DB};

    $self->{+CODE} = abs_path($self->{+CODE}) or croak "Invalid code directory";

    my ($engine) = $self->{+DB} =~ m/^([a-z]+)(?:-[\d.]+)?$/ or croak "Database '$self->{+DB}' should look like 'mysql-8.4' or 'postgresql'";
    my $spec     = $ENGINE{$engine}                          or croak "Unsupported database '$self->{+DB}'";
    ($self->{+FAMILY}, $self->{+QDB_DRIVER}) = @$spec;

    $self->{+LOGS}        //= [$self->demo_logs];
    $self->{+DIGEST_LOGS} //= {map { $_ => 1 } @DIGEST_LOGS};

    $self->{+ROUTES} = {};
    $self->{+NAMES}  = {};
    $self->{+IDS}    = {};
    $self->{+WALKED} = {};
}

sub demo_logs {
    my $self = shift;
    opendir(my $dh, "$self->{+CODE}/demo") or die "Could not open demo dir: $!";
    return sort grep { m/\.jsonl\.bz2$/ } readdir($dh);
}

# A stable UUID for an id the driver chooses itself (users, projects, runs).
sub fixed_uuid {
    my $self   = shift;
    my ($name) = @_;
    my $hex    = md5_hex($name);
    substr($hex, 12, 1, '4');
    return join '-' => map { substr($hex, $_->[0], $_->[1]) } [0, 8], [8, 4], [12, 4], [16, 4], [20, 12];
}

sub project_for {
    my $self = shift;
    my ($log) = @_;
    return 'Moose' if $log =~ m/moose/i;
    return $1      if $log =~ m/^([\w\d]+)/;
    return 'oops';
}

sub setup {
    my $self = shift;

    # A versioned name uses that install under ~/dbs, a bare engine name uses
    # the one on $PATH.
    if ($self->{+DB} =~ m/-/) {
        my $bin = "$ENV{HOME}/dbs/$self->{+DB}/bin";
        croak "No database install at '$bin'" unless -d $bin;
        $ENV{PATH} = "$bin:$ENV{PATH}";
    }

    $ENV{TZ}                = 'UTC';
    $ENV{T2_HARNESS_UI_ENV} = 'dev';

    chdir($self->{+CODE}) or die "Could not chdir to '$self->{+CODE}': $!";
    unshift @INC => "$self->{+CODE}/lib";

    my $class = $self->adapter_class;
    require(File::Spec->catfile(split /::/, $class) . '.pm');

    $self->{+ADAPTER} = $class->new(
        code       => $self->{+CODE},
        family     => $self->{+FAMILY},
        qdb_driver => $self->{+QDB_DRIVER},
    );
    $self->{+ADAPTER}->start_db;

    return $self->{+ADAPTER};
}

# The only place that decides which adapter drives the code directory.
sub adapter_class {
    my $self = shift;
    return 'DemoGolden::Master'   if -e "$self->{+CODE}/lib/Test2/Harness/UI/Schema.pm";
    return 'DemoGolden::QuickORM' if -e "$self->{+CODE}/lib/Test2/Harness/UI/ORM.pm";
    croak "No adapter for the code in '$self->{+CODE}'";
}

sub import_logs {
    my $self = shift;

    my $adapter = $self->{+ADAPTER};
    my $ids     = $self->{+IDS};

    $ids->{user} = $adapter->create_user($self->fixed_uuid('user:root'), 'root');

    # MySQL keeps run timestamps to the second and run lists sort by them, so
    # each run is created in a later second than the previous one.
    my $last = 0;

    my %status;
    for my $log (@{$self->{+LOGS}}) {
        my $project = $self->project_for($log);

        Time::HiRes::sleep(0.1) while int(Time::HiRes::time()) <= $last;

        $ids->{project}->{$project} //= $adapter->create_project(
            $self->fixed_uuid("project:$project"),
            $project
        );

        my $run_id = $self->fixed_uuid("run:$log");
        my $res    = $adapter->import_log(
            name       => $log,
            file       => "./demo/$log",
            run_id     => $run_id,
            user_id    => $ids->{user},
            project_id => $ids->{project}->{$project},
        );

        $last = int(Time::HiRes::time());

        # The first line names the failure, the rest is a stack trace.
        $res->{error} =~ s/\n.*//s if defined $res->{error};

        $status{$log} = $res;
        $ids->{run}->{$log} = $run_id;
    }

    return \%status;
}

sub capture {
    my $self = shift;

    $self->setup;
    my $status = $self->import_logs;

    $self->{+TEST} = Plack::Test->create($self->wrap_app($self->{+ADAPTER}->app));

    $self->name_id($self->{+IDS}->{user},          'user root');
    $self->name_id($self->{+IDS}->{project}->{$_}, "project $_") for keys %{$self->{+IDS}->{project}};
    $self->name_id($self->{+IDS}->{run}->{$_},     "run $_")     for keys %{$self->{+IDS}->{run}};

    $self->walk_global;
    $self->walk_project($_) for sort keys %{$self->{+IDS}->{project}};
    $self->walk_run($_)     for @{$self->{+LOGS}};
    $self->walk_errors;
    $self->walk_mutations;

    my $meta = {
        db      => $self->{+DB},
        family  => $self->{+FAMILY},
        adapter => $self->adapter_class,
        code    => $self->{+CODE},
        logs    => $status,
        names   => $self->{+NAMES},
    };

    my $routes = $self->{+ROUTES};
    for my $label (keys %$routes) {
        my $entry = $routes->{$label};
        next unless delete $entry->{digest};
        $entry->{body} = DemoGolden::Normalize->digest_body($entry->{body}, $meta, $label);
    }

    return {
        meta   => $meta,
        routes => $routes,
    };
}

# Writes a compressed SQL dump (schema and data) of the adapter's database.
sub dump_db {
    my $self = shift;
    my ($file) = @_;

    my $adapter = $self->{+ADAPTER};
    my $db      = $adapter->db;
    my $name    = $adapter->db_name;

    my @cmd =
        $self->{+FAMILY} eq 'postgresql'
        ? ('pg_dump', '-h' => $db->dir, '--no-owner', '--no-privileges', $name)
        : (
        'mysqldump', '--defaults-file=' . $db->cfg_file,
        '--single-transaction', '--hex-blob', '--skip-dump-date', $name
        );

    open(my $fh, '-|', @cmd) or die "Could not run '$cmd[0]': $!";
    my $sql = do { local $/; <$fh> };
    close($fh) or die "'$cmd[0]' failed: $?";

    require IO::Compress::Bzip2;
    IO::Compress::Bzip2::bzip2(\$sql => $file) or die "bzip2 failed: $IO::Compress::Bzip2::Bzip2Error";

    return $file;
}

# A live view. Master streams it from a /stream route. Code that polls answers
# the matching /poll route instead: the driver records two polls, the second
# with the cursors the first returned, and records their items in master's
# stream form under the /stream label, so they compare with master's stream.
sub live {
    my $self = shift;
    my ($path, %params) = @_;

    return $self->request($path, %params) unless $self->{+ADAPTER}->polls;

    (my $poll = $path) =~ s{^/stream}{/poll};
    my $tag = $params{tag} ? "$params{tag} " : '';

    my $first = $self->request($poll, %params, method => 'POST', tag => "$tag(poll 1)");

    # An error answer, such as a 404, is recorded as it came.
    my $status = $self->{+ROUTES}->{$self->label('POST', $poll) . " $tag(poll 1)"}->{status};
    return $self->record_live($path, $first, $status, %params) unless $status == 200;

    # Events come in pages, and the browser asks for the next one at once. The last request is the second poll.
    my @bodies = ($first);
    my $page   = 1;
    while (1) {
        my $last = $bodies[-1];
        my %cursor;
        for my $kind (qw/run job event/) {
            my $set = ref($last) eq 'HASH' && $last->{$kind} or next;
            $cursor{$kind} = {since => $set->{since}, $set->{track} ? (track => $set->{track}) : (), $set->{top} ? (top => 1) : ()};
        }

        my $more = ref($last) eq 'HASH' && $last->{event} && $last->{event}->{more};
        my $name = $more ? '(poll 1 page ' . ++$page . ')' : '(poll 2)';
        push @bodies => $self->request($poll, %params, method => 'POST', tag => "$tag$name", content => $JSON->encode(\%cursor));
        last unless $more;
    }

    my @lines;
    for my $body (@bodies) {
        next unless ref($body) eq 'HASH';
        for my $kind (qw/run job event/) {
            my $set = $body->{$kind} or next;
            push @lines => map { {type => $kind, update => JSON::PP::false(), data => $_} } @{$set->{items}   || []};
            push @lines => map { {type => $kind, update => JSON::PP::true(),  data => $_} } @{$set->{changed} || []};
        }
    }

    return $self->record_live($path, \@lines, $status, %params);
}

# Records a body built from other requests under the label of $path.
sub record_live {
    my $self = shift;
    my ($path, $body, $status, %params) = @_;

    my $label = $self->label('GET', $path);
    $label .= " $params{tag}"              if $params{tag};
    croak "Duplicate route label '$label'" if $self->{+ROUTES}->{$label};

    my $entry = {path => $path, status => $status, type => $status == 200 ? 'application/x-jsonl' : 'text/html', body => $body};
    $entry->{digest} = 1 if $params{digest};
    $self->{+ROUTES}->{$label} = $entry;

    return $body;
}

# Master's streams that never finish on their own (all runs, a project, a user)
# stop at the first keep-alive newline. The stream loop checks connected()
# after each write, so marking the connection closed there ends the response.
# Code that polls gets the app as it is.
sub wrap_app {
    my $self = shift;
    my ($app) = @_;

    return $app if $self->{+ADAPTER}->polls;

    return sub {
        my $env = shift;

        my $connected = 1;
        $env->{'psgix.io'} = Plack::Util::inline_object(connected => sub { $connected });

        return Plack::Util::response_cb(
            $app->($env),
            sub {
                return sub {
                    my $chunk = shift;
                    $connected = 0 if defined($chunk) && $chunk eq "\n";
                    return $chunk;
                };
            },
        );
    };
}

sub name_id {
    my $self = shift;
    my ($id, $name) = @_;
    return unless defined $id;
    $self->{+NAMES}->{lc $id} //= $name;
}

sub label {
    my $self = shift;
    my ($method, $path) = @_;

    my $names = $self->{+NAMES};
    my $label = $path;
    $label =~ s/($DemoGolden::Normalize::UUID_RE)/exists $names->{lc $1} ? "{$names->{lc $1}}" : $1/ge;

    return "$method $label";
}

sub request {
    my $self = shift;
    my ($path, %params) = @_;

    my $method = $params{method} // 'GET';
    my $label  = $self->label($method, $path);
    $label .= " $params{tag}" if $params{tag};

    croak "Duplicate route label '$label'" if $self->{+ROUTES}->{$label};

    my $req = HTTP::Request->new($method => "http://localhost$path");
    $req->header('User-Agent' => 'DemoGolden');
    $req->content($params{content}) if defined $params{content};

    my $res = $self->{+TEST}->request($req);

    my $type = lc($res->header('Content-Type') // '');
    $type =~ s/;.*$//;

    my $entry = {
        path   => $path,
        status => $res->code,
        type   => $type,
        body   => $self->parse_body($type, $res->content),
    };

    if (my $disp = $res->header('Content-Disposition')) {
        $entry->{disposition} = $disp;
    }

    $entry->{request} = $params{content} if defined $params{content};

    $entry->{digest} = 1 if $params{digest};
    $self->{+ROUTES}->{$label} = $entry;

    return $entry->{body};
}

sub parse_body {
    my $self = shift;
    my ($type, $content) = @_;

    if ($type eq 'application/json') {
        my $data;
        return $data if eval { $data = $JSON->decode($content); 1 };
        return {invalid_json => $self->text($content)};
    }

    if ($type eq 'application/x-jsonl') {
        my @out;
        for my $line (split /\n/, $content) {
            next unless length $line;
            my $data;
            push @out => (
                eval { $data = $JSON->decode($line); 1 }
                ? $data
                : {invalid_json => $self->text($line)}
            );
        }
        return \@out;
    }

    # HTML is only an error page here, so its title, which carries the message,
    # is enough.
    if ($type eq 'text/html') {
        my ($title) = $content =~ m{<title>(.*?)</title>}s;
        return {html_title => $self->text($title // $content)};
    }

    return {text => $self->text($content)} if $type =~ m{^text/};

    return {
        binary_sha256 => sha256_hex($content),
        binary_length => length($content)
    };
}

# Error messages can carry the binary UUIDs MySQL stores, so text that is not
# valid UTF-8 is kept byte for byte.
sub text {
    my $self = shift;
    my ($bytes) = @_;

    my $copy = $bytes;
    my $text;
    return $text if eval { $text = Encode::decode('UTF-8', $copy, Encode::FB_CROAK()); 1 };
    return $bytes;
}

sub walk_global {
    my $self = shift;

    my $user_id = $self->{+IDS}->{user};

    $self->request('/query/projects');
    $self->live('/stream');
    $self->live('/stream/root', tag => '(by name)');
    $self->live("/stream/$user_id");
    $self->request('/resources/data/global');

    # The run list filter bar's suggestions, and a search for each kind.
    for my $kind (qw/user project machine branch/) {
        $self->request("/filter/options/$kind");
        $self->request("/filter/options/$kind?q=m");
    }
}

sub walk_project {
    my $self = shift;
    my ($project) = @_;

    my $id     = $self->{+IDS}->{project}->{$project};
    my $digest = $self->project_is_digest($project);
    my %opts   = (digest => $digest);

    $self->request("/query/$_/$project", %opts) for qw/versions categories tiers builds/;

    $self->live("/stream/$project", %opts, tag => '(by name)');
    $self->live("/stream/$id", %opts);

    $self->request("/recent/$project/root",   %opts);
    $self->request("/recent/$project/root/2", %opts);

    my $json = '?content-type=application/json';
    $self->request("/durations/$project$json",             %opts);
    $self->request("/durations/$project/median$json",      %opts);
    $self->request("/durations/$project/median/root$json", %opts);
    $self->request("/durations/$project/1/2$json",         %opts);

    $self->request("/coverage/$project",      %opts);
    $self->request("/coverage/$project/root", %opts);

    for my $kind (qw/failed files/) {
        $self->request("/$kind/$project",        %opts);
        $self->request("/$kind/$project/json",   %opts);
        $self->request("/$kind/$project/1",      %opts);
        $self->request("/$kind/$project/root/0", %opts);
    }

    $self->request("/rerun/$project/root", %opts);

    $self->walk_stats($project, $id, %opts);
}

sub project_is_digest {
    my $self = shift;
    my ($project) = @_;

    my $digest = $self->{+DIGEST_LOGS};
    for my $log (@{$self->{+LOGS}}) {
        next unless $self->project_for($log) eq $project;
        return 1 if $digest->{$log};
    }

    return 0;
}

sub walk_stats {
    my $self = shift;
    my ($project, $id, %opts) = @_;

    my $user_id = $self->{+IDS}->{user};

    my %variants = (
        plain => {},
        n     => {n          => 2},
        users => {users      => [$user_id]},
        both  => {users      => [$user_id],   n        => 2},
        range => {start_date => '01/01/2000', end_date => '12/31/2099'},
    );

    for my $variant (sort keys %variants) {
        my @stats = map { {type => $_, %{$variants{$variant}}} } @STAT_TYPES;
        $self->request(
            "/project/$project/stats",
            %opts,
            method  => 'POST',
            tag     => "($variant)",
            content => $JSON->encode(\@stats),
        );
    }

    $self->request(
        "/project/$id/stats", %opts,
        method  => 'POST',
        content => $JSON->encode([map { {type => $_} } @STAT_TYPES, 'bogus'])
    );
}

sub walk_run {
    my $self = shift;
    my ($log) = @_;

    my $id     = $self->{+IDS}->{run}->{$log};
    my $digest = $self->{+DIGEST_LOGS}->{$log} ? 1 : 0;
    my %opts   = (digest => $digest);

    my $run = $self->request("/run/$id", %opts);
    $self->request("/run/$id/parameters", %opts);

    if (ref($run) eq 'HASH') {
        # Field names are unique within a run or job, so a field is named by its name and not its place in the list.
        for my $field (@{$run->{fields} || []}) {
            my $fid = $field->{run_field_id} or next;
            $self->name_id($fid, "run_field $log " . ($field->{name} // ''));
            $self->request("/run/field/$fid", %opts);
        }
    }

    my $stream = $self->live("/stream/$id", %opts);
    $self->live("/stream/run/$id", %opts);

    $self->request("/coverage/$id", %opts);
    for my $kind (qw/failed files/) {
        $self->request("/$kind/$id",      %opts);
        $self->request("/$kind/$id/json", %opts);
    }
    $self->request("/rerun/$id",       %opts);
    $self->request("/lookup/data/$id", %opts);
    $self->request("/download/$id",    %opts);

    my $stamps = $self->request("/resources/data/$id", %opts);
    $self->walk_resources($log, $id, $stamps, %opts);

    my @jobs = map { $_->{data} }
        grep { ref($_) eq 'HASH' && ($_->{type} // '') eq 'job' } @{ref($stream) eq 'ARRAY' ? $stream : []};
    $self->walk_job($log, $id, $_, %opts) for $self->sort_jobs(@jobs);
}

sub sort_jobs {
    my $self = shift;
    return sort { ($a->{job_ord} // 0) <=> ($b->{job_ord} // 0) || ($a->{job_try} // 0) <=> ($b->{job_try} // 0) } @_;
}

sub walk_resources {
    my $self = shift;
    my ($log, $id, $stamps, %opts) = @_;

    return unless ref($stamps) eq 'ARRAY';

    my $i = 0;
    for my $item (@$stamps) {
        next unless ref($item) eq 'HASH' && $item->{stamps};
        for my $stamp (@{$item->{stamps}}) {
            my $batch = $stamp->[0] or next;
            $self->name_id($batch, "resource_batch $log " . $i++);
            $self->request("/resources/data/$id/$batch", %opts);
        }
    }
}

sub walk_job {
    my $self = shift;
    my ($log, $run_id, $job, %opts) = @_;

    my $key  = $job->{job_key} or return;
    my $name = "job $log " . ($job->{file} // $job->{name} // 'unknown') . " try " . ($job->{job_try} // 0);
    $self->name_id($key, $name);

    $self->request("/job/$key", %opts);

    if (my $job_id = $job->{job_id}) {
        $self->name_id(
            $job_id,
            "job_id $log " . ($job->{file} // $job->{name} // 'unknown')
        );
        $self->request("/job/$job_id/" . ($job->{job_try} // 0), %opts);
    }

    for my $field (@{$job->{fields} || []}) {
        my $fid = $field->{job_field_id} or next;
        $self->name_id($fid, "job_field $name " . ($field->{name} // ''));
        $self->request("/job/field/$fid", %opts);
    }

    my $stream = $self->live("/stream/$run_id/$key", %opts);
    $self->request("/lookup/data/$key", %opts);

    return if $opts{digest};

    my @events = map { $_->{data} }
        grep { ref($_) eq 'HASH' && ($_->{type} // '') eq 'event' } @{ref($stream) eq 'ARRAY' ? $stream : []};

    # Every event the job stream lists is named before any child route runs, so
    # a child route that fails cannot shift the names of the events after it.
    my $n = 0;
    $self->name_id($_->{event_id}, "event $name #" . $n++) for grep { $_->{event_id} } @events;

    $self->walk_event($name, $_, \$n, first => $_ == $events[0]) for @events;
}

sub walk_event {
    my $self = shift;
    my ($job_name, $event, $counter, %params) = @_;

    my $id = $event->{event_id} or return;
    return if $self->{+WALKED}->{lc $id}++;

    $self->name_id($id, "event $job_name #" . $$counter++) unless $self->{+NAMES}->{lc $id};

    $self->request("/event/$id");

    for my $line (@{$event->{lines} || []}) {
        next unless ref($line) eq 'ARRAY' && $line->[0] eq 'binary';
        my $bid = $line->[3] or next;
        $self->name_id($bid, "binary $job_name " . ($line->[2] // ''));
        $self->request("/binary/$bid");
    }

    if ($params{first} || $event->{is_fail}) {
        $self->request("/interactions/data/$id/1");
        $self->request("/lookup/data/$id");
    }

    return unless $event->{is_parent};

    my $children = $self->request("/event/$id/events");
    $self->request("/event/$id/events?load_subtests=1");

    $self->walk_event($job_name, $_, $counter) for grep { ref($_) eq 'HASH' } @{ref($children) eq 'ARRAY' ? $children : []};
}

sub walk_errors {
    my $self = shift;

    my $missing = $self->fixed_uuid('missing');
    $self->name_id($missing, 'missing');

    $self->request("/run/$missing");
    $self->request('/run/not-a-uuid');
    $self->request("/job/$missing");
    $self->request("/event/$missing");
    $self->request("/event/$missing/events");
    $self->live("/stream/$missing");
    $self->request("/coverage/$missing");
    $self->request("/rerun/$missing");
    $self->request("/binary/$missing");
    $self->request("/lookup/data/$missing");
    $self->request("/interactions/data/$missing");
    $self->request("/interactions/data/$missing/1");
    $self->request("/resources/data/$missing");
    $self->request('/query/bogus');
    $self->request('/query/versions');
}

# Requests that change data run last, so they cannot affect the reads above.
sub walk_mutations {
    my $self = shift;

    my $runs = $self->{+IDS}->{run};

    if (my $id = $runs->{'tiny.jsonl.bz2'}) {
        $self->request("/run/$id/pin", tag => '(on)');
        $self->request("/run/$id/pin", tag => '(off)');
        $self->request("/run/$id/cancel");
        $self->request("/run/$id/delete");
        $self->request("/run/$id", tag => '(after delete)');
    }

    my $names   = $self->{+NAMES};
    my %by_name = reverse %$names;

    my ($run_field) = map { $by_name{$_} } sort grep { m/^run_field / } values %$names;
    if ($run_field) {
        $self->request("/run/field/$run_field/delete");
        $self->request("/run/field/$run_field", tag => '(after delete)');
    }

    my ($job_field) = map { $by_name{$_} } sort grep { m/^job_field / } values %$names;
    if ($job_field) {
        $self->request("/job/field/$job_field/delete");
        $self->request("/job/field/$job_field", tag => '(after delete)');
    }

    if (my $id = $runs->{'coverage.jsonl.bz2'}) {
        $self->request("/coverage/$id/delete");
        $self->request("/coverage/$id", tag => '(after delete)');
    }

    $self->request('/sweeper/1/days?content-type=application/json');
}

1;
