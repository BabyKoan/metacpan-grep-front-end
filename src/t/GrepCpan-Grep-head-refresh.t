use v5.036;

use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;
use Git::Repository ();
use File::Temp      ();
use File::Path      ();
use File::Slurper   ();
use POSIX           ();

my $git_bin = ( grep { -x $_ } qw{ /usr/bin/git /opt/homebrew/bin/git } )[0];
skip_all("no git binary available") unless $git_bin;

my $tmp = File::Temp->newdir(
    "grep-head-XXXXXX",
    DIR    => $ENV{TMPDIR} // '/tmp',
    UNLINK => 1
);
my $tmpdir    = $tmp->dirname;
my $cache_dir = "$tmpdir/cache";
my $repo      = "$tmpdir/repo";
my $version   = '1.00';

$grepcpan::VERSION = '0.00';

sub write_file ( $file, $content ) {
    open( my $fh, '>', $file ) or die "cannot write $file: $!";
    print {$fh} $content;
    close($fh) or die "cannot close $file: $!";
}

my $distro_dir = "$repo/distros/A/Acme-1.00/lib";
File::Path::make_path( $cache_dir, $distro_dir );
write_file( "$distro_dir/Acme.pm",
    "package Acme;\nour \$V = '1.00';  # FINDME_ONE\n1;\n" );

Git::Repository->run( 'init', '-q', $repo );
my $r = Git::Repository->new( work_tree => $repo, { git => $git_bin } );

sub commit ($message) {
    $r->run( 'add', '-A' );
    $r->run( '-c', 'user.email=test@example.com', '-c', 'user.name=Test',
        'commit', '-q', '-m', $message );
    my $sha = $r->run(qw{rev-parse --short HEAD});
    chomp $sha;
    return $sha;
}

my $sha_one = commit('v1');

my $grep = GrepCpan::Grep->new(
    config => {
        'binaries'   => { 'git'       => $git_bin },
        'cache'      => { 'directory' => $cache_dir, 'version' => $version },
        'gitrepo'    => $repo,
        'maxworkers' => 2,
        'nocache'    => 0,
        'limit'      => {
            'distros_per_page'      => 30,
            'files_git_run_bg'      => 2000,
            'files_per_search'      => 60,
            'search_context'        => 5,
            'search_context_distro' => 10,
            'search_context_file'   => 60,
        },
        'timeout' => { 'grep_search' => 60, 'user_search' => 10 },
    }
);

# the child of run_git_cmd_limit reports on its own stdout: keep it out of the TAP
my $kid_out = "$tmpdir/kid.log";

sub search ($query) {
    open( my $keep_out, '>&', \*STDOUT ) or die "cannot dup stdout: $!";
    open( STDOUT,       '>',  $kid_out ) or die "cannot redirect stdout: $!";
    my $result = $grep->do_search( search => $query );
    open( STDOUT, '>&', $keep_out ) or die "cannot restore stdout: $!";
    close($keep_out)                or die "cannot close stdout: $!";
    return $result;
}

# --- the cache namespace names the revision the index is at ----------------
my $dir_one = $grep->cache;
is(
    $dir_one,
    "$cache_dir/$version/HEAD-$sha_one",
    'the namespace is named after the current revision'
);

my $first = search('FINDME_ONE');
is( $first->{match}{files}, 1, 'the first revision has one matching file' );

# --- the refresh job moves the index: the same string is gone --------------
write_file( "$distro_dir/Acme.pm",
    "package Acme;\nour \$V = '2.00';  # FINDME_TWO\n1;\n" );
my $sha_two = commit('v2');

# pretend the time to live of the revision is over: the test does not wait 5 minutes
$grep->{_head_at} = 0;

is( $grep->HEAD, $sha_two,
    'a live worker sees the revision the index moved to' );
is(
    $grep->cache,
    "$cache_dir/$version/HEAD-$sha_two",
    'the namespace follows the revision'
);

my $second = search('FINDME_ONE');
is( $second->{match}{files},
    0, 'the count of a dead revision is not served for the new one' );

my $third = search('FINDME_TWO');
is( $third->{match}{files}, 1, 'the new revision is searched' );

# --- a namespace removed under a worker is rebuilt -------------------------
my $dir_two = $grep->cache;
File::Path::remove_tree($dir_two);
ok( !-d $dir_two,    'the namespace of the worker is gone' );
ok( -d $grep->cache, 'the worker builds it again' );

# --- a purge leaves alone a directory another worker still writes to -------
my $version_dir = "$cache_dir/$version";
my $quiet_dir   = "$version_dir/HEAD-aaaaaaa";
my $busy_dir    = "$version_dir/HEAD-bbbbbbb";
File::Path::make_path( $quiet_dir, $busy_dir );

my $old = time() - 3600;
utime $old, $old, $quiet_dir;
$grep->cache_cleanup( $grep->cache );

ok( -d $busy_dir,   'a directory written to recently is not purged' );
ok( !-d $quiet_dir, 'a quiet directory of an old revision is purged' );

1 while waitpid( -1, POSIX::WNOHANG() ) > 0;

done_testing;
