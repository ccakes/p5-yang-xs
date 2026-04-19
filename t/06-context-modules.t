use strict;
use warnings;
use Test2::V0;
use FindBin qw($Bin);
use YANG::XS qw(:all);

# parse_module_string (yang format)
{
    my $ctx = YANG::XS::Context->new(options => LY_CTX_NO_YANGLIBRARY);
    my $src = <<'EOF';
module inline-mod {
    yang-version 1.1;
    namespace "urn:example:inline";
    prefix im;
    revision 2026-04-19;
    container top { leaf msg { type string; } }
}
EOF
    my $mod = $ctx->parse_module_string($src);
    isa_ok $mod, ['YANG::XS::Module'], "parse_module_string yang";
    is $mod->name, 'inline-mod', "inline module name";
    is $mod->namespace, 'urn:example:inline', "inline namespace";
}

# parse_module_file (yang + yin)
{
    my $ctx = YANG::XS::Context->new(options => LY_CTX_NO_YANGLIBRARY);
    my $yang_mod = $ctx->parse_module_file("$Bin/yang/base.yang");
    is $yang_mod->name, 'base', "parse_module_file .yang";

    my $yin_mod = $ctx->parse_module_file("$Bin/yang/yin-test.yin");
    is $yin_mod->name,      'yin-test',                    "parse_module_file .yin auto-detected";
    is $yin_mod->namespace, 'urn:example:yang-xs-yin',     "yin namespace";
    is $yin_mod->prefix,    'yt',                          "yin prefix";
}

# parse_module_string with explicit format => 'yin'
{
    my $ctx = YANG::XS::Context->new(options => LY_CTX_NO_YANGLIBRARY);
    open my $fh, '<', "$Bin/yang/yin-test.yin" or die $!;
    my $yin = do { local $/; <$fh> };
    close $fh;
    my $mod = $ctx->parse_module_string($yin, format => 'yin');
    is $mod->name, 'yin-test', "parse_module_string format=>yin";
}

# load_module with features enabled
{
    my $ctx = YANG::XS::Context->new(
        search_paths => ["$Bin/yang"],
        options      => LY_CTX_NO_YANGLIBRARY,
    );
    my $mod = $ctx->load_module('features', undef, ['fast']);
    isa_ok $mod, ['YANG::XS::Module'];

    # Data that uses the feature-gated leaf should now validate.
    ok $ctx->check_xml(
        '<root xmlns="urn:example:yang-xs-features">'
      . '<always>a</always><fast-only>v</fast-only></root>'),
        "fast-only leaf accepted when 'fast' feature enabled";
}

# Without the feature, the same leaf is rejected under strict parse
{
    my $ctx = YANG::XS::Context->new(
        search_paths => ["$Bin/yang"],
        options      => LY_CTX_NO_YANGLIBRARY,
    );
    $ctx->load_module('features');
    ok !$ctx->check_xml(
        '<root xmlns="urn:example:yang-xs-features">'
      . '<always>a</always><fast-only>v</fast-only></root>',
        parse_options => LYD_PARSE_STRICT,
    ), "fast-only leaf rejected under strict parse when feature disabled";
}

# load_module with an explicit revision
{
    my $ctx = YANG::XS::Context->new(
        search_paths => ["$Bin/yang"],
        options      => LY_CTX_NO_YANGLIBRARY,
    );
    my $mod = $ctx->load_module('example', '2026-04-19');
    is $mod->revision, '2026-04-19', "explicit revision round-trips";

    my $got = $ctx->get_module('example', '2026-04-19');
    is $got->name, 'example', "get_module with revision";

    # Wrong revision should return undef.
    my $none = $ctx->get_module('example', '1999-01-01');
    is $none, undef, "get_module returns undef for unknown revision";
}

# load_module failure for nonexistent module
{
    my $ctx = YANG::XS::Context->new(
        search_paths => ["$Bin/yang"],
        options      => LY_CTX_NO_YANGLIBRARY,
    );
    my $err;
    eval { $ctx->load_module('this-module-does-not-exist') } or $err = $@;
    isa_ok $err, ['YANG::XS::Error'], "missing module throws YANG::XS::Error";
    ok defined $err->message, "error has a message";
}

# Search-path mutators
{
    my $ctx = YANG::XS::Context->new(options => LY_CTX_NO_YANGLIBRARY);
    my @p = $ctx->search_paths;
    is scalar(@p), 0, "fresh context has no search paths";

    $ctx->set_search_paths(["$Bin/yang", $Bin]);
    @p = $ctx->search_paths;
    is \@p, [ "$Bin/yang", $Bin ], "set_search_paths installs both";

    $ctx->clear_search_paths;
    @p = $ctx->search_paths;
    is scalar(@p), 0, "clear_search_paths empties the list";

    $ctx->add_search_path("$Bin/yang");
    @p = $ctx->search_paths;
    is \@p, [ "$Bin/yang" ], "add_search_path after clear";
}

# Options round-trip
{
    my $ctx = YANG::XS::Context->new(options => LY_CTX_NO_YANGLIBRARY);
    my $bits = $ctx->get_options;
    ok $bits & LY_CTX_NO_YANGLIBRARY(), "get_options reflects constructor options";

    $ctx->set_options(LY_CTX_EXPLICIT_COMPILE);
    ok $ctx->get_options & LY_CTX_EXPLICIT_COMPILE(), "set_options enables a bit";

    $ctx->unset_options(LY_CTX_EXPLICIT_COMPILE);
    ok !($ctx->get_options & LY_CTX_EXPLICIT_COMPILE()), "unset_options clears it";
}

# clear_errors
{
    my $ctx = YANG::XS::Context->new(
        search_paths => ["$Bin/yang"],
        options      => LY_CTX_NO_YANGLIBRARY,
    );
    $ctx->load_module('example');

    # A list entry with no key is an unambiguous validation error.
    my $bad = '<top xmlns="urn:example:yang-xs-test">'
            . '<item><note>no id</note></item></top>';
    ok !$ctx->check_xml($bad), "invalid data fails check";
    my @errs = $ctx->last_errors;
    ok scalar(@errs) >= 1, "errors present after failure";

    $ctx->clear_errors;
    @errs = $ctx->last_errors;
    is scalar(@errs), 0, "clear_errors empties the chain";
}

# modules() returns at least everything we loaded
{
    my $ctx = YANG::XS::Context->new(
        search_paths => ["$Bin/yang"],
        options      => LY_CTX_NO_YANGLIBRARY,
    );
    $ctx->load_module('base');
    $ctx->load_module('example');
    my @mods = $ctx->modules;
    my %by_name = map { $_->name => 1 } @mods;
    ok $by_name{base},    "modules() includes base";
    ok $by_name{example}, "modules() includes example";
}

done_testing;
