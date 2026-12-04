package Test2::Harness::UI::UUID;
use strict;
use warnings;

our $VERSION = '0.000151';

use Carp qw/croak/;
use UUID 0.35 qw/parse unparse_lower/;
use Test2::Harness::Util qw/looks_like_uuid/;

use Importer Importer => 'import';
our @EXPORT_OK = qw/uuid_legacy_bin uuid_legacy_string uuid_lookup/;

# The legacy order puts time_hi and time_mid before time_low, as MySQL's uuid_to_bin($id, true) does.
sub uuid_legacy_bin {
    my ($string) = @_;
    my $bin;
    croak "'" . ($string // 'undef') . "' is not a UUID" unless defined($string) && looks_like_uuid($string) && parse($string, $bin) == 0;
    return substr($bin, 6, 2) . substr($bin, 4, 2) . substr($bin, 0, 4) . substr($bin, 8, 8);
}

sub uuid_legacy_string {
    my ($bin) = @_;
    croak "A stored UUID is 16 bytes" unless defined($bin) && length($bin) == 16;
    unparse_lower(substr($bin, 4, 4) . substr($bin, 2, 2) . substr($bin, 0, 2) . substr($bin, 8, 8), my $string);
    return $string;
}

sub uuid_lookup {
    my ($id, $legacy, $code) = @_;

    my $found = $code->($id);
    return $found if $found;
    return $found unless $legacy && defined($id) && looks_like_uuid($id);

    unparse_lower(uuid_legacy_bin($id), my $stored);
    return $code->($stored);
}

1;

__END__

=pod

=encoding UTF-8

=head1 NAME

Test2::Harness::UI::UUID - Find rows by the UUID strings older MySQL installs showed.

=head1 DESCRIPTION

Older releases stored UUIDs on MySQL with their bytes reordered, as MySQL's
C<uuid_to_bin($id, true)> does, and showed the original string in URLs, yath
output, and API keys. The bytes are now read in plain order, so a row stored
then has a different id string now. These functions convert between the two
forms, and retry a lookup with the id an old row has now.

=head1 SYNOPSIS

    use Test2::Harness::UI::UUID qw/uuid_lookup uuid_legacy_bin/;

    my $orm    = $config->orm;
    my $legacy = $config->legacy_uuid_lookup;

    # Tries $id, then, on a miss with legacy lookup on, the id the row has now.
    my $run = uuid_lookup($id, $legacy, sub { $orm->find(runs => $_[0]) });

    my $job = uuid_lookup($id, $legacy, sub {
        my ($job_id) = @_;
        $orm->handle('jobs')->where({job_id => $job_id})->order_by({-desc => 'job_try'})->one;
    });

    # An old API key: api_keys.value held the reordered bytes themselves.
    my $key = $orm->handle('api_keys')->where({value => $value})->first;
    $key //= $orm->handle('api_keys')->where({value => uuid_legacy_bin($value)})->first if $legacy;

=head1 EXPORTS

=over 4

=item $bytes = uuid_legacy_bin($string)

Returns the 16 bytes an older MySQL install stored for the id string, the
same as MySQL's C<uuid_to_bin($string, true)>. Croaks if the string is not a
UUID.

=item $string = uuid_legacy_string($bytes)

Returns the id string an older MySQL install showed for 16 stored bytes, the
same as MySQL's C<bin_to_uuid($bytes, true)>.

=item $found = uuid_lookup($id, $legacy, sub { my ($uuid) = @_; ... })

Calls the block with C<$id> and returns its result. If that is false,
C<$legacy> is true, and C<$id> is a UUID, it calls the block again with the
id a row stored for C<$id> by an older MySQL install has now, and returns
that result.

    my $user = uuid_lookup($id, 1, sub { $orm->find(users => $_[0]) });

B<NOTES:>

=over 4

=item 1.

Pass C<legacy_uuid_lookup()> from L<Test2::Harness::UI::Config> as C<$legacy>.

=item 2.

The block runs in scalar context. Return a reference to give back a list.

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
