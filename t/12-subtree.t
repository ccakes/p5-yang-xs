use strict;
use warnings;
use Test2::V0;
use FindBin qw($Bin);
use YANG::XS qw(:all);

# libyang auto-injects an ietf-yang-schema-mount:schema-mounts container
# alongside parsed user data. This test treats it as background noise and
# focuses on what subtree iteration is actually for: walking user data
# subtrees one at a time without pre-parsing the whole forest.

my $ctx = YANG::XS::Context->new(
    search_paths => ["$Bin/yang"],
    options      => LY_CTX_NO_YANGLIBRARY,
);
$ctx->load_module('subtree-iter');

sub _user_entry_label {
    my ($wrapper, $id) = @_;
    my $node = $wrapper->find_path(qq{/subtree-iter:entry[id="$id"]/label});
    return $node ? $node->value : undef;
}

my $xml_three = <<'EOF';
<entry xmlns="urn:example:yang-xs-subtree-iter"><id>1</id><label>one</label></entry>
<entry xmlns="urn:example:yang-xs-subtree-iter"><id>2</id><label>two</label></entry>
<entry xmlns="urn:example:yang-xs-subtree-iter"><id>3</id><label>three</label></entry>
EOF

# ---- subtree mode walks each top-level user subtree lazily ----
{
    my $d = YANG::XS::Data->from_xml($ctx, $xml_three,
        parse_options => LYD_PARSE_SUBTREE,
    );

    isa_ok $d, ['YANG::XS::Data'], "first subtree returned";
    is _user_entry_label($d, 1), 'one',
        "first subtree contains entry id=1";
    ok exists $d->{_in_session},
        "first root carries an _in_session";

    my $second = $d->next_sibling;
    isa_ok $second, ['YANG::XS::Data'], "second subtree returned";
    is _user_entry_label($second, 2), 'two',
        "second subtree contains entry id=2";
    ok exists $second->{_in_session},
        "session moved to second root";
    ok !exists $d->{_in_session},
        "session no longer on first root";

    my $third = $second->next_sibling;
    isa_ok $third, ['YANG::XS::Data'], "third subtree returned";
    is _user_entry_label($third, 3), 'three',
        "third subtree contains entry id=3";

    is $third->next_sibling, undef,
        "input exhausted after third sibling";
}

# ---- previous root keeps its parsed tree alive after the cursor moves ----
{
    my $d = YANG::XS::Data->from_xml($ctx, $xml_three,
        parse_options => LYD_PARSE_SUBTREE,
    );
    my $first = $d;
    my $second = $d->next_sibling;
    is _user_entry_label($first, 1),  'one',
        "first root is still readable after cursor moved";
    is _user_entry_label($second, 2), 'two',
        "second root is the new cursor";
}

# ---- single-subtree input: one root, then exhaustion ----
{
    my $xml_one = '<entry xmlns="urn:example:yang-xs-subtree-iter"><id>42</id><label>only</label></entry>';
    my $d = YANG::XS::Data->from_xml($ctx, $xml_one,
        parse_options => LYD_PARSE_SUBTREE,
    );
    isa_ok $d, ['YANG::XS::Data'], "single-subtree input parses";
    is _user_entry_label($d, 42), 'only',
        "single subtree contains entry id=42";
    is $d->next_sibling, undef,
        "no more siblings after the single subtree";
}

# ---- non-subtree mode: next_sibling walks already-parsed chain only ----
{
    my $d = YANG::XS::Data->from_xml($ctx, $xml_three);
    isa_ok $d, ['YANG::XS::Data'], "non-subtree parse returns a wrapper";
    ok !exists $d->{_in_session},
        "non-subtree root has no _in_session";

    # All three entries are pre-parsed and discoverable from the root.
    is _user_entry_label($d, 1), 'one',   "entry 1 found";
    is _user_entry_label($d, 2), 'two',   "entry 2 found";
    is _user_entry_label($d, 3), 'three', "entry 3 found";

    # Walking the in-memory sibling chain visits every node exactly once
    # (including the auto-injected schema-mounts head); no parsing is
    # triggered by next_sibling.
    my %seen_entries;
    my $cur = $d;
    while ($cur) {
        if ($cur->schema_node->{name} eq 'entry') {
            my $id = $cur->find_xpath('id');
            $seen_entries{ $id->raw_value }++ if $id;
        }
        $cur = $cur->next_sibling;
    }
    is [ sort { $a <=> $b } keys %seen_entries ], [1, 2, 3],
        "in-memory next_sibling walks the parsed chain to all three entries";
}

# ---- views into a subtree-iter root keep their original tree alive ----
{
    my $first  = YANG::XS::Data->from_xml($ctx, $xml_three,
        parse_options => LYD_PARSE_SUBTREE,
    );
    my $view   = $first->find_path('/subtree-iter:entry[id="1"]/label');
    my $second = $first->next_sibling;
    $first = undef;  # drop the strong root ref

    is $view->value, 'one',
        "view keeps its root tree alive across cursor advance";
    is _user_entry_label($second, 2), 'two',
        "second root is independent and works";
}

# ---- subtree-mode parse from a file ----
{
    my $tmp = "$Bin/yang/subtree-iter-input.xml";
    open my $fh, '>', $tmp or die "open $tmp: $!";
    print $fh $xml_three;
    close $fh;

    my @ids;
    my $d = YANG::XS::Data->from_xml_file($ctx, $tmp,
        parse_options => LYD_PARSE_SUBTREE,
    );
    while ($d) {
        for my $id (1, 2, 3) {
            my $lbl = _user_entry_label($d, $id);
            push @ids, $id if defined $lbl;
        }
        $d = $d->next_sibling;
    }
    is \@ids, [1, 2, 3],
        "file-mode subtree iteration yields all three entries in order";

    unlink $tmp;
}

done_testing;
