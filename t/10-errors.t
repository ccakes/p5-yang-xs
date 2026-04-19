use strict;
use warnings;
use Test2::V0;
use FindBin qw($Bin);
use YANG::XS qw(:all);

# ---- multi-error validation proves LY_LOSTORE is in effect ----
{
    my $ctx = YANG::XS::Context->new(
        search_paths => ["$Bin/yang"],
        options      => LY_CTX_NO_YANGLIBRARY,
    );
    $ctx->load_module('multi');

    # 'a' over its length limit, 'b' out of range, 'c' missing: at least
    # three validation errors in one call.
    my $bad = '<c xmlns="urn:example:yang-xs-multi">'
            . '<a>toolong</a><b>99</b>'
            . '</c>';

    ok !$ctx->check_xml($bad,
        validate_options => LYD_VALIDATE_MULTI_ERROR,
    ), "multi-constraint data fails check";

    my @errs = $ctx->last_errors;
    ok scalar(@errs) >= 2,
        "LY_LOSTORE retains >= 2 errors (got " . scalar(@errs) . ")";

    for my $e (@errs) {
        isa_ok $e, ['YANG::XS::Error'];
    }

    # Find the length-violation error and assert its fields
    my ($length_err) = grep { ($_->message // '') =~ /length/ } @errs;
    ok defined $length_err, "length-violation error present";
    ok $length_err->code != LY_SUCCESS(), "code non-zero";
    ok $length_err->validation != 0, "validation sub-code populated";
    like $length_err->path // '', qr{/multi:c/a}, "path points to offending leaf";
    ok defined $length_err->level, "level populated";
}

# ---- errors are cleared at the start of each call (not cumulative) ----
{
    my $ctx = YANG::XS::Context->new(
        search_paths => ["$Bin/yang"],
        options      => LY_CTX_NO_YANGLIBRARY,
    );
    $ctx->load_module('multi');

    # First call: failure → errors populated.
    my $bad = '<c xmlns="urn:example:yang-xs-multi"><a>toolong</a></c>';
    $ctx->check_xml($bad, validate_options => LYD_VALIDATE_MULTI_ERROR);
    my @first = $ctx->last_errors;
    ok scalar(@first) >= 1, "first call left errors on the chain";

    # Second call: success → chain cleared.
    my $good = '<c xmlns="urn:example:yang-xs-multi">'
             . '<a>ok</a><b>5</b><c>abc</c></c>';
    ok $ctx->check_xml($good), "valid data passes";
    my @second = $ctx->last_errors;
    is scalar(@second), 0, "successful call clears the previous errors";
}

# ---- line numbers populated for parse-time errors ----
{
    my $ctx = YANG::XS::Context->new(
        search_paths => ["$Bin/yang"],
        options      => LY_CTX_NO_YANGLIBRARY,
    );
    $ctx->load_module('example');

    # Malformed XML — libyang's XML parser should report a line number.
    my $malformed = "<top xmlns=\"urn:example:yang-xs-test\">\n"
                  . "  <name>hi</name\n"         # missing >
                  . "</top>\n";
    my $err;
    eval { YANG::XS::Data->from_xml($ctx, $malformed) } or $err = $@;
    isa_ok $err, ['YANG::XS::Error'], "malformed XML throws";
    ok $err->code != LY_SUCCESS(), "code non-zero for parse error";
    # line isn't guaranteed for every error, but for XML syntax it usually is
    my $has_line = defined $err->line && $err->line > 0;
    my $any_line = $has_line || grep { defined $_->line && $_->line > 0 }
                                 $ctx->last_errors;
    ok $any_line, "at least one error on the chain reports a line number";
}

# ---- stringification ----
{
    my $e1 = YANG::XS::Error->new(
        code    => LY_EVALID(),
        message => "value too big",
    );
    is "$e1", "value too big\n", "bare message with trailing newline";

    my $e2 = YANG::XS::Error->new(
        code    => LY_EVALID(),
        message => "value too big",
        path    => "/mod:c/x",
        line    => 5,
        apptag  => "range-error",
    );
    my $s = "$e2";
    like $s, qr/value too big/,         "stringification includes message";
    like $s, qr{\(path: /mod:c/x\)},    "stringification includes path";
    like $s, qr/\(line 5\)/,            "stringification includes line";
    like $s, qr/\[app-tag: range-error\]/, "stringification includes app-tag";

    # An error with no optional fields just renders the message.
    my $e3 = YANG::XS::Error->new(message => "bare");
    is "$e3", "bare\n", "bare error stringifies to message + newline";
}

# ---- throw() convenience ----
{
    my $err;
    eval {
        YANG::XS::Error->throw(
            code    => LY_EINVAL(),
            message => "thrown explicitly",
        );
    } or $err = $@;
    isa_ok $err, ['YANG::XS::Error'], "throw() dies with a YANG::XS::Error";
    is $err->message, "thrown explicitly", "thrown message preserved";
    is $err->code, LY_EINVAL(), "thrown code preserved";
}

# ---- Boolean-overload: an error is always truthy in boolean context ----
{
    my $e = YANG::XS::Error->new(message => "x");
    ok !!$e, "YANG::XS::Error boolifies to true";
}

done_testing;
