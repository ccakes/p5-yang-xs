use strict;
use warnings;
use Test2::V0;
use FindBin qw($Bin);
use YANG::XS qw(:ctx);

my $ctx = YANG::XS::Context->new(
    search_paths => ["$Bin/yang"],
    options      => LY_CTX_NO_YANGLIBRARY,
);
isa_ok $ctx, ['YANG::XS::Context'];

my @paths = $ctx->search_paths;
is $paths[0], "$Bin/yang", "search path recorded";

$ctx->add_search_path("$Bin");
@paths = $ctx->search_paths;
is scalar(@paths), 2, "second search path added";

my $mod = $ctx->load_module('example');
isa_ok $mod, ['YANG::XS::Module'];
is $mod->name,      'example',                      "module name";
is $mod->namespace, 'urn:example:yang-xs-test',     "module namespace";
is $mod->prefix,    'ex',                           "module prefix";
is $mod->revision,  '2026-04-19',                   "module revision";
ok $mod->is_implemented, "implemented by default";

my $got = $ctx->get_module('example');
is $got->name, 'example', "get_module round-trips";

my @all = $ctx->modules;
ok scalar(@all) >= 1, "modules() returns loaded modules";

done_testing;
