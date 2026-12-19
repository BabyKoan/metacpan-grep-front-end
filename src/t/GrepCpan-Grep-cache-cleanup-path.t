use v5.036;

use Test2::V0;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;

use File::Path ();
use File::Temp ();

# Every environment except production-docker.yml writes its cache under a
# ~APPDIR~-relative path (config.yml, development.yml, production.yml,
# metacpan.yml all use '~APPDIR~/var/tmp'). _build_cache() resolves it before
# creating the directory, so cache_cleanup() has to resolve it too — otherwise
# it opens a path that does not exist and purges nothing, ever.

my $tmp     = File::Temp->newdir( 'grep-cleanup-path-XXXXXX', TMPDIR => 1 );
my $appdir  = $tmp->dirname . '/app';
my $version = '1.03';

my $config = {
    'binaries' => { 'git' => '/usr/bin/git' },
    'cache'    => {
        'directory' => '~APPDIR~/var/tmp',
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

# pin what ~APPDIR~ resolves to, so the test never writes inside the checkout.
# No trailing slash: that is what _build_root() and production's root_dir give.
$grep->{root} = $appdir;

sub make_dir ($path) {
    File::Path::make_path($path);
    open my $fh, '>', "$path/keep.txt"
        or die "cannot write $path/keep.txt: $!";
    print {$fh} "content\n";
    close $fh;
    return $path;
}

my $cache_root  = "$appdir/var/tmp";
my $current     = "$cache_root/$version/HEAD-fedcba9";
my $old_head    = "$cache_root/$version/HEAD-deadbeef";
my $old_version = "$cache_root/1.00/HEAD-cafebabe";
my $foreign     = "$cache_root/not-a-version-directory";

make_dir($_) for ( $current, $old_head, $old_version, $foreign );

$grep->cache_cleanup($current);

ok -d $grep->_current_cache_version_directory,
    'the version directory the code names exists, ~APPDIR~ resolved and all';

ok !-d $old_head,
    'the stale HEAD directory under the ~APPDIR~ root is purged';
ok -d $current,            'the current HEAD directory is kept';
ok -e "$current/keep.txt", 'and its content with it';

ok !-d "$cache_root/1.00", 'the old cache version directory is purged';
ok -d $foreign,            'a directory that is not ours survives';
ok -e "$foreign/keep.txt", 'and keeps its file';

done_testing();
