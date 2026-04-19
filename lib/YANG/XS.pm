package YANG::XS;
use strict;
use warnings;

our $VERSION = '0.01';

use Exporter 'import';
require XSLoader;
XSLoader::load('YANG::XS', $VERSION);

# Make sub-classes discoverable.
require YANG::XS::Empty;
require YANG::XS::Error;
require YANG::XS::Constants;
require YANG::XS::Context;
require YANG::XS::Module;
require YANG::XS::Data;
require YANG::XS::Data::RPC;

# --- Wire up YANG::XS::Constants ---
# Each LY_/LYD_/LYS_ constant is materialised lazily from the XS
# _const_<NAME>() stub. We install plain constants into
# YANG::XS::Constants at require-time.
{
    ## no critic
    no strict 'refs';
    my @names = (
        # ctx
        qw(LY_CTX_ALL_IMPLEMENTED LY_CTX_REF_IMPLEMENTED LY_CTX_NO_YANGLIBRARY
           LY_CTX_DISABLE_SEARCHDIRS LY_CTX_DISABLE_SEARCHDIR_CWD
           LY_CTX_PREFER_SEARCHDIRS LY_CTX_EXPLICIT_COMPILE
           LY_CTX_ENABLE_IMP_FEATURES LY_CTX_LEAFREF_EXTENDED
           LY_CTX_LEAFREF_LINKING LY_CTX_BUILTIN_PLUGINS_ONLY),
        # parse
        qw(LYD_PARSE_ONLY LYD_PARSE_STRICT LYD_PARSE_OPAQ LYD_PARSE_NO_STATE
           LYD_PARSE_ORDERED LYD_PARSE_SUBTREE LYD_PARSE_WHEN_TRUE
           LYD_PARSE_NO_NEW LYD_PARSE_STORE_ONLY LYD_PARSE_JSON_NULL
           LYD_PARSE_JSON_STRING_DATATYPES),
        # validate
        qw(LYD_VALIDATE_NO_STATE LYD_VALIDATE_PRESENT LYD_VALIDATE_NOT_FINAL
           LYD_VALIDATE_MULTI_ERROR LYD_VALIDATE_OPERATIONAL
           LYD_VALIDATE_NO_DEFAULTS),
        # print
        qw(LYD_PRINT_WITHSIBLINGS LYD_PRINT_SHRINK LYD_PRINT_KEEPEMPTYCONT
           LYD_PRINT_WD_EXPLICIT LYD_PRINT_WD_TRIM LYD_PRINT_WD_ALL
           LYD_PRINT_WD_ALL_TAG LYD_PRINT_WD_IMPL_TAG),
        # format
        qw(LYD_XML LYD_JSON LYS_IN_YANG LYS_IN_YIN),
        # err
        qw(LY_SUCCESS LY_EMEM LY_ESYS LY_EINVAL LY_EEXIST LY_ENOTFOUND
           LY_EINT LY_EVALID LY_EDENIED LY_ENOT LY_EOTHER LY_EPLUGIN),
    );
    for my $n (@names) {
        my $val = YANG::XS::_const($n);
        *{"YANG::XS::Constants::$n"}  = sub () { $val };
        *{"YANG::XS::$n"}             = sub () { $val };
    }
}

# --- EMPTY export ---
sub EMPTY () { YANG::XS::Empty->instance }

our @EXPORT_OK = (
    'EMPTY',
    @YANG::XS::Constants::EXPORT_OK,
);
our %EXPORT_TAGS = (
    all      => [ @EXPORT_OK ],
    ctx      => $YANG::XS::Constants::EXPORT_TAGS{ctx},
    parse    => $YANG::XS::Constants::EXPORT_TAGS{parse},
    validate => $YANG::XS::Constants::EXPORT_TAGS{validate},
    print    => $YANG::XS::Constants::EXPORT_TAGS{print},
    format   => $YANG::XS::Constants::EXPORT_TAGS{format},
    err      => $YANG::XS::Constants::EXPORT_TAGS{err},
);

1;

__END__

=head1 NAME

YANG::XS - Perl bindings for libyang3

=head1 VERSION

0.01

=head1 SYNOPSIS

    use YANG::XS qw(:all EMPTY);
    use JSON::PP qw(true false);

    # Build a context and load some modules
    my $ctx = YANG::XS::Context->new(
        search_paths => ['./yang', '/usr/share/yang/modules'],
        options      => LY_CTX_ALL_IMPLEMENTED,
    );
    $ctx->load_module('ietf-interfaces');
    $ctx->load_module('ietf-ip');

    # Parse + validate JSON in one step
    my $data = YANG::XS::Data->from_json_file($ctx, 'config.json',
        parse_options    => LYD_PARSE_STRICT,
        validate_options => LYD_VALIDATE_NO_STATE,
    );

    # Convert to a Perl hashref (leaves coerced to native types)
    my $perl = $data->to_hashref;

    # Emit as XML
    print $data->to_xml(pretty => 1);

=head1 DESCRIPTION

C<YANG::XS> is an XS binding to libyang3 (L<https://github.com/CESNET/libyang>).
It lets Perl applications load YANG schema modules, parse XML or JSON data
against those schemas, validate in-memory Perl data structures, and
round-trip trees through XML, JSON, and idiomatic Perl hashrefs.

This module was written against the published specification in
F<docs/INITIAL-SPEC.md>. The shape of the API follows the spec; see the
per-class POD below for details.

=head2 Design in one paragraph

Contexts are explicit objects (no singletons). YANG modules are loaded into a
context and are represented as read-only L<YANG::XS::Module> handles. Data
trees are L<YANG::XS::Data> objects constructed from XML, JSON, or a Perl
hashref. Every leaf value is coerced on output to an idiomatic Perl type —
integers as Perl ints, C<int64>/C<uint64> as L<Math::BigInt>, C<decimal64>
as L<Math::BigFloat>, booleans as L<JSON::PP/true>/L<JSON::PP/false>, and
C<empty>-typed leaves as L<YANG::XS::Empty> singletons. All failures throw
L<YANG::XS::Error> exceptions; the full libyang error chain from the failed
operation is still available via C<< $ctx->last_errors >>.

=head1 CLASSES

=over 4

=item L<YANG::XS::Context>

A libyang context — the schema registry.

=item L<YANG::XS::Module>

Read-only handle onto a loaded YANG module.

=item L<YANG::XS::Data>

A parsed or constructed YANG data tree.

=item L<YANG::XS::Data::RPC>

Subclass for RPC/action requests and replies and for notifications.

=item L<YANG::XS::Empty>

Singleton marker for C<empty>-typed leaves.

=item L<YANG::XS::Error>

Structured exception class.

=item L<YANG::XS::Constants>

Symbolic names for libyang flag constants.

=back

=head1 EXPORTS

Nothing is exported by default. Available on request:

=over 4

=item C<EMPTY>

Shorthand for C<< YANG::XS::Empty->instance >>.

=item C<:all>, C<:ctx>, C<:parse>, C<:validate>, C<:print>, C<:format>, C<:err>

Tag imports for groups of constants. See L<YANG::XS::Constants>.

=back

=head1 ERROR HANDLING

Methods documented as "dies on failure" throw L<YANG::XS::Error> objects.
These stringify naturally, so plain C<eval {} ... $@> or L<Try::Tiny> usage
works without ceremony. Boolean-returning methods (C<< $ctx->check_* >>,
C<< $data->is_valid >>) never die; after a failing call, the full list of
errors is available via C<< $ctx->last_errors >>.

YANG::XS opts every context into libyang's C<LY_LOSTORE> logging mode and
auto-clears the error chain at the start of each parse, validate, and
C<check_*> call. The net effect: after any operation, C<last_errors>
contains exactly the errors from that operation, and nothing else. See
L<YANG::XS::Context/last_errors> and the spec at F<docs/INITIAL-SPEC.md>
§9.2 for the rationale.

=head1 THREADING

libyang contexts are safe for concurrent reads but not concurrent mutation.
YANG::XS does not provide any thread-aware wrapping. Under C<threads>, wrap
mutating access with your own mutex.

=head1 INTROSPECTION

    YANG::XS::libyang_version();  # e.g. "3.13.6"

Returns the compile-time libyang version the XS was linked against.

=head1 BUILD REQUIREMENTS

=over 4

=item *

Perl 5.20 or newer.

=item *

libyang 3.x with development headers and C<pkg-config> metadata.

=item *

L<JSON::PP>, L<Math::BigInt>, L<Math::BigFloat> at runtime.

=back

=head1 SEE ALSO

L<libyang|https://github.com/CESNET/libyang>,
L<RFC 7950|https://datatracker.ietf.org/doc/html/rfc7950> — The YANG 1.1 Data Modeling Language,
L<RFC 7951|https://datatracker.ietf.org/doc/html/rfc7951> — JSON Encoding of Data Modeled with YANG.

=head1 LICENSE

This library is free software; you can redistribute it and/or modify it under
the same terms as Perl itself.

=cut
