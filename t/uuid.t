# Test origin: AI
use Test2::V0;
use lib 't/lib';

use Test2::Harness::UI::UUID qw/uuid_legacy_bin uuid_legacy_string uuid_lookup/;
use Test2::Harness::UI::Test qw/do_for_all_dbs db_config/;

# MySQL's documented example: uuid_to_bin('6ccd780c-baba-1026-9564-5b8c656024db', true).
my $OLD = '6ccd780c-baba-1026-9564-5b8c656024db';
my $BIN = pack('H*', '1026baba6ccd780c95645b8c656024db');
my $NOW = '1026baba-6ccd-780c-9564-5b8c656024db';           # how the stored bytes read now

is(uuid_legacy_bin($OLD),    $BIN, "uuid_legacy_bin() matches uuid_to_bin(\$id, true)");
is(uuid_legacy_bin(uc $OLD), $BIN, "in either case");
is(uuid_legacy_string($BIN), $OLD, "uuid_legacy_string() reverses it");
like(dies { uuid_legacy_bin('nope') }, qr/'nope' is not a UUID/,      "A non-UUID croaks");
like(dies { uuid_legacy_string('x') }, qr/A stored UUID is 16 bytes/, "Bytes of the wrong length croak");

for my $id (
    map {
        sprintf('%08x-%04x-%04x-%04x-%012x', map { int rand(2**16) } 1 .. 5)
    } 1 .. 20
    )
{
    is(uuid_legacy_string(uuid_legacy_bin($id)), $id, "round trip $id");
}

my %rows = ($NOW => 'row');
my @asked;
my $finder = sub { push @asked => $_[0]; $rows{$_[0]} };

is(uuid_lookup($NOW, 0, $finder), 'row', "uuid_lookup() finds a current id");
is(uuid_lookup($OLD, 0, $finder), undef, "an old id misses with legacy lookup off");
@asked = ();
is(uuid_lookup($OLD, 1, $finder), 'row',        "and is found with it on");
is(\@asked,                       [$OLD, $NOW], "trying the id as given first");
@asked = ();
is(uuid_lookup('a-name', 1, $finder), undef,      "A name is not retried");
is(\@asked,                           ['a-name'], "it was tried once");

do_for_all_dbs {
    my ($db, $set) = @_;

    my $config = db_config($db);
    require Test2::Harness::UI::ORM;
    Test2::Harness::UI::ORM->build_schema(credentials => {dsn => $config->dbi_dsn, user => $config->dbi_user, pass => $config->dbi_pass});
    my $orm = $config->orm;

    is($config->legacy_uuid_lookup, $set->{family} =~ m/^(?:MySQL|MariaDB)$/ ? 1 : 0, "legacy_uuid_lookup defaults by database");

    if ($set->{family} eq 'MySQL') {
        my ($bin) = $orm->connection->dbh->selectrow_array('SELECT uuid_to_bin(?, true)', undef, $OLD);
        is($bin, $BIN, "The server's uuid_to_bin(\$id, true) agrees");
    }

    # An old install stored a user under the legacy bytes of $OLD.
    my $user = $orm->insert(users => {user_id => $NOW, username => 'old'});
    is(uuid_lookup($OLD, 1, sub { $orm->find(users => $_[0]) })->field('username'), 'old', "An old id finds the row");
    is(uuid_lookup($OLD, 0, sub { $orm->find(users => $_[0]) }),                    undef, "unless legacy lookup is off");

    my $run_project = $orm->insert(projects => {name   => 'p'});
    my $run         = $orm->insert(runs     => {run_id => $NOW, user_id => $NOW, project_id => $run_project->field('project_id'), status => 'complete'});
    is($orm->vague_run_search(source => $OLD, legacy_uuid_lookup => 1)->field('run_id'), $NOW, "vague_run_search() takes an old run id");
};

done_testing;
