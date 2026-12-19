use v5.36;

use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;
use Git::Repository ();
use File::Temp      ();
use File::Path      ();

# a git command that fails must never be cached as a complete search: it would
# be served as "0 results" for the whole life of the current CPAN HEAD

my $git_bin = ( grep { -x $_ } qw{ /usr/bin/git /opt/homebrew/bin/git } )[0];
skip_all("no git binary available") unless $git_bin;

my $tmp = File::Temp->newdir(
    "grep-fail-XXXXXX",
    DIR    => $ENV{TMPDIR} || '/tmp',
    UNLINK => 1
);
my $tmpdir    = $tmp->dirname;
my $cache_dir = "$tmpdir/cache";
my $repo      = "$tmpdir/repo";

sub write_file ( $file, $content ) {
    open( my $fh, '>', $file ) or die "cannot write $file: $!";
    print {$fh} $content;
    close($fh) or die "cannot close $file: $!";
}

File::Path::make_path( $cache_dir, "$repo/distros/A/Alpha/lib" );
write_file( "$repo/distros/A/Alpha/lib/Alpha.pm", "FINDME\n" );

Git::Repository->run( 'init', '-q', $repo );
my $r = Git::Repository->new( work_tree => $repo, { git => $git_bin } );
$r->run( 'add', '-A' );
$r->run( '-c', 'user.email=test@example.com', '-c', 'user.name=Test',
    'commit', '-q', '-m', 'init' );

my $grep = GrepCpan::Grep->new(
    config => {
        'binaries' => { 'git'       => $git_bin },
        'cache'    => { 'directory' => $cache_dir, 'version' => '1.00' },
        'gitrepo'  => $repo,
        'timeout'  => { 'user_search' => 18, 'grep_search' => 60 },
        'limit'    => {
            'distros_per_page'      => 30,
            'files_per_search'      => 60,
            'files_git_run_bg'      => 2000,
            'search_context'        => 15,
            'search_context_file'   => 15,
            'search_context_distro' => 15,
        },
        'maxworkers' => 1,
        'nocache'    => 0,
    },
);

# the forked child writes its progress to the app's output: keep it out of the
# test stream without hiding a real failure from the reader
sub quiet ( $code, $label ) {
    my $log = "$tmpdir/$label.log";
    open( my $keep_out, '>&', \*STDOUT )  or die "cannot dup STDOUT: $!";
    open( my $keep_err, '>&', \*STDERR )  or die "cannot dup STDERR: $!";
    open( STDOUT,       '>', "$log.out" ) or die "cannot redirect STDOUT: $!";
    open( STDERR,       '>', "$log.err" ) or die "cannot redirect STDERR: $!";
    my @return = $code->();
    open( STDOUT, '>&', $keep_out ) or die "cannot restore STDOUT: $!";
    open( STDERR, '>&', $keep_err ) or die "cannot restore STDERR: $!";
    return wantarray ? @return : $return[0];
}

my $cachedir = $grep->cache();
ok( -d $cachedir, 'the cache directory exists' );

sub cache_entries ($dir) {
    my @found = grep {m{\.cache$}} glob( $dir . '/*' );
    return @found;
}

### the child must not mark a failed command as a finished search
{
    # a cold cache: an existing file would be served instead of the command
    # ever running (that is a different bug, and a different test)
    my $raw = "$cachedir/search-ls-failure.cache.raw";
    unlink $raw if -e $raw;

    my $lines = quiet(
        sub {
            $grep->run_git_cmd_limit(
                cache_file => $raw,
                cmd        => [qw{definitely-not-a-git-command}],
                limit      => 10,
            );
        },
        'bogus-command'
    );

    my @got = grep {length} @{ $lines // [] };
    my $eof = GrepCpan::Grep::END_OF_FILE_MARKER();

    ok( !( grep { $_ eq $eof } @got ),
        'a failed git command does not report a complete search' );
    ok( !-e $raw, 'a failed git command leaves no cache file behind' );
}

### a user cannot tell a refused pattern from a real empty answer
{
    # Perl's regex engine accepts this; git runs PCRE2, which does not
    my $pattern = '(?(3)a|b)';

    my $git_refuses = !eval {
        $r->run( 'grep', '-l', '-P', '-e', $pattern, 'HEAD',
            '--', 'distros/A/Alpha/*' );
        1;
    };
    skip_all( "this git build accepts '$pattern'", 3 ) if !$git_refuses;

    my @before = cache_entries($cachedir);

    my $result = quiet(
        sub { $grep->_get_match_cache( $pattern, '-P', 'Alpha', '', 0, '' ) },
        'refused-pattern'
    );

    is( $result->{search_in_progress},
        0, 'a refused pattern is not presented as a search still running' );

    ok(
        $result->{adjusted_request}{q}{error},
        'the user is told the search did not run'
    );

    my @after = cache_entries($cachedir);
    is( @after, @before,
        'a refused pattern is not cached as a complete zero-result answer' );
}

done_testing;
