use strict;
use warnings;

use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;

# GrepCpan::Grep reports the app version, which grepcpan.pm owns
$grepcpan::VERSION = '0.01';

use File::Path  ();
use File::Temp  ();
use Time::HiRes qw{sleep};

# A search wider than limit.files_per_search is answered from the raw cache the
# background grep writes. That file ends with a padding line before its end
# marker, and the padding line was counted as a matching file.

my $tmp    = File::Temp->newdir( "grep-XXXXXX", DIR => q[/tmp], UNLINK => 1 );
my $tmpdir = $tmp->dirname;
ok -d $tmpdir, "using tmp directory: $tmpdir";

# the cache root is purged down to its current version directory: the fixture
# repository must not live inside it
my $home = File::Temp->newdir(
    "grep-fixture-XXXXXX",
    DIR    => q[/tmp],
    UNLINK => 1
);

my $git;
foreach my $c (
    qw{ /opt/homebrew/bin/git /usr/local/cpanel/3rdparty/bin/git /usr/bin/git }
    )
{
    next unless -x $c;
    $git = $c;
}
die "missing git binary" unless defined $git && length $git;

# a repository of three files matching 'sub', in two distros
my $repo  = $home->dirname . '/extracted';
my %files = (
    'distros/A/Acme-1.00/lib/Acme.pm' => "package Acme;\nsub new { 1 }\n1;\n",
    'distros/A/Acme-1.00/t/01-load.t' =>
        "use Test::More;\nsub loaded { 1 }\n",
    'distros/B/Beta-0.01/lib/Beta.pm' =>
        "package Beta;\nsub beta { 1 }\n1;\n",
    'distros/B/Beta-0.01/README' => "Beta is a module. Nothing here.\n",
);

for my $path ( sort keys %files ) {
    my ($dir) = $path =~ m{^(.*)/}xms;
    File::Path::make_path("$repo/$dir");
    open my $fh, '>', "$repo/$path" or die "cannot write $path: $!";
    print {$fh} $files{$path};
    close $fh;
}

my @git = (
    $git, '-C', $repo, '-c', 'user.email=skuggi@grep.cpan',
    '-c', 'user.name=skuggi',
);
system( @git, 'init' ) == 0                     or die "git init failed";
system( @git, 'add', '-A' ) == 0                or die "git add failed";
system( @git, 'commit', '-qm', 'fixture' ) == 0 or die "git commit failed";

my $config = {
    'binaries' => { 'git' => $git },
    'cache'    => {
        'directory' => $tmpdir,
        'version'   => "0.$$"
    },
    'cookie'  => { 'history_name' => 'lastsearch', 'history_size' => '20' },
    'gitrepo' => $repo,
    'limit'   => {
        'distros_per_page'      => '30',
        'files_git_run_bg'      => '2000',
        'files_per_search'      => '1',      # force the background cache path
        'search_context'        => '5',
        'search_context_distro' => '5',
        'search_context_file'   => '5',
    },
    'maxworkers' => '2',
    'timeout'    => { 'user_search' => 10, 'grep_search' => 60 },
};

my $grep = GrepCpan::Grep->new( config => $config );

note "test the file count of a search answered from the background cache";

# the first request stops at files_per_search and leaves the grep running
my $result;
for my $attempt ( 1 .. 50 ) {
    $result = $grep->do_search( search => 'sub' );
    last unless $result->{search_in_progress};
    sleep 0.1;
}

is $result->{search_in_progress}, 0, 'the background search finished'
    or diag( explain($result) );
is $result->{match}{files}, 3,
    'three files matched, the padding line excluded'
    or diag( explain( $result->{match} ) );
is $result->{match}{distros}, 2, 'in two distributions'
    or diag( explain( $result->{match} ) );
is $result->{is_incomplete}, 0, 'and all of them are shown';

done_testing;
