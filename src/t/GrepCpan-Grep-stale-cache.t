use v5.36;

use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;
use Git::Repository ();
use File::Temp      ();
use File::Path      ();
use POSIX           ();
use Fcntl           qw(:flock);
use Time::HiRes     qw(sleep);

my $git_bin = ( grep { -x $_ } qw{ /usr/bin/git /opt/homebrew/bin/git } )[0];
skip_all("no git binary available") unless $git_bin;

my $tmp
    = File::Temp->newdir( "grep-stale-XXXXXX", DIR => '/tmp', UNLINK => 1 );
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

my $GREP_SEARCH = 60;
my $grep        = GrepCpan::Grep->new(
    config => {
        'binaries'   => { 'git'       => $git_bin },
        'cache'      => { 'directory' => $cache_dir, 'version' => '1.00' },
        'gitrepo'    => $repo,
        'maxworkers' => '2',
        'nocache'    => '0',
        'timeout' => { 'grep_search' => $GREP_SEARCH, 'user_search' => '10' },
    }
);
$grep->{cache} = $cache_dir;
$grep->{git}   = $r;

my $EOF   = GrepCpan::Grep::END_OF_FILE_MARKER();
my $match = 'distros/A/Alpha/lib/Alpha.pm';
my $cmd
    = [ 'grep', '-l', '--fixed-string', '-e', 'FINDME', '--', 'distros/' ];

my $n = 0;

sub new_raw_cache_file {
    return "$cache_dir/raw-" . ++$n . '.cache.raw';
}

sub run_search_on ($cache_file) {
    return $grep->run_git_cmd_limit(
        cache_file       => $cache_file,
        cmd              => $cmd,
        limit            => 10,
        limit_bg_process => 100,
    );
}

# A raw cache written by nobody: the file is the only evidence we have of it.
sub search_with_raw_cache ( $content, $age ) {
    my $cache_file = new_raw_cache_file();
    write_file( $cache_file, $content );
    my $mtime = time() - $age;
    utime( $mtime, $mtime, $cache_file ) or die "utime: $!";

    return run_search_on($cache_file);
}

# fork a grep that opens its cache file, writes $content, locks the file and
# stays alive: a search we know for a fact is still running
sub writer_of ( $cache_file, $content, %options ) {
    my $pid = fork();
    die "cannot fork: $!" unless defined $pid;

    if ( !$pid ) {
        open( my $fh, '>', $cache_file ) or POSIX::_exit(1);
        print {$fh} $content;
        flock( $fh, LOCK_EX | LOCK_NB );
        sleep $options{life};
        POSIX::_exit(3);
    }

    # the kid has to create and lock the file before we query it
    my $tries = 0;
    sleep 0.02 while !-s $cache_file && ++$tries < 100;
    sleep 0.05;    # let the flock land

    return $pid;
}

# an age past grep_search, below the 20 and 30 minutes used before
my $stale = 2 * $GREP_SEARCH;

# a live writer is a running search, whatever the age of its file says
my $running = new_raw_cache_file();
my $kid     = writer_of( $running, "distros/Z/Running/x.pm\n", life => 60 );
is run_search_on($running), ['distros/Z/Running/x.pm'],
    'live writer without the end marker: the partial result, no second search';
kill( 'TERM', $kid );
waitpid( $kid, 0 );

# a writer that died mid-write is not a running search, however young its file
my $dead = new_raw_cache_file();
my $gone = writer_of( $dead, "distros/Z/Dead/x.pm\n", life => 0 );
waitpid( $gone, 0 );
is run_search_on($dead), [ $match, $EOF ],
    'writer gone without the end marker: the search runs again';

is search_with_raw_cache( '', $stale ), [ $match, $EOF ],
    'stale empty file: the search runs again';

is search_with_raw_cache( "distros/Z/Partial/x.pm\n", $stale ),
    [ $match, $EOF ],
    'stale file without the end marker: the search runs again';

is search_with_raw_cache( "distros/Z/Old/x.pm\n$EOF\n", 7200 ),
    [ 'distros/Z/Old/x.pm', $EOF ],
    'old file with the end marker: served from the cache';

# no writer at all, so no age to wait for
is search_with_raw_cache( '', 0 ), [ $match, $EOF ],
    'fresh empty file without a writer: the search runs again';

is search_with_raw_cache( "distros/Z/Partial/x.pm\n", 0 ),
    [ $match, $EOF ],
    'fresh file without the end marker and without a writer: the search runs again';

# Two cases where the lock tells us nothing, because the file cannot be opened
# for writing at all: only its age can end them. A fresh one may still have a
# live writer, an old one cannot — its writer stopped itself long ago.
# The kid that cannot write its cache says so and answers anyway (pinned in
# t/GrepCpan-Grep-fork-pipe.t). Here we only ask what the reader decided, so
# that log line stays out of the plan.
sub unwritable_cache ($age) {
    my $cache_file = new_raw_cache_file();
    write_file( $cache_file, "distros/Z/Partial/x.pm\n" );
    chmod 0444, $cache_file or die "chmod: $!";
    my $mtime = time() - $age;
    utime( $mtime, $mtime, $cache_file ) or die "utime: $!";

    local $SIG{__WARN__} = sub { };
    return run_search_on($cache_file);
}

is unwritable_cache(0), ["distros/Z/Partial/x.pm"],
    'unwritable fresh file: still taken for a running search';
is unwritable_cache($stale), [ $match, $EOF ],
    'unwritable file older than grep_search: the search runs again';

1 while waitpid( -1, POSIX::WNOHANG() ) > 0;

done_testing;
