package DemoGolden;
use strict;
use warnings;

# Agent Note: imports the demo logs into a scratch database through an adapter
# (DemoGolden::Master for the DBIx::Class code), for make-fixtures.pl. Only the
# adapter knows how the code under test is built.

use Carp qw/croak/;
use Cwd qw/abs_path/;
use Digest::MD5 qw/md5_hex/;
use File::Spec;
use Plack::Util;
use Time::HiRes ();

use Object::HashBase qw{
    <code <db <family <qdb_driver <logs <digest_logs
    <adapter <ids
};

# Logs too big for the fixtures, which make-fixtures.pl leaves out.
our @DIGEST_LOGS = qw/large.jsonl.bz2 moose.jsonl.bz2/;

# Engine => [schema family, DBIx::QuickDB driver]. The generic QuickDB 'MySQL'
# driver picks whichever MySQL-family server it finds first, so each engine
# names its own.
my %ENGINE = (
    postgresql => ['postgresql', 'PostgreSQL'],
    mysql      => ['mysql',      'MySQLCom'],
    percona    => ['mysql',      'Percona'],
    mariadb    => ['mysql',      'MariaDB'],
);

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

    $self->{+IDS} = {};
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

sub sort_jobs {
    my $self = shift;
    return sort { ($a->{job_ord} // 0) <=> ($b->{job_ord} // 0) || ($a->{job_try} // 0) <=> ($b->{job_try} // 0) } @_;
}

1;
