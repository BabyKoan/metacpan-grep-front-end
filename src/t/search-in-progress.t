use strict;
use warnings;

use Test2::Bundle::Extended;
use Test2::Plugin::NoWarnings;

use FindBin qw($Bin);
use Template;

# The in-progress notice carries the hooks grepcpan.js needs to refresh the page;
# a finished search carries none, so the refresh stops.
my $tt = Template->new(
    INCLUDE_PATH => "$Bin/../views",
    START_TAG    => quotemeta('<%'),
    END_TAG      => quotemeta('%>'),
    ANYCASE      => 1,
) or die Template->error;

sub render {
    my ($query) = @_;
    my $out = '';
    $tt->process(
        '_display.tt',
        {
            subview    => 'show-ls',
            show_sumup => 1,
            search     => 'foo',
            page       => 1,
            query      => {
                match   => { distros => 2, files => 3 },
                results => [],
                %$query,
            },
        },
        \$out
    ) or die $tt->error;
    return $out;
}

my $running = render( { search_in_progress => 1 } );
like $running,
    qr{<p class="gc-notice" role="status" data-search-in-progress>},
    'the in-progress notice asks for a refresh';
like $running, qr{<span data-refresh-countdown aria-live="off">},
    'the countdown is not announced every second';

my $done = render( {} );
unlike $done, qr{data-search-in-progress},
    'a finished search does not refresh';

# every worker slot is taken: no search is running, so nothing to wait for
my $busy
    = render( { is_too_busy => 1, match => { distros => 0, files => 0 } } );
like $busy, qr{class="gc-notice"}, 'a busy server says so';
like $busy, qr{did not start},     'and says the search did not start';
unlike $busy, qr{data-search-in-progress},
    'a busy server does not reload the page';
unlike $busy, qr{search in progress}i,
    'a busy server is not a running search';

done_testing;
