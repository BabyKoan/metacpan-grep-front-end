use strict;
use warnings;

BEGIN {
    use FindBin;
    unshift @INC, $FindBin::Bin . "/lib";
}

use Test::Grep::MetaCPAN;

use grepcpan;
use Test2::Bundle::Extended;
use Test2::Plugin::NoWarnings;
use Plack::Test;
use HTTP::Request::Common;
use JSON::MaybeXS ();

# an empty query answers at once on both routes, without a git grep
my $test = Plack::Test->create( grepcpan->to_app );

for my $q ( '', '%20%20' ) {
    my $res = $test->request( GET "/search?q=$q" );
    ok $res->is_success, "[GET /search?q=$q] successful";
    like $res->content, qr{Found <b>0</b> distributions},
        "[GET /search?q=$q] reports no match";

    $res = $test->request( GET "/api/search?q=$q" );
    ok $res->is_success, "[GET /api/search?q=$q] successful";
    my $json = JSON::MaybeXS::decode_json( $res->content );
    is $json->{results}, [], "[GET /api/search?q=$q] has no results";
    is $json->{search_in_progress}, 0,
        "[GET /api/search?q=$q] is not in progress";
    is $json->{page_count}, 1, "[GET /api/search?q=$q] has one page";
}

# p is a page number or it is page 1. A non-numeric page reached the pager as a
# string, and a warning is fatal with warnings: 1, so those requests were a 500.
for my $p ( 'abc', '-1', '6abc', '', '2' ) {
    my $res = $test->request( GET "/search?q=&p=$p" );
    ok $res->is_success, "[GET /search?q=&p=$p] successful";

    $res = $test->request( GET "/api/search?q=&p=$p" );
    ok $res->is_success, "[GET /api/search?q=&p=$p] successful";
    is JSON::MaybeXS::decode_json( $res->content )->{page_count}, 1,
        "[GET /api/search?q=&p=$p] has one page";
}

done_testing;
