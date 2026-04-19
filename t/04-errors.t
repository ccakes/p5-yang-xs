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

# Missing 'key' for a list entry: should not validate.
my $bad_xml = <<'EOF';
<top xmlns="urn:example:yang-xs-test">
  <name>hi</name>
  <item><note>no id</note></item>
</top>
EOF

my $ok = $ctx->check_xml($bad_xml);
ok !$ok, "check_xml returns false for invalid data";
my @errs = $ctx->last_errors;
ok scalar(@errs) >= 1, "last_errors populated after failed check";
isa_ok $errs[0], ['YANG::XS::Error'];
like "$errs[0]", qr/./, "stringifies to something";

my $err;
eval { YANG::XS::Data->from_xml($ctx, $bad_xml) } or do { $err = $@ };
isa_ok $err, ['YANG::XS::Error'], "constructor throws YANG::XS::Error on invalid data";
ok defined $err->message,    "error has a message";
ok $err->code != LY_SUCCESS, "error code non-zero";

# After a successful op, last_errors should be empty.
my $good_xml = '<top xmlns="urn:example:yang-xs-test"><name>ok</name></top>';
ok $ctx->check_xml($good_xml), "valid data passes check_xml";
my @cleared = $ctx->last_errors;
is scalar(@cleared), 0, "last_errors cleared after success";

done_testing;
