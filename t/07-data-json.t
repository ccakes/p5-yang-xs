use strict;
use warnings;
use Test2::V0;
use FindBin qw($Bin);
use File::Temp qw(tempfile tempdir);
use YANG::XS qw(:all);

my $ctx = YANG::XS::Context->new(
    search_paths => ["$Bin/yang"],
    options      => LY_CTX_NO_YANGLIBRARY,
);
$ctx->load_module('example');
$ctx->load_module('defaults');

my $xml = <<'EOF';
<top xmlns="urn:example:yang-xs-test">
  <name>hello</name>
  <count>7</count>
</top>
EOF

my $json = <<'EOF';
{
  "example:top": {
    "name": "hello",
    "count": 7,
    "item": [ { "id": 1, "note": "one" }, { "id": 2, "note": "two" } ]
  }
}
EOF

# ---- from_json ----
{
    my $d = YANG::XS::Data->from_json($ctx, $json);
    isa_ok $d, ['YANG::XS::Data'], "from_json";
    my $back = $d->to_json(pretty => 1);
    like $back, qr{"example:top"},  "serialised json has module-qualified top";
    like $back, qr{"name":\s*"hello"}, "serialised json has name";
}

# ---- from_xml_file ----
{
    my ($fh, $path) = tempfile(SUFFIX => '.xml', UNLINK => 1);
    print {$fh} $xml;
    close $fh;
    my $d = YANG::XS::Data->from_xml_file($ctx, $path);
    isa_ok $d, ['YANG::XS::Data'], "from_xml_file";
    like $d->to_xml(pretty => 1), qr{<name>hello</name>}, "xml round-trip from file";
}

# ---- from_json_file ----
{
    my ($fh, $path) = tempfile(SUFFIX => '.json', UNLINK => 1);
    print {$fh} $json;
    close $fh;
    my $d = YANG::XS::Data->from_json_file($ctx, $path);
    isa_ok $d, ['YANG::XS::Data'], "from_json_file";
    my $out = $d->to_json;
    like $out, qr{"name":"hello"}, "shrink is default (no whitespace between key/value)";
}

# ---- to_xml_file / to_json_file ----
{
    my $d = YANG::XS::Data->from_xml($ctx, $xml);

    my $dir = tempdir(CLEANUP => 1);
    $d->to_xml_file("$dir/out.xml");
    $d->to_json_file("$dir/out.json");

    open my $xh, '<', "$dir/out.xml" or die $!;
    my $x = do { local $/; <$xh> };
    close $xh;
    like $x, qr{<name>hello</name>}, "to_xml_file wrote XML";

    open my $jh, '<', "$dir/out.json" or die $!;
    my $j = do { local $/; <$jh> };
    close $jh;
    like $j, qr{"example:top"}, "to_json_file wrote JSON";

    # Round-trip file through from_xml_file.
    my $d2 = YANG::XS::Data->from_xml_file($ctx, "$dir/out.xml");
    is $d2->to_hashref->{'example:top'}{name}, 'hello', "round-trip via file";
}

# ---- shrink vs pretty ----
{
    my $d = YANG::XS::Data->from_xml($ctx, $xml);
    my $shrunk = $d->to_xml;
    my $pretty = $d->to_xml(pretty => 1);
    ok length($pretty) >= length($shrunk), "pretty output at least as long as shrunk";
    like $pretty, qr/\n/, "pretty contains newlines";

    # Explicit shrink matches default (no pretty).
    my $explicit_shrink = $d->to_xml(shrink => 1);
    is $explicit_shrink, $shrunk, "explicit shrink matches default";
}

# ---- with_defaults × 5 ----
{
    # Build tree without setting 'mode', so the default 'normal' is implicit.
    my $d = YANG::XS::Data->from_json(
        $ctx, '{"defaults:top":{"msg":"hi"}}'
    );

    my %out = map {
        $_ => $d->to_json(with_defaults => $_, pretty => 1)
    } qw(explicit trim all all-tagged impl-tagged);

    # 'explicit' and 'trim' both suppress the implicit default;
    # 'all' and the *-tagged modes surface it.
    unlike $out{explicit},    qr/"mode"/, "with_defaults=explicit omits implicit default";
    unlike $out{trim},        qr/"mode"/, "with_defaults=trim omits implicit default";
    like   $out{all},         qr/"mode":\s*"normal"/, "with_defaults=all emits default";
    like   $out{'all-tagged'},  qr/"mode":\s*"normal"/, "with_defaults=all-tagged emits default";
    like   $out{'impl-tagged'}, qr/"mode"/, "with_defaults=impl-tagged mentions mode";
}

# ---- unknown with_defaults mode ----
{
    my $d = YANG::XS::Data->from_xml($ctx, $xml);
    my $err;
    eval { $d->to_xml(with_defaults => 'bogus') } or $err = $@;
    isa_ok $err, ['YANG::XS::Error'], "unknown with_defaults throws";
    like "$err", qr/unknown with_defaults/, "error message mentions with_defaults";
    is $err->code, LY_EINVAL(), "code is LY_EINVAL";
}

# ---- raw print_options bitmask ----
{
    my $d = YANG::XS::Data->from_xml($ctx, $xml);
    my $compact = $d->to_xml(print_options => LYD_PRINT_SHRINK());
    unlike $compact, qr/\n\s+</, "raw LYD_PRINT_SHRINK produces compact output";
}

done_testing;
