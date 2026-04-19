# YANG::XS

Perl bindings for [libyang3](https://github.com/CESNET/libyang) — load YANG
schema modules, parse and validate data against them, and round-trip data
trees between XML, JSON, and idiomatic Perl hashrefs.

This project was built with significant help from LLMs. Treat the code as
any other open-source dependency — read it, test it against your data,
and file issues if the behaviour surprises you.

## Installation

```sh
# NOTE: Not on CPAN yet
cpanm YANG::XS
```

or, from a checkout:

```sh
perl Makefile.PL
make
make install
```

libyang 3.x development headers are required; the build uses `pkg-config
libyang` to discover flags.

## Quick start

```perl
use YANG::XS qw(:all EMPTY);
use JSON::PP ();

# 1. Build a context and load the modules you care about.
my $ctx = YANG::XS::Context->new(
    search_paths => ['./yang', '/usr/share/yang/modules'],
    options      => LY_CTX_NO_YANGLIBRARY,
);
$ctx->load_module('ietf-interfaces');
$ctx->load_module('ietf-ip');

# 2. Parse + validate JSON in one call.
my $data = YANG::XS::Data->from_json_file($ctx, 'config.json',
    parse_options    => LYD_PARSE_STRICT,
    validate_options => LYD_VALIDATE_NO_STATE,
);

# 3. Convert to a Perl hashref. Leaves are coerced to native types.
my $perl = $data->to_hashref;

# 4. Emit as XML or JSON.
print $data->to_xml(pretty => 1);
```

## What you can do

### Load schemas

A context is a libyang schema registry. Create one (or many — there's no
singleton), add search paths, and load modules:

```perl
my $ctx = YANG::XS::Context->new(search_paths => ['./yang']);

$ctx->load_module('ietf-interfaces');                       # latest revision
$ctx->load_module('ietf-interfaces', '2018-02-20');         # specific
$ctx->load_module('ietf-interfaces', undef, ['if-mib']);    # with features

$ctx->parse_module_file('/path/to/module.yang');
```

### Parse data

```perl
my $data = YANG::XS::Data->from_xml($ctx, $xml_string);
my $data = YANG::XS::Data->from_json($ctx, $json_string);
my $data = YANG::XS::Data->from_xml_file($ctx, $path);
my $data = YANG::XS::Data->from_json_file($ctx, $path);
my $data = YANG::XS::Data->from_hashref($ctx, \%perl_data);
```

By default each call parses *and* validates. Pass `validate => 0` or set
`LYD_PARSE_ONLY` in `parse_options` to skip validation.

### The canonical Perl representation

YANG data as Perl data is a hashref keyed by RFC 7951–style node names.
Top-level (and cross-module) keys use `module:node`; same-module
descendants use the bare name.

```perl
use YANG::XS qw(EMPTY);
use JSON::PP ();
use Math::BigInt;

my $data = YANG::XS::Data->from_hashref($ctx, {
    'ietf-interfaces:interfaces' => {
        interface => [
            {
                name    => 'lo',
                type    => 'iana-if-type:softwareLoopback',
                enabled => JSON::PP::true(),
                'ietf-ip:ipv4' => {
                    address => [
                        { ip => '127.0.0.1', 'prefix-length' => 8 },
                    ],
                },
            },
            {
                name    => 'eth0',
                type    => 'iana-if-type:ethernetCsmacd',
                enabled => JSON::PP::true(),
                'example:link-up' => EMPTY,   # empty-typed leaf
            },
        ],
    },
});
```

Every leaf round-trips through a fixed type mapping:

| YANG type | Perl representation |
|---|---|
| `int8`…`uint32` | native Perl integer |
| `int64`, `uint64` | `Math::BigInt` |
| `decimal64` | `Math::BigFloat` |
| `boolean` | `JSON::PP::true` / `JSON::PP::false` |
| `empty` | `YANG::XS::Empty` singleton (exported as `EMPTY`) |
| `string`, `enumeration`, `identityref`, `binary`, `leafref`, `instance-identifier` | Perl string |
| `bits` | arrayref of bit-name strings |

Input accepts either the canonical string form or the coerced form; output
always uses the coerced form.

### Serialise

```perl
my $xml  = $data->to_xml(pretty => 1);
my $json = $data->to_json(with_defaults => 'explicit');

$data->to_xml_file('/tmp/config.xml');
$data->to_json_file('/tmp/config.json', pretty => 1);

my $perl = $data->to_hashref;
```

### Walk and search

```perl
for my $child ($data->children) {
    printf "%s — %s\n", $child->path, $child->schema_node->{name};
}

my $node = $data->find_path('/ietf-interfaces:interfaces/interface[name="eth0"]');
my @set  = $data->find_xpath('/ietf-interfaces:interfaces/interface');

print $node->value;      # coerced per the table above
print $node->raw_value;  # the canonical YANG string form libyang stores
```

### Validate without constructing

```perl
if ($ctx->check_json($json, validate_options => LYD_VALIDATE_NO_STATE)) {
    # data is valid
} else {
    warn $_ for $ctx->last_errors;    # every YANG::XS::Error from the call
}
```

Also available: `check_xml`, `check_xml_file`, `check_json_file`,
`check_hashref`.

### Compare and merge

```perl
my $diff = $old->diff($new);     # returns a YANG::XS::Data diff tree, or undef
$old->merge($new);               # merges $new into $old in place
```

## Error handling

Every method that returns a value throws `YANG::XS::Error` on failure.
Errors stringify naturally and carry the libyang code, message, path, and
line:

```perl
use Try::Tiny;

try {
    YANG::XS::Data->from_xml($ctx, $xml);
} catch {
    if (ref $_ && $_->isa('YANG::XS::Error')) {
        warn "failed at ", $_->path // '(root)', ": ", $_->message;

        # When a single operation produced several errors, fetch them all:
        warn "  also: $_" for $ctx->last_errors;
    } else {
        die $_;
    }
};
```

`check_*` and `is_valid` are the boolean-returning alternatives — they
never die, and `$ctx->last_errors` holds the full list afterwards.

## Threading

libyang contexts are safe for concurrent reads but not concurrent
modification, and YANG::XS does not wrap them with a mutex. If you need
to use a context from multiple threads, serialise mutating operations
yourself.

## Building and testing from source

Requirements:

* Perl 5.20 or newer
* libyang 3.x with headers and `pkg-config` metadata
* `JSON::PP`, `Math::BigInt`, `Math::BigFloat`

```sh
perl Makefile.PL
make
prove -l -b t/
```

## License

Same terms as Perl itself.
