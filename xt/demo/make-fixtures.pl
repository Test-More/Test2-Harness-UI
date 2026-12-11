use strict;
use warnings;

# Agent Note: builds a database with the code in --code (master), dumps it,
# and records ids as that code printed them, with the row each should find.
# The dumps let newer code prove it still opens a database built by master.
# See xt/demo/README.md.
#
#   perl xt/demo/make-fixtures.pl --code DIR --db mysql-8.4 --out xt/demo/fixtures

use FindBin;
use lib "$FindBin::Bin/lib";

use File::Spec;
use Getopt::Long;
use HTTP::Request;
use JSON::PP;
use Plack::Test;

use DemoGolden;

# Logs that exercise retries, subtests, binaries, coverage, and fields.
my @SAMPLE_LOGS = qw/fail_once.jsonl.bz2 subtests.jsonl.bz2 image.jsonl.bz2 coverage.jsonl.bz2 fields.jsonl.bz2/;

my ($code, $db, $out);
GetOptions(
    'code=s' => \$code,
    'db=s'   => \$db,
    'out=s'  => \$out,
) or die "Invalid options\n";

die "--code, --db and --out are required\n" unless $code && $db && $out;
$out = File::Spec->rel2abs($out);

my $commit = `git -C '$code' rev-parse HEAD`;
chomp($commit);

my $driver = DemoGolden->new(code => $code, db => $db);
@{$driver->logs} = grep { !$driver->digest_logs->{$_} } @{$driver->logs};

my $adapter = $driver->setup;
my $status  = $driver->import_logs;

my $user_id    = $adapter->create_user($driver->fixed_uuid('user:legacy'), 'legacy');
my $project_id = $adapter->create_project($driver->fixed_uuid('project:legacy'), 'legacy');

# Master's MySQL schema declares api_keys.value as VARCHAR(16) but stores the
# 16 raw bytes of a UUID there. A utf8mb4 column and connection reject those
# bytes, so master cannot create a key on a fresh MySQL 8 database. The column
# is made binary here so the dump holds a key in master's stored form.
my @notes;
if ($driver->family eq 'mysql') {
    my $dbh = $adapter->db->connect($adapter->db_name, AutoCommit => 1, RaiseError => 1);
    $dbh->do('ALTER TABLE api_keys MODIFY value VARBINARY(16) NOT NULL');
    push @notes => 'api_keys.value was altered to VARBINARY(16) before the key was created, because master cannot store the raw UUID bytes of a key in its utf8mb4 VARCHAR(16) column.';
}

my $api_key = $adapter->create_api_key($user_id, 'legacy key');

my $test = Plack::Test->create($driver->wrap_app($adapter->app));
my $json = JSON::PP->new->utf8->canonical(1)->pretty(1);

my %expect = (
    master_commit => $commit,
    notes         => \@notes,
    database      => $db,
    logs          => [map { {name => $_, status => $status->{$_}->{status}} } sort keys %$status],
    api_key       => {
        value    => $api_key,
        name     => 'legacy key',
        status   => 'active',
        username => 'legacy',
        user_id  => $user_id,
    },
    user    => {user_id    => $user_id,    username => 'legacy'},
    project => {project_id => $project_id, name     => 'legacy'},
    runs    => [],
    jobs    => [],
    events  => [],
);

for my $log (@SAMPLE_LOGS) {
    my $run_id = $driver->ids->{run}->{$log};

    my $run = get("/run/$run_id");
    push @{$expect{runs}} => {log => $log, %{pick($run, qw/run_id status project user passed failed retried mode has_coverage/)}};

    my @jobs = $driver->sort_jobs(map { $_->{data} } grep { $_->{type} eq 'job' } @{get("/stream/$run_id")});
    for my $glance (@jobs) {
        my $job = get("/job/$glance->{job_key}");
        push @{$expect{jobs}} => {log => $log, %{pick($job, qw/job_key job_id job_try run_id file name fail pass_count fail_count retry/)}};

        my ($first) = grep { $_->{type} eq 'event' } @{get("/stream/$run_id/$glance->{job_key}")};
        next unless $first;

        my $event = get("/event/$first->{data}->{event_id}");
        push @{$expect{events}} => {log => $log, %{pick($event, qw/event_id job_key event_ord nested is_subtest causes_fail parent_id stamp/)}};
    }
}

mkdir($out) unless -d $out;
my $dump = $driver->dump_db("$out/$db.sql.bz2");

open(my $fh, '>', "$out/$db.json") or die "Could not open '$out/$db.json': $!\n";
print $fh $json->encode(\%expect);
close($fh) or die "Could not write '$out/$db.json': $!\n";

print "Wrote $dump and $out/$db.json\n";

sub get {
    my ($path) = @_;

    my $req = HTTP::Request->new(GET => "http://localhost$path");
    $req->header('User-Agent' => 'DemoGolden');

    my $res = $test->request($req);
    die "GET $path failed: " . $res->status_line . "\n" unless $res->is_success;

    my $type = $res->header('Content-Type') // '';
    return JSON::PP->new->utf8->decode($res->content) unless $type =~ m/jsonl/;
    return [map { JSON::PP->new->utf8->decode($_) } grep { length } split /\n/, $res->content];
}

sub pick {
    my ($data, @fields) = @_;
    return {map { exists $data->{$_} ? ($_ => $data->{$_}) : () } @fields};
}
