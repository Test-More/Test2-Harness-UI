# Test origin: AI
use Test2::V0;

# Imports the demo logs with this checkout's code, requests every JSON route,
# and compares the responses with those master gave for the same data. Each
# file in xt/demo/golden/ names the database it was captured on.

use FindBin;
use lib "$FindBin::Bin/lib";

use File::Basename qw/basename/;
use File::Temp qw/tempdir/;
use IO::Uncompress::Bunzip2 qw/bunzip2 $Bunzip2Error/;
use JSON::PP;

use DemoGolden::Expected;
use DemoGolden::Normalize;

skip_all 'Set AUTHOR_TESTING to run the golden comparison' unless $ENV{AUTHOR_TESTING};

my @golden = sort glob("$FindBin::Bin/golden/*.json.bz2");
skip_all 'No golden data in xt/demo/golden' unless @golden;

my $code = "$FindBin::Bin/../..";
my $tmp  = tempdir(CLEANUP => 1);

for my $file (@golden) {
    my ($db) = basename($file) =~ m/^(.+)\.json\.bz2$/;

    subtest $db => sub {
        skip_all "No $db install in ~/dbs" if $db =~ m/-/ && !-d "$ENV{HOME}/dbs/$db/bin";
        skip_all "No PostgreSQL on PATH" if $db eq 'postgresql' && !grep { -x "$_/initdb" } split /:/, $ENV{PATH};

        my $out = "$tmp/$db.json";
        my $log = "$tmp/$db.log";

        my $exit = system("$^X '$FindBin::Bin/capture.pl' --code '$code' --db '$db' --out '$out' > '$log' 2>&1");
        unless (ok(!$exit, "captured routes on $db")) {
            diag(read_file($log));
            return;
        }

        my $want = load($file);
        my $got  = load($out);

        is(statuses($got), statuses($want), "same import results on $db");

        my @diffs = DemoGolden::Normalize->compare(
            DemoGolden::Normalize->normalize_capture($want),
            DemoGolden::Normalize->normalize_capture($got),
            expected => DemoGolden::Expected->for_family($want->{meta}->{family}),
        );

        ok(!@diffs, "every route matches the golden output on $db") or diag(join "\n" => scalar(@diffs) . " routes differ:", @diffs);
    };
}

done_testing;

sub load {
    my ($file) = @_;

    my $json;
    if ($file =~ m/\.bz2$/) {
        bunzip2($file => \$json) or die "bunzip2 failed on '$file': $Bunzip2Error";
    }
    else {
        $json = read_file($file);
    }

    return JSON::PP->new->utf8->decode($json);
}

sub statuses {
    my ($capture) = @_;
    my $logs = $capture->{meta}->{logs};
    return {map { $_ => $logs->{$_}->{status} } keys %$logs};
}

sub read_file {
    my ($file) = @_;
    open(my $fh, '<', $file) or die "Could not open '$file': $!";
    local $/;
    return <$fh>;
}
