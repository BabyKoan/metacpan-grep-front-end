use v5.036;

use Test2::V0;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;

use File::Path ();
use File::Temp ();

# cache_cleanup() purges the cache directories this application created: a
# <version>/ directory at the cache root, and a HEAD-<sha>/ directory inside a
# version. The cache root is a shared directory in two environments —
# unit-tests.yml uses /tmp, production-docker.yml uses /var/tmp — so a purge
# that walks it without checking the name deletes other people's directories.

my $tmp     = File::Temp->newdir( 'grep-cleanup-XXXXXX', TMPDIR => 1 );
my $root    = $tmp->dirname;
my $version = '1.03';

$grepcpan::VERSION = q[1.00];

my $config = {
    'binaries' => { 'git' => '/usr/bin/git' },
    'cache'    => {
        'directory' => $root,
        'version'   => $version,
    },
    'gitrepo'    => '/does-not-exist',
    'maxworkers' => '1',
    'nocache'    => '0',
    'limit'      => {
        'distros_per_page'      => '30',
        'files_git_run_bg'      => '2000',
        'files_per_search'      => '60',
        'search_context'        => '5',
        'search_context_distro' => '10',
        'search_context_file'   => '60'
    },
    'timeout' => { 'grep_search' => '900', 'user_search' => '18' }
};

my $grep = GrepCpan::Grep->new( config => $config );

# a directory of our own, with one file inside, so a purge leaves a trace
sub make_dir ($path) {
    File::Path::make_path($path);
    open my $fh, '>', "$path/keep.txt"
        or die "cannot write $path/keep.txt: $!";
    print {$fh} "content\n";
    close $fh;
    return $path;
}

my $current = "$root/$version/HEAD-fedcba9";
my @mine    = ( "$root/1.00/HEAD-cafebabe", "$root/$version/HEAD-deadbeef" );

# directories that are none of our business, of the kind /tmp and /var/tmp hold
my @foreign = qw{
    lost+found
    pytest-of-root
    systemd-private-0123456789abcdef-chrony.service-abcdef
    tmp0123456
    tomcat.8080
};

my @kept = ( map { make_dir("$root/$_") } @foreign );
push @kept, make_dir($current);
push @kept, make_dir("$root/$version/not-a-head-directory");
make_dir($_) for @mine;

# a symlink must never be walked into, in either direction
my $outside = make_dir( $tmp->dirname . '-outside/link-target' );
symlink $outside => "$root/link-outside";

$grep->cache_cleanup($current);

# our own stale directories are gone
ok !-d "$root/1.00", 'the old cache version directory is purged';
ok !-d "$root/$version/HEAD-deadbeef", 'the old HEAD directory is purged';

# our current one stays
ok -d $current,            'the current cache directory is kept';
ok -e "$current/keep.txt", 'and its content with it';

# everything else in the shared root is untouched
for my $dir (@kept) {
    ok -d $dir,            "the foreign directory survives: $dir";
    ok -e "$dir/keep.txt", "and keeps its file: $dir";
}
is readlink("$root/link-outside"), $outside, 'the symlink is still a symlink';
ok -d $outside, 'and its target is untouched';

done_testing();
