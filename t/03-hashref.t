use strict;
use warnings;
use Test2::V0;
use FindBin qw($Bin);
use YANG::XS qw(:all EMPTY);
use JSON::PP ();
use Math::BigInt;
use Math::BigFloat;

sub true  () { JSON::PP::true()  }
sub false () { JSON::PP::false() }

my $ctx = YANG::XS::Context->new(
    search_paths => ["$Bin/yang"],
    options      => LY_CTX_NO_YANGLIBRARY,
);
$ctx->load_module('example');

my $perl = {
    'example:top' => {
        name    => 'hello',
        count   => 7,
        big     => Math::BigInt->new('9223372036854775001'),
        ratio   => Math::BigFloat->new('1.25'),
        enabled => true,
        present => EMPTY,
        tags    => [qw(a b c)],
        item    => [
            { id => 10, note => 'ten'    },
            { id => 20, note => 'twenty' },
        ],
    },
};

my $data = YANG::XS::Data->from_hashref($ctx, $perl);
isa_ok $data, ['YANG::XS::Data'];

my $round = $data->to_hashref;
my $top   = $round->{'example:top'};

is $top->{name},  'hello',   "name round-trips";
is $top->{count}, 7,         "count round-trips as int";
isa_ok $top->{big},   ['Math::BigInt'],   "int64 coerced to Math::BigInt";
isa_ok $top->{ratio}, ['Math::BigFloat'], "decimal64 coerced to Math::BigFloat";
ok JSON::PP::is_bool($top->{enabled}),    "boolean coerced to JSON::PP bool";
ok $top->{enabled},                       "boolean is true";
isa_ok $top->{present}, ['YANG::XS::Empty'], "empty leaf coerced to YANG::XS::Empty";
is [ sort @{ $top->{tags} } ], [qw(a b c)], "leaf-list round-trips";
is scalar(@{ $top->{item} }), 2, "list has two entries";

is $data->schema_node->{name}, 'top', "root wrapper is the 'top' container";
my @kids = $data->children;
ok scalar(@kids) >= 1, "'top' container has children (name, count, ...)";
my %by_name = map { $_->schema_node->{name} => 1 } @kids;
ok $by_name{name},   "'name' leaf present";
ok $by_name{count},  "'count' leaf present";

ok $data->is_valid, "is_valid reports true";

done_testing;
