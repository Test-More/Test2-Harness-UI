use strict;
use warnings;

BEGIN { $ENV{T2_HARNESS_UI_ENV} = 'dev' }

use lib 'lib';
use DBIx::QuickDB;
use Test2::Harness::UI::Config;
use Test2::Harness::UI::ORM;
use Test2::Harness::UI::ORM::Table::User;

use POSIX ":sys_wait_h";

my ($driver) = @ARGV;

$driver //= 'PostgreSQL';

my %spec = (driver => $driver);
$spec{dbd_driver} = 'DBD::MariaDB' if $driver =~ m/^(?:MySQL|MariaDB|Percona|MySQLCom)$/;

my $db = DBIx::QuickDB->build_db(harness_ui => \%spec);

$SIG{INT} = sub { $db = undef; exit 255 };

$db->connect('quickdb', AutoCommit => 1, RaiseError => 1)->do('CREATE DATABASE harness_ui') unless $driver eq 'SQLite';

my $dsn = $db->connect_string('harness_ui');
print "DBI_DSN: $dsn\n";

$ENV{HARNESS_UI_DSN} = $dsn;

my $config = Test2::Harness::UI::Config->new(
    dbi_dsn     => $dsn,
    dbi_user    => $db->username // '',
    dbi_pass    => $db->password // '',
    single_user => 1,
    show_user   => 1,
    email       => 'exodist7@gmail.com',
);

Test2::Harness::UI::ORM->build_schema(credentials => {dsn => $dsn, user => $config->dbi_user, pass => $config->dbi_pass});

my $orm  = $config->orm;
my $user = $orm->insert(users => {username => 'root', realname => 'root', Test2::Harness::UI::ORM::Table::User->password_fields('root')});

my %projects;
#for my $file (qw/moose.jsonl.bz2/) {
opendir(my $dh, 'demo') or die "Could not open demo dir";
for my $file (sort readdir($dh)) {
    next unless $file =~ m/\.bz2$/;

    load_file($file);
}

sub load_file {
    my ($file) = @_;

    my $project;
    if ($file =~ m/moose/i) {
        $project = 'Moose';
    }
    else {
        $project = $1 if $file =~ m/^([\w\d]+)/;
    }

    $project //= "oops";

    unless ($projects{$project}) {
        $projects{$project} = $orm->insert(projects => {name => $project});
    }

    my $logfile = $orm->insert(
        log_files => {
            name       => $file,
            local_file => $file =~ m{^/} ? $file : "./demo/$file",
        },
    );

    my $run = $orm->insert(
        runs => {
            user_id    => $user->field('user_id'),
            mode       => 'complete',
            buffer     => 'job',
            status     => 'pending',
            project_id => $projects{$project}->field('project_id'),

            log_file_id => $logfile->field('log_file_id'),
        },
    );

    return $run;
}

my %commands = (
    importer1 => [$^X,       '-Ilib', 'scripts/yath-ui-importer.pl', $dsn, "",          "", int(rand(1000))],
    importer2 => [$^X,       '-Ilib', 'scripts/yath-ui-importer.pl', $dsn, "",          "", int(rand(1000))],
    importer3 => [$^X,       '-Ilib', 'scripts/yath-ui-importer.pl', $dsn, "",          "", int(rand(1000))],
    importer4 => [$^X,       '-Ilib', 'scripts/yath-ui-importer.pl', $dsn, "",          "", int(rand(1000))],
    importer5 => [$^X,       '-Ilib', 'scripts/yath-ui-importer.pl', $dsn, "",          "", int(rand(1000))],
    starman   => ['starman', '-Ilib', '--port',                      8081, '--workers', 20, './demo/demo.psgi'],
);
my $start = $$;
my %pids;

launch($_) for keys %commands;

sub launch {
    my $cmd = shift;

    last unless $start == $$;

    my $pid = fork();
    die "Failed to fork" unless defined $pid;

    if ($pid) {
        $pids{$cmd} = $pid;
        return;
    }
    else {
        my $run = $commands{$cmd};
        exec(@$run);
    }

    exit 255;
}

while (1) {
    last unless $start == $$;

    print "DBI_DSN: $dsn\n";

    chomp(my $in = <>);
    $in ||= 'starman';

    exit 0 if $in eq 'exit' || $in eq 'q';

    if ($in =~ m/^l\s+(.*)$/) {
        load_file($1);
        next;
    }

    if ($in eq 'db') {
        $db->shell('harness_ui');
        next;
    }

    if (my $pid = delete $pids{$in}) {
        print "Restarting $in...\n";
        kill('TERM', $pid);
        waitpid($pid, 0);
        launch($in);
        next;
    }

    warn "Invalid command '$in'\n" unless $in eq 'h' || $in eq 'help' || $in eq '?';
    print <<"    EOT";
Valid Commands:
    [enter]  - restart starman
    starman  - restart starman
    importer - restart the importer
    db       - launch db shell
    l <file> - load a log file
    exit     - exit
    q        - exit
    help     - this help
    h        - this help
    ?        - this help
    EOT
}

exit 0;
