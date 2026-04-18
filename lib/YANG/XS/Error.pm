package YANG::XS::Error;
use strict;
use warnings;

our $VERSION = '0.01';

use overload
    '""'     => \&as_string,
    'bool'   => sub { 1 },
    fallback => 1;

sub new {
    my ($class, %args) = @_;
    my $self = {
        code       => $args{code}       // 0,
        message    => $args{message}    // '(no message)',
        path       => $args{path},
        apptag     => $args{apptag},
        line       => $args{line},
        validation => $args{validation} // 0,
        level      => $args{level},
    };
    return bless $self, $class;
}

sub code       { $_[0]->{code}       }
sub message    { $_[0]->{message}    }
sub path       { $_[0]->{path}       }
sub apptag     { $_[0]->{apptag}     }
sub line       { $_[0]->{line}       }
sub validation { $_[0]->{validation} }
sub level      { $_[0]->{level}      }

sub as_string {
    my ($self) = @_;
    my $s = $self->{message};
    $s .= " (path: $self->{path})"   if defined $self->{path} && length $self->{path};
    $s .= " (line $self->{line})"    if defined $self->{line} && $self->{line};
    $s .= " [app-tag: $self->{apptag}]" if defined $self->{apptag} && length $self->{apptag};
    return $s . "\n";
}

sub throw {
    my ($class, %args) = @_;
    die $class->new(%args);
}

1;

__END__

=head1 NAME

YANG::XS::Error - structured exception thrown by YANG::XS

=head1 SYNOPSIS

    use Try::Tiny;

    try {
        my $data = YANG::XS::Data->from_xml($ctx, $xml);
    } catch {
        if (ref $_ && $_->isa('YANG::XS::Error')) {
            warn "YANG failure: ",     $_->message;
            warn "  path: ",           $_->path // '(none)';
            warn "  validation code: ",$_->validation;

            # Full chain of errors from the same operation:
            warn $_ for $ctx->last_errors;
        } else {
            die $_;
        }
    };

=head1 DESCRIPTION

Every method in YANG::XS that is documented as "dies on failure" throws a
C<YANG::XS::Error> object. Stringification is overloaded so the usual
idioms — C<warn $@>, C<< die "$err" >>, logging frameworks — all give a
readable message including path and line.

On the libyang side each error maps to a
L<C<struct ly_err_item>|https://netopeer.liberouter.org/doc/libyang/master/html/structly__err__item.html>
entry accumulated on the context's error chain (see
L<"ERROR STORAGE"|/"ERROR STORAGE">).

=head1 ACCESSORS

=head2 code

Returns the C<LY_ERR> numeric code, e.g. C<LY_EVALID> or C<LY_ENOTFOUND>.
Compare against constants from L<YANG::XS::Constants>.

=head2 message

Human-readable message from libyang (the C<msg> field of C<ly_err_item>).

=head2 path

XPath-style data path (C<data_path>) or, if that is not available, the schema
path (C<schema_path>) where the error occurred. C<undef> if libyang did not
provide one.

=head2 apptag

The YANG C<error-app-tag> value if one was attached to the failing constraint.
C<undef> otherwise.

=head2 line

1-based input line number (when the error came from parsing an XML/JSON
string); C<undef> when not applicable.

=head2 validation

The C<LY_VECODE> validation sub-code. Non-zero only when C<< code ==
LY_EVALID >>.

=head2 level

The libyang log level of the record (typically C<LY_LLERR>).

=head1 STRINGIFICATION

An error stringifies to:

    "<message> (path: <path>) (line <n>) [app-tag: <tag>]\n"

with optional fields omitted when absent.

=head1 ERROR STORAGE

A thrown error carries the most relevant I<single> error. When an operation
produces multiple errors (for example, a validation pass that fails multiple
constraints), the complete list is retained on the context and can be fetched
via C<< $ctx->last_errors >>. See L<YANG::XS/"Error handling">.

=head1 CONSTRUCTOR

=head2 new(%fields)

Accepts any of the accessor names above as keyword arguments. Normally
constructed by XS code — users rarely need to call this directly.

=head2 throw(%fields)

Convenience: C<< die __PACKAGE__->new(@_) >>.

=head1 SEE ALSO

L<YANG::XS::Context/last_errors>, L<YANG::XS::Constants>.

=cut
