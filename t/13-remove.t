use strict;
use warnings;
use Test2::V0;
use FindBin qw($Bin);
use YANG::XS qw(:all);

my $ctx = YANG::XS::Context->new(
    search_paths => ["$Bin/yang"],
    options      => LY_CTX_NO_YANGLIBRARY,
);
$ctx->load_module('example');

my $XML = <<'EOF';
<top xmlns="urn:example:yang-xs-test">
  <name>hello</name>
  <count>1</count>
  <item><id>1</id><note>one</note></item>
  <item><id>2</id><note>two</note></item>
  <item><id>3</id><note>three</note></item>
</top>
EOF

# ---- removing a leaf removes it from the tree's hashref view ----
{
    my $d = YANG::XS::Data->from_xml($ctx, $XML);
    my $count = $d->find_path('/example:top/count');
    isa_ok $count, ['YANG::XS::Data'], "located the count leaf";
    is $count->value, 1, "leaf has value 1";

    $count->remove;

    my $h = $d->to_hashref;
    ok !exists $h->{'example:top'}{count},
        "count is gone from the rebuilt hashref";
    ok exists $h->{'example:top'}{name},
        "siblings of removed leaf survive";
}

# ---- the removed wrapper itself throws on subsequent access ----
{
    my $d = YANG::XS::Data->from_xml($ctx, $XML);
    my $count = $d->find_path('/example:top/count');
    $count->remove;

    my $err;
    eval { $count->value; 1 } or $err = $@;
    like "$err", qr/node has been removed/i,
        "value() on removed wrapper throws";

    eval { $count->raw_value; 1 } or $err = $@;
    like "$err", qr/node has been removed/i,
        "raw_value() on removed wrapper throws";

    eval { $count->path; 1 } or $err = $@;
    like "$err", qr/node has been removed/i,
        "path() on removed wrapper throws";

    eval { $count->remove; 1 } or $err = $@;
    like "$err", qr/node has been removed/i,
        "remove() on already-removed wrapper throws";
}

# ---- removing an interior subtree invalidates aliases inside it ----
{
    my $d = YANG::XS::Data->from_xml($ctx, $XML);
    my $item2     = $d->find_path('/example:top/item[id="2"]');
    my $item2note = $d->find_path('/example:top/item[id="2"]/note');
    my $item1note = $d->find_path('/example:top/item[id="1"]/note');

    is $item2note->value, 'two', "alias inside item 2 starts valid";
    is $item1note->value, 'one', "alias inside item 1 starts valid";

    $item2->remove;

    my $err;
    eval { $item2note->value; 1 } or $err = $@;
    like "$err", qr/node has been removed/i,
        "descendant alias inside removed subtree is invalidated";

    # Sibling alias outside the removed subtree must still work.
    is $item1note->value, 'one',
        "sibling subtree's aliases are unaffected by remove";

    # to_hashref reflects the removal.
    my $items = $d->to_hashref->{'example:top'}{item};
    my %ids = map { $_->{id} => 1 } @$items;
    ok !exists $ids{2},  "item id=2 is gone";
    ok  exists $ids{1},  "item id=1 remains";
    ok  exists $ids{3},  "item id=3 remains";
}

# ---- removing a leaf inside a list entry doesn't invalidate the entry ----
{
    my $d = YANG::XS::Data->from_xml($ctx, $XML);
    my $item3     = $d->find_path('/example:top/item[id="3"]');
    my $item3note = $d->find_path('/example:top/item[id="3"]/note');

    $item3note->remove;

    my $err;
    eval { $item3note->value; 1 } or $err = $@;
    like "$err", qr/node has been removed/i,
        "removed leaf wrapper throws";

    # The list entry still exists; it just has no note any more.
    my $h = $d->to_hashref->{'example:top'}{item};
    my ($entry3) = grep { $_->{id} == 3 } @$h;
    ok defined $entry3,
        "list entry survives leaf removal";
    ok !exists $entry3->{note},
        "removed leaf is gone from the rebuilt entry";

    # The entry wrapper itself is still usable.
    is $item3->find_path('/example:top/item[id="3"]/id')->value, 3,
        "list entry wrapper still works after one of its children is gone";
}

# ---- removing the only top-level subtree of a tree is allowed ----
{
    # When the wrapper is the root AND has no top-level siblings,
    # remove() frees the whole tree and DESTROY becomes a no-op (no
    # double-free).
    my $d = YANG::XS::Data->from_xml($ctx,
        '<top xmlns="urn:example:yang-xs-test"><name>only</name></top>',
        # Skip validation so libyang doesn't try to add defaults that
        # would change sibling-count behavior.
        validate => 0,
    );
    # Find the user's top container; the root may be schema-mounts
    # depending on libyang's auto-injection.
    my $top = $d->find_path('/example:top');
    isa_ok $top, ['YANG::XS::Data'], "found example:top";

    # If $top has no siblings (single-rooted user data), remove is OK.
    # Otherwise we can't predict the libyang context state — skip the
    # destructive subtest.
    SKIP: {
        skip "top has top-level siblings on this libyang build", 1
            if $top->{_root}
            && do {
                my $node = $top;
                # We're a view; just check via parent — top of user data
                # has no parent.
                defined $top->parent;
            };

        # Removing $top frees the user data; the schema-mounts sibling
        # (if any) is owned by the root wrapper which still does
        # lyd_free_all on DESTROY. Just confirm no crash and no
        # exception.
        ok lives { $top->remove },
            "remove on a top user container survives without crash";
    }
}

# ---- remove on a root with siblings is rejected ----
{
    # Construct a forest by parsing two top-level user subtrees in
    # subtree mode and forcing them to coexist via merge. Easier route:
    # use the multi-rooted subtree-iter module and parse without
    # subtree mode, which yields a root whose chain has both
    # schema-mounts and user entries.
    $ctx->load_module('subtree-iter');
    my $forest = YANG::XS::Data->from_xml($ctx, <<'XML');
<entry xmlns="urn:example:yang-xs-subtree-iter"><id>10</id><label>a</label></entry>
<entry xmlns="urn:example:yang-xs-subtree-iter"><id>11</id><label>b</label></entry>
XML

    # The root wrapper points at the head of the chain. If it has
    # siblings (which it will for a multi-entry parse), remove must
    # croak.
    SKIP: {
        skip "this libyang build collapses parsed siblings", 1
            unless $forest->{_owned} && do {
                # Use siblings count > 1 as the test for forest mode.
                my @s = $forest->siblings;
                scalar(@s) > 1;
            };

        my $err;
        eval { $forest->remove; 1 } or $err = $@;
        like "$err",
             qr/cannot remove a root wrapper that has top-level siblings/,
             "remove on a root with siblings croaks with helpful message";

        # The wrapper must still be intact (remove was rejected before
        # any state change).
        ok defined $forest->{_ptr}, "_ptr unchanged after rejected remove";
        ok $forest->{_owned},        "_owned unchanged after rejected remove";
    }
}

# ---- registry compaction: dropped views don't accumulate problems ----
{
    my $d = YANG::XS::Data->from_xml($ctx, $XML);
    # Spawn many views and let them drop.
    for (1 .. 50) {
        my $tmp = $d->find_path('/example:top/name');
        $tmp->value;  # use it
    }
    # The internal _views array now has many stale weak slots. A
    # subsequent remove must walk it without choking.
    my $name = $d->find_path('/example:top/name');
    ok lives { $name->remove },
        "remove tolerates a registry full of stale weak refs";
    my $h = $d->to_hashref;
    ok !exists $h->{'example:top'}{name},
        "name is removed";
}

done_testing;
