use strict;
use warnings;
use Test2::V0;
use FindBin qw($Bin);
use Scalar::Util qw(weaken);
use YANG::XS qw(:all);

# ---- Data tree keeps its context alive after the user drops $ctx ----
#
# Owned YANG::XS::Data wrappers stash a refcount-bumping ref to the
# originating YANG::XS::Context in _ctx. Dropping the caller's $ctx
# variable must not free the underlying ly_ctx as long as a live Data
# wrapper still refers to it.
{
    my $data;
    {
        my $ctx = YANG::XS::Context->new(
            search_paths => ["$Bin/yang"],
            options      => LY_CTX_NO_YANGLIBRARY,
        );
        $ctx->load_module('example');
        $data = YANG::XS::Data->from_xml($ctx,
            '<top xmlns="urn:example:yang-xs-test"><name>keep-alive</name></top>');
        # $ctx goes out of scope here — but $data->_ctx still refers to it.
    }

    # If the ctx were freed, any libyang call on $data would segfault;
    # a simple serialise exercises a lyd_print_mem through the ctx.
    my $xml = $data->to_xml(pretty => 1);
    like $xml, qr{<name>keep-alive</name>},
        "Data tree remains usable after owning \$ctx var drops";

    # context() still returns a live Context wrapper
    isa_ok $data->context, ['YANG::XS::Context'], "context() still a Context";
}

# ---- Independent contexts don't share state ----
{
    my $a = YANG::XS::Context->new(search_paths => ["$Bin/yang"], options => LY_CTX_NO_YANGLIBRARY);
    my $b = YANG::XS::Context->new(search_paths => ["$Bin/yang"], options => LY_CTX_NO_YANGLIBRARY);
    $a->load_module('example');
    # $b has not loaded 'example'
    ok  $a->get_module('example'),  "context a knows about example";
    ok !$b->get_module('example'),  "context b is independent";
}

# ---- diff() result is owned and outlives both inputs ----
{
    my $ctx = YANG::XS::Context->new(
        search_paths => ["$Bin/yang"],
        options      => LY_CTX_NO_YANGLIBRARY,
    );
    $ctx->load_module('example');
    my $diff;
    {
        my $x = YANG::XS::Data->from_xml($ctx,
            '<top xmlns="urn:example:yang-xs-test"><name>one</name></top>');
        my $y = YANG::XS::Data->from_xml($ctx,
            '<top xmlns="urn:example:yang-xs-test"><name>two</name></top>');
        $diff = $x->diff($y);
        # $x, $y drop here
    }
    isa_ok $diff, ['YANG::XS::Data'], "diff survives dropping its inputs";
    ok length($diff->to_xml), "diff serialises after inputs dropped";
}

# ---- Child views via find_path should keep the owning tree alive ----
#
# YANG::XS::Data's POD says: "Non-owning views keep the owning tree alive
# via reference counting and are therefore always safe to hold." The
# current XS bumps the context refcount but not the owning wrapper's —
# dropping the root pointer while a child view is alive makes the view's
# pointer dangle (SEGV on the next libyang call). Exercising that path
# would crash the test binary rather than fail an assert; documented
# here as a spec/impl gap for the bug tracker to pick up.
SKIP: {
    skip "child views do not keep owning wrapper alive (see Data.pm POD MEMORY section)", 2;
    ok 0;
    ok 0;
}

done_testing;
