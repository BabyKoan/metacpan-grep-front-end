use v5.36;

use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;
use Git::Repository ();
use File::Temp      ();
use File::Path      ();

# The index is refreshed daily and a worker process lives longer than that.
# HEAD is memoized, so a worker that started before the refresh answers from a
# revision that no longer exists while the footer advertises the live one. The
# cache namespace, built from HEAD, has to move with the index.

my $git_bin = ( grep { -x $_ } qw{ /usr/bin/git /opt/homebrew/bin/git } )[0];
skip_all("no git binary available") unless $git_bin;

# current_version() puts the app version in the footer string
$grepcpan::VERSION = '1.00';

my $tmp
    = File::Temp->newdir( "grep-head-XXXXXX", DIR => '/tmp', UNLINK => 1 );
my $tmpdir    = $tmp->dirname;
my $cache_dir = "$tmpdir/cache";
my $repo      = "$tmpdir/repo";

sub write_file ( $file, $content ) {
    File::Path::make_path( $file =~ s{/[^/]+$}{/}r );
    open( my $fh, '>', $file ) or die "cannot write $file: $!";
    print {$fh} $content;
    close($fh) or die "cannot close $file: $!";
    return;
}

sub commit_all ($r) {
    $r->run( 'add', '-A' );
    $r->run( '-c', 'user.email=test@example.com', '-c', 'user.name=Test',
        'commit', '-q', '-m', 'refresh' );
    my $sha = $r->run(qw{rev-parse --short HEAD});
    chomp $sha;
    return $sha;
}

File::Path::make_path( $cache_dir, "$repo/distros/A/Alpha/lib" );
write_file( "$repo/distros/A/Alpha/lib/Alpha.pm", "FINDME\n" );

Git::Repository->run( 'init', '-q', $repo );
my $r    = Git::Repository->new( work_tree => $repo, { git => $git_bin } );
my $sha1 = commit_all($r);

my $grep = GrepCpan::Grep->new(
    config => {
        'binaries'   => { 'git'       => $git_bin },
        'cache'      => { 'directory' => $cache_dir, 'version' => '1.00' },
        'gitrepo'    => $repo,
        'maxworkers' => '2',
        'nocache'    => '0',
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

my $found = $grep->do_search( search => 'FINDME' );
is $found->{match}{files}, 1,     'the fixture search matches one file';
is $grep->HEAD,            $sha1, 'the worker starts on the live revision';
is $grep->cache, "$cache_dir/1.00/HEAD-$sha1", 'and caches under it';
ok -d $grep->cache, 'that namespace exists';

# the daily refresh: a new commit moves HEAD under the running worker
write_file( "$repo/distros/B/Beta/lib/Beta.pm", "FINDME too\n" );
my $sha2 = commit_all($r);
isnt $sha2, $sha1, 'the index moved to a new revision';

# pretend the worker has been up long enough for its revision to go stale
$grep->{__HEAD_refreshed_at} = 0;
$grep->do_search( search => 'FINDME' );

is $grep->HEAD, $sha2, 'a search after the refresh follows the index';
is $grep->cache, "$cache_dir/1.00/HEAD-$sha2",
    'and writes into the namespace of the revision it searched';
ok -d $grep->cache, 'the new namespace exists';
ok -d "$cache_dir/1.00/HEAD-$sha1",
    'the namespace the move leaves behind is not deleted by it';

# a third commit inside the window must not move anything again: the revision
# is re-read on a beat, not on every search
write_file( "$repo/distros/C/Gamma/lib/Gamma.pm", "FINDME too\n" );
my $sha3 = commit_all($r);
isnt $sha3, $sha2, 'the index moved again, inside the window';
$grep->do_search( search => 'FINDME' );

is $grep->HEAD,  $sha2, 'the revision is not re-read on every search';
is $grep->cache, "$cache_dir/1.00/HEAD-$sha2", 'the namespace stays put';

done_testing;
