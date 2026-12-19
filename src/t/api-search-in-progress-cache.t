use strict;
use warnings;

BEGIN {
    use FindBin;
    unshift @INC, $FindBin::Bin . "/lib";
}

use Test::Grep::MetaCPAN;

use grepcpan;
use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Plack::Test;
use HTTP::Request::Common;

# /api/search answers a search that is still running with search_in_progress,
# and api.tt tells the client to ask again a little later. Handing that first
# answer to a browser or a CDN for an hour lets the cache answer the retry with
# the same unfinished search, so the client never sees the real result.

my $search_in_progress = 1;
{
    no warnings 'redefine';
    *GrepCpan::Grep::do_search = sub {
        return {
            is_incomplete      => 0,
            search_in_progress => $search_in_progress,
            match              => { distros => 2, files => 3 },
            adjusted_request   => {},
            results            => [],
            time_elapsed       => '0.001',
            is_a_known_distro  => 0,
            version            => 'test',
        };
    };
}

my $test = Plack::Test->create( grepcpan->to_app );

$search_in_progress = 1;
my $running = $test->request( GET '/api/search?q=package' );
ok $running->is_success,
    '[GET /api/search while the search is running] successful';
is $running->header('Cache-Control'), 'no-store',
    'an unfinished search is not cached'
    or diag( explain( $running->headers->as_string ) );
ok !defined $running->header('Surrogate-Control'),
    'and it is not offered to a CDN either';

$search_in_progress = 0;
my $finished = $test->request( GET '/api/search?q=package' );
ok $finished->is_success,
    '[GET /api/search once the search is done] successful';
like $finished->header('Cache-Control'), qr{max-age=},
    'a finished search keeps its cache headers'
    or diag( explain( $finished->headers->as_string ) );
like $finished->header('Surrogate-Control'), qr{max-age=},
    'including the one for the CDN';

done_testing;
