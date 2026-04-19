use strict;
use warnings;
use Test2::V0;
use FindBin qw($Bin);
use YANG::XS qw(:all EMPTY);
use JSON::PP ();
use Math::BigInt;

sub _true  () { JSON::PP::true()  }
sub _false () { JSON::PP::false() }

my $ctx = YANG::XS::Context->new(
    search_paths => ["$Bin/yang"],
    options      => LY_CTX_NO_YANGLIBRARY,
);
$ctx->load_module('example');

# ---- context() round-trip ----
{
    my $d = YANG::XS::Data->from_xml($ctx,
        '<top xmlns="urn:example:yang-xs-test"><name>x</name></top>');
    my $got = $d->context;
    isa_ok $got, ['YANG::XS::Context'], "context() returns a Context";
    is $$got, $$ctx, "context() is the same underlying pointer";
}

# ---- parent / siblings / next_sibling ----
{
    my $d = YANG::XS::Data->from_xml($ctx, <<'EOF');
<top xmlns="urn:example:yang-xs-test">
  <name>hello</name>
  <count>1</count>
  <item><id>1</id><note>one</note></item>
  <item><id>2</id><note>two</note></item>
</top>
EOF

    # Root has no parent
    is $d->parent, undef, "root has no parent";

    # Child leaf's parent is the top container
    my $name = $d->find_path('/example:top/name');
    my $p    = $name->parent;
    isa_ok $p, ['YANG::XS::Data'], "leaf has a parent";
    is $p->schema_node->{name}, 'top', "parent is 'top'";

    # siblings(): includes self, walks the child chain of the parent
    my @sibs = $name->siblings;
    ok scalar(@sibs) >= 2, "siblings returns more than just self";
    my %by_name = map { $_->schema_node->{name} => 1 } @sibs;
    ok $by_name{name},  "siblings include self (name)";
    ok $by_name{count}, "siblings include count";
    ok $by_name{item},  "siblings include item";

    # next_sibling: walks the in-memory chain
    my $ns = $name->next_sibling;
    isa_ok $ns, ['YANG::XS::Data'], "next_sibling returns a wrapper";
    is $ns->schema_node->{name}, 'count', "next_sibling of name is count";

    # Walking to the end returns undef eventually
    my $tail = $name;
    my $hops = 0;
    while (my $n = $tail->next_sibling) {
        $tail = $n;
        last if ++$hops > 20;  # guard
    }
    is $tail->next_sibling, undef, "tail sibling's next_sibling is undef";
}

# ---- set_value with coerced Perl inputs ----
{
    $ctx->load_module('types');
    my $d = YANG::XS::Data->from_json($ctx, <<'EOF');
{
  "types:c": {
    "b":  true,
    "i32": 1,
    "i64": "1",
    "e":   [null],
    "s":   "start"
  }
}
EOF

    my $b = $d->find_path('/types:c/b');
    $b->set_value(_false());
    is $b->raw_value, 'false', "set_value(JSON::PP::false) => 'false'";
    $b->set_value(_true());
    is $b->raw_value, 'true',  "set_value(JSON::PP::true) => 'true'";

    my $i = $d->find_path('/types:c/i64');
    $i->set_value(Math::BigInt->new('9223372036854775001'));
    is $i->raw_value, '9223372036854775001',
        "set_value(Math::BigInt) stringifies to canonical form";

    my $e = $d->find_path('/types:c/e');
    $e->set_value(EMPTY);
    is $e->raw_value, '', "set_value(EMPTY) => ''";

    my $s = $d->find_path('/types:c/s');
    $s->set_value("changed");
    is $s->raw_value, 'changed', "set_value(string) works";

    # undef coerces to empty string
    my $s2 = $d->find_path('/types:c/s');
    $s2->set_value(undef);
    is $s2->raw_value, '', "set_value(undef) => ''";
}

# ---- merge ----
{
    my $a = YANG::XS::Data->from_xml($ctx, <<'EOF');
<top xmlns="urn:example:yang-xs-test">
  <name>a</name>
  <item><id>1</id><note>from-a</note></item>
</top>
EOF

    my $b = YANG::XS::Data->from_xml($ctx, <<'EOF');
<top xmlns="urn:example:yang-xs-test">
  <name>a</name>
  <item><id>2</id><note>from-b</note></item>
</top>
EOF

    my $ret = $a->merge($b);
    ref_is $ret, $a, "merge returns self for chaining";

    my $items = $a->to_hashref->{'example:top'}{item};
    is scalar(@$items), 2, "merged tree has both list entries";
    my %notes = map { $_->{id} => $_->{note} } @$items;
    is $notes{1}, 'from-a', "original entry retained";
    is $notes{2}, 'from-b', "merged entry present";
}

# ---- remove() throws (declared but not implemented) ----
{
    my $d = YANG::XS::Data->from_xml($ctx,
        '<top xmlns="urn:example:yang-xs-test"><name>x</name></top>');
    my $err;
    eval { $d->remove } or $err = $@;
    isa_ok $err, ['YANG::XS::Error'], "remove() throws YANG::XS::Error";
    like $err->message, qr/not yet implemented/, "message says unimplemented";
}

done_testing;
