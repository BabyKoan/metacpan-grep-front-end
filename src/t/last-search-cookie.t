use strict;
use warnings;

BEGIN {
    use FindBin;
    unshift @INC, $FindBin::Bin . "/lib";
}

use Test::Grep::MetaCPAN;

use grepcpan;
use Test2::Bundle::Extended;
use Plack::Test;
use HTTP::Request::Common;

# "Your recent searches" lives in a cookie the browser owns. Dancer2 reads a
# cookie value percent-decoded and then splits it on '&', which is exactly the
# separator an entry uses between its filters — so the value we store has to be
# escaped one level above Dancer2's own, or every entry is cut at its first '&'.

my $test = Plack::Test->create( grepcpan->to_app );

sub lastsearch_of {
    my ($res) = @_;
    my @headers = $res->header('Set-Cookie');
    for my $header (@headers) {
        return $1 if $header =~ m{(?:^|,\s*)lastsearch=([^;]*)};
    }
    return undef;
}

sub recent_searches_of {
    my ($res) = @_;
    my ($nav) = $res->content =~ m{(<nav class="gc-recent".*?</nav>)}s;
    return $nav // '';
}

# 1. a cookie that is not UTF-8 text must not break the search page
{
    my $res = $test->request(
        GET '/search?q=Mojo',
        Cookie => 'lastsearch=%FF%FE',    # bytes no UTF-8 decoder can read
    );
    is $res->code, 200,
        'a lastsearch cookie we cannot read still answers the search'
        or diag $res->status_line;
    like $res->content, qr/name="q"/, 'the search form is rendered';
}

# 2. a cookie written by an older version: one plain, non-ASCII search term
{
    my $res = $test->request(
        GET '/search?q=Mojo',
        Cookie => 'lastsearch=caf%C3%A9',    # "café", UTF-8 percent-encoded
    );
    is $res->code, 200, 'a legacy non-ASCII cookie is accepted';
    like recent_searches_of($res), qr{>caf\xC3\xA9</a>},
        'the legacy term is shown as café, not as mojibake';

    my $again = $test->request( GET '/search?q=perl',
        Cookie => 'lastsearch=' . ( lastsearch_of($res) // '' ) );
    like recent_searches_of($again), qr{>caf\xC3\xA9</a>},
        'café still reads back as café after one round trip through the cookie';
}

# 3. the filters of a search have to survive the cookie they are stored in
{
    my $filtered = $test->request( GET '/search?q=Mojo&qd=Mojo-ACME' );
    is $filtered->code, 200, 'a filtered search is answered';

    my $res = $test->request( GET '/search?q=perl',
        Cookie => 'lastsearch=' . ( lastsearch_of($filtered) // '' ) );
    like recent_searches_of($res), qr/qd=Mojo-ACME/,
        'the distro filter is still attached to the recent search'
        or diag recent_searches_of($res);
}

# 4. and so do several searches, each with its own filters
{
    my $res = $test->request( GET '/search?q=Mojo&qd=Mojo-ACME' );
    $res = $test->request( GET '/search?q=URI&qft=*.pm',
        Cookie => 'lastsearch=' . ( lastsearch_of($res) // '' ) );
    my $nav = recent_searches_of($res);
    like $nav, qr/qd=Mojo-ACME/, 'the first search is listed with its distro';
    like $nav, qr/qft=/, 'the second search is listed with its filetype';
}

# 5. a non-ASCII search, read back from the cookie, must not turn into mojibake
{
    my $first = $test->request( GET '/search?q=h%C3%A9llo&qft=%2A.pm' );
    is $first->code, 200, 'a non-ASCII search is answered';

    my $res = $test->request( GET '/search?q=perl',
        Cookie => 'lastsearch=' . ( lastsearch_of($first) // '' ) );
    like recent_searches_of($res), qr{>h\xC3\xA9llo</a>},
        'the previous search is still listed as héllo'
        or diag recent_searches_of($res);
}

# 6. the history has to fit in one cookie, or the browser drops the whole thing
{
    ok length grepcpan::config()->{'grepcpan'}->{'default_ignore_files'},
        'config.yml holds the default exclude rules';

    my ( $cookie, $wire_bytes, $entries ) = ( '', 0, 0 );
    for my $i ( 1 .. 25 ) {
        my $res
            = $test->request(
            GET "/search?q=Query$i&qft=%2A.pm&default-excludes=on",
            ( $cookie ? ( Cookie => $cookie ) : () ) );
        my ($value)
            = map { /lastsearch=([^;]*)/ ? $1 : () }
            $res->header('Set-Cookie');
        $wire_bytes = length( $value // '' );
        $cookie     = 'lastsearch=' . ( $value // '' );
        my ($nav) = $res->content =~ m{(<nav class="gc-recent".*?</nav>)}s;
        $entries = () = ( $nav // '' ) =~ m{<li>}g;
    }

    cmp_ok $wire_bytes, '<', 4096,
        "the cookie fits the ~4 kB a browser accepts (got $wire_bytes bytes)"
        or diag "cookie: $cookie";
    cmp_ok $entries, '>', 1,
        "and it still lists several recent searches (got $entries)";
}

done_testing;
