package YANG::XS::Constants;
use strict;
use warnings;

our $VERSION = '0.01';

use Exporter 'import';

# The XS layer defines the actual numeric values; we just re-export them.
# (YANG::XS::Constants is loaded *after* the XS bootstrap — see YANG::XS.)
require YANG::XS;

my @ctx = qw(
    LY_CTX_ALL_IMPLEMENTED
    LY_CTX_REF_IMPLEMENTED
    LY_CTX_NO_YANGLIBRARY
    LY_CTX_DISABLE_SEARCHDIRS
    LY_CTX_DISABLE_SEARCHDIR_CWD
    LY_CTX_PREFER_SEARCHDIRS
    LY_CTX_EXPLICIT_COMPILE
    LY_CTX_ENABLE_IMP_FEATURES
    LY_CTX_LEAFREF_EXTENDED
    LY_CTX_LEAFREF_LINKING
    LY_CTX_BUILTIN_PLUGINS_ONLY
);

my @parse = qw(
    LYD_PARSE_ONLY
    LYD_PARSE_STRICT
    LYD_PARSE_OPAQ
    LYD_PARSE_NO_STATE
    LYD_PARSE_ORDERED
    LYD_PARSE_SUBTREE
    LYD_PARSE_WHEN_TRUE
    LYD_PARSE_NO_NEW
    LYD_PARSE_STORE_ONLY
    LYD_PARSE_JSON_NULL
    LYD_PARSE_JSON_STRING_DATATYPES
);

my @validate = qw(
    LYD_VALIDATE_NO_STATE
    LYD_VALIDATE_PRESENT
    LYD_VALIDATE_NOT_FINAL
    LYD_VALIDATE_MULTI_ERROR
    LYD_VALIDATE_OPERATIONAL
    LYD_VALIDATE_NO_DEFAULTS
);

my @print = qw(
    LYD_PRINT_WITHSIBLINGS
    LYD_PRINT_SHRINK
    LYD_PRINT_KEEPEMPTYCONT
    LYD_PRINT_WD_EXPLICIT
    LYD_PRINT_WD_TRIM
    LYD_PRINT_WD_ALL
    LYD_PRINT_WD_ALL_TAG
    LYD_PRINT_WD_IMPL_TAG
);

my @format = qw(
    LYD_XML
    LYD_JSON
    LYS_IN_YANG
    LYS_IN_YIN
);

my @err = qw(
    LY_SUCCESS
    LY_EMEM
    LY_ESYS
    LY_EINVAL
    LY_EEXIST
    LY_ENOTFOUND
    LY_EINT
    LY_EVALID
    LY_EDENIED
    LY_ENOT
    LY_EOTHER
    LY_EPLUGIN
);

our @EXPORT_OK = (@ctx, @parse, @validate, @print, @format, @err);
our %EXPORT_TAGS = (
    all      => [ @EXPORT_OK ],
    ctx      => \@ctx,
    parse    => \@parse,
    validate => \@validate,
    print    => \@print,
    format   => \@format,
    err      => \@err,
);

1;

__END__

=head1 NAME

YANG::XS::Constants - symbolic names for libyang bitmask flags and error codes

=head1 SYNOPSIS

    use YANG::XS::Constants qw(:all);

    my $ctx = YANG::XS::Context->new(
        options => LY_CTX_ALL_IMPLEMENTED | LY_CTX_NO_YANGLIBRARY,
    );

    my $data = YANG::XS::Data->from_xml($ctx, $xml,
        parse_options    => LYD_PARSE_STRICT,
        validate_options => LYD_VALIDATE_NO_STATE,
    );

    print $data->to_xml(
        print_options => LYD_PRINT_SHRINK | LYD_PRINT_WD_ALL,
    );

=head1 DESCRIPTION

These constants are the symbolic names libyang uses in its C headers, re-exposed
at their original numeric values. They are safe to combine with Perl's bitwise
OR (C<|>). Each is defined in C and exposed to Perl from the XS layer of
L<YANG::XS>.

=head1 EXPORT TAGS

None of the constants are exported by default. Pull in what you need:

=over 4

=item C<:ctx>

Context creation flags.

   LY_CTX_ALL_IMPLEMENTED       all imported modules are also implemented
   LY_CTX_REF_IMPLEMENTED       implement referenced modules
   LY_CTX_NO_YANGLIBRARY        do not auto-load ietf-yang-library
   LY_CTX_DISABLE_SEARCHDIRS    disable all searchdir lookups
   LY_CTX_DISABLE_SEARCHDIR_CWD do not fall back to CWD when searching
   LY_CTX_PREFER_SEARCHDIRS     searchdirs win over user callback
   LY_CTX_EXPLICIT_COMPILE      defer compilation until ly_ctx_compile
   LY_CTX_ENABLE_IMP_FEATURES   enable all features of imported modules
   LY_CTX_LEAFREF_EXTENDED      allow extended leafref path syntax
   LY_CTX_LEAFREF_LINKING       link leafref targets at validation time
   LY_CTX_BUILTIN_PLUGINS_ONLY  skip external type/extension plugins

=item C<:parse>

C<LYD_PARSE_*> flags for the C<parse_options> bitmask accepted by
L<YANG::XS::Data> constructors and L<YANG::XS::Context/check_*>.

=item C<:validate>

C<LYD_VALIDATE_*> flags for C<validate_options>.

=item C<:print>

C<LYD_PRINT_*> flags for serialisation methods on L<YANG::XS::Data>.

=item C<:format>

Data and schema format enumerations: C<LYD_XML>, C<LYD_JSON>, C<LYS_IN_YANG>,
C<LYS_IN_YIN>. These are rarely needed directly — the constructors pick a
format based on the method you call.

=item C<:err>

C<LY_ERR> codes. Compare against C<< $err->code >> from L<YANG::XS::Error>.

=item C<:all>

Everything above.

=back

=head1 UPSTREAM REFERENCE

Flag meanings and exact numeric values track libyang's own headers. See
libyang's F<context.h>, F<parser_data.h>, F<printer_data.h>, F<log.h>, and
F<tree.h>.

=cut
