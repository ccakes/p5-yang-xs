use strict;
use warnings;
use Test2::V0;
use FindBin  qw($Bin);
use YANG::XS qw(:all);

my $ctx = YANG::XS::Context->new(
  search_paths => ["$Bin/yang"],
  options      => LY_CTX_NO_YANGLIBRARY,
);
$ctx->load_module('example');

my $xml = <<'EOF';
<top xmlns="urn:example:yang-xs-test">
  <name>original</name>
  <count>1</count>
  <item><id>1</id><note>one</note></item>
  <item><id>2</id><note>two</note></item>
</top>
EOF

my $data = YANG::XS::Data->from_xml($ctx, $xml);

# find_xpath
my @items = $data->find_xpath('/example:top/item');
is scalar(@items), 2, "find_xpath finds both list entries";

# find_path
my $name = $data->find_path('/example:top/name');
isa_ok $name, ['YANG::XS::Data'];
is $name->value,     'original', "find_path resolves and value reads";
is $name->raw_value, 'original', "raw_value matches";

# set_value
$name->set_value('modified');
is $name->value, 'modified', "set_value updates the leaf";

# diff
my $other = YANG::XS::Data->from_xml($ctx, <<'EOF');
<top xmlns="urn:example:yang-xs-test">
  <name>different</name>
  <count>2</count>
  <item><id>1</id><note>one</note></item>
  <item><id>3</id><note>three</note></item>
</top>
EOF

my $diff = $data->diff($other);
isa_ok $diff, ['YANG::XS::Data'];
my $xml_diff = $diff->to_xml(pretty => 1);
ok length($xml_diff) > 0, "diff serialises to non-empty XML";

done_testing;
