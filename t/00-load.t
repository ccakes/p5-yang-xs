use strict;
use warnings;
use Test2::V0;

use YANG::XS;
use YANG::XS::Context;
use YANG::XS::Module;
use YANG::XS::Data;
use YANG::XS::Data::RPC;
use YANG::XS::Empty;
use YANG::XS::Error;
use YANG::XS::Constants qw(:all);

ok defined &YANG::XS::libyang_version, "XS loaded";
like YANG::XS::libyang_version(), qr/^3\./, "linked libyang >= 3.x";

ok LY_CTX_ALL_IMPLEMENTED() > 0, "constant imported and non-zero";
is LYD_XML(), 1, "LYD_XML sentinel";

done_testing;
