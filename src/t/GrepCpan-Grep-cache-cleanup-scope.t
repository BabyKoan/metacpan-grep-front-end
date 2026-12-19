use strict;
use warnings;

use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;
use File::Temp ();
use File::Path ();

# cache.directory is a shared path: /var/tmp in production, /tmp in the unit
# tests. cache_cleanup may only remove what the cache created itself, i.e. a
# "<version>" directory under the root and a "HEAD-<sha>" directory under a
# version. Anything else living next to the cache is somebody else's data.

my $tmp    = File::Temp->newdir();
my $tmpdir = $tmp->dirname;

my $grep = GrepCpan::Grep->new(
    config => { cache => { directory => $tmpdir, version => '2.11' } } );

my $current = "$tmpdir/2.11/HEAD-current";
File::Path::make_path("$current/lib");
File::Path::make_path("$tmpdir/2.11/HEAD-old");
File::Path::make_path("$tmpdir/2.10/HEAD-stale");

# somebody else's data, living next to the cache
File::Path::make_path("$tmpdir/sessions/private");
File::Path::make_path("$tmpdir/systemd-private-7c1f");
File::Path::make_path("$tmpdir/2.11/apache2");
my $foreign_file = "$tmpdir/sessions/private/token.txt";
open my $fh, '>', $foreign_file or die "Cannot write $foreign_file: $!";
print {$fh} "somebody else's data\n";
close $fh;
my $foreign_file_in_version_dir = "$tmpdir/2.11/apache2/index.html";
open my $fh2, '>', $foreign_file_in_version_dir
    or die "Cannot write $foreign_file_in_version_dir: $!";
print {$fh2} "somebody else's data\n";
close $fh2;

ok -d "$tmpdir/sessions/private", 'foreign directory created next to the cache';

$grep->cache_cleanup($current);

# --- what the cleanup is for ---
ok !-d "$tmpdir/2.10",          'old cache version is purged';
ok !-d "$tmpdir/2.11/HEAD-old", 'old HEAD directory is purged';
ok -d "$current",               'the running cache directory is kept';
ok -d "$current/lib",           'and its content is kept';

# --- what it must never touch ---
ok -d "$tmpdir/sessions",             'a foreign directory in the cache root survives';
ok -f $foreign_file,                  'and the files inside it survive';
ok -d "$tmpdir/systemd-private-7c1f", 'a foreign private directory survives';
ok -d "$tmpdir/2.11/apache2",         'a foreign directory in a version directory survives';
ok -f $foreign_file_in_version_dir,   'and the files inside it survive';

done_testing;
