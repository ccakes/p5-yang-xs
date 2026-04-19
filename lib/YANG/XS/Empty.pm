package YANG::XS::Empty;
use strict;
use warnings;

our $VERSION = '0.01';

my $INSTANCE;

sub instance {
    my $class = shift // __PACKAGE__;
    $INSTANCE ||= bless \(my $dummy = 1), $class;
    return $INSTANCE;
}

sub is_empty { 1 }

1;

__END__

=head1 NAME

YANG::XS::Empty - marker class for YANG C<empty>-typed leaves

=head1 SYNOPSIS

    use YANG::XS qw(EMPTY);

    my $data = {
        'example:some-container' => {
            'link-up' => EMPTY,
        },
    };

=head1 DESCRIPTION

The YANG C<empty> built-in type represents a leaf whose presence in the data
tree is itself the information — it has no value. See
L<RFC 7950 section 9.11|https://datatracker.ietf.org/doc/html/rfc7950#section-9.11>.

Encoding this with a Perl boolean would be a footgun: is C<false>
"present-but-false" or "absent"? C<YANG::XS::Empty> removes the ambiguity.
There is exactly one instance (the singleton returned by C<instance>); its
presence in a hashref under a key means the leaf is set, its absence means the
leaf is not set.

On the libyang side, nodes of this type are stored as
L<lyd_node_term|https://netopeer.liberouter.org/doc/libyang/master/html/structlyd__node__term.html>
with an empty canonical value (C<"">) and type C<LY_TYPE_EMPTY>.

=head1 METHODS

=head2 instance

    my $e = YANG::XS::Empty->instance;

Returns the shared singleton. The exported C<EMPTY> constant from L<YANG::XS>
calls this — prefer C<EMPTY> in user code.

=head2 is_empty

Always returns true. Useful for writing defensive guards when handling values
that might be scalars, booleans, or C<YANG::XS::Empty>.

=head1 SEE ALSO

L<YANG::XS>, L<YANG::XS::Data>.

=cut
