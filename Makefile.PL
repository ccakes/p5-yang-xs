use strict;
use warnings;
use ExtUtils::MakeMaker;
use Config;

sub pkg_config {
    my ($flag) = @_;
    my $cmd = "pkg-config $flag libyang";
    my $out = `$cmd`;
    if ($? != 0) {
        die "pkg-config failed for libyang (exit $?). Is libyang3 installed and in PKG_CONFIG_PATH?\n";
    }
    chomp $out;
    return $out;
}

my $libs    = pkg_config('--libs');
my $cflags  = pkg_config('--cflags');
my $version = pkg_config('--modversion');
(my $major) = $version =~ /^(\d+)/;
if (!defined $major || $major < 3) {
    die "YANG::XS requires libyang >= 3.x, found $version\n";
}

WriteMakefile(
    NAME             => 'YANG::XS',
    VERSION_FROM     => 'lib/YANG/XS.pm',
    ABSTRACT         => 'Perl bindings for libyang3',
    AUTHOR           => 'YANG::XS Authors',
    LICENSE          => 'perl_5',
    MIN_PERL_VERSION => '5.020',

    LIBS   => [ $libs ],
    INC    => $cflags,
    OBJECT => '$(O_FILES)',
    XS     => { 'XS.xs' => 'XS.c' },
    C      => [ 'XS.c' ],
    TYPEMAPS => [ 'typemap' ],

    CCFLAGS => ($Config{ccflags} || '') . ' -Wall',

    PREREQ_PM => {
        'JSON::PP'      => '4.00',
        'Math::BigInt'  => '1.999',
        'Math::BigFloat'=> '1.999',
        'Exporter'      => '5.70',
        'Scalar::Util'  => '1.50',
    },

    TEST_REQUIRES => {
        'Test2::V0'       => '0.000145',
        'Test::Exception' => '0.43',
    },

    META_MERGE => {
        'meta-spec' => { version => 2 },
        resources   => {
            repository => {
                type => 'git',
                url  => 'https://example.invalid/p5-yang-xs.git',
                web  => 'https://example.invalid/p5-yang-xs',
            },
        },
        prereqs => {
            configure => {
                requires => {
                    'ExtUtils::MakeMaker' => '7.00',
                },
            },
        },
    },

    dist  => { COMPRESS => 'gzip -9f', SUFFIX => 'gz' },
    clean => { FILES    => 'YANG-XS-* *.bak' },
);
