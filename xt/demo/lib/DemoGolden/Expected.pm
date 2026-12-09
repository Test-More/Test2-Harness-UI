package DemoGolden::Expected;
use strict;
use warnings;

use JSON::PP ();

# Agent Note: the differences from master's output that are intended: master bugs the new code fixes, and rulings that
# change output. Each entry names the routes it covers (a regex on the route label), optionally the database family,
# the reason, and one way to account for the difference (see KEYS below). A route no regex matches is still compared
# byte for byte after normalization.

our @EXPECTED = (
    {
        why   => 'Run and job field lists flag the fields that hold data. Master lost the flag and always sent false.',
        route => qr/./,
        fresh => \&_field_data_false,
    },
    {
        why    => 'Live views poll /poll instead of streaming /stream. The driver records the items of two polls under the /stream label. Master sent older runs again on every poll, so only the first of each of its lines is compared.',
        route  => qr#^GET /stream(?:/(?!\{run )[^/]+)?(?: \(by name\))?$#,
        master => \&_first_of_each,
    },
    {
        why    => 'Run and job field lists are ordered by name, then id, on every database. Master sent no ORDER BY, so the order followed the query plan.',
        route  => qr/./,
        master => \&_fields_by_name,
    },
    {
        why   => 'Times are UTC ISO 8601 text with a Z. Master sent the same wall clock without one.',
        route => qr/./,
        fresh => \&_utc_no_z,
    },
    {
        why   => "/recent sends added as UTC ISO 8601 text, like every other route. Master sent the run's wall clock as '%Y-%m-%d %I:%M%P'. added is normalized as a database-set value, so this puts it back in master's form only to record the change.",
        route => qr#^GET /recent/#,
        fresh => \&_added_as_master,
    },
    {
        why       => "A run's job stream puts failed jobs first, then orders by status, try, job order, and name. Master sent no ORDER BY.",
        route     => qr#^GET /stream/(?:run/)?\{run [^}]+\}$#,
        unordered => 1,
    },
    {
        why       => 'Coverage is ordered by test file, source file, and sub id. Those ids are v7 UUIDs now, so rows made in one millisecond sort in any order.',
        route     => qr#^GET /coverage/#,
        unordered => 1,
    },
    {
        why           => 'master answered 500 on PostgreSQL: /event/:id/events bound the job row from the job_key relationship',
        family        => 'postgresql',
        route         => qr#^GET /event/\{[^}]+\}/events#,
        golden_failed => qr/Cannot bind a reference/,
    },
    {
        why       => 'master never listed the events inside a subtest on PostgreSQL, so their routes were not reached',
        family    => 'postgresql',
        route     => qr#^GET /(?:event|lookup/data|interactions/data|binary)/\{(?:event|binary) #,
        new_route => 1,
    },
    {
        why           => 'master answered 500 on MySQL: the job_key and run relationships returned UUID objects',
        family        => 'mysql',
        route         => qr#^GET /(?:event/\{[^}]+\}/events\?load_subtests=1|interactions/data/|lookup/data/)#,
        golden_failed => qr/foreign_values|via package (?:&quot;|")Test2::Harness::UI::UUID|^500$/,
    },
    {
        why           => "master answered 500 on PostgreSQL: interactions built INTERVAL '1' seconds, which PostgreSQL rejects",
        family        => 'postgresql',
        route         => qr#^GET /interactions/data/#,
        golden_failed => qr/syntax error at or near .seconds/,
    },
    {
        why           => "master answered 500 on PostgreSQL: per-user coverage aliased a column as the reserved word user",
        family        => 'postgresql',
        route         => qr#^GET /coverage/\w+/root$#,
        golden_failed => qr/syntax error at or near &quot;user&quot;|^500$/,
    },
    {
        why           => 'The versions, categories, tiers, and builds query routes are removed. Master read columns runs does not have.',
        route         => qr#^GET /query/(?:versions|categories|tiers|builds)#,
        golden_failed => qr/does not exist|Unknown column|project_name is required|^500$/,
    },
    {
        why    => "/poll/run/:run_id sends the run alone, which is all the resource page uses. Master sent the jobs too. A digest of master's body cannot drop them, so digests of this route are not compared.",
        route  => qr#^GET /stream/run/#,
        master => sub {
            my ($b) = @_;
            ref($b) eq 'ARRAY' ? [grep { ref($_) eq 'HASH' && ($_->{type} // '') eq 'run' } @$b] : $b;
        },
        diff => qr#^/body/(?:normalized_sha256|items): golden#,
    },
    {
        why       => 'The poll requests behind each former /stream route. Their items are compared under the /stream label.',
        route     => qr#^POST /poll#,
        new_route => 1,
    },
    {
        why   => "The median durations routes send each file's longest time, unrounded. Master sent the median, rounded to two places. The labelled routes still compare.",
        route => qr#^GET /durations/[^/]+/median#,
        diff  => qr#^/body/(?:lookup/|sorted/|normalized_sha256: golden)#,
    },
    {
        why   => 'Coverage for an unknown run answers 404. Master answered 405.',
        route => qr#^GET /coverage/\{missing\}$#,
        diff  => qr#^/(?:status: golden 405, fresh 404|body/html_title: golden "error: 405 - Method Not Allowed", fresh "error: 404 - Invalid Run")$#,
    },
    {
        why   => "'global' is no longer a resources id. It showed nothing, so it answers 404 now.",
        route => qr#^GET /resources/data/global$#,
        diff  => qr#^/(?:body: golden \[\{"complete":1\}\], fresh \{"html_title":"error: 404 - No run or host has this id or hostname"\}|status: golden 200, fresh 404|type: golden "application/x-jsonl", fresh "text/html")$#,
    },
    {
        why   => 'The resources 404 names what was looked for. Master named job ids, which it never took.',
        route => qr#^GET /resources/data/\{missing\}$#,
        diff  => qr#^/body/html_title: golden "error: 404 - Invalid Job ID or Host ID", fresh "error: 404 - No run or host has this id or hostname"$#,
    },
    {
        why   => 'Event lines in /event/:id/events carry the orphan flag. Master lost it and always sent 0.',
        route => qr#^GET /event/\{[^}]+\}/events#,
        diff  => qr#^/body/\d+/orphan: golden 0, fresh 1$#,
    },
    {
        why    => 'On MySQL master wrote the raw stored job key bytes into this facet text, the new code writes the id',
        family => 'mysql',
        route  => qr#^GET /event/#,
        diff   => qr#^/body(?:/\d+)?/facets/harness_job: golden "Removed, see job with job_key <binary>", fresh "Removed, see job with job_key <job #,
    },
    {
        why    => 'jobs.coverage_manager was a MySQL-only column, always NULL, and new databases do not have it',
        family => 'mysql',
        route  => qr#^GET /job/\{job[ _]#,
        fresh  => sub { my ($b) = @_; $b->{coverage_manager} = undef if ref($b) eq 'HASH' && $b->{job_key} && !exists $b->{coverage_manager}; $b },
    },
    {
        why   => 'The error names the module that raised it, which moved from Schema.pm to ORM.pm',
        route => qr#^GET /rerun/\{missing\}$#,
        diff  => qr#^/body/html_title: golden "[^"]*/lib/Test2/Harness/UI/Sche\.\.\., fresh "[^"]*/lib/Test2/Harness/UI/ORM\.\.\.\.$#,
    },
    {
        why   => "The user summary's average time per job divides the jobs' total time by the job count. Master divided the runs' total.",
        route => qr#^POST /project/#,
        diff  => qr#^/body/\d+/pair_sets/2/1/1: #,
    },
    {
        why   => "The user summary works for a project with no job rows. Master assumed three result rows and failed.",
        route => qr#^POST /project/(?:fields|\{project fields\})/stats#,
        diff  => qr#^/body/3/(?:error: missing from fresh|pair_sets: not in golden)#,
    },
    {
        why   => "Statistics for the last N runs count the project's runs. Master took the last N runs of every project. With one user, the n filter alone matches n with that user.",
        route => qr#^POST /project/\w+/stats \(n\)$#,
        like  => sub { $_[0] =~ s/\(n\)$/(both)/r },
        diff  => qr#^/body/\d+/users: golden has 1 items, fresh has 0$#,
    },
    {
        why   => 'Statistics bodies of the digest logs hold the job time and last N runs fixes above, which a digest cannot isolate',
        route => qr#^POST /project/(?:large|Moose|\{project (?:large|Moose)\})/stats#,
        diff  => qr#^/body/normalized_sha256: #,
    },
    {
        why       => 'The run list filter bar asks /filter/options/:kind for the values it offers. Master had no filters.',
        route     => qr#^GET /filter/options/#,
        new_route => 1,
    },
);

sub for_family {
    my $class = shift;
    my ($family) = @_;
    return [grep { !$_->{family} || $_->{family} eq $family } @EXPECTED];
}

# Drops list items identical to an earlier one.
sub _first_of_each {
    my ($body) = @_;
    return $body unless ref($body) eq 'ARRAY';

    my $json = JSON::PP->new->canonical(1);
    my %seen;
    return [grep { !$seen{$json->encode($_)}++ } @$body];
}

sub _utc_no_z {
    my ($body) = @_;

    if (ref($body) eq 'HASH') {
        for my $key (keys %$body) {
            my $val = $body->{$key};
            if    (ref $val)                                                   { _utc_no_z($val) }
            elsif (defined($val) && $key =~ m/^(?:launch|start|ended|stamp)$/) { $body->{$key} =~ s/^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)Z$/$1/ }
        }
    }
    elsif (ref($body) eq 'ARRAY') {
        _utc_no_z($_) for @$body;
    }

    return $body;
}

# Sorts every list of run or job fields by name (unique within a run or job).
sub _fields_by_name {
    my ($body) = @_;

    if (ref($body) eq 'HASH') {
        for my $key (keys %$body) {
            my $val = $body->{$key};
            next unless ref $val;
            $val = $body->{$key} = [sort { ($a->{name} // '') cmp ($b->{name} // '') } @$val] if $key eq 'fields' && ref($val) eq 'ARRAY' && !grep { ref($_) ne 'HASH' } @$val;
            _fields_by_name($val);
        }
    }
    elsif (ref($body) eq 'ARRAY') {
        _fields_by_name($_) for @$body;
    }

    return $body;
}

sub _added_as_master {
    my ($body) = @_;
    return $body unless ref($body) eq 'ARRAY';

    for my $run (grep { ref($_) eq 'HASH' } @$body) {
        my ($day, $h, $m) = ($run->{added} // '') =~ m/^(\d{4}-\d\d-\d\d)T(\d\d):(\d\d):\d\d(?:\.\d+)?Z$/ or next;
        $run->{added} = sprintf('%s %02d:%s%s', $day, ($h % 12) || 12, $m, $h < 12 ? 'am' : 'pm');
    }

    return $body;
}

sub _field_data_false {
    my ($body) = @_;

    if (ref($body) eq 'HASH') {
        $body->{data} = JSON::PP::false()
            if ($body->{run_field_id} || $body->{job_field_id}) && JSON::PP::is_bool($body->{data}) && $body->{data};
        _field_data_false($_) for values %$body;
    }
    elsif (ref($body) eq 'ARRAY') {
        _field_data_false($_) for @$body;
    }

    return $body;
}

1;

__END__

=head1 KEYS

=over 4

=item golden_failed => qr/.../

Master answered 5xx with a message this matches (a digest matches as its status code). The new code must not answer
5xx, and nothing else of the route is compared.

=item new_route => 1

A route master never reached (it was listed by a route master failed on) may appear.

=item unordered => 1

List items are compared as sorted, on both sides.

=item diff => qr/.../

Drop the comparison lines this matches.

=item fresh => sub {}

Rewrite the new code's body into master's form before normalizing (applies to digests too).

=item master => sub {}

Rewrite master's body into the new code's form before normalizing (not digests, made at capture).

=item like => sub {}

Compare against the golden route this label maps to.

=back

=cut
