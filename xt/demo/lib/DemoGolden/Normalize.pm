package DemoGolden::Normalize;
use strict;
use warnings;

# Agent Note: turns a capture into a form two captures can be compared in.
# UUIDs the driver named while walking the routes become their names (run,
# job, event, field, binary), so the same row reads the same no matter which
# string the code printed for it. Any other UUID becomes <uuid-N>, numbered by
# first appearance within its route. Values the database fills in at insert
# time (timestamps from defaults, serial ord columns) become <key>. The code
# directory in error messages becomes <code>. The normalizing calls take the
# capture's meta hash, which holds the names and the code directory.

use Digest::SHA qw/sha256_hex/;
use JSON::PP;

use DemoGolden::Expected;

our $UUID_RE = qr/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/;

our %VOLATILE_KEYS = map { $_ => 1 } qw{
    added created accessed updated
    run_ord insert_ord
    last_run_stamp
};

my $JSON = JSON::PP->new->utf8->canonical(1)->allow_nonref(1);

sub normalize_capture {
    my $class = shift;
    my ($capture) = @_;

    my $meta   = $capture->{meta};
    my $routes = $capture->{routes};

    return {map { $_ => $class->normalize_entry($routes->{$_}, $meta, $_) } keys %$routes};
}

sub normalize_entry {
    my $class = shift;
    my ($entry, $meta, $label) = @_;

    my $state = $class->_state($meta);

    my %out = %$entry;
    delete $out{path};
    $out{body}        = $class->normalize_body($entry->{body}, $meta, $label) unless $entry->{body} && ref($entry->{body}) eq 'HASH' && $entry->{body}->{normalized_sha256};
    $out{request}     = $class->_walk($entry->{request},     $state) if defined $entry->{request};
    $out{disposition} = $class->_walk($entry->{disposition}, $state) if defined $entry->{disposition};

    return \%out;
}

# With a label, the intended differences listed in DemoGolden::Expected for
# that route apply: one side's body is put into the other's form, and
# unordered lists are sorted.
sub normalize_body {
    my $class = shift;
    my ($body, $meta, $label) = @_;

    my @expected = defined($label) ? grep { $label =~ $_->{route} } @{DemoGolden::Expected->for_family($meta->{family} // '')} : ();

    my $side = ($meta->{adapter} // '') eq 'DemoGolden::Master' ? 'master' : 'fresh';
    $body = $_->{$side}->($body) for grep { $_->{$side} } @expected;

    my $norm = $class->_walk($class->_stabilize($body), $class->_state($meta));

    $norm = [sort { $JSON->encode($a) cmp $JSON->encode($b) } @$norm] if ref($norm) eq 'ARRAY' && grep { $_->{unordered} } @expected;

    return $norm;
}

sub _state {
    my $class = shift;
    my ($meta) = @_;
    return {names => $meta->{names} // {}, code => $meta->{code}, seen => {}, count => 0};
}

# The median durations list sorts by time only, so files with equal times
# come out in hash order. Break those ties by name.
sub _stabilize {
    my $class = shift;
    my ($body) = @_;

    return $body unless ref($body) eq 'HASH' && ref($body->{sorted}) eq 'ARRAY' && ref($body->{lookup}) eq 'HASH';

    my $lookup = $body->{lookup};
    return {%$body, sorted => [sort { $lookup->{$b} <=> $lookup->{$a} || $a cmp $b } @{$body->{sorted}}]};
}

sub digest_body {
    my $class = shift;
    my ($body, $meta, $label) = @_;

    my $norm = $class->normalize_body($body, $meta, $label);

    return {
        normalized_sha256 => sha256_hex($JSON->encode($norm)),
        items             => ref($norm) eq 'ARRAY' ? scalar(@$norm) : 1,
    };
}

sub _walk {
    my $class = shift;
    my ($val, $state) = @_;

    return $val unless defined $val;

    if (ref($val) eq 'HASH') {
        my %out;
        for my $key (sort keys %$val) {
            my $nkey = $class->_string($key, $state);
            $out{$nkey} = ($VOLATILE_KEYS{$key} && defined $val->{$key}) ? "<$key>" : $class->_walk($val->{$key}, $state);
        }
        return \%out;
    }

    return [map { $class->_walk($_, $state) } @$val] if ref($val) eq 'ARRAY';
    return $val                                      if ref($val);

    return $class->_string($val, $state);
}

sub _string {
    my $class = shift;
    my ($val, $state) = @_;

    my $code = $state->{code};
    $val =~ s/\Q$code\E/<code>/g if $code;

    # On MySQL master puts the stored binary job_key in this message.
    $val =~ s/^(Removed, see job with job_key )(?!$UUID_RE\z).*\z/$1<binary>/s;

    $val =~ s/($UUID_RE)/$class->_uuid($1, $state)/ge;
    return $val;
}

sub _uuid {
    my $class = shift;
    my ($uuid, $state) = @_;

    $uuid = lc $uuid;
    if (my $name = $state->{names}->{$uuid}) {
        return "<$name>";
    }

    return $state->{seen}->{$uuid} //= '<uuid-' . ++$state->{count} . '>';
}

# Returns a list of readable differences between two normalized captures.
# The expected param takes the DemoGolden::Expected entries for the database
# family, which account for the intended differences.
sub compare {
    my $class = shift;
    my ($want, $got, %params) = @_;

    my $limit    = $params{limit}    // 5;
    my $expected = $params{expected} // [];

    my @out;
    my %labels = map { $_ => 1 } keys %$want, keys %$got;

    for my $label (sort keys %labels) {
        my @exp = grep { $label =~ $_->{route} } @$expected;

        my ($like) = map { $_->{like}->($label) } grep { $_->{like} } @exp;
        my $w      = $want->{$like // $label};
        my $g      = $got->{$label};

        unless ($g) {
            push @out => "$label: missing from the fresh capture";
            next;
        }
        unless ($w) {
            push @out => "$label: not in the golden capture" unless grep { $_->{new_route} } @exp;
            next;
        }

        if ($w->{status} >= 500 && (my ($why) = grep { $_->{golden_failed} && _error_text($w) =~ $_->{golden_failed} } @exp)) {
            push @out => "$label: status $g->{status} where master failed ($why->{why})" if $g->{status} >= 500;
            next;
        }

        if ($like) {
            $w = {%$w};
            $g = {%$g};
            delete $w->{request};
            delete $g->{request};
        }

        my @diffs;
        $class->_diff($w, $g, '', \@diffs);

        for my $filter (map { $_->{diff} } grep { $_->{diff} } @exp) {
            @diffs = grep { $_ !~ $filter } @diffs;
        }

        next unless @diffs;

        my $more = @diffs > $limit ? (@diffs - $limit) : 0;
        splice(@diffs, $limit) if $more;
        push @diffs => "... and $more more" if $more;

        push @out => join "\n    " => "$label:", @diffs;
    }

    return @out;
}

# The message of a failed response, or its status when the body is a digest.
sub _error_text {
    my ($entry) = @_;
    my $body = $entry->{body};
    return "$entry->{status}" unless ref($body) eq 'HASH';
    return $body->{html_title} // $body->{text} // "$entry->{status}";
}

sub _diff {
    my $class = shift;
    my ($want, $got, $path, $diffs) = @_;

    my $wt = ref($want);
    my $gt = ref($got);

    if ($wt ne $gt) {
        push @$diffs => ($path || '/') . ': golden ' . $class->_show($want) . ', fresh ' . $class->_show($got);
        return;
    }

    if ($wt eq 'HASH') {
        my %keys = map { $_ => 1 } keys %$want, keys %$got;
        for my $key (sort keys %keys) {
            my $sub = "$path/$key";
            if (!exists $got->{$key}) {
                push @$diffs => "$sub: missing from fresh (golden " . $class->_show($want->{$key}) . ')';
            }
            elsif (!exists $want->{$key}) {
                push @$diffs => "$sub: not in golden (fresh " . $class->_show($got->{$key}) . ')';
            }
            else {
                $class->_diff($want->{$key}, $got->{$key}, $sub, $diffs);
            }
        }
        return;
    }

    if ($wt eq 'ARRAY') {
        push @$diffs => ($path || '/') . ': golden has ' . scalar(@$want) . ' items, fresh has ' . scalar(@$got)
            if @$want != @$got;

        my $max = @$want < @$got ? @$want : @$got;
        $class->_diff($want->[$_], $got->[$_], "$path/$_", $diffs) for 0 .. $max - 1;
        return;
    }

    return if $class->_show($want) eq $class->_show($got);
    push @$diffs => ($path || '/') . ': golden ' . $class->_show($want) . ', fresh ' . $class->_show($got);
}

sub _show {
    my $class = shift;
    my ($val) = @_;

    my $out = $JSON->encode($val);
    $out = substr($out, 0, 120) . '...' if length($out) > 120;
    return $out;
}

1;
