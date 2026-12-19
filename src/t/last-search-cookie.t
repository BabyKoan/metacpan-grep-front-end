use v5.036;

BEGIN {
    use FindBin;
    unshift @INC, $FindBin::Bin . "/lib";
}

use Test::Grep::MetaCPAN;

use grepcpan;
use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;
use URI::Escape qw(uri_unescape);
use Plack::Test;
use HTTP::Request::Common;

# The recent-searches cookie holds one "q=...&qd=..." entry per search. Dancer2
# unescapes a cookie value on read and keeps only what comes before the first
# "&", so an entry with any filter was cut short and every later entry lost: the
# panel showed one search, never a history. The app now escapes the whole value,
# so no separator ever reaches the wire.

my $conf  = grepcpan::config()->{'grepcpan'};
my $name  = $conf->{'cookie'}{'history_name'};
my $count = $conf->{'cookie'}{'history_size'};
my $rules = $conf->{'default_ignore_files'};

my $test = Plack::Test->create( grepcpan->to_app );

# $jar is what a browser sends back: the value as it stands in Set-Cookie.
sub search ( $query, $jar ) {
    my @headers = defined $jar ? ( Cookie => "$name=$jar" ) : ();
    my $res     = $test->request( GET "/search?$query", @headers );
    ok $res->is_success, "[GET /search?$query] successful"
        or explain $res->content;
    return $res;
}

sub jar_of ($res) {
    for my $set ( $res->header('Set-Cookie') ) {
        return $1 if $set =~ /\A\Q$name\E=([^;]*)/;
    }
    return;
}

# One level of escaping comes off with Dancer2's own unescaping, the other is
# the app's, so both are undone to read the entries back.
sub history_of ($res) {
    my $jar = jar_of($res);
    return [] unless defined $jar;
    return [ split /\|\|/, uri_unescape uri_unescape $jar ];
}

# --- a filter no longer truncates the history -----------------------------

my $jar;
for my $n ( 1 .. 6 ) {
    $jar = jar_of( search( "q=Mojo%20$n&default-excludes=1", $jar ) ) // $jar;
}
is [ map { /q=(Mojo%20\d+)/ ? $1 : () }
        @{ history_of( search( "q=Mojo%207&default-excludes=1", $jar ) ) } ],
    [ map {"Mojo%20$_"} reverse 1 .. 7 ],
    'every search of the history survives, newest first';

# --- the default ignore list is referenced, not repeated ------------------

my $history = history_of( search( "q=Mojo&default-excludes=1", $jar ) );
my $repeats = () = join( '||', @{$history} ) =~ /\Q$rules\E/g;
is $repeats, 0, 'no entry carries the default ignore list';
like $history->[0], qr/default-excludes=1/,
    'an entry names the flag instead of repeating the list';

# --- a custom ignore list is still kept in full ---------------------------

$history = history_of( search( "q=Mojo&qifl=%2A.pod", $jar ) );
like $history->[0], qr/qifl=%2A\.pod/, 'a custom ignore list is kept';

# --- the cookie stays inside the limit browsers put on it -----------------

# The queries here are long enough that 20 of them are well over 4 KB, so the
# test only passes if the oldest entries were dropped.
my $long = 'Mojo' . ( '%20search' x 25 );
my $big;
for my $n ( 1 .. $count ) {
    $big = jar_of( search( "q=$long%20$n&default-excludes=1", $big ) )
        // $big;
}
my $kept = history_of( search( "q=$long%20last&default-excludes=1", $big ) );
my $bytes
    = length jar_of( search( "q=$long%20last2&default-excludes=1", $big ) )
    // '';
note "history cookie: $bytes bytes, "
    . scalar @{$kept}
    . " of $count entries";
cmp_ok( $bytes, '<', 4096,
    'a history of long searches stays inside the 4 KB browsers put on a cookie'
);
ok scalar @{$kept} < $count,
    'the oldest entries gave way, not the whole cookie';

# --- a cookie with broken bytes is answered, not fatal ---------------------

is scalar( search( "q=Mojo", "$name=\xFF\xFE||q=previous" ) )->code, 200,
    'a cookie with invalid UTF-8 still returns the page';

done_testing;
