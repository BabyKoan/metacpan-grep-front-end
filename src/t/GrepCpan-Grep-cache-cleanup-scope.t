use strict;
use warnings;

use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;
use File::Temp ();
use File::Path ();

# cache_cleanup() is a tmpwatch pointed at the cache root, which is /var/tmp in
# the container: it may only remove its own directories, and only once they are
# idle. Everything else in that root belongs to another program.

my $tmp = File::Temp->newdir(
    "grep-cleanup-scope-XXXXXX",
    DIR    => '/tmp',
    UNLINK => 1
);
my $tmpdir = $tmp->dirname;
ok -d $tmpdir, "using tmp directory: $tmpdir";

my $version = '1.03';
my $config  = {
    'cache' => {
        'directory' => $tmpdir,
        'version'   => $version,
        'idle_days' => 1,
    },
    'gitrepo'    => $tmpdir,
    'maxworkers' => '1',
    'nocache'    => '0',
};

my $grep = GrepCpan::Grep->new( config => $config );

sub age_dir {
    my ( $path, $days ) = @_;
    my $when = time() - $days * 86400;
    utime $when, $when, $path;
    return;
}

my $current = "$tmpdir/$version/HEAD-current";
File::Path::make_path($current);

# our own, idle: the only thing that must go
File::Path::make_path("$tmpdir/0.99/HEAD-oldrev");
my $idle_version = "$tmpdir/0.99/HEAD-oldrev";
age_dir( $idle_version,  3 );
age_dir( "$tmpdir/0.99", 3 );

# our own, but busy: another worker is still writing in it
File::Path::make_path("$tmpdir/0.97/HEAD-busy");

# not our shape at all, however old: another program's directory
File::Path::make_path("$tmpdir/systemd-private-0123/tmp");
open my $foreign, '>', "$tmpdir/systemd-private-0123/state.xml" or die $!;
print {$foreign} "not ours\n";
close $foreign;
age_dir( "$tmpdir/systemd-private-0123/tmp", 30 );
age_dir( "$tmpdir/systemd-private-0123",     30 );

File::Path::make_path("$tmpdir/lost+found");
age_dir( "$tmpdir/lost+found", 30 );

# ours by name, but holding something we never write: leave it alone
File::Path::make_path("$tmpdir/0.96/HEAD-half");
open my $stray, '>', "$tmpdir/0.96/stray-file" or die $!;
print {$stray} "not a namespace\n";
close $stray;
age_dir( "$tmpdir/0.96", 30 );

# inside the current version: an idle namespace goes, a fresh one stays,
# and a directory we never created stays whatever its age
File::Path::make_path("$tmpdir/$version/HEAD-idle");
age_dir( "$tmpdir/$version/HEAD-idle", 3 );
File::Path::make_path("$tmpdir/$version/HEAD-neighbour");
File::Path::make_path("$tmpdir/$version/uploads");
age_dir( "$tmpdir/$version/uploads", 30 );

$grep->cache_cleanup($current);

# --- our own, idle stuff is gone
ok !-d "$tmpdir/0.99",               'idle version directory removed';
ok !-d "$tmpdir/$version/HEAD-idle", 'idle HEAD namespace removed';

# --- our own, but still in use
ok -d "$tmpdir/0.97/HEAD-busy", 'version directory written to recently kept';
ok -d "$tmpdir/$version/HEAD-neighbour", 'namespace another worker uses kept';
ok -d $current,                          'the current namespace kept';

# --- never ours
ok -d "$tmpdir/systemd-private-0123/tmp", 'another program directory kept';
ok -e "$tmpdir/systemd-private-0123/state.xml", 'another program file kept';
ok -d "$tmpdir/lost+found",                     'unrelated directory kept';
ok -d "$tmpdir/0.96/HEAD-half",
    'directory holding a file we never write kept';
ok -e "$tmpdir/0.96/stray-file",  'stray file kept';
ok -d "$tmpdir/$version/uploads", 'directory in the version dir kept';

done_testing;
