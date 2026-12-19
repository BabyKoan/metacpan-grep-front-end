use strict;
use warnings;

use Test2::Bundle::Extended;
use Test2::Plugin::NoWarnings;

use FindBin qw($Bin);
use Template;
use URI::Escape ();

# Render show-search.tt with a file name that carries characters a URL reserves.
# The link out to metacpan.org escaped it with TT's `url` filter, which lets `&`,
# `=`, `?` and `+` through untouched, so a file named `lib/Foo&x=1.pm` — any CPAN
# author can ship that — appended a parameter to a link the site hands to a
# visitor. `uri` escapes the whole path instead.
my $tt = Template->new(
    INCLUDE_PATH => "$Bin/../views",
    START_TAG    => quotemeta('<%'),
    END_TAG      => quotemeta('%>'),
    ANYCASE      => 1,
) or die Template->error;

my $file = 'lib/Foo &x=1.pm';

my $out = '';
$tt->process(
    'show-search.tt',
    {
        search => 'Mojo',
        qd     => '',
        qft    => '*.pm',
        qci    => 1,
        qifl   => '',
        query  => {
            results => [
                {
                    distro  => 'Mojo-7.3',
                    version => '7.3',
                    files   => [ { file => $file } ],
                    matches => [
                        {
                            file   => $file,
                            blocks => [
                                {
                                    code       => "my \$x = 1;\n",
                                    start_at   => 3,
                                    matchlines => [4],
                                },
                            ],
                        },
                    ],
                },
            ],
        },
    },
    \$out,
) or die $tt->error;

my ($source_link)
    = $out =~ m{href="(https://metacpan\.org/release/[^"]*/source/[^"]*)"};
ok $source_link, 'the view links to the file on metacpan.org';

( my $link = $source_link )
    =~ s{&amp;}{&}g;    # what the browser puts on the wire

unlike $link, qr{&x=1}, 'the file name cannot add a parameter to the link';
like $link,   qr{%26x%3D1}, 'the reserved characters are percent-encoded';

# The in-site link has to come back with the same file it left with.
my ($file_link) = $out =~ m{href="(/search\?[^"]*?&amp;f=[^"]*)"};
ok $file_link, 'the view links back to a grep of this file';

my ($f) = $file_link =~ m{&amp;f=([^&]*)};
is URI::Escape::uri_unescape($f), $file,
    'the link comes back with the same file name';

done_testing;
