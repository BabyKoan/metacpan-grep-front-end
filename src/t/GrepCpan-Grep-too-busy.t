use strict;
use warnings;

use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;
use Git::Repository ();
use File::Temp      ();
use File::Path      ();
use File::Slurper   ();
use Fcntl           qw(:flock);
use POSIX           ();

my $git_bin = ( grep { -x $_ } qw{ /usr/bin/git /opt/homebrew/bin/git } )[0];
skip_all("no git binary available") unless $git_bin;

# do_search reports the application version, which grepcpan.pm normally sets
$grepcpan::VERSION = '1.00';

my $tmp
    = File::Temp->newdir( "grep-busy-XXXXXX", DIR => '/tmp', UNLINK => 1 );
my $tmpdir    = $tmp->dirname;
my $cache_dir = "$tmpdir/cache";
my $repo      = "$tmpdir/repo";
File::Path::make_path( $cache_dir, $repo );

Git::Repository->run( 'init', '-q', $repo );
my $r = Git::Repository->new( work_tree => $repo, { git => $git_bin } );
$r->run( '-c', 'user.email=test@example.com', '-c', 'user.name=Test',
    'commit', '-q', '--allow-empty', '-m', 'init' );

my $MAX_WORKERS = 2;
my $grep        = GrepCpan::Grep->new(
    config => {
        'binaries'   => { 'git'       => $git_bin },
        'cache'      => { 'directory' => $cache_dir, 'version' => '1.00' },
        'gitrepo'    => $repo,
        'maxworkers' => $MAX_WORKERS,
        'nocache'    => 1,
        'timeout'    => { 'grep_search' => '10', 'user_search' => '10' },
    }
);
$grep->{cache} = $cache_dir;
$grep->{git}   = $r;

# hold every worker slot so the child answers TOO_BUSY_MARKER
my @locks;
foreach my $id ( 1 .. $MAX_WORKERS ) {
    open( my $fh, '>', "$cache_dir/worker-id-$id" ) or die $!;
    flock( $fh, LOCK_EX | LOCK_NB ) or die "cannot lock worker $id";
    push @locks, $fh;
}

# a file for the search to find, once a worker slot frees up
File::Path::make_path("$repo/distros/A/Alpha/lib");
File::Slurper::write_text( "$repo/distros/A/Alpha/lib/Alpha.pm", "FINDME\n" );
$r->run( 'add', '-A' );
$r->run(
    '-c',     'user.email=test@example.com',
    '-c',     'user.name=Test',
    'commit', '-q',
    '-m',     'a file to find'
);

is $grep->check_if_a_worker_is_available(), undef, 'every worker is busy';

my $out = $grep->run_git_cmd_limit(
    cmd   => [ 'grep', '-l', '-e', 'nothing', '--', '.' ],
    limit => 10,
);

my $busy = GrepCpan::Grep::TOO_BUSY_MARKER();
is $out,     [$busy], 'too busy: the refusal reaches the caller';
is alarm(0), 0,       'too busy: no alarm left pending';

# a refusal is not a search in progress: no refresh will ever show more, and
# the refusal must not be saved as though it were the answer
my $search = GrepCpan::Grep->new(
    config => {
        'binaries'   => { 'git'       => $git_bin },
        'cache'      => { 'directory' => $cache_dir, 'version' => '1.00' },
        'gitrepo'    => $repo,
        'maxworkers' => $MAX_WORKERS,
        'nocache'    => 0,
        'limit'      => {
            'distros_per_page'      => 30,
            'files_git_run_bg'      => 2000,
            'files_per_search'      => 60,
            'search_context'        => 5,
            'search_context_distro' => 10,
            'search_context_file'   => 60,
        },
        'timeout' => { 'grep_search' => 10, 'user_search' => 10 },
    }
);
$search->{cache} = $cache_dir;
$search->{git}   = $r;

my $refused = $search->do_search( search => 'FINDME' );
is $refused->{is_too_busy},        1, 'every slot busy: the refusal is told';
is $refused->{search_in_progress}, 0, 'a refused search is not running';
is $refused->{match}{files},       0, 'a refused search has found nothing';

# free the slots: the same query runs now, so nothing was cached from the
# refusal
@locks = ();
my $run = $search->do_search( search => 'FINDME' );
is $run->{is_too_busy},  0, 'a free slot runs the search';
is $run->{match}{files}, 1, 'the search runs after a refusal';

1 while waitpid( -1, POSIX::WNOHANG() ) > 0;

done_testing;
