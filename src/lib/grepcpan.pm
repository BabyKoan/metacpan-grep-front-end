package grepcpan;    # the dancer app

# smoke one more time
use Dancer2;
use Dancer2::Serializer::JSON;
use Encode;

use GrepCpan::Grep ();

use GrepCpan::std;

use URI::Escape qw(uri_escape uri_escape_utf8 uri_unescape);
use utf8;

our $VERSION = '1.01';

my $Config = config()->{'grepcpan'};

# patch the LD_LIBRARY_PATH to load libpcre
if ( $Config->{'ENV'} && $Config->{'ENV'}{'LD_LIBRARY_PATH'} ) {
    $ENV{'LD_LIBRARY_PATH'} = $Config->{'ENV'}{'LD_LIBRARY_PATH'};
}

my $grep = GrepCpan::Grep->new( config => $Config );
$grep->cache();    # create and cleanup cache directory at startup

# Enforced: scripts come from the site and the CDN (Prism), everything else from the site only.
my $CSP = join '; ',
    q{default-src 'self'},
    q{script-src 'self' https://cdn.jsdelivr.net},
    q{style-src 'self'},
    q{font-src 'self'},
    q{img-src 'self' data:},
    q{connect-src 'self'},
    q{object-src 'none'},
    q{base-uri 'self'},
    q{form-action 'self'},
    q{frame-ancestors 'self'};

# Security headers on every response; X-Frame-Options covers browsers without frame-ancestors.
my %SECURITY_HEADERS = (
    'Content-Security-Policy' => $CSP,
    'X-Frame-Options'         => 'SAMEORIGIN',
    'X-Content-Type-Options'  => 'nosniff',
    'Referrer-Policy'         => 'strict-origin-when-cross-origin',
    'Permissions-Policy'      => 'geolocation=(), microphone=(), camera=()',
    'X-Permitted-Cross-Domain-Policies' => 'none',
);

hook after => sub ($response) {
    $response->header( $_ => $SECURITY_HEADERS{$_} )
        for keys %SECURITY_HEADERS;
};

my $COOKIE_LAST_SEARCH = $Config->{'cookie'}->{'history_name'}
    or die "missing cookie:history entry";

# The common exclude rules live here, in config.yml, and nowhere else: the
# search form renders them for grepcpan.js, which holds no copy of its own.
my $DEFAULT_IGNORE_FILES = $Config->{'default_ignore_files'};

# The recent-searches cookie holds one "q=...&qd=..." entry per search, joined
# by "||". Dancer2 unescapes the value on read and keeps only what comes before
# the first "&", so the whole history is percent-escaped here and unescaped
# again below: only [A-Za-z0-9] ever reaches the wire.
my $HISTORY_SEPARATOR = q{||};
my $HISTORY_SAFE      = q{^A-Za-z0-9};

# A cookie over this is dropped by the browser without a sign, so the oldest
# entries go first instead of the whole history.
my $HISTORY_MAX_BYTES = 4096;

###
### regular routes
###

get '/' => \&home;

get '/about' => sub {
    _set_cache_headers_for('aboutpage');
    return template 'about' =>
        { 'title' => 'About grep::metacpan', menu => 'about' };
};

get '/faq' => sub {
    _set_cache_headers_for('faqpage');
    return template 'faq' =>
        { 'title' => 'FAQs for grep::metacpan', menu => 'faq' };
};

get '/api' => sub {
    _set_cache_headers_for('apipage');
    return template 'api' =>
        { 'title' => 'APIs how to use grep::metacpan APIs', menu => 'api' };
};

get '/source-code' => sub {
    return template 'source-code' => {
        'title' => 'Source code of grep::metacpan, list of git reposities',
        menu    => 'gh'
    };
};

get '/search' => sub {
    my %i = (    # input
        q    => param('q'),                                 # search query
        qft  => param('qft'),                               # filetype
        qd   => param('qd'),                                # distro
        qls  => param('qls'),                               # only list files
        qifl => _with_default_excludes( param('qifl') ),    # ignore files
    );

    my $qci  = param('qci');                                # case insensitive
    my $page = _page_param();
    my $file = param('f');

    my $query = $grep->do_search(
        search          => $i{'q'},
        page            => $page - 1,
        search_distro   => $i{'qd'},  # filter on a distribution
        search_file     => $file,
        filetype        => $i{'qft'},
        caseinsensitive => $qci,
        list_files      => $i{'qls'}, # not used for now, only impact the view
        ignore_files    => $i{'qifl'},
    );

    my $nopagination = defined $file && length $file ? 1 : 0;
    my $show_sumup   = !$query->{is_a_known_distro}
        ;    #defined $distro && length $distro ? 0 : 1;

    my $template = $i{'qls'} ? 'list-files' : 'search';

    my $alerts = {};

    # check if some of the input parameters are invalid and updated
    if ( my $adjustments = $query->{adjusted_request} ) {
        foreach my $key ( keys $adjustments->%* ) {
            my $adjustment = $adjustments->{$key} // {};
            if ( $adjustment->{error} ) {
                $alerts->{danger} //= '';
                $alerts->{danger} .= $adjustment->{error};
            }
            $i{$key} = $adjustment->{value} if defined $adjustment->{value};
        }
    }

    return template $template => {
        search        => $i{'q'},
        search_distro => $i{'qd'},
        query         => $query,
        page          => $page,
        last_searches => _update_history_cookie(
            {
                q    => $i{'q'},
                qft  => $i{'qft'},
                qd   => $i{'qd'},
                qls  => $i{'qls'},
                qci  => $qci,
                qifl => $i{'qifl'},
            }
        ),
        nopagination     => $nopagination,
        show_sumup       => $show_sumup,
        qft              => $i{'qft'} // '',
        qd               => $i{'qd'}  // '',
        qls              => $i{'qls'},
        qci              => $qci,
        qifl             => $i{'qifl'},
        default_excludes => param('default-excludes') ? 1 : 0,
        alert            => $alerts // {},

        # rendered for grepcpan.js, which holds no copy of the exclude rules
        default_ignore_files => $DEFAULT_IGNORE_FILES,
    };
};

### API routes
get '/api/search' => sub {
    _set_cache_headers_for('apisearch');

    my $q            = param('q');
    my $filetype     = param('qft');
    my $qdistro      = param('qd');
    my $qci          = param('qci');      # case insensitive
    my $page         = _page_param();
    my $file         = param('f');
    my $ignore_files = _with_default_excludes( param('qifl') );

    my $query = $grep->do_search(
        search          => $q,
        page            => $page - 1,
        search_distro   => $qdistro,        # filter on a distribution
        search_file     => $file,
        filetype        => $filetype,
        caseinsensitive => $qci,
        ignore_files    => $ignore_files,
    );

    content_type 'application/json';
    return to_json $query;
};

###
### dummies helpers
###

# default-excludes=1 fills an empty qifl with the common exclude rules of
# config.yml: the checkbox works without JS, and an API call opts in alike.
sub _with_default_excludes ($qifl) {
    return $qifl if defined $qifl && length $qifl;
    return param('default-excludes')
        ? $DEFAULT_IGNORE_FILES
        : $qifl;
}

# p is a page number or it is page 1: a non-numeric p makes the pager's
# arithmetic warn (a 200 plus a warning in the log, as production's warnings: 0
# gives) and shows page 1 with a broken window of page links.
sub _page_param {
    my $page = param('p') || 1;
    return $page =~ m{\A(\d+)\z} ? $1 : 1;
}

sub _update_history_cookie ($params)
{    # and return the human version list in all cases...

    my $raw = uri_unescape( cookie($COOKIE_LAST_SEARCH) // q{} );

    # FB_DEFAULT: a hand-made cookie with broken bytes must not 500 every
    # search page until it expires.
    my $value = Encode::decode( 'UTF-8', $raw, Encode::FB_DEFAULT );

    my @last_searches = split( qr{\Q$HISTORY_SEPARATOR\E}, $value );

    my $search = ref $params eq 'HASH' ? $params->{q} : $params;

    if ( defined $search && length $search ) {

        # build a query string entry with all active filters
        my $entry;
        if ( ref $params eq 'HASH' ) {
            $entry = _build_search_entry($params);
        }
        else {
            $entry = $search;
        }

        # deduplicate by comparing the q param (core search term)
        @last_searches = grep { _extract_q($_) ne $search } @last_searches;
        unshift @last_searches, $entry;    # move it first
        @last_searches = splice( @last_searches, 0,
            $Config->{'cookie'}->{'history_size'} );
        _trim_to_cookie_size( \@last_searches );

        cookie
            $COOKIE_LAST_SEARCH => _encode_history( \@last_searches ),
            expires             => "21 days",
            http_only           => 1,
            same_site           => 'Lax';
    }

    # return structured data for the template
    return [ map { _parse_search_entry($_) } @last_searches ];
}

sub _encode_history ($entries) {
    return uri_escape_utf8( join( $HISTORY_SEPARATOR, @{$entries} ),
        $HISTORY_SAFE );
}

# Keep the newest entries that fit: an over-long cookie is dropped whole. The
# size is measured with Dancer2's own escaping on top, since that is what the
# browser actually receives.
sub _trim_to_cookie_size ($entries) {
    while ( @{$entries} > 1
        && length( uri_escape( _encode_history($entries) ) )
        > $HISTORY_MAX_BYTES )
    {
        pop @{$entries};
    }
    return;
}

sub _build_search_entry ($params) {
    my @parts;
    for my $key (qw(q qd qft qci qls)) {
        my $val = $params->{$key};
        push @parts, "$key=" . uri_escape_utf8($val)
            if defined $val && length $val;
    }

   # The default ignore list is 180+ characters, and it went into every entry.
   # The flag replays it instead, and follows config.yml rather than freezing
   # the rules into a 21-day-old link.
    my $ignore = $params->{qifl};
    if ( defined $ignore && length $ignore ) {
        push @parts, $ignore eq $DEFAULT_IGNORE_FILES
            ? 'default-excludes=1'
            : 'qifl=' . uri_escape_utf8($ignore);
    }

    return join( '&', @parts );
}

sub _extract_q ($entry) {

    # handle both old format (plain string) and new format (query string)
    if ( $entry =~ m{(?:^|&)q=([^&]*)} ) {
        return uri_unescape($1);
    }
    return $entry;    # legacy plain search term
}

sub _parse_search_entry ($entry) {

    # new format: q=foo&qd=Bar&qci=1
    if ( $entry =~ m{(?:^|&)q=} ) {
        my %params;
        for my $pair ( split /&/, $entry ) {
            my ( $k, $v ) = split /=/, $pair, 2;
            $params{$k} = $v if defined $k && defined $v;
        }
        return {
            query_string => $entry,
            display      => uri_unescape( $params{q} // '' ),
        };
    }

    # legacy format: plain search term
    return {
        query_string => "q=$entry",
        display      => $entry,
    };
}

sub home {

    _set_cache_headers_for('homepage');

    template(
        'index' => {
            'title'         => 'grepcpan',
            'cpan_index_at' => $grep->cpan_index_at(),

            default_ignore_files => $DEFAULT_IGNORE_FILES,
        }
    );
}

sub _set_cache_headers_for($key) {

    # for browsers
    response_header( 'Cache-Control' => 'max-age=3600' );

    # for CDN, reverse proxies & co
    response_header(
        'Surrogate-Control' => 'max-age=3600, stale-while-revalidate=60' );
    response_header( 'Surrogate-Key' => $key );

    return;
}

true;
