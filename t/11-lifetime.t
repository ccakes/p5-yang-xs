use strict;
use warnings;
use Test2::V0;
use FindBin qw($Bin);
use Scalar::Util qw(weaken isweak);
use YANG::XS qw(:all EMPTY);

# Helper: build a fresh context + loaded 'example' module.
sub make_ctx {
    my $c = YANG::XS::Context->new(
        search_paths => ["$Bin/yang"],
        options      => LY_CTX_NO_YANGLIBRARY,
    );
    $c->load_module('example');
    return $c;
}

my $SAMPLE_XML = <<'EOF';
<top xmlns="urn:example:yang-xs-test">
  <name>hi</name>
  <count>3</count>
  <item><id>1</id><note>one</note></item>
  <item><id>2</id><note>two</note></item>
  <item><id>3</id><note>three</note></item>
</top>
EOF

# ==================================================================== #
# 1. Context keepalive                                                  #
# ==================================================================== #

# Data tree keeps its context alive after the user drops $ctx.
{
    my $data;
    {
        my $ctx = make_ctx();
        $data = YANG::XS::Data->from_xml($ctx,
            '<top xmlns="urn:example:yang-xs-test"><name>keep-alive</name></top>');
    }
    like $data->to_xml(pretty => 1), qr{<name>keep-alive</name>},
        "Data tree usable after owning \$ctx var drops";
    isa_ok $data->context, ['YANG::XS::Context'], "context() still a Context";
}

# A view-only handle also keeps the context alive. After dropping both
# the user's $ctx and the root variable, a lingering view must be able
# to call through to the context (e.g. for to_xml / print) without UAF.
{
    my ($view, $weak_ctx);
    {
        my $ctx = make_ctx();
        $weak_ctx = $ctx;
        weaken $weak_ctx;
        my $root = YANG::XS::Data->from_xml($ctx, $SAMPLE_XML);
        $view = $root->find_path('/example:top/name');
    }
    ok defined $weak_ctx, "view alone keeps ctx alive after root+\$ctx drop";
    is $view->value, 'hi', "view readable after root+\$ctx drop";
    undef $view;
    is $weak_ctx, undef, "ctx released once the last view also drops";
}

# Independent contexts don't share state.
{
    my $a = make_ctx();
    my $b = YANG::XS::Context->new(
        search_paths => ["$Bin/yang"],
        options      => LY_CTX_NO_YANGLIBRARY,
    );
    ok  $a->get_module('example'),  "context a knows example";
    ok !$b->get_module('example'),  "context b is independent";
}

# ==================================================================== #
# 2. Root-view keepalive (the main Option A guarantee)                  #
# ==================================================================== #

# Single view keeps root alive, last view drop releases the root.
{
    my ($view, $weak_root);
    {
        my $ctx = make_ctx();
        my $root = YANG::XS::Data->from_xml($ctx, $SAMPLE_XML);
        $weak_root = $root;
        weaken $weak_root;
        $view = $root->find_path('/example:top/name');
    }
    ok defined $weak_root, "root kept alive by a live view";
    is $view->value, 'hi', "view still readable";
    undef $view;
    is $weak_root, undef, "root freed once last view drops";
}

# Many views of the same root: root must stay alive until the *last*
# one drops, and must be released exactly then (not sooner, not later).
{
    my $ctx = make_ctx();
    my $weak_root;
    my @views;
    {
        my $root = YANG::XS::Data->from_xml($ctx, $SAMPLE_XML);
        $weak_root = $root;
        weaken $weak_root;
        push @views,
            $root->find_path('/example:top/name'),
            $root->find_path('/example:top/count'),
            $root->find_path('/example:top/item[id="1"]'),
            $root->find_path('/example:top/item[id="2"]'),
            $root->find_path('/example:top/item[id="3"]');
    }
    ok defined $weak_root, "5 views hold the root alive";

    # Drop views one by one; root must stay alive while any view remains.
    for my $i (1 .. 4) {
        shift @views;
        ok defined $weak_root, "root still alive with " . scalar(@views) . " views remaining";
    }

    # Last view
    @views = ();
    is $weak_root, undef, "root released exactly when the final view drops";
}

# Views chained through views (data_root_sv must collapse to the real
# root so the chain doesn't pile up nested _root refs).
{
    my ($leaf_view, $weak_root);
    {
        my $ctx = make_ctx();
        my $root  = YANG::XS::Data->from_xml($ctx, $SAMPLE_XML);
        $weak_root = $root;
        weaken $weak_root;

        my $top  = $root->find_path('/example:top');
        my $item = $top->find_path('item[id="2"]');
        my $note = $item->find_path('note');
        my @kids = $note->siblings;           # siblings of 'note' = id + note
        $leaf_view = $kids[0];                # first sibling (id or note)
    }
    ok defined $weak_root, "4-deep view chain keeps root alive";
    ok defined $leaf_view->value,       "chained view still readable";
    ok defined $leaf_view->schema_node, "chained view has schema info";
}

# ==================================================================== #
# 3. Every view-producing method keeps the root alive                   #
# ==================================================================== #

for my $case (
    [ find_path    => sub { $_[0]->find_path('/example:top/name') } ],
    [ find_xpath   => sub { ($_[0]->find_xpath('/example:top/item'))[0] } ],
    [ children     => sub { ($_[0]->children)[0] } ],
    [ parent       => sub {
        my $leaf = $_[0]->find_path('/example:top/name');
        $leaf->parent;
    } ],
    [ next_sibling => sub {
        my $leaf = $_[0]->find_path('/example:top/name');
        $leaf->next_sibling;
    } ],
    [ siblings     => sub {
        my $leaf = $_[0]->find_path('/example:top/name');
        ($leaf->siblings)[1];
    } ],
) {
    my ($name, $maker) = @$case;
    my ($view, $weak_root);
    {
        my $ctx = make_ctx();
        my $root = YANG::XS::Data->from_xml($ctx, $SAMPLE_XML);
        $weak_root = $root;
        weaken $weak_root;
        $view = $maker->($root);
    }
    ok defined $weak_root, "view from $name keeps root alive";
    ok defined $view->schema_node, "view from $name is usable after root drop";
    undef $view;
    is $weak_root, undef, "view from $name releases root on its drop";
}

# ==================================================================== #
# 4. Views stored in closures and collections                           #
# ==================================================================== #

# View captured in a closure keeps root alive as long as the closure lives.
{
    my ($cb, $weak_root);
    {
        my $ctx  = make_ctx();
        my $root = YANG::XS::Data->from_xml($ctx, $SAMPLE_XML);
        $weak_root = $root;
        weaken $weak_root;
        my $view = $root->find_path('/example:top/name');
        $cb = sub { $view->value };
    }
    ok defined $weak_root, "closure capturing a view keeps root alive";
    is $cb->(), 'hi', "closure still calls into the tree";
    undef $cb;
    is $weak_root, undef, "root released when closure drops";
}

# Views stashed in an arrayref and a hashref.
{
    my ($weak_root, $stash);
    {
        my $ctx  = make_ctx();
        my $root = YANG::XS::Data->from_xml($ctx, $SAMPLE_XML);
        $weak_root = $root;
        weaken $weak_root;
        $stash = {
            leaves => [
                $root->find_path('/example:top/name'),
                $root->find_path('/example:top/count'),
            ],
            by_id => {
                map { $_->find_path('id')->value => $_ } $root->find_xpath('/example:top/item'),
            },
        };
    }
    ok defined $weak_root, "views inside nested structures keep root alive";
    is $stash->{leaves}[0]->value, 'hi', "array-stashed view usable";
    is $stash->{by_id}{2}->find_path('note')->value, 'two',
        "hash-stashed view usable, views-of-views work too";
    undef $stash;
    is $weak_root, undef, "releasing the collection releases the root";
}

# ==================================================================== #
# 5. Every Data method works on a view after root-var drop              #
# ==================================================================== #

{
    my ($view, $weak_root);
    {
        my $ctx  = make_ctx();
        my $root = YANG::XS::Data->from_xml($ctx, $SAMPLE_XML);
        $weak_root = $root;
        weaken $weak_root;
        $view = $root->find_path('/example:top');
    }
    ok defined $weak_root, "setup: view holds root";

    like $view->to_xml,     qr{<name>hi</name>},  "to_xml on view";
    like $view->to_json,    qr{"name":"hi"},      "to_json on view";
    is   $view->to_hashref->{'example:top'}{name}, 'hi', "to_hashref on view";
    ok   defined $view->path,                     "path on view";
    is   $view->schema_node->{name}, 'top',       "schema_node on view";
    ok   defined $view->context,                  "context on view";
    ok   $view->is_valid,                         "is_valid on view";

    my $leaf = $view->find_path('name');
    isa_ok $leaf, ['YANG::XS::Data'], "find_path from view";
    is $leaf->value,     'hi',  "value on found leaf";
    is $leaf->raw_value, 'hi',  "raw_value on found leaf";
    $leaf->set_value('changed');
    is $leaf->value, 'changed', "set_value on view after root drop";

    my @kids = $view->children;
    ok scalar(@kids) > 0, "children on view";
    isa_ok $_, ['YANG::XS::Data'] for @kids;
}

# ==================================================================== #
# 6. Multiple trees share a context correctly                           #
# ==================================================================== #

{
    my ($a, $b, $weak_ctx);
    {
        my $ctx = make_ctx();
        $weak_ctx = $ctx;
        weaken $weak_ctx;
        $a = YANG::XS::Data->from_xml($ctx,
            '<top xmlns="urn:example:yang-xs-test"><name>a</name></top>');
        $b = YANG::XS::Data->from_xml($ctx,
            '<top xmlns="urn:example:yang-xs-test"><name>b</name></top>');
    }
    ok defined $weak_ctx, "ctx alive through two trees";
    undef $a;
    ok defined $weak_ctx, "ctx alive through remaining tree";
    like $b->to_xml, qr{<name>b</name>}, "surviving tree unaffected";
    undef $b;
    is $weak_ctx, undef, "ctx released once both trees gone";
}

# ==================================================================== #
# 7. diff() result is an independent owned tree                         #
# ==================================================================== #

{
    my ($diff, $weak_x, $weak_y);
    {
        my $ctx = make_ctx();
        my $x = YANG::XS::Data->from_xml($ctx,
            '<top xmlns="urn:example:yang-xs-test"><name>one</name></top>');
        my $y = YANG::XS::Data->from_xml($ctx,
            '<top xmlns="urn:example:yang-xs-test"><name>two</name></top>');
        $weak_x = $x; weaken $weak_x;
        $weak_y = $y; weaken $weak_y;
        $diff = $x->diff($y);
    }
    is $weak_x, undef, "diff doesn't artificially keep input x alive";
    is $weak_y, undef, "diff doesn't artificially keep input y alive";
    isa_ok $diff, ['YANG::XS::Data'], "diff is still valid";
    ok length($diff->to_xml), "diff serialises after inputs dropped";
}

# ==================================================================== #
# 8. merge() doesn't invalidate existing views of unaffected subtrees   #
# ==================================================================== #

{
    my $ctx = make_ctx();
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

    my $item1_note = $a->find_path('/example:top/item[id="1"]/note');
    is $item1_note->value, 'from-a', "pre-merge: note readable";

    $a->merge($b);

    # The note we held onto belongs to a subtree that merge doesn't
    # touch, so the view should still be valid.
    is $item1_note->value, 'from-a', "view of unaffected node still valid after merge";

    my $items = $a->to_hashref->{'example:top'}{item};
    is scalar(@$items), 2, "merge added b's item";
}

# ==================================================================== #
# 9. No-leak proofs (weak-ref sweeps)                                   #
# ==================================================================== #

# 100 independent roots: all released when we drop our refs.
#
# Note: push-ing a weak ref into an array copies it into a *strong*
# slot (weakness is a property of the slot, not the referent), so we
# have to weaken the array slot in place after pushing.
{
    my @weaks;
    {
        my $ctx = make_ctx();
        my @roots;
        for (1 .. 100) {
            my $r = YANG::XS::Data->from_xml($ctx,
                '<top xmlns="urn:example:yang-xs-test"><name>n</name></top>');
            push @roots, $r;
            push @weaks, $r;
            weaken $weaks[-1];
        }
        # drop @roots and $ctx at end of block
    }
    my $live = grep { defined } @weaks;
    is $live, 0, "all 100 roots released (no leaks)";
}

# Ctx + roots + views: weak-ref everything, drop all strong refs, assert
# the entire graph collapses to nothing.
{
    my ($weak_ctx, @weak_roots, @weak_views);
    {
        my $ctx = make_ctx();
        $weak_ctx = $ctx;
        weaken $weak_ctx;

        my @roots;
        my @views;
        for (1 .. 10) {
            my $r = YANG::XS::Data->from_xml($ctx, $SAMPLE_XML);
            push @roots, $r;
            push @weak_roots, $r;
            weaken $weak_roots[-1];

            for my $p ('/example:top/name', '/example:top/count',
                       '/example:top/item[id="1"]') {
                my $v = $r->find_path($p);
                push @views, $v;
                push @weak_views, $v;
                weaken $weak_views[-1];
            }
        }
        # Drop user refs
    }
    my $live_ctx   = defined $weak_ctx;
    my $live_roots = grep { defined } @weak_roots;
    my $live_views = grep { defined } @weak_views;
    ok !$live_ctx,   "ctx freed";
    is $live_roots, 0, "all 10 roots freed";
    is $live_views, 0, "all 30 views freed";
}

# ==================================================================== #
# 10. Cross-traversal: up-and-down walking around the tree              #
# ==================================================================== #

# A view's parent, its parent's children, and the original view all
# refer into the same tree, and every one of them must keep the same
# root alive.
{
    my ($weak_root, $leaf, $parent, @siblings);
    {
        my $ctx = make_ctx();
        my $root = YANG::XS::Data->from_xml($ctx, $SAMPLE_XML);
        $weak_root = $root;
        weaken $weak_root;
        $leaf    = $root->find_path('/example:top/count');
        $parent  = $leaf->parent;
        @siblings = $parent->children;
    }
    ok defined $weak_root, "many intertwined views keep root alive";
    is $leaf->value, 3, "leaf still readable";
    is $parent->schema_node->{name}, 'top', "parent still readable";
    ok scalar(@siblings) >= 2, "siblings still readable";

    undef $leaf;
    undef $parent;
    @siblings = ();
    is $weak_root, undef, "dropping every tangled view releases the root";
}

# ==================================================================== #
# 11. Stress: repeated creation and destruction                         #
# ==================================================================== #

# Loop over ctx/root/view creation many times. No asserts inside the
# loop — we're just making sure destruction is stable and no refcount
# errors accumulate. A final weak-ref sweep confirms nothing leaked.
{
    my @weak_final;
    for (1 .. 50) {
        my $ctx  = make_ctx();
        my $r1   = YANG::XS::Data->from_xml($ctx, $SAMPLE_XML);
        my $r2   = YANG::XS::Data->from_xml($ctx, $SAMPLE_XML);
        my @v    = (
            $r1->find_path('/example:top/name'),
            $r1->find_xpath('/example:top/item'),
            $r2->children,
        );
        # Poke at the views to force libyang calls under the churn.
        $_->schema_node for @v;
        # All drop at loop end.
        if ($_ == 50) {
            push @weak_final, $r1;
            weaken $weak_final[-1];
        }
    }
    my $live = grep { defined } @weak_final;
    is $live, 0, "final root from stress loop is freed after loop exits";
}

done_testing;
