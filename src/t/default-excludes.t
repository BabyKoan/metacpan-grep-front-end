use strict;
use warnings;

BEGIN {
    use FindBin;
    unshift @INC, $FindBin::Bin . "/lib";
}

use Test::Grep::MetaCPAN;

use grepcpan;
use GrepCpan::Grep ();
use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Plack::Test;
use HTTP::Request::Common;
use JSON::MaybeXS ();

# default-excludes=1 opts into the common exclude rules; nothing else does

my $rules = grepcpan::config()->{'grepcpan'}->{'default_ignore_files'};
ok length $rules, 'config.yml holds default_ignore_files';

my $test = Plack::Test->create( grepcpan->to_app );

# grepcpan.js reads the rules off the rendered form, so the page carrying
# exactly what config.yml holds is the whole contract between the two.
for my $route ( '/', '/search?q=Mojo' ) {
    my $res = $test->request( GET $route );
    ok $res->is_success, "[GET $route] successful";
    like $res->content,
        qr{id="search-form"[^>]*data-default-ignore-list="\Q$rules\E"},
        "the form on $route hands the rules to grepcpan.js";
}

# every entry of the default exclude list reaches git as a rule
{
    my @entries = split /\s*,\s*/, $rules;
    my $grep
        = GrepCpan::Grep->new( config => grepcpan::config()->{'grepcpan'} );
    is scalar $grep->_parse_ignore_files($rules)->@*, scalar @entries,
        'no default exclude rule is dropped';
    is [ grep {m{\?}} @entries ], [],
        'no entry uses a regex ? (git reads ? as one character)';
}

my $files_for = sub {
    my ($query) = @_;
    my $res = $test->request( GET "/api/search?q=Mojo&qd=Mojo-ACME$query" );
    ok $res->is_success, "[GET /api/search ...$query] successful";
    my $json = JSON::MaybeXS::decode_json( $res->content );
    return [ map { $_->{files}->@* } $json->{results}->@* ];
};

my $excluded
    = qr{^(?:META\.|Build\.PL$|t/|cpanfile|README$|Changes$|MANIFEST)};

my $files = $files_for->('');
ok scalar( grep { $_ =~ $excluded } @$files ),
    'an API call without default-excludes keeps every file'
    or diag explain $files;

$files = $files_for->('&default-excludes=1');
ok scalar @$files, 'default-excludes=1 still finds files';
is [ grep { $_ =~ $excluded } @$files ], [],
    'default-excludes=1 drops the common exclude rules';

$files = $files_for->('&default-excludes=1&qifl=*.pm');
ok scalar( grep { $_ eq 'README' } @$files ),
    'an explicit qifl wins over default-excludes'
    or diag explain $files;

{
    my $res = $test->request(
        GET '/search?q=Mojo&qd=Mojo-ACME&default-excludes=on' );
    ok $res->is_success, '[GET /search with the checkbox, no JS] successful';
    like $res->content, qr{name="qifl"[^>]+value="\*\.PL, /t/\*},
        'the form shows the rules that were applied';
}

done_testing;
