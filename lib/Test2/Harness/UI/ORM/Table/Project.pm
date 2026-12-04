package Test2::Harness::UI::ORM::Table::Project;
use strict;
use warnings;

our $VERSION = '0.000151';

use DBIx::QuickORM::DSL qw/:table :row/;

table projects => sub {
    type $_ => 'UUID' for qw/project_id owner/;

    schema {
        column project_id => sub { type 'UUID';                                                                     primary_key };
        column name       => sub { db_type {postgresql => 'citext', any_mysql => 'varchar(128)', sqlite => 'text'}; collate {sqlite => 'NOCASE', any => undef}; not_null; unique };
        column owner      => sub { type 'UUID';                                                                     references 'users', 'user_id' };
    };
};

row {
    parent 'Test2::Harness::UI::ORM::Row';
};

no DBIx::QuickORM::DSL;

use Statistics::Basic qw/median/;

sub last_covered_run {
    my $self   = shift;
    my %params = @_;

    my %query = (
        status       => 'complete',
        project_id   => $self->field('project_id'),
        has_coverage => 1,
    );

    if (my $username = $params{user}) {
        my $user = $self->orm->handle('users')->where({username => $username})->first or return undef;
        $query{user_id} = $user->field('user_id');
    }

    return $self->orm->handle('runs')->where(\%query)->order_by({-desc => 'run_ord'})->one;
}

sub durations {
    my $self   = shift;
    my %params = @_;

    my $median = $params{median} || 0;
    my $short  = $params{short}  || 15;
    my $medium = $params{medium} || 30;
    my $limit  = $params{limit};

    my $orm  = $self->orm;
    my %runs = (project_id => $self->field('project_id'));

    if (my $username = $params{user}) {
        my $user = $orm->handle('users')->where({username => $username})->first or return {};
        $runs{user_id} = $user->field('user_id');
    }

    my %query = (map({ ("runs.$_" => $runs{$_}) } keys %runs), 'jobs.duration' => {'!=' => undef});

    if ($limit) {
        my @ids = map { $_->field('run_id') } $orm->handle('runs')->where(\%runs)->order_by({-desc => 'run_ord'})->limit($limit)->fields(['run_id'])->all;
        return {} unless @ids;
        $query{'jobs.run_id'} = {-in => \@ids};
    }

    my @rows = $orm->handle('jobs')->join('runs')->join('test_files')->where(\%query)->fields({filename => 'test_files.filename', duration => 'jobs.duration'})->data_only->all;

    my $data = {};
    push @{$data->{$_->{filename}}} => $_->{duration} for @rows;
    $data->{$_} = median($data->{$_}) for keys %$data;

    if ($median) {
        my $sorted = [sort { $data->{$b} <=> $data->{$a} } keys %$data];
        return {lookup => $data, sorted => $sorted};
    }

    for my $file (keys %$data) {
        my $time = $data->{$file};
        $data->{$file} = $time < $short ? 'SHORT' : $time < $medium ? 'MEDIUM' : 'LONG';
    }

    return $data;
}

1;

__END__

=pod

=encoding UTF-8

=head1 NAME

Test2::Harness::UI::ORM::Table::Project - The projects table.

=head1 DESCRIPTION

A project: the runs of one code base, usually one distribution. Its schema is part of L<Test2::Harness::UI::ORM>.

=head1 SYNOPSIS

    my $project = $orm->handle('projects')->where({name => 'My-Dist'})->first;

    my $run   = $project->last_covered_run(user => 'bob');
    my $times = $project->durations(limit => 10);    # {'t/foo.t' => 'SHORT', ...}

=head1 ATTRIBUTES AND METHODS

=over 4

=item $run = $project->last_covered_run

=item $run = $project->last_covered_run(user => $username)

Returns the project's latest complete run with coverage, by that user when
given, or undef if there is none.

=item $hashref = $project->durations(%params)

Returns the median duration of each test file over the project's jobs, as
C<SHORT>, C<MEDIUM>, or C<LONG>. With C<median> it returns
C<< {lookup => {file => seconds}, sorted => [files, slowest first]} >>
instead.

=over 4

=item * user => $username - Optional: Only this user's runs.

=item * limit => $n - Optional: Only the latest C<$n> runs of the project.

=item * median => $bool - Optional: Return the medians, not the labels.

=item * short => $seconds - Optional: Below this a file is C<SHORT>. The default is 15.

=item * medium => $seconds - Optional: Below this a file is C<MEDIUM>. The default is 30.

=back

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
