package DemoGolden::Master;
use strict;
use warnings;

# Agent Note: the adapter for the DBIx::Class code on master. Every call that
# depends on the code under test lives here, so another adapter can drive a
# different database API with the same DemoGolden driver.

use Carp qw/croak/;

use Object::HashBase qw{
    <code <family <qdb_driver <db <config
};

my %SCHEMA = (
    postgresql => 'PostgreSQL',
    mysql      => 'MySQL',
);

sub init {
    my $self = shift;

    croak "'code' is a required attribute"                 unless $self->{+CODE};
    croak "'family' is a required attribute"               unless $self->{+FAMILY};
    croak "'qdb_driver' is a required attribute"           unless $self->{+QDB_DRIVER};
    croak "Unsupported database family '$self->{+FAMILY}'" unless $SCHEMA{$self->{+FAMILY}};

    $ENV{YATH_UI_SCHEMA} = $SCHEMA{$self->{+FAMILY}};

    require Test2::Util;
    require(Test2::Util::pkg_to_file("Test2::Harness::UI::Schema::$SCHEMA{$self->{+FAMILY}}"));
    require Test2::Harness::UI;
    require Test2::Harness::UI::Config;
    require Test2::Harness::UI::Importer;
    require Test2::Harness::UI::UUID;
    require Test2::Harness::UI::Util;
}

sub start_db {
    my $self = shift;

    my $schema = $SCHEMA{$self->{+FAMILY}};

    require DBIx::QuickDB;
    my $db = $self->{+DB} = DBIx::QuickDB->build_db(
        harness_ui => {
            driver     => $self->{+QDB_DRIVER},
            dbd_driver => Test2::Harness::UI::Util::dbd_driver($schema),
        },
    );

    my $dbh = $db->connect('quickdb', AutoCommit => 1, RaiseError => 1);
    $dbh->do('CREATE DATABASE harness_ui') or die "Could not create db " . $dbh->errstr;
    $db->load_sql(harness_ui => "share/schema/$schema.sql");

    $self->{+CONFIG} = Test2::Harness::UI::Config->new(
        dbi_dsn     => $db->connect_string('harness_ui'),
        dbi_user    => '',
        dbi_pass    => '',
        single_user => 1,
        show_user   => 1,
    );

    return $db;
}

sub db_name { 'harness_ui' }

# Master streams live views from /stream.
sub polls { 0 }

sub create_user {
    my $self = shift;
    my ($id, $username) = @_;

    my $user = $self->_schema->resultset('User')->create(
        {
            user_id  => $self->_uuid($id),
            username => $username,
            password => $username,
            realname => $username,
        }
    );

    return "" . $user->user_id;
}

sub create_project {
    my $self = shift;
    my ($id, $name) = @_;

    my $project = $self->_schema->resultset('Project')->create(
        {
            project_id => $self->_uuid($id),
            name       => $name,
        }
    );

    return "" . $project->project_id;
}

# Queues the log as demo/demo.pl does, then imports it as `yath ui` does.
sub import_log {
    my $self   = shift;
    my %params = @_;

    my $schema = $self->_schema;

    my $log_file = $schema->resultset('LogFile')->create(
        {
            log_file_id => Test2::Harness::UI::UUID::gen_uuid(),
            name        => $params{name},
            local_file  => $params{file},
        }
    );

    $schema->resultset('Run')->create(
        {
            run_id      => $self->_uuid($params{run_id}),
            user_id     => $self->_uuid($params{user_id}),
            project_id  => $self->_uuid($params{project_id}),
            log_file_id => $log_file->log_file_id,
            mode        => 'complete',
            buffer      => 'job',
            status      => 'pending',
        }
    );

    Test2::Harness::UI::Importer->new(config => $self->{+CONFIG})->run(1);

    my $run = $schema->resultset('Run')->find({run_id => $self->_uuid($params{run_id})});
    return {status => $run->status, error => $run->error};
}

sub create_api_key {
    my $self = shift;
    my ($user_id, $name) = @_;

    # The same row User::gen_api_key() inserts. That method leaves out
    # api_key_id, which MySQL has no default for, so it cannot be used there.
    my $key = $self->_schema->resultset('ApiKey')->create(
        {
            api_key_id => Test2::Harness::UI::UUID::gen_uuid(),
            user_id    => $self->_uuid($user_id),
            value      => Test2::Harness::UI::UUID::gen_uuid(),
            status     => 'active',
            name       => $name,
        }
    );

    return "" . $key->value;
}

sub app {
    my $self = shift;
    return Test2::Harness::UI->new(config => $self->{+CONFIG})->to_app;
}

sub _schema { $_[0]->{+CONFIG}->schema }

sub _uuid { Test2::Harness::UI::UUID::uuid_inflate($_[1]) }

1;
