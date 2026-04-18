package YANG::XS::Data::RPC;
use strict;
use warnings;

our $VERSION = '0.01';

use parent -norequire, 'YANG::XS::Data';

require YANG::XS;
require YANG::XS::Data;

# NOTE: The RPC-specific libyang calls (lyd_parse_op, lyd_new_path2 + output
# subtree handling, request/reply pairing) are not wired into XS in this
# release. This module provides the public shape described in the spec so
# callers can write against it; calls that require libyang's RPC-aware
# parser throw a clear "not yet implemented" error.

sub from_xml {
    my ($class, $ctx, $xml, %opts) = @_;
    my $op = delete $opts{operation} // 'rpc';
    _unimpl_op($op, 'XML');
}

sub from_json {
    my ($class, $ctx, $json, %opts) = @_;
    my $op = delete $opts{operation} // 'rpc';
    _unimpl_op($op, 'JSON');
}

sub operation_name   { _unimpl('operation_name') }
sub operation_module { _unimpl('operation_module') }
sub is_request       { _unimpl('is_request') }
sub is_reply         { _unimpl('is_reply') }
sub build_reply      { _unimpl('build_reply') }

sub _unimpl_op {
    my ($op, $fmt) = @_;
    die YANG::XS::Error->new(
        code    => YANG::XS::LY_EINVAL(),
        message => "YANG::XS::Data::RPC $fmt '$op' parsing is not yet implemented "
                 . "(lyd_parse_op bindings pending)",
    );
}

sub _unimpl {
    my ($name) = @_;
    die YANG::XS::Error->new(
        code    => YANG::XS::LY_EINVAL(),
        message => "YANG::XS::Data::RPC::$name is not yet implemented",
    );
}

1;

__END__

=head1 NAME

YANG::XS::Data::RPC - RPC / action / notification data tree

=head1 SYNOPSIS

    # Parse an incoming RPC request
    my $rpc = YANG::XS::Data::RPC->from_xml($ctx, $xml,
        operation => 'rpc',       # 'rpc' | 'action' | 'reply' | 'notification'
    );

    print $rpc->operation_name;   # e.g. 'get-config'

    my $reply = $rpc->build_reply({ data => { ... } });
    print $reply->to_xml;

=head1 DESCRIPTION

RPCs, actions, their replies, and notifications are semantically different
from plain configuration/state data. The top-level node is the operation
itself, input and output branches have different validation rules, and a
reply must be validated against the schema of I<its request>. libyang exposes
this via the dedicated C<lyd_parse_op> family and an
C<enum lyd_type> argument (C<LYD_TYPE_RPC_YANG>, C<LYD_TYPE_REPLY_YANG>, etc.).

This class is the Perl surface for those operations. It inherits from
L<YANG::XS::Data>, so once you hold an RPC object you can call
C<< ->to_xml >>, C<< ->children >>, C<< ->find_xpath >>, and the rest of
the tree-manipulation API on it directly.

=head1 STATUS

The C<lyd_parse_op> / reply-pairing bindings are not wired up in this
release. The methods below are declared so callers can depend on the
public shape, but they currently throw a
L<YANG::XS::Error> with a "not yet implemented" message. See the TODO
section in the module source.

=head1 CONSTRUCTORS

=head2 from_xml

    my $rpc = YANG::XS::Data::RPC->from_xml($ctx, $xml, operation => 'rpc');

=head2 from_json

    my $rpc = YANG::XS::Data::RPC->from_json($ctx, $json, operation => 'rpc');

C<operation> is one of:

=over 4

=item C<'rpc'>

Incoming RPC request. Maps to C<LYD_TYPE_RPC_YANG>.

=item C<'action'>

Incoming action request. Maps to C<LYD_TYPE_RPC_YANG> on the relevant node.

=item C<'reply'>

An RPC/action reply. Maps to C<LYD_TYPE_REPLY_YANG>.

=item C<'notification'>

A YANG notification. Maps to C<LYD_TYPE_NOTIF_YANG>.

=back

=head1 ACCESSORS

=head2 operation_name

The unqualified operation name (e.g. C<'get-config'>).

=head2 operation_module

The L<YANG::XS::Module> the operation is defined in.

=head2 is_request

True for RPC/action requests and notifications; false for replies.

=head2 is_reply

True iff the operation was parsed as a reply.

=head1 BUILDING A REPLY

=head2 build_reply

    my $reply = $rpc->build_reply({ data => $output_hashref });

Constructs a reply whose output parameters are validated against the
corresponding C<output> subtree of the request's schema. The reply shares
the request's context and can be serialised like any other
L<YANG::XS::Data>.

=head1 SEE ALSO

L<YANG::XS::Data>, L<YANG::XS>,
L<libyang parser_data.h|https://netopeer.liberouter.org/doc/libyang/master/html/parser__data_8h.html>.

=cut
