package YANG::XS::Module;
use strict;
use warnings;

our $VERSION = '0.01';

require YANG::XS;

# Everything else is XS. Features/imports lists could be added later.

1;

__END__

=head1 NAME

YANG::XS::Module - read-only handle onto a loaded YANG module

=head1 SYNOPSIS

    my $mod = $ctx->load_module('ietf-interfaces');

    print $mod->name;          # "ietf-interfaces"
    print $mod->namespace;     # "urn:ietf:params:xml:ns:yang:ietf-interfaces"
    print $mod->prefix;        # "if"
    print $mod->revision;      # "2018-02-20"
    print $mod->is_implemented ? "implemented" : "imported";

=head1 DESCRIPTION

Thin wrapper onto
L<C<struct lys_module>|https://netopeer.liberouter.org/doc/libyang/master/html/structlys__module.html>.
The underlying memory is owned by the context the module was loaded into —
module handles are simply borrowed pointers, freed together with the context.
That means you should not hold a module handle past the lifetime of its
context, though as long as the context stays alive (for example because a
L<YANG::XS::Data> refers to it), module handles are safe.

You do not construct module objects directly; they come back from
L<YANG::XS::Context/load_module>, L<YANG::XS::Context/get_module>, and
L<YANG::XS::Context/modules>.

=head1 ACCESSORS

=head2 name

Module name. Always present.

=head2 namespace

The XML namespace URI declared by the module's C<namespace> statement.

=head2 prefix

The module's declared prefix.

=head2 revision

The latest revision date declared in the module, or C<undef> if the module
has no revision statement.

=head2 description

The module's C<description> statement, if any.

=head2 org

The module's C<organization> statement, if any.

=head2 contact

The module's C<contact> statement, if any.

=head2 filepath

Absolute filesystem path from which libyang loaded the module, or C<undef>
when the module was parsed from memory.

=head2 is_implemented

Boolean. An I<implemented> module contributes to the data tree that can be
instantiated against this context; an imported-but-not-implemented module
is reachable by augments or imports but its own top-level nodes cannot
appear in data.

=head1 SEE ALSO

L<YANG::XS::Context>, L<YANG::XS>.

=cut
