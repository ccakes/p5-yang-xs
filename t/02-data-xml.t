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

my $xml = <<'EOF';
<top xmlns="urn:example:yang-xs-test">
  <name>hello</name>
  <count>42</count>
  <big>9223372036854775000</big>
  <ratio>3.14</ratio>
  <enabled>true</enabled>
  <present/>
  <tags>one</tags>
  <tags>two</tags>
  <item><id>1</id><note>first</note></item>
  <item><id>2</id><note>second</note></item>
</top>
EOF

my $data = YANG::XS::Data->from_xml($ctx, $xml);
isa_ok $data, ['YANG::XS::Data'];

my $serialised = $data->to_xml(pretty => 1);
like $serialised, qr{<name>hello</name>},  "xml round-trip contains leaf";
like $serialised, qr{<count>42</count>},   "count leaf";

my $json = $data->to_json(pretty => 1);
like $json, qr{"example:top"},             "json has top-level module-qualified key";
like $json, qr{"name":\s*"hello"},         "json has name";

done_testing;
