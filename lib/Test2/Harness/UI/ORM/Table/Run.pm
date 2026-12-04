package Test2::Harness::UI::ORM::Table::Run;
use strict;
use warnings;

our $VERSION = '0.000151';

use DBIx::QuickORM::DSL qw/:table :row/;

table runs => sub {
    type $_ => 'UUID' for qw/run_id user_id project_id log_file_id/;
    type $_ => 'JSON' for qw/parameters/;

    schema {
        column run_id       => sub { type 'UUID';         primary_key };
        column run_ord      => sub { db_type 'bigint';    unique;   identity };
        column user_id      => sub { type 'UUID';         not_null; references 'users' };
        column status       => sub { enum 'queue_status'; not_null; default 'pending' };
        column worker_id    => sub { db_type 'text' };
        column error        => sub { db_type 'text' };
        column project_id   => sub { type 'UUID';         not_null; references 'projects' };
        column pinned       => sub { db_type 'boolean';   not_null; default \'FALSE' };
        column has_coverage => sub { db_type 'boolean';   not_null; default \'FALSE' };
        column added        => sub { db_type 'timestamp'; not_null; default \'CURRENT_TIMESTAMP' };
        column duration     => sub { db_type 'text' };
        column mode         => sub { enum 'run_modes';     not_null; default 'qvfd' };
        column buffer       => sub { enum 'run_buffering'; not_null; default 'job' };
        column log_file_id  => sub { type 'UUID';          references 'log_files' };
        column passed       => sub { db_type 'integer' };
        column failed       => sub { db_type 'integer' };
        column retried      => sub { db_type 'integer' };
        column concurrency  => sub { db_type 'integer' };
        column parameters   => sub { type 'JSON' };

        add_index 'project_id'              => {name => 'run_projects'};
        add_index 'status'                  => {name => 'run_status'};
        add_index 'user_id'                 => {name => 'run_user'};
        add_index 'added'                   => {name => 'run_added'};
        add_index ['project_id', 'run_ord'] => {name => 'run_project_ord'};
    };
};

row {
    parent 'Test2::Harness::UI::ORM::Row';
};

no DBIx::QuickORM::DSL;

my %COMPLETE_STATUS = (complete => 1, failed => 1, canceled => 1, broken => 1);
my @SHORT_FIELDS    = qw/run_field_id run_id name details raw link/;

sub complete { $COMPLETE_STATUS{$_[0]->field('status')} // 0 }

sub short_run_fields {
    my $self = shift;
    return $self->_short_fields_by_run([$self->field('run_id')])->{$self->field('run_id')} // [];
}

sub TO_JSON { $_[0]->batch_json([$_[0]])->[0] }

# Renders many runs with one query each for their users, projects, and fields.
sub batch_json {
    my $class = shift;
    my ($runs, %params) = @_;

    return [] unless @$runs;

    my $orm   = $runs->[0]->orm;
    my %null  = map  { $_ => 1 } @{$params{null_fields} // []};
    my @names = grep { !$null{$_} } sort keys %{$runs->[0]->qorm_table_record->{fields}};

    my %ids;
    for my $run (@$runs) {
        my ($run_id, $user_id, $project_id) = $run->fields(qw/run_id user_id project_id/);
        $ids{runs}{$run_id}         = 1;
        $ids{users}{$user_id}       = 1;
        $ids{projects}{$project_id} = 1;
    }

    my %users    = map { $_->field('user_id')    => $_->field('username') } $orm->handle('users')->where({user_id => {-in => [keys %{$ids{users}}]}})->fields(['username'])->all;
    my %projects = map { $_->field('project_id') => $_->field('name') } $orm->handle('projects')->where({project_id => {-in => [keys %{$ids{projects}}]}})->fields(['name'])->all;
    my $fields   = $class->_short_fields_by_run([keys %{$ids{runs}}], $orm);

    return [
        map {
            my $run = $_;
            my $out = $run->_json_fields(\@names);
            $out->{user}    = $users{$out->{user_id}};
            $out->{project} = $projects{$out->{project_id}};
            $out->{fields}  = $fields->{$out->{run_id}} // [];
            $out->{$_}      = undef for keys %null;
            $out;
        } @$runs
    ];
}

sub normalize_to_mode {
    my $self   = shift;
    my %params = @_;

    my $mode = $params{mode};
    if ($mode) { $self->update({mode => $mode}) }
    else       { $mode = $self->field('mode') }

    $_->normalize_to_mode(mode => $mode) for $self->follow_fk('jobs')->all;
}

sub expanded_coverages {
    my $self = shift;
    my ($query) = @_;

    my $pick_me = {'coverage.run_id' => $self->field('run_id')};
    $query = $query ? {-and => [$query, $pick_me]} : $pick_me;

    return $self->orm->handle('coverage')->join('test_files', as => 'test_file')->join('source_files', as => 'source_file')->join('source_subs', as => 'source_sub')->left_join('coverage_manager')->where($query)->order_by([map { "coverage.$_" } qw/test_file_id source_file_id source_sub_id/]);
}

sub coverage_data {
    my $self   = shift;
    my %params = @_;

    my $it = $self->expanded_coverages($params{query})->iter;

    my ($curr_test, $data);
    my $end = 0;

    my $iterator = sub {
        while (1) {
            return undef if $end;

            my $item = $it->next;
            unless ($item) {
                $end = 1;
                my $out = $data;
                $data = undef;
                return $out;
            }

            my $manager = $item->row('coverage_manager');
            my $test    = $item->row('test_file')->field('filename');

            my $out;
            if (!$curr_test || $curr_test ne $test) {
                $out       = $data;
                $curr_test = $test;
                $data      = {
                    test       => $test,
                    aggregator => 'Test2::Harness::Log::CoverageAggregator::ByTest',
                    files      => {},
                };
                $data->{manager} = $manager->field('package') if $manager;
            }

            my $source = $item->row('source_file')->field('filename');
            my $sub    = $item->row('source_sub')->field('subname');
            $data->{files}->{$source}->{$sub} = $item->row('coverage')->field('metadata') // ['*'];

            return $out if $out;
        }
    };

    return $iterator if $params{iterator};

    my @out;
    while (my $item = $iterator->()) {
        push @out => $item;
    }

    return @out;
}

sub rerun_data {
    my $self = shift;

    my @rows = $self->orm->handle('jobs')->join('test_files')->where({'jobs.run_id' => $self->field('run_id')})->fields(
        {
            job_try  => 'jobs.job_try',
            ended    => 'jobs.ended',
            fail     => 'jobs.fail',
            filename => 'test_files.filename',
        }
    )->order_by('test_files.filename')->all;

    my $data = {};
    for my $job (@rows) {
        my $name = $job->field('filename') || next;

        my $row = $data->{$name} //= {};

        $row->{retry}++ if $job->field('job_try') > 0;

        next unless $job->field('ended');
        $row->{end}++;
        $row->{$job->field('fail') ? 'fail' : 'pass'}++;
    }

    return $data;
}

# Ordered by name, with the id breaking ties, so the order never depends on the query plan.
sub _short_fields_by_run {
    my $self = shift;
    my ($run_ids, $orm) = @_;

    $orm //= $self->orm;

    my %out;
    for my $row ($orm->handle('run_fields')->where({run_id => {-in => $run_ids}})->fields({(map { $_ => $_ } @SHORT_FIELDS), has_data => \'data IS NOT NULL'})->order_by([qw/name run_field_id/])->all) {
        my %data = map { $_ => $row->field($_) } @SHORT_FIELDS;
        $data{data} = $row->field('has_data') ? \'1' : \'0';
        push @{$out{$data{run_id}}} => \%data;
    }

    return \%out;
}

1;

__END__

=pod

=encoding UTF-8

=head1 NAME

Test2::Harness::UI::ORM::Table::Run - The runs table.

=head1 DESCRIPTION

A test run: one upload of a yath log, or one live yath run. Its schema is part of L<Test2::Harness::UI::ORM>.

=head1 SYNOPSIS

    my $run = $orm->find(runs => $run_id);

    my $json  = $run->TO_JSON;
    my $files = $run->rerun_data;    # {'t/a.t' => {pass => 1, end => 1}, ...}

    my $next = $run->coverage_data(iterator => 1);
    while (my $test = $next->()) { ... }

=head1 ATTRIBUTES AND METHODS

=over 4

=item $bool = $run->complete

Returns true if the run has finished: complete, failed, canceled, or broken.

=item $arrayref = $run->short_run_fields

Returns the run's fields as hashrefs without their data. Each C<data> is
C<\'1'> if the field has data, otherwise C<\'0'>.

=item $hashref = $run->TO_JSON

Returns the run as L<Test2::Harness::UI::ORM::Row> does, plus C<user> (the
user name), C<project> (the project name), and C<fields> (from
C<short_run_fields()>). C<added>, like every time field, is UTC text such as
C<2026-12-03T15:19:07Z>.

=item $arrayref = Test2::Harness::UI::ORM::Table::Run->batch_json(\@runs)

=item $arrayref = Test2::Harness::UI::ORM::Table::Run->batch_json(\@runs, null_fields => \@names)

Returns C<TO_JSON()> for each run, in order, with one query each for all
their users, projects, and fields.

    my $data = Test2::Harness::UI::ORM::Table::Run->batch_json([$orm->handle('runs')->limit(10)->all]);

    # Runs fetched without their parameters
    my @names = grep { $_ ne 'parameters' } keys %{$orm->db_map->table_ref('runs')->{fields}};
    my @runs  = $orm->handle('runs')->fields(\@names)->all;
    my $list  = Test2::Harness::UI::ORM::Table::Run->batch_json(\@runs, null_fields => ['parameters']);

B<Arguments:>

=over 4

=item * null_fields => \@names - Optional: Send these fields as null without reading them, so runs fetched without them need no query for them.

=back

=item $run->normalize_to_mode(mode => $mode)

Sets the run's mode, then deletes the events that mode does not keep from
each of its jobs. With no mode, it uses the run's own.

=item $handle = $run->expanded_coverages

=item $handle = $run->expanded_coverages(\%where)

Returns a handle on the run's coverage rows, joined to their test file
(C<test_file>), source file (C<source_file>), source sub (C<source_sub>), and
C<coverage_manager>, ordered by test file, source file, and sub. Its rows are
join rows.

    my @rows = $run->expanded_coverages({'source_file.filename' => 'lib/Foo.pm'})->all;
    my $test = $rows[0]->row('test_file')->field('filename');

=item @tests = $run->coverage_data

=item $iterator = $run->coverage_data(iterator => 1)

Returns the run's coverage grouped by test: one hashref per test, with
C<test>, C<aggregator>, C<files> (source file to sub to metadata), and
C<manager> when the test has one. With C<iterator> it returns a code reference
that gives one per call, then undef.

B<Arguments:>

=over 4

=item * query => \%where - Optional: Passed to C<expanded_coverages()>.

=item * iterator => $bool - Optional: Return an iterator.

=back

=item $hashref = $run->rerun_data

Returns a hashref of test file name to counts: C<retry> for retried jobs,
C<end> for finished ones, and C<pass> or C<fail> for how they finished.

=back

=head1 SOURCE

The source code repository for Test2-Harness-UI can be found at
L<https://github.com/Test-More/Test2-Harness-UI/>.

=head1 MAINTAINERS

=over 4

=item Chad Granum E<lt>exodist7@gmail.comE<gt>

=back

=head1 AUTHORS

=over 4

=item Chad Granum E<lt>exodist7@gmail.comE<gt>

=back

=head1 COPYRIGHT

Copyright Chad Granum E<lt>exodist7@gmail.comE<gt>.

This program is free software; you can redistribute it and/or
modify it under the same terms as Perl itself.

See L<https://dev.perl.org/licenses/>

=cut
