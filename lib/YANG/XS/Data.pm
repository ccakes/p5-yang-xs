package YANG::XS::Data;
use strict;
use warnings;

our $VERSION = '0.01';

require YANG::XS;

use Scalar::Util qw(blessed reftype);
use JSON::PP ();

# ---------------- Constructors ----------------

sub _parse {
    my ($class, $ctx, $input, $format, $is_file, %opts) = @_;
    my $pflags = $opts{parse_options}    // 0;
    my $vflags = $opts{validate_options} // 0;
    if (exists $opts{validate} && !$opts{validate}) {
        $pflags |= YANG::XS::LYD_PARSE_ONLY();
    }
    my $data = YANG::XS::Context::_parse_data(
        $ctx, $ctx, $input, $format, $pflags, $vflags, $is_file ? 1 : 0,
    );
    bless $data, $class;
    return $data;
}

sub from_xml       { my ($c,$ctx,$xml, %o) = @_; $c->_parse($ctx,$xml, YANG::XS::LYD_XML(),  0, %o) }
sub from_json      { my ($c,$ctx,$js,  %o) = @_; $c->_parse($ctx,$js,  YANG::XS::LYD_JSON(), 0, %o) }
sub from_xml_file  { my ($c,$ctx,$p,   %o) = @_; $c->_parse($ctx,$p,   YANG::XS::LYD_XML(),  1, %o) }
sub from_json_file { my ($c,$ctx,$p,   %o) = @_; $c->_parse($ctx,$p,   YANG::XS::LYD_JSON(), 1, %o) }

sub from_hashref {
    my ($class, $ctx, $perl, %opts) = @_;
    my $json = _hashref_to_json($perl);
    return $class->from_json($ctx, $json, %opts);
}

# ---------------- Serialisation ----------------

sub _print_opts {
    my (%opts) = @_;
    my $bits = $opts{print_options} // 0;
    $bits |= YANG::XS::LYD_PRINT_SHRINK() if $opts{shrink};
    if (defined $opts{with_defaults}) {
        my %map = (
            explicit    => YANG::XS::LYD_PRINT_WD_EXPLICIT(),
            trim        => YANG::XS::LYD_PRINT_WD_TRIM(),
            all         => YANG::XS::LYD_PRINT_WD_ALL(),
            'all-tagged'  => YANG::XS::LYD_PRINT_WD_ALL_TAG(),
            'impl-tagged' => YANG::XS::LYD_PRINT_WD_IMPL_TAG(),
        );
        my $wd = $map{ $opts{with_defaults} };
        defined $wd or die YANG::XS::Error->new(
            code    => YANG::XS::LY_EINVAL(),
            message => "unknown with_defaults mode '$opts{with_defaults}'",
        );
        $bits |= $wd;
    }
    $bits |= YANG::XS::LYD_PRINT_WITHSIBLINGS();
    # Pretty is the libyang default; shrink is the only knob — nothing to set.
    return $bits;
}

sub to_xml {
    my ($self, %opts) = @_;
    $opts{shrink} = 1 if !$opts{pretty} && !exists $opts{shrink} && !$opts{pretty};
    # Pretty is the default in libyang (no flag); shrink suppresses formatting.
    $opts{shrink} = 1 unless $opts{pretty} || $opts{shrink};
    my $bits = _print_opts(%opts);
    return YANG::XS::Data::_to_string($self, YANG::XS::LYD_XML(), $bits);
}

sub to_json {
    my ($self, %opts) = @_;
    $opts{shrink} = 1 unless $opts{pretty} || $opts{shrink};
    my $bits = _print_opts(%opts);
    return YANG::XS::Data::_to_string($self, YANG::XS::LYD_JSON(), $bits);
}

sub to_xml_file {
    my ($self, $path, %opts) = @_;
    $opts{shrink} = 1 unless $opts{pretty} || $opts{shrink};
    my $bits = _print_opts(%opts);
    YANG::XS::Data::_to_file($self, $path, YANG::XS::LYD_XML(), $bits);
}

sub to_json_file {
    my ($self, $path, %opts) = @_;
    $opts{shrink} = 1 unless $opts{pretty} || $opts{shrink};
    my $bits = _print_opts(%opts);
    YANG::XS::Data::_to_file($self, $path, YANG::XS::LYD_JSON(), $bits);
}

sub to_hashref {
    my ($self) = @_;
    return YANG::XS::Data::_to_hashref($self);
}

# ---------------- Validation ----------------

sub validate {
    my ($self, %opts) = @_;
    my $vflags = $opts{validate_options} // 0;
    YANG::XS::Data::_validate($self, $vflags);
}

sub is_valid {
    my ($self, %opts) = @_;
    my $vflags = $opts{validate_options} // 0;
    return YANG::XS::Data::_is_valid($self, $vflags);
}

# ---------------- Tree walk ----------------

sub children     { YANG::XS::Data::_children($_[0]) }
sub parent       { YANG::XS::Data::_parent($_[0]) }
sub siblings     { YANG::XS::Data::_siblings($_[0]) }
sub next_sibling { YANG::XS::Data::_next_sibling($_[0]) }

sub find_xpath { my ($self,$xp) = @_; YANG::XS::Data::_find_xpath($self, $xp) }
sub find_path  { my ($self,$p)  = @_; YANG::XS::Data::_find_path($self, $p) }

sub schema_node {
    my ($self) = @_;
    return {
        name        => YANG::XS::Data::_schema_name($self),
        module_name => YANG::XS::Data::_schema_module_name($self),
        nodetype    => YANG::XS::Data::_schema_nodetype($self),
    };
}

sub context {
    my ($self) = @_;
    return undef unless ref $self && reftype($self) eq 'HASH';
    return $self->{_ctx};
}

sub set_value {
    my ($self, $value) = @_;
    my $str = _perl_value_to_canonical($value);
    YANG::XS::Data::_set_value($self, $str);
    return $self;
}

sub merge {
    my ($self, $other) = @_;
    YANG::XS::Data::_merge($self, $other);
    return $self;
}

sub diff {
    my ($self, $other) = @_;
    return YANG::XS::Data::_diff($self, $other);
}

sub remove { YANG::XS::Data::_remove($_[0]); return }

# ---------------- Internals ----------------

# Coerce an arbitrary Perl scalar to the canonical YANG string form libyang
# expects when setting a leaf value via lyd_change_term.
sub _perl_value_to_canonical {
    my ($v) = @_;
    return '' unless defined $v;
    if (my $b = blessed $v) {
        return 'true'  if JSON::PP::is_bool($v) && $v;
        return 'false' if JSON::PP::is_bool($v);
        return ''      if $b eq 'YANG::XS::Empty';
        # Math::BigInt / Math::BigFloat stringify to their canonical form.
        return "$v";
    }
    return "$v";
}

# Recursively walk a Perl data structure, replacing YANG::XS::Empty
# singletons with [undef] (RFC 7951 JSON encoding of empty leaves), and
# returning a structure that JSON::PP can encode losslessly.
sub _prep_for_json {
    my ($v) = @_;
    return $v unless defined $v;
    if (my $b = blessed $v) {
        return [undef] if $b eq 'YANG::XS::Empty';
        return $v      if JSON::PP::is_bool($v);
        # RFC 7951 encodes int64/uint64/decimal64 as JSON strings (to avoid
        # precision loss crossing JSON's IEEE-754 boundary). Stringify
        # Math::BigInt / Math::BigFloat so they come out as quoted JSON
        # strings — libyang's JSON parser accepts that form for 64-bit and
        # decimal types.
        return "$v"    if $b->isa('Math::BigInt') || $b->isa('Math::BigFloat');
        return "$v";
    }
    if (ref $v eq 'HASH') {
        return { map { $_ => _prep_for_json($v->{$_}) } keys %$v };
    }
    if (ref $v eq 'ARRAY') {
        return [ map { _prep_for_json($_) } @$v ];
    }
    return $v;
}

sub _hashref_to_json {
    my ($hashref) = @_;
    my $prepared = _prep_for_json($hashref);
    my $json = JSON::PP->new
        ->utf8(0)
        ->canonical(1)
        ->allow_nonref(1);
    return $json->encode($prepared);
}

1;

__END__

=head1 NAME

YANG::XS::Data - parsed or constructed YANG data tree

=head1 SYNOPSIS

    use YANG::XS qw(:all EMPTY);
    use JSON::PP qw(true false);

    # Parse JSON with validation
    my $data = YANG::XS::Data->from_json($ctx, $json,
        parse_options    => LYD_PARSE_STRICT,
        validate_options => LYD_VALIDATE_NO_STATE,
    );

    # Convert to Perl hashref (leaves coerced to idiomatic types)
    my $perl = $data->to_hashref;

    # Convert a Perl hashref directly
    my $d2 = YANG::XS::Data->from_hashref($ctx, {
        'ietf-interfaces:interfaces' => {
            interface => [
                { name => 'lo', type => 'iana-if-type:softwareLoopback', enabled => true },
                { name => 'eth0', type => 'iana-if-type:ethernetCsmacd', enabled => true,
                  'example:link-up' => EMPTY },
            ],
        },
    });

    # Emit XML / JSON
    print $d2->to_xml(pretty => 1);
    print $d2->to_json(pretty => 1);

    # Walk
    for my $c ($data->children) {
        printf "%s (%s)\n", $c->path, $c->schema_node->{name};
    }

    # Diff two trees
    my $diff = $data->diff($d2);

=head1 DESCRIPTION

C<YANG::XS::Data> wraps libyang's
L<C<struct lyd_node>|https://netopeer.liberouter.org/doc/libyang/master/html/structlyd__node.html>.
Every instance is either the root of an owned tree (constructed here, and
freed with C<lyd_free_all> on DESTROY) or a non-owning view onto a node
inside another tree. Non-owning views keep the owning tree alive via
reference counting and are therefore always safe to hold.

All constructors take a L<YANG::XS::Context> as their first argument. Parse
and validate happen in one step by default; pass C<< validate => 0 >> (or
C<LYD_PARSE_ONLY> in C<parse_options>) to skip validation.

All methods documented as "dies on failure" throw L<YANG::XS::Error>.

=head1 CONSTRUCTORS

=head2 from_xml

    my $data = YANG::XS::Data->from_xml($ctx, $xml, %opts);

Parse XML-encoded data. Wraps C<lyd_parse_data> with
L<C<LYD_XML>|https://netopeer.liberouter.org/doc/libyang/master/html/tree__data_8h.html>.

=head2 from_json

    my $data = YANG::XS::Data->from_json($ctx, $json, %opts);

Parse RFC 7951 JSON-encoded data.

=head2 from_xml_file / from_json_file

    my $data = YANG::XS::Data->from_xml_file($ctx, $path, %opts);
    my $data = YANG::XS::Data->from_json_file($ctx, $path, %opts);

Parse from a filesystem path, streamed via C<ly_in_new_filepath>.

=head2 from_hashref

    my $data = YANG::XS::Data->from_hashref($ctx, $perl, %opts);

Build a data tree from the canonical Perl representation (spec §6). This is
implemented as an in-memory JSON round trip: the hashref is encoded as RFC
7951 JSON, then parsed by libyang. Consequences:

=over 4

=item *

Numeric leaf values can be given as Perl numbers I<or> strings — libyang
handles coercion.

=item *

L<JSON::PP/true> and L<JSON::PP/false> become C<true> / C<false>.

=item *

L<Math::BigInt> / L<Math::BigFloat> are stringified; libyang accepts the
resulting canonical digit sequences.

=item *

C<YANG::XS::Empty> instances become C<[null]> — the RFC 7951 encoding for
empty-typed leaves.

=back

=head2 Common options

=over 4

=item parse_options => $bits

Bitmask of C<LYD_PARSE_*> flags. See L<YANG::XS::Constants>.

=item validate_options => $bits

Bitmask of C<LYD_VALIDATE_*> flags.

=item validate => $bool

Shortcut: when false, C<LYD_PARSE_ONLY> is set and no validation is run.
Default is true.

=back

=head1 SERIALISATION

=head2 to_xml

=head2 to_json

    my $xml  = $data->to_xml(%opts);
    my $json = $data->to_json(%opts);

C<%opts>:

=over 4

=item pretty => $bool

=item shrink => $bool

libyang's default output is pretty-printed; C<< shrink => 1 >> maps to
C<LYD_PRINT_SHRINK>. Setting C<< pretty => 1 >> is equivalent to leaving
C<shrink> off.

=item with_defaults => $mode

One of C<'explicit'>, C<'trim'>, C<'all'>, C<'all-tagged'>, C<'impl-tagged'>,
corresponding to the C<LYD_PRINT_WD_*> flags.

=item print_options => $bits

Raw bitmask, OR'd into whatever the convenience flags produce.

=back

=head2 to_xml_file / to_json_file

    $data->to_xml_file($path, %opts);
    $data->to_json_file($path, %opts);

Streams to a file via C<lyd_print_path>.

=head2 to_hashref

    my $perl = $data->to_hashref;

Walks the tree and produces a Perl structure per spec §6. Every leaf is
coerced to its idiomatic Perl type (Perl int, L<Math::BigInt>,
L<Math::BigFloat>, L<JSON::PP/true>, L<YANG::XS::Empty>, etc.).

=head1 VALIDATION

=head2 validate

    $data->validate(validate_options => $bits);

Runs C<lyd_validate_all>. Dies on failure; C<< $data->context->last_errors >>
holds every error from the pass.

=head2 is_valid

    my $ok = $data->is_valid(validate_options => $bits);

Same as C<validate> but returns false on error instead of dying.

=head1 TREE WALK

=head2 children

    my @kids = $data->children;

Returns the immediate children of an inner node (container, list, RPC,
action, notification). Wraps the C<LY_LIST_FOR> of C<lyd_node_inner.child>.

=head2 parent

Returns the parent node or C<undef> when the node is a root.

=head2 siblings

Returns all siblings in document order (including C<$data> itself).

=head2 next_sibling

Returns the next sibling, or C<undef> at end of chain.

When the parent tree was parsed with C<LYD_PARSE_SUBTREE>, calling
C<next_sibling> on the root I<lazily parses> the next sibling subtree from
the same input source, returning a fresh C<YANG::XS::Data> root or
C<undef> when the input is exhausted. The cursor moves with each call —
the previous root keeps its already-parsed tree alive but no longer
extends the iteration. Outside subtree mode, C<next_sibling> simply walks
the in-memory chain.

=head2 find_path

    my $node = $data->find_path('/ietf-interfaces:interfaces/interface[name="eth0"]');

Wraps C<lyd_find_path>. Returns a L<YANG::XS::Data> view or C<undef>.

=head2 find_xpath

    my @nodes = $data->find_xpath('/ietf-interfaces:interfaces/interface');

Wraps C<lyd_find_xpath>.

=head1 LEAF VALUE ACCESS

=head2 value

    my $v = $leaf->value;

Returns the idiomatic Perl form per spec §6.2. See L<YANG::XS> for the type
mapping table.

=head2 raw_value

    my $s = $leaf->raw_value;

The canonical YANG string form (the C<lyd_get_value> return value) — useful
for logging or round-tripping to systems that expect the wire form
verbatim.

=head2 set_value

    $leaf->set_value($new);

Accepts either a Perl scalar or one of the coerced types (L<JSON::PP/true>,
L<YANG::XS::Empty>, etc.); the value is stringified to canonical form and
passed to C<lyd_change_term>. Dies on type-validation failure.

=head1 MERGE, DIFF

=head2 merge

    $data->merge($other);

Wraps C<lyd_merge_siblings>. Merges a duplicate of C<$other> into C<$data>.
Returns C<$data> for chaining.

=head2 diff

    my $diff = $data->diff($other);

Wraps C<lyd_diff_siblings>. Returns a new L<YANG::XS::Data> whose nodes
carry C<yang:operation> metadata describing the changes (create, delete,
replace). Returns C<undef> if the trees are identical.

=head2 remove

    $node->remove;

Detaches C<$node> from its parent chain and frees the subtree (wraps
C<lyd_free_tree>). Every other live wrapper that pointed into the freed
subtree is invalidated — calling any read/write method on those handles
afterwards throws C<"node has been removed">. Sibling and parent handles
that point I<outside> the removed subtree continue to work.

Calling C<remove> on a root wrapper that has top-level siblings throws,
since freeing just the head would leave the surviving siblings unowned.
To free a whole tree, drop the root wrapper.

=head1 MISCELLANEOUS

=head2 path

    my $p = $node->path;

XPath-style data path via C<lyd_path(node, LYD_PATH_STD, ...)>.

=head2 schema_node

    my $info = $node->schema_node;
    # { name => ..., module_name => ..., nodetype => <LYS_* bitmask> }

Lightweight hashref. Full schema-node wrapping is not yet provided.

=head2 context

Returns the L<YANG::XS::Context> the tree was parsed against.

=head1 MEMORY

Root nodes constructed here own their libyang memory and call
C<lyd_free_all> in DESTROY. Views onto child nodes share ownership and hold
a strong reference to the owning wrapper, so a child can outlive its
immediate caller without danger. The context is also kept alive by every
owned data wrapper.

=head1 SEE ALSO

L<YANG::XS>, L<YANG::XS::Context>, L<YANG::XS::Data::RPC>.

=cut
