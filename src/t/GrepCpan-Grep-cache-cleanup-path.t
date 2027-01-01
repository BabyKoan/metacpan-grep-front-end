use strict;
use warnings;

use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;
use File::Temp ();
use File::Path ();

# Every environment but the container writes its cache directory with the
# ~APPDIR~ placeholder. The placeholder has to be resolved before the cleanup
# opens the cache root: opendir() on the literal '~APPDIR~/var/tmp' fails, both
# purge loops are skipped, and the cache grows one directory per refresh.

my $tmp = File::Temp->newdir(
    "grep-cleanup-path-XXXXXX",
    DIR    => '/tmp',
    UNLINK => 1
);
my $tmpdir = $tmp->dirname;
ok -d $tmpdir, "using tmp directory: $tmpdir";

my $version = '1.03';
my $config  = {
    'root_dir'   => $tmpdir,
    'gitrepo'    => $tmpdir,
    'maxworkers' => '1',
    'nocache'    => '0',
    'cache'      => {
        'directory' => '~APPDIR~/var/tmp',
        'version'   => $version,
        'idle_days' => 1,
    },
};

my $grep = GrepCpan::Grep->new( config => $config );

is $grep->_current_cache_version_directory, "$tmpdir/var/tmp/$version",
    'the version directory is resolved, placeholder and all';

# what the cleanup must remove, once it is idle
my $old = "$tmpdir/var/tmp/0.99/HEAD-oldrev";
File::Path::make_path($old);
my $idle = time() - 30 * 86400;
utime $idle, $idle, "$tmpdir/var/tmp/0.99/HEAD-oldrev",
    "$tmpdir/var/tmp/0.99";
ok -d "$tmpdir/var/tmp/0.99", 'idle version directory created';

my $current = "$tmpdir/var/tmp/$version/HEAD-current";
File::Path::make_path($current);

$grep->cache_cleanup($current);

ok !-d "$tmpdir/var/tmp/0.99", 'cleanup ran on the resolved cache root';
ok -d $current,                'the current namespace kept';

done_testing;
