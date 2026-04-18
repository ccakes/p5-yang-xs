package YANG::XS::Context;
use strict;
use warnings;

our $VERSION = '0.01';

require YANG::XS;   # XS symbols

sub new {
    my ($class, %args) = @_;

    my $first_dir;
    my @paths = @{ $args{search_paths} // [] };
    $first_dir = shift @paths if @paths;

    my $options = $args{options} // 0;

    my $self = YANG::XS::Context::_new($class, $first_dir, $options);

    $self->add_search_path($_) for @paths;

    return $self;
}

sub load_module {
    my ($self, $name, $revision, $features) = @_;
    return YANG::XS::Context::_load_module($self, $name, $revision, $features);
}

sub parse_module_string {
    my ($self, $source, %opts) = @_;
    my $format = $opts{format} // 'yang';
    return YANG::XS::Context::_parse_module_string($self, $source, $format);
}

sub parse_module_file {
    my ($self, $path, %opts) = @_;
    my $format = $opts{format} // ($path =~ /\.yin$/i ? 'yin' : 'yang');
    return YANG::XS::Context::_parse_module_file($self, $path, $format);
}

sub get_module {
    my ($self, $name, $revision) = @_;
    return YANG::XS::Context::_get_module($self, $name, $revision);
}

sub modules      { YANG::XS::Context::_modules($_[0]) }
sub last_errors  { YANG::XS::Context::_last_errors($_[0]) }

sub search_paths     { YANG::XS::Context::_search_paths($_[0]) }
sub add_search_path  { YANG::XS::Context::_add_search_path($_[0], $_[1]) }
sub clear_search_paths { YANG::XS::Context::_clear_search_paths($_[0]) }

sub set_search_paths {
    my ($self, $paths) = @_;
    $self->clear_search_paths;
    $self->add_search_path($_) for @$paths;
    return;
}

# ---------------- check_* convenience methods ----------------

sub _format_bool {
    my ($self, $format, $input, %opts) = @_;
    my $pflags = $opts{parse_options}    // 0;
    my $vflags = $opts{validate_options} // 0;
    my $is_file = $opts{_is_file} ? 1 : 0;
    return YANG::XS::Context::_check_data(
        $self, $self, $input, $format, $pflags, $vflags, $is_file,
    );
}

sub check_xml {
    my ($self, $xml, %opts) = @_;
    return $self->_format_bool(YANG::XS::LYD_XML(),  $xml, %opts);
}

sub check_json {
    my ($self, $json, %opts) = @_;
    return $self->_format_bool(YANG::XS::LYD_JSON(), $json, %opts);
}

sub check_xml_file {
    my ($self, $path, %opts) = @_;
    return $self->_format_bool(YANG::XS::LYD_XML(),  $path, %opts, _is_file => 1);
}

sub check_json_file {
    my ($self, $path, %opts) = @_;
    return $self->_format_bool(YANG::XS::LYD_JSON(), $path, %opts, _is_file => 1);
}

sub check_hashref {
    my ($self, $hashref, %opts) = @_;
    require YANG::XS::Data;
    my $json = YANG::XS::Data::_hashref_to_json($hashref);
    return $self->check_json($json, %opts);
}

1;

__END__

=head1 NAME

YANG::XS::Context - libyang schema context

=head1 SYNOPSIS

    use YANG::XS qw(:ctx);

    my $ctx = YANG::XS::Context->new(
        search_paths => ['./yang', '/usr/share/yang/modules'],
        options      => LY_CTX_ALL_IMPLEMENTED | LY_CTX_NO_YANGLIBRARY,
    );

    $ctx->load_module('ietf-interfaces');
    $ctx->load_module('ietf-interfaces', '2018-02-20');
    $ctx->load_module('ietf-interfaces', undef, ['if-mib']);

    $ctx->add_search_path('/extra/yang');

    for my $m ($ctx->modules) {
        printf "%s (%s) @ %s\n", $m->name, $m->revision // '-', $m->namespace;
    }

=head1 DESCRIPTION

A C<YANG::XS::Context> wraps libyang's
L<C<struct ly_ctx>|https://netopeer.liberouter.org/doc/libyang/master/html/structly__ctx.html>.
A context holds loaded YANG modules, the searchdir list, and the error chain
for operations performed against it. Data is always parsed and validated
against a specific context; several independent contexts can coexist in one
process.

Each YANG::XS::Context created here calls C<ly_log_options(LY_LOLOG |
LY_LOSTORE)> once at context creation so that the error chain retains
B<every> message for an operation, not just the last one. See
L<YANG::XS/"Error handling">.

=head1 CONSTRUCTOR

=head2 new

    my $ctx = YANG::XS::Context->new(
        search_paths => [ ... ],    # optional arrayref
        options      => $bitmask,   # optional, default 0
    );

Returns a fresh, empty context. The C<options> bitmask is OR'd from
C<LY_CTX_*> constants (see L<YANG::XS::Constants>) and is passed straight to
L<C<ly_ctx_new>|https://netopeer.liberouter.org/doc/libyang/master/html/context_8h.html>.
The first search path (if any) is passed as libyang's initial C<search_dir>;
any remaining paths are added via C<< $ctx->add_search_path >>.

Dies with a L<YANG::XS::Error> on allocation or option-validation failure.

=head1 LOADING MODULES

=head2 load_module

    my $mod = $ctx->load_module($name);
    my $mod = $ctx->load_module($name, $revision);
    my $mod = $ctx->load_module($name, $revision, \@features);

Loads a YANG module by name from any configured searchdir. C<$revision> is
optional (pass C<undef> or omit to accept the latest available revision).
C<\@features> is an arrayref of feature names to enable for this module.

Thin wrapper over libyang's C<ly_ctx_load_module>. Imports and includes are
resolved automatically. Dies with L<YANG::XS::Error> if the module cannot be
found or parsed.

=head2 parse_module_file

    my $mod = $ctx->parse_module_file($path);
    my $mod = $ctx->parse_module_file($path, format => 'yang');

Parses a YANG module from an explicit filesystem path. C<format> defaults to
C<'yang'> (or C<'yin'> when the file extension ends in F<.yin>).

=head2 parse_module_string

    my $mod = $ctx->parse_module_string($source, format => 'yang');

Parses a YANG module held in a string.

=head1 INTROSPECTION

=head2 get_module

    my $mod = $ctx->get_module($name);
    my $mod = $ctx->get_module($name, $revision);

Returns a previously-loaded L<YANG::XS::Module> or C<undef>. Wraps
C<ly_ctx_get_module> / C<ly_ctx_get_module_latest>.

=head2 modules

    my @modules = $ctx->modules;

Returns every module currently in the context, including the ones libyang
auto-loaded (C<ietf-yang-library>, C<ietf-yang-types>, etc.) unless those
were disabled at construction via C<LY_CTX_NO_YANGLIBRARY>. Iterates via
C<ly_ctx_get_module_iter>.

=head1 SEARCH PATHS

=head2 search_paths

    my @paths = $ctx->search_paths;

=head2 add_search_path

    $ctx->add_search_path('/extra/yang');

=head2 set_search_paths

    $ctx->set_search_paths([ '/a', '/b' ]);

Replaces the current searchdir list.

=head2 clear_search_paths

    $ctx->clear_search_paths;

Wraps C<ly_ctx_unset_searchdir(ctx, NULL)>.

=head1 CHECKING DATA WITHOUT CONSTRUCTING

    $ctx->check_xml($xml, %opts);
    $ctx->check_json($json, %opts);
    $ctx->check_xml_file($path, %opts);
    $ctx->check_json_file($path, %opts);
    $ctx->check_hashref($perl, %opts);

Each parses the input against the loaded schemas and returns true on
success, false on any parse or validation error. C<%opts> accepts the same
C<parse_options> and C<validate_options> bitmasks as the L<YANG::XS::Data>
constructors.

After a false return, C<< $ctx->last_errors >> holds the full list of
errors from the call.

=head1 ERROR CHAIN

=head2 last_errors

    my @errors = $ctx->last_errors;

Returns a list of L<YANG::XS::Error> objects representing every error
libyang stored during the last parse, validate, or C<check_*> operation.
Empty after a successful operation.

Wraps C<ly_err_first()> traversal. YANG::XS is responsible for clearing
this chain at the start of each operation so you never see stale errors.

=head2 clear_errors

    $ctx->clear_errors;

Explicitly empty the error chain. Rarely needed — YANG::XS resets it before
every operation anyway. Wraps C<ly_err_clean(ctx, NULL)>.

=head1 OPTIONS

=head2 get_options

    my $bits = $ctx->get_options;

Returns the current C<LY_CTX_*> bitmask. Wraps C<ly_ctx_get_options>.

=head2 set_options

=head2 unset_options

    $ctx->set_options(LY_CTX_LEAFREF_LINKING);
    $ctx->unset_options(LY_CTX_LEAFREF_LINKING);

Wraps C<ly_ctx_set_options> / C<ly_ctx_unset_options>. Changing some options
(for example, the searchdir-related bits) has immediate effect; others
(compilation-affecting bits) require re-compilation.

=head1 MEMORY

C<DESTROY> calls C<ly_ctx_destroy>. Any L<YANG::XS::Data> objects parsed
against this context hold a strong reference to it, so the context cannot
be freed while live data refers to it. There is no need to destroy data
trees before the context in user code.

=head1 SEE ALSO

L<YANG::XS>, L<YANG::XS::Data>, L<YANG::XS::Module>.

=cut
