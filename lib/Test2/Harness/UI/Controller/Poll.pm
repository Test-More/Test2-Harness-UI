package Test2::Harness::UI::Controller::Poll;
use strict;
use warnings;

our $VERSION = '0.000151';

use Digest::MD5 qw/md5_hex/;
use Test2::Harness::Util qw/looks_like_uuid/;
use Test2::Harness::UI::Response qw/resp error/;
use Test2::Harness::Util::JSON qw/decode_json encode_canon_json/;

use Test2::Harness::UI::ORM::Table::Event;
use Test2::Harness::UI::ORM::Table::Job;
use Test2::Harness::UI::ORM::Table::Run;

use parent 'Test2::Harness::UI::Controller';
use Test2::Harness::UI::Util::HashBase;

use constant RUN_LIMIT   => 100;
use constant EVENT_LIMIT => 1000;

# stdout, stderr, and parameters can be large, and the job list never shows them.
my @JOB_FIELDS = qw{
    job_key job_id job_try job_ord run_id is_harness_out status test_file_id name fail retry exit_code
    launch start ended duration pass_count fail_count
};

sub title { 'Poll' }

sub handle {
    my $self = shift;
    my ($route) = @_;

    my $req  = $self->{+REQUEST};
    my $args = $self->_args($req);

    my %out;
    my ($run, $job) = $self->_poll_runs($route, $args, \%out);

    $self->_poll_jobs($run, $args->{job}, \%out, $job) if $run && !$route->{run_only};
    $self->_poll_events($job, $args->{event}, \%out)   if $job;

    # A job left unfinished in a complete run (canceled or broken) never changes again.
    $out{unfinished} = (grep { %{$_->{track} // {}} } values %out) ? 1 : 0;
    $out{unfinished} = 1 if $job && !$job->complete && !$run->complete;

    my $res = resp(200);
    $res->header('Cache-Control' => 'no-store');
    $res->content_type('application/json');
    $res->raw_body(\%out);
    return $res;
}

# The cursors come as a JSON body. A page of older or newer runs is named in the query string.
sub _args {
    my $self = shift;
    my ($req) = @_;

    my $body = $req->content;
    my $args;
    if (defined($body) && length($body)) {
        my $ok = eval { $args = decode_json($body); 1 };
        die error(400 => 'The body must be a JSON object') unless $ok && ref($args) eq 'HASH';
    }
    $args //= {};

    for my $kind (qw/run job event/) {
        my $set = $args->{$kind} // next;
        die error(400 => "'$kind' must be an object")            unless ref($set) eq 'HASH';
        die error(400 => "'$kind.since' must be a whole number") unless !defined($set->{since}) || $self->_is_ord($set->{since});
        die error(400 => "'$kind.track' must map ids to signatures") if defined($set->{track}) && ref($set->{track}) ne 'HASH';
    }

    my $p = $req->parameters;
    for my $name (qw/before after count/) {
        my $val = $p->{$name} // next;
        die error(400 => "'$name' must be a positive whole number") unless $val =~ m/^[1-9]/ && $self->_is_ord($val);
        $args->{run}->{$name} = $val;
    }
    die error(400 => "Give 'before' or 'after', not both") if defined($p->{before}) && defined($p->{after});

    return $args;
}

# A whole number that fits a bigint column.
sub _is_ord {
    my $self = shift;
    my ($val) = @_;
    return 0 if ref($val) || $val !~ m/^\d+$/;
    $val =~ s/^0+(?=\d)//;
    return length($val) < 19 || (length($val) == 19 && $val le '9223372036854775807');
}

# Returns the run and job of a run or job view, nothing for a list of runs.
sub _poll_runs {
    my $self = shift;
    my ($route, $args, $out) = @_;

    my $orm    = $self->orm;
    my $id     = $route->{id};
    my $run_id = $route->{run_id};
    my %scope;

    if ($id) {
        if (my $project = $orm->handle('projects')->where({name => $id})->first || $self->find_uuid(projects => $id)) {
            $scope{project_id} = $project->field('project_id');
        }
        elsif (my $user = $orm->handle('users')->where({username => $id})->first || $self->find_uuid(users => $id)) {
            $scope{user_id} = $user->field('user_id');
        }
        else {
            $run_id //= $id;
        }
    }

    unless ($run_id) {
        $out->{run} = $self->_run_list(\%scope, $args->{run} // {});
        return;
    }

    die error(404 => 'Invalid run id') unless looks_like_uuid($run_id);
    my $run = $self->find_uuid(runs => $run_id) or die error(404 => 'Invalid run');
    $out->{run} = $self->_changes(run => {run_id => $run->field('run_id')}, $args->{run} // {});

    my $job_uuid = $route->{job} // return ($run);
    die error(404 => 'Invalid job id') unless looks_like_uuid($job_uuid);
    my $job = $self->find_job($job_uuid, $route->{try}) or die error(404 => 'Invalid job');

    return ($run, $job);
}

# A page of runs, newest first. Without 'since' it is the newest page, or with 'before' or 'after' the page just
# older or newer than that run_ord. An 'after' page that would reach the newest run is the newest page.
sub _run_list {
    my $self = shift;
    my ($scope, $set) = @_;

    return $self->_changes(run => $scope, $set) if defined $set->{since};

    my $count = $set->{count} // RUN_LIMIT;
    $count = RUN_LIMIT if $count > RUN_LIMIT;

    my $before = $set->{before};
    my $runs   = $set->{after} ? $self->_runs_after($scope, $set->{after}, $count) : undef;

    my $newer = 1;
    unless ($runs) {
        $runs  = [$self->_runs({%$scope, $before ? (run_ord => {'<' => $before}) : ()})->limit($count)->all];
        $newer = $before ? $self->_has_run({%$scope, run_ord => {'>=' => $before}}) : 0;
    }

    my $out = $self->_render_set(run => $runs, [], {});
    $out->{more}  = @$runs ? $self->_has_run({%$scope, run_ord => {'<' => $runs->[-1]->field('run_ord')}}) : 0;
    $out->{newer} = $newer;
    return $out;
}

# The runs just newer than run_ord $after, newest first. Returns undef if they all fit on the newest page.
sub _runs_after {
    my $self = shift;
    my ($scope, $after, $count) = @_;

    my @runs = $self->_runs({%$scope, run_ord => {'>' => $after}}, {-asc => 'run_ord'})->limit($count + 1)->all;
    return undef unless @runs > $count;

    pop @runs;
    return [reverse @runs];
}

sub _has_run {
    my $self = shift;
    my ($where) = @_;
    return $self->orm->handle('runs')->where($where)->fields(['run_ord'])->limit(1)->one ? 1 : 0;
}

sub _poll_jobs {
    my $self = shift;
    my ($run, $set, $out, $job) = @_;

    # A job view shows the one job.
    my $scope = $job ? {job_key => $job->field('job_key')} : {run_id => $run->field('run_id')};

    $out->{job} = $self->_changes(job => $scope, $set // {});

    # Once the run is complete its jobs no longer change, even those an aborted run left unfinished.
    $out->{job}->{track} = {} if $run->complete;
}

sub _poll_events {
    my $self = shift;
    my ($job, $set, $out) = @_;

    $set //= {};
    my $since = $set->{since};

    # A finished job opens with its top level events, and its later pages keep to them. A view that watched it
    # run keeps every event it was sent.
    my $top = $job->complete && (!defined($since) || $set->{top}) ? 1 : 0;

    # A finished job gets no new events, so its pages follow event order. Otherwise they follow insert_ord, since
    # events can be inserted out of event order, and each page is shown in event order.
    my $cursor = $top ? 'event_ord' : 'insert_ord';

    my %where = (job_key => $job->field('job_key'), $top ? (nested => 0) : ());
    $where{$cursor} = {'>' => $since} if defined $since;

    my $orm    = $self->orm;
    my $class  = 'Test2::Harness::UI::ORM::Table::Event';
    my @events = $orm->handle('events')->where(\%where)->fields($class->line_fields($orm))->order_by({-asc => $cursor})->limit(EVENT_LIMIT + 1)->all;
    my $more   = @events > EVENT_LIMIT ? 1 : 0;
    pop @events if $more;
    @events = sort { $a->field('event_ord') <=> $b->field('event_ord') } @events;

    my $max = $since // 0;
    for my $event (@events) {
        my $ord = $event->field($cursor) // next;
        $max = $ord if $ord > $max;
    }

    my $orphans = @events ? $class->orphan_ids($orm->handle('events')->where({event_id => {-in => [map { $_->field('event_id') } @events]}})) : {};

    $out->{event} = {
        items => [map { $_->line_data(has_orphan => $orphans->{$_->field('event_id')}) } @events],
        since => $max,
        more  => $more,
        top   => $top,
    };
}

# New items of the scope since the cursor, and the tracked ones that changed.
sub _changes {
    my $self = shift;
    my ($kind, $scope, $set) = @_;

    my $since = $set->{since};
    my $track = $set->{track} // {};

    my @ids = grep { looks_like_uuid($_) } keys %$track;

    my (@new, @tracked);
    if ($kind eq 'run') {
        @new     = $self->_runs({%$scope, defined($since) ? (run_ord => {'>' => $since}) : ()})->limit(RUN_LIMIT)->all;
        @tracked = $self->_runs({run_id => {-in => \@ids}})->all if @ids;
    }
    else {
        @new     = $self->_jobs({%$scope, defined($since) ? (job_ord => {'>' => $since}) : ()})->all;
        @tracked = $self->_jobs({job_key => {-in => \@ids}})->all if @ids;
    }

    my $out = $self->_render_set($kind, \@new, \@tracked, $track);
    $out->{since} = $since if defined($since) && $since > $out->{since};
    return $out;
}

sub _runs {
    my $self = shift;
    my ($where, $order) = @_;

    my $orm    = $self->orm;
    my @fields = grep { $_ ne 'parameters' } sort keys %{$orm->db_map->table_ref('runs')->{fields}};
    return $orm->handle('runs')->where($where)->fields(\@fields)->order_by($order // {-desc => 'run_ord'});
}

sub _jobs {
    my $self = shift;
    my ($where) = @_;

    my $order = [{-desc => Test2::Harness::UI::ORM::Table::Job->status_order_sql}, {-desc => [qw/job_try job_ord name/]}];
    return $self->orm->handle('jobs')->where($where)->fields(\@JOB_FIELDS)->order_by($order);
}

# Renders new and tracked rows in one batch. Tracked rows come back only if their signature changed. The new track
# holds the signature of every row still unfinished, which the browser sends back on its next poll.
sub _render_set {
    my $self = shift;
    my ($kind, $new, $tracked, $old_track) = @_;

    my %is_new  = map  { ($self->_id($kind, $_) => 1) } @$new;
    my @tracked = grep { !$is_new{$self->_id($kind, $_)} } @$tracked;
    my @rows    = (@$new, @tracked);

    my $data = $kind eq 'run' ? Test2::Harness::UI::ORM::Table::Run->batch_json(\@rows, null_fields => ['parameters']) : Test2::Harness::UI::ORM::Table::Job->batch_glance_data(\@rows);

    my $ord_field = $kind eq 'run' ? 'run_ord' : 'job_ord';
    my $out       = {items => [], changed => [], track => {}, since => 0};

    for my $i (0 .. $#rows) {
        my $row  = $rows[$i];
        my $item = $data->[$i];
        my $id   = $self->_id($kind, $row);
        my $sig  = md5_hex(encode_canon_json($item));
        my $ord  = $row->field($ord_field) // 0;

        $out->{since} = $ord if $ord > $out->{since};
        $out->{track}->{$id} = $sig unless $row->complete;

        if ($is_new{$id}) {
            push @{$out->{items}} => $item;
        }
        elsif ($sig ne ($old_track->{$id} // '')) {
            push @{$out->{changed}} => $item;
        }
    }

    return $out;
}

sub _id {
    my $self = shift;
    my ($kind, $row) = @_;
    return lc $row->field($kind eq 'run' ? 'run_id' : 'job_key');
}

1;

__END__

=pod

=encoding UTF-8

=head1 NAME

Test2::Harness::UI::Controller::Poll - Returns the runs, jobs, and events that changed since the browser last asked.

=head1 DESCRIPTION

Internal to Test2-Harness-UI. The main page
(L<Test2::Harness::UI::Controller::View>) polls these routes for runs, jobs,
and events. Each request is short: it returns what is new or changed since the
cursors the browser sends, and the browser stops polling when nothing it shows
can change any more.

=for highlighter language=json

    POST /poll/proj
    {"run": {"since": 1042, "track": {"0193...": "5f2c..."}}}

    {
      "run": {
        "items":   [{"run_id": "0193...", "status": "running", ...}],
        "changed": [{"run_id": "0193...", "status": "complete", ...}],
        "since":   1043,
        "track":   {"0193...": "9ab1..."}
      },
      "unfinished": 1
    }

=over 4

=item C</poll>

=item C</poll/:id>

The newest runs, or with C<:id> naming a project or user by name or id, theirs.
If C<:id> is a run id, that run and its jobs.

=item C</poll/run/:run_id>

The run alone.

=item C</poll/:run_id/:job>

=item C</poll/:run_id/:job/:try>

The run, the job, and the job's events.

=back

=head1 NOTES

=over 4

=item 1.

The body is an optional JSON object with a key for each kind the route
returns: C<run>, C<job>, and C<event>. Under it, C<since> is the cursor the
last response gave, and C<track> (runs and jobs) is the C<track> the last
response gave. With no body, each kind starts over.

=item 2.

Each kind in the response holds C<items>, the rows new since C<since>,
C<changed>, the tracked rows whose shown data changed, the next C<since>, and
for runs and jobs the next C<track>: an id and signature for each unfinished
row. C<unfinished> is true while anything shown can still change.

=item 3.

A list of runs shows at most 100 runs, newest first. Without C<since>, the
query parameters C<before> or C<after> (a C<run_ord>) and C<count> pick the
page of runs just older or newer than that run. C<more> says whether older
runs exist, and C<newer> whether newer ones do. If no page of C<count> runs
fits between C<after> and the newest run, the newest page is sent, with
C<newer> false.

=item 4.

Events come at most 1000 per request, and C<more> says whether more are
waiting. A complete job starts with its top level events only, and C<top>
says so. Send C<top> back with C<since> to keep later pages to them, in event
order. Events never change, so only new ones are sent.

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
