use v5.036;

use Test2::V0;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;
use Git::Repository ();

use File::Find ();
use File::Path qw(make_path);
use File::Spec ();
use File::Temp ();

# git itself is the only judge of a pattern: what its PCRE2 refuses becomes an
# alert (never an empty result page), and what it accepts runs, even where Perl
# would not compile it. Candidate patterns are probed against the git at hand,
# since the dialects and their property tables differ between builds.

my ($git) = grep { -x $_ } map {"$_/git"} File::Spec->path
    or skip_all 'missing git binary';

$grepcpan::VERSION = q[0.01];

my $tmp      = File::Temp->newdir( "grep-git-error-XXXXXX", TMPDIR => 1 );
my $repo     = $tmp->dirname . '/repo';
my $cachedir = $tmp->dirname . '/cache';

make_path("$repo/distros/F/Foo-Bar/lib/Foo");
open my $fh, '>', "$repo/distros/F/Foo-Bar/lib/Foo/Bar.pm" or die $!;
print {$fh} <<'PERL';
package Foo::Bar;

use strict;
use warnings;

sub hello {
    return "Hello, World!";
}

1;
PERL
close $fh;

# more files than files_git_run_bg allows later on, to truncate a search
make_path("$repo/distros/G/Good-Bye/lib");
for my $n ( 1 .. 6 ) {
    open my $many, '>', "$repo/distros/G/Good-Bye/lib/More$n.pm" or die $!;
    print {$many} "package Good::Bye::More$n;\nour \$x = 'goodbye';\n1;\n";
    close $many;
}

sub git_in_repo (@cmd) {
    system( $git, '-C', $repo, @cmd ) == 0 or die "git @cmd failed";
}

git_in_repo( 'init',   '-q' );
git_in_repo( 'config', 'user.email', 'koan@metacpan.org' );
git_in_repo( 'config', 'user.name',  'Koan' );
git_in_repo( 'add',    '.' );
git_in_repo( 'commit', '-q', '-m', 'fixture' );

my $repository = Git::Repository->new( work_tree => $repo, { git => $git } );

sub git_answer ($pattern) {    # 0 match, 1 none, above 1 git itself failed
    my $run = $repository->command(
        grep => '-l',
        '-P', '-e', $pattern, '--', 'distros/'
    );

    # drain the pipe before closing: `<$out>` would assign to the read-only $_
    # of the grep block calling us
    my $out   = $run->stdout;
    my $lines = 0;
    $lines++ while defined( my $line = readline $out );
    $run->close;

    note sprintf '%-14s exit %d, %d line(s)', $pattern, $run->exit, $lines;
    return $run->exit;
}

sub perl_accepts ($pattern) {
    return eval { my $unused = qr/$pattern/; 1 } ? 1 : 0;
}

# 'Is' prefixes, character names, conditionals: Perl compiles them, PCRE2 does not
my ($refused)
    = grep { perl_accepts($_) && git_answer($_) > 1 }
    ( '\p{IsGreek}', '\N{BULLET}', '(?(3)a|b)', '\p{Word}', );

# the other way round: PCRE2 compiles them, Perl would refuse the search
my ($accepted)
    = grep { !perl_accepts($_) && git_answer($_) <= 1 }
    ( '\p{Xan}', '(?J)(?<n>a)(?<n>b)', '\p{Xwd}', );

note 'git refuses, perl accepts: ' . ( $refused  // 'none' );
note 'perl refuses, git accepts: ' . ( $accepted // 'none' );

my $grep = GrepCpan::Grep->new(
    config => {
        gitrepo  => $repo,
        binaries => { git       => $git },
        cache    => { directory => $cachedir, version => 'git-error' },
        limit    => {
            files_per_search      => 60,
            files_git_run_bg      => 2000,
            distros_per_page      => 30,
            search_context        => 5,
            search_context_distro => 10,
            search_context_file   => 60,
        },
        timeout => { user_search => 18, grep_search => 900 },

        # kids keep caching after the parent stopped reading: more slots than
        # this file runs searches, so none of them is ever told it is too busy
        maxworkers => 10,
    }
);

sub cache_files () {
    return () unless -d $cachedir;
    my @found;
    File::Find::find(
        sub { push @found, $File::Find::name if -f && m{\.cache\z} },
        $cachedir );
    return @found;
}

subtest 'a pattern git rejects is reported, not answered with nothing' =>
    sub {
    skip 'no pattern this git rejects while perl accepts it'
        unless defined $refused;

    my $query = $grep->do_search( search => $refused );

    like $query->{adjusted_request}{q}{error} // '',
        qr/Invalid regular expression/, 'the alert blames the pattern';
    like $query->{adjusted_request}{q}{error} // '',
        qr/\S$/, 'git explains itself, in its own words';
    is $query->{adjusted_request}{q}{value}, $refused,
        'the form keeps what the user typed';
    is $query->{match}{files},       0, 'no file is reported';
    is $query->{results}->@*,        0, 'no result block is rendered';
    is $query->{search_in_progress}, 0, 'the search is over, not pending';
    is [ cache_files() ], [], 'a search that never ran is not cached';

    # the next request must not be served the empty answer of the first one
    my $again = $grep->do_search( search => $refused );
    like $again->{adjusted_request}{q}{error} // '',
        qr/Invalid regular expression/, 'the next request is told as well';
    is [ cache_files() ], [], 'and still nothing was cached';
    };

subtest 'a pattern only PCRE2 knows still searches' => sub {
    skip 'no pattern this git accepts but perl rejects'
        unless defined $accepted;

    my $query = $grep->do_search( search => $accepted );

    ok !exists $query->{adjusted_request}{q},
        'no complaint about a pattern git accepts';
    ok $query->{match}{files} > 0, 'the search ran and matched';
};

subtest 'a search truncated at the background limit is not a failure' => sub {
    my $engine = GrepCpan::Grep->new(
        config => {
            %{ $grep->config },
            limit => { %{ $grep->config->{limit} }, files_git_run_bg => 1 },

            # its own cache root: a second version in $cachedir would make
            # cache_cleanup() purge the version the other engine still writes
            cache => {
                directory => $tmp->dirname . '/cache-truncated',
                version   => 'truncated'
            },
        }
    );

    my $query = $engine->do_search( search => 'goodbye' );

    ok !exists $query->{adjusted_request}{q},
        'a truncated run is not reported as a git failure';
    ok $query->{match}{files} > 0,
        'the truncated answer still reaches the user';
};

subtest 'a working search still answers and still caches' => sub {
    my $query = $grep->do_search( search => 'hello' );

    ok !exists $query->{adjusted_request}{q},
        'a good pattern raises no alert';
    is $query->{match}{files}, 1, 'the fixture matched';
    ok scalar cache_files(), 'a completed search is cached';
};

done_testing;
