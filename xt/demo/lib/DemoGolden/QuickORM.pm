package DemoGolden::QuickORM;
use strict;
use warnings;

# Agent Note: the adapter for the QuickORM code. It drives the same DemoGolden
# calls as DemoGolden::Master through Config->orm and the table classes.

use Carp qw/croak/;

use Object::HashBase qw{
    <code <family <qdb_driver <db <config
};

my %DBD = (
    postgresql => undef,
    mysql      => 'DBD::MariaDB',
);

sub init {
    my $self = shift;

    croak "'code' is a required attribute"                 unless $self->{+CODE};
    croak "'family' is a required attribute"               unless $self->{+FAMILY};
    croak "'qdb_driver' is a required attribute"           unless $self->{+QDB_DRIVER};
    croak "Unsupported database family '$self->{+FAMILY}'" unless exists $DBD{$self->{+FAMILY}};

    require Test2::Harness::UI;
    require Test2::Harness::UI::Config;
    require Test2::Harness::UI::Importer;
    require Test2::Harness::UI::ORM;
    require Test2::Harness::UI::ORM::Table::User;
}

sub start_db {
    my $self = shift;

    my $dbd = $DBD{$self->{+FAMILY}};

    require DBIx::QuickDB;
    my $db = $self->{+DB} = DBIx::QuickDB->build_db(
        harness_ui => {
            driver => $self->{+QDB_DRIVER},
            $dbd ? (dbd_driver => $dbd) : (),
        },
    );

    my $dbh = $db->connect('quickdb', AutoCommit => 1, RaiseError => 1);
    $dbh->do('CREATE DATABASE harness_ui') or die "Could not create db " . $dbh->errstr;

    my %creds = (dsn => $db->connect_string('harness_ui'), user => $db->username // '', pass => $db->password // '');
    Test2::Harness::UI::ORM->build_schema(credentials => \%creds);

    $self->{+CONFIG} = Test2::Harness::UI::Config->new(
        dbi_dsn     => $creds{dsn},
        dbi_user    => $creds{user},
        dbi_pass    => $creds{pass},
        single_user => 1,
        show_user   => 1,
    );

    return $db;
}

sub db_name { 'harness_ui' }

# Live views poll /poll, which replaced /stream.
sub polls { 1 }

sub create_user {
    my $self = shift;
    my ($id, $username) = @_;

    my $user = $self->_orm->insert(
        users => {
            user_id  => $id,
            username => $username,
            realname => $username,
            Test2::Harness::UI::ORM::Table::User->password_fields($username),
        }
    );

    return $user->field('user_id');
}

sub create_project {
    my $self = shift;
    my ($id, $name) = @_;
    return $self->_orm->insert(projects => {project_id => $id, name => $name})->field('project_id');
}

# Queues the log as demo/demo.pl does, then imports it as `yath ui` does.
sub import_log {
    my $self   = shift;
    my %params = @_;

    my $orm = $self->_orm;

    my $log_file = $orm->insert(log_files => {name => $params{name}, local_file => $params{file}});

    $orm->insert(
        runs => {
            run_id      => $params{run_id},
            user_id     => $params{user_id},
            project_id  => $params{project_id},
            log_file_id => $log_file->field('log_file_id'),
            mode        => 'complete',
            buffer      => 'job',
            status      => 'pending',
        }
    );

    Test2::Harness::UI::Importer->new(config => $self->{+CONFIG})->run(1);

    my $run = $self->_orm->handle('runs')->where({run_id => $params{run_id}})->first;
    return {status => $run->field('status'), error => $run->field('error')};
}

sub create_api_key {
    my $self = shift;
    my ($user_id, $name) = @_;

    my $user = $self->_orm->handle('users')->where({user_id => $user_id})->first;
    return $user->gen_api_key($name)->field('value');
}

sub app {
    my $self = shift;
    return Test2::Harness::UI->new(config => $self->{+CONFIG})->to_app;
}

sub _orm { $_[0]->{+CONFIG}->orm }

1;
