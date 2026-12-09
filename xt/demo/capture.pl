use strict;
use warnings;

# Agent Note: imports the demo logs with the code in --code and saves every
# JSON route's response. See xt/demo/README.md.
#
#   perl xt/demo/capture.pl --code DIR --db postgresql-17 --out FILE.json.bz2 [--log NAME ...]

use FindBin;
use lib "$FindBin::Bin/lib";

use Getopt::Long;
use IO::Compress::Bzip2 qw/bzip2 $Bzip2Error/;

use DemoGolden;

my ($code, $db, $out, @logs);
GetOptions(
    'code=s' => \$code,
    'db=s'   => \$db,
    'out=s'  => \$out,
    'log=s'  => \@logs,
) or die "Invalid options\n";

die "--code, --db and --out are required\n" unless $code && $db && $out;

$out = File::Spec->rel2abs($out);

my $driver = DemoGolden->new(code => $code, db => $db, @logs ? (logs => \@logs) : ());

my $capture = $driver->capture;

my $dir = $driver->code;
chomp($capture->{meta}->{commit} = `git -C '$dir' rev-parse HEAD`);
my $json    = JSON::PP->new->utf8->canonical(1)->pretty(1)->encode($capture);

if ($out =~ m/\.bz2$/) {
    bzip2(\$json => $out) or die "bzip2 failed: $Bzip2Error\n";
}
else {
    open(my $fh, '>', $out) or die "Could not open '$out': $!\n";
    print $fh $json;
    close($fh) or die "Could not write '$out': $!\n";
}

print "Wrote $out\n";
