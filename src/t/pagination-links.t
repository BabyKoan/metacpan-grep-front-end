use strict;
use warnings;

use Test2::Bundle::Extended;
use Test2::Plugin::NoWarnings;

use FindBin qw($Bin);
use Template;
use URI;

# Render _pagination.tt and decode each href the way a browser does: every link must keep the
# search query. The URL plugin already writes "&amp;" between parameters, so a second
# html filter turned it into "&amp;amp;" and page 2 lost the query.
my $tt = Template->new(
    INCLUDE_PATH => "$Bin/../views",
    START_TAG    => quotemeta('<%'),
    END_TAG      => quotemeta('%>'),
    ANYCASE      => 1,
) or die Template->error;

my $search = q{Mojo::Base "><svg onload=alert()>};

sub render_pager {
    my ( $page, $page_count ) = @_;

    my $out = '';
    $tt->process(
        'main/_pagination.tt',
        {
            page   => $page,
            search => $search,
            qft    => '*.pm, *.t',
            qd     => '',
            query  => {
                results    => [1],
                page_count => $page_count,

                # the old pager divided this distro count by a hardcoded 30
                match => { distros => 1000 },
            },
        },
        \$out,
    ) or die $tt->error;

    my @numbered = $out =~ m{<a href="/search\?[^"]*"[^>]*>(\d+)</a>}g;
    my ($previous)
        = $out
        =~ m{<a href="/search\?[^"]*?p=(\d+)[^"]*"[^>]*aria-label="Previous pages"};
    my ($next)
        = $out
        =~ m{<a href="/search\?[^"]*?p=(\d+)[^"]*"[^>]*aria-label="Next pages"};
    my ($current)
        = $out
        =~ m{<a href="/search\?[^"]*"[^>]*aria-current="page"[^>]*>(\d+)</a>};

    return {
        html     => $out,
        numbered => \@numbered,
        previous => $previous,
        next     => $next,
        current  => $current,
        hrefs    => [ $out =~ m{href="(/search\?[^"]*)"}g ],
    };
}

# Every link keeps the query, and nothing is escaped twice.
{
    my $pager = render_pager( 12, 100 );

    ok $pager->{hrefs}->@* >= 3, 'pagination renders page links';

    unlike $pager->{html}, qr/&amp;amp;/, 'no double-escaped ampersand';
    unlike $pager->{html}, qr/<svg/,      'the query is not emitted raw';

    for my $href ( $pager->{hrefs}->@* ) {
        ( my $decoded = $href ) =~ s/&amp;/&/g;
        my %param = URI->new($decoded)->query_form;
        is $param{q},   $search,     "$decoded keeps the search query";
        is $param{qft}, '*.pm, *.t', "$decoded keeps the file filter";
        like $param{p}, qr/\A\d+\z/, "$decoded has a page number";
    }
}

# A window holds ten pages and starts where the current page belongs.
my @windows = (
    [ 1,  [ 1 .. 10 ] ],
    [ 10, [ 1 .. 10 ] ],
    [ 11, [ 11 .. 20 ] ],
    [ 12, [ 11 .. 20 ] ],
    [ 20, [ 11 .. 20 ] ],
    [ 21, [ 21 .. 30 ] ],
);

for my $case (@windows) {
    my ( $page, $expected ) = @$case;
    my $pager = render_pager( $page, 100 );

    is $pager->{numbered}, $expected,
        "page $page shows the window $expected->[0]-$expected->[-1]";
    is $pager->{current}, $page, "page $page is marked as the current page";
}

# « walks back to the previous window, and is not a link in the first one.
my @previous = (
    [ 1,  undef ],
    [ 10, undef ],
    [ 11, 1 ],

    # from the 21-30 window, « goes back to the start of the 11-20 window
    [ 25, 11 ],
);

for my $case (@previous) {
    my ( $page, $expected ) = @$case;
    is render_pager( $page, 100 )->{previous}, $expected,
        "page $page « points at "
        . (
        defined $expected
        ? "page $expected"
        : 'no page: it is the first window'
        );
}

# page_count is the last page: the window stops there and » is not a link.
{
    my $pager = render_pager( 11, 13 );

    is $pager->{numbered}, [ 11, 12, 13 ], 'the window stops at page_count';
    is $pager->{next},     undef, '» is not a link on the last window';

    is render_pager( 11, 100 )->{next}, 21, '» points at the next window';
}

done_testing;
