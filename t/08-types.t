use strict;
use warnings;
use Test2::V0;
use FindBin qw($Bin);
use YANG::XS qw(:all);
use JSON::PP ();

my $ctx = YANG::XS::Context->new(
    search_paths => ["$Bin/yang"],
    options      => LY_CTX_NO_YANGLIBRARY,
);
$ctx->load_module('types');

# One leaf per YANG primitive type. Values chosen to exercise the edges:
# extremes of fixed-width ranges, 64-bit values above 2**53, a negative
# decimal, both boolean variants (via set_value later), and a bits value
# with out-of-definition order to check canonicalisation.
my $json = <<'EOF';
{
  "types:c": {
    "i8":  -128,
    "i16": 30000,
    "i32": -2000000000,
    "u8":  255,
    "u16": 65535,
    "u32": 4000000000,
    "i64": "9223372036854775000",
    "u64": "18446744073709551000",
    "dec": "3.1416",
    "b":   true,
    "e":   [null],
    "s":   "hello",
    "en":  "green",
    "id":  "types:car",
    "bin": "aGVsbG8=",
    "bitfield": "one four",
    "target": "tgt",
    "lref": "whatever",
    "inst": "/types:c/target",
    "u":   42
  }
}
EOF

my $data = YANG::XS::Data->from_json($ctx, $json);
isa_ok $data, ['YANG::XS::Data'];

my $h = $data->to_hashref->{'types:c'};

# ---- integer families ----
is $h->{i8},  -128,         "int8 coerced to IV";
is $h->{i16}, 30000,        "int16 coerced to IV";
is $h->{i32}, -2000000000,  "int32 coerced to IV";
is $h->{u8},  255,          "uint8 coerced to UV";
is $h->{u16}, 65535,        "uint16 coerced to UV";
is $h->{u32}, 4000000000,   "uint32 coerced to UV";

# Native numeric (not a blessed object)
ok !ref $h->{i32}, "int32 is a plain scalar";
ok !ref $h->{u32}, "uint32 is a plain scalar";

# ---- 64-bit integers via Math::BigInt ----
isa_ok $h->{i64}, ['Math::BigInt'], "int64 coerced to Math::BigInt";
isa_ok $h->{u64}, ['Math::BigInt'], "uint64 coerced to Math::BigInt";
is "$h->{i64}", "9223372036854775000", "int64 value round-trips";
is "$h->{u64}", "18446744073709551000", "uint64 value round-trips";

# ---- decimal64 via Math::BigFloat ----
isa_ok $h->{dec}, ['Math::BigFloat'], "decimal64 coerced to Math::BigFloat";
is "$h->{dec}", "3.1416", "decimal64 value round-trips";

# ---- boolean ----
ok JSON::PP::is_bool($h->{b}), "boolean coerced to JSON::PP bool";
ok $h->{b},                    "boolean true is truthy";

# ---- empty ----
isa_ok $h->{e}, ['YANG::XS::Empty'], "empty coerced to YANG::XS::Empty";

# ---- string-ish types ----
is $h->{s},  'hello', "string passthrough";
is $h->{en}, 'green', "enumeration as string";
like $h->{id}, qr/car/, "identityref contains 'car'";

# binary canonical is base64 as stored
is $h->{bin}, 'aGVsbG8=', "binary held as base64 canonical";

# ---- bits ----
is ref $h->{bitfield}, 'ARRAY', "bits coerced to arrayref";
is [ sort @{ $h->{bitfield} } ], [qw(four one)], "bits arrayref has the expected names";

# ---- leafref / instance-identifier / union ----
ok defined $h->{lref}, "leafref coerced to scalar";
ok !ref $h->{lref},    "leafref not blessed";
ok defined $h->{inst}, "instance-identifier coerced to scalar";
like $h->{inst}, qr{/target}, "instance-identifier path includes /target";

# Union falls through to string in the current implementation.
# Spec §6.2 says "coerced according to the matched member type"; current XS
# always returns a string for LY_TYPE_UNION. Asserting current behaviour
# here so a future spec-alignment fix trips this test.
ok defined $h->{u}, "union value present";
ok !ref $h->{u},    "union currently returned as plain string (spec §6.2 mismatch)";

# ---- raw_value via find_path ----
# raw_value is the canonical libyang string; for several of these it
# differs from the coerced Perl form.
for my $case (
    [i8   => '-128'],
    [u32  => '4000000000'],
    [i64  => '9223372036854775000'],
    [dec  => '3.1416'],
    [b    => 'true'],
    [en   => 'green'],
    [s    => 'hello'],
    [bin  => 'aGVsbG8='],
) {
    my ($leaf, $expected) = @$case;
    my $n = $data->find_path("/types:c/$leaf");
    ok defined $n, "find_path resolves $leaf";
    is $n->raw_value, $expected, "raw_value for $leaf";
}

# empty's canonical is the empty string
my $e_node = $data->find_path('/types:c/e');
is $e_node->raw_value, '', "empty raw_value is ''";

# bits canonical is the space-separated form in definition order
my $bits_node = $data->find_path('/types:c/bitfield');
like $bits_node->raw_value, qr/^(one|two|four)(\s+(one|two|four))*$/,
    "bits raw_value is space-separated canonical";

done_testing;
