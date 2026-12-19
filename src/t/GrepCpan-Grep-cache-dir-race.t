use v5.036;

use Test2::V0;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;

use File::Path ();
use File::Spec ();
use File::Temp ();

# Two first requests after the extracted CPAN moved to a new HEAD both find no
# cache directory, both call File::Path::make_path, and the loser of the race
# gets an empty list back: make_path returns what it created, which is nothing.
# "or die" read that as a failure, so the request died with
# "Failed to create …/HEAD-<sha>: File exists" on a directory that is there.

my ($git) = grep { -x $_ } map {"$_/git"} File::Spec->path
    or skip_all 'missing git binary';

$grepcpan::VERSION = q[1.00];

my $tmp = File::Temp->newdir( 'grep-cache-race-XXXXXX', TMPDIR => 1 );

# a git repository is what HEAD is read from
my $repo = $tmp->dirname . '/repo';
File::Path::make_path("$repo/lib");
open my $fh, '>', "$repo/lib/Acme.pm"
    or die "cannot write the fixture: $!";
print {$fh} "package Acme;\n\n1;\n";
close $fh;

for my $args (
    [ 'init', '-q' ],
    [ 'add',  '.' ],
    [
        '-c',     'user.name=t', '-c', 'user.email=t@t',
        'commit', '-q',          '-m', 'fixture'
    ],
    )
{
    system( $git, '-C', $repo, $args->@* ) == 0
        or die "git $args->@[0] failed: $?";
}
ok -d "$repo/.git", 'the fixture is a git repository';

my $config = {
    'binaries' => { 'git' => $git },
    'cache'    => {
        'directory' => $tmp->dirname . '/cache',
        'version'   => '1.00',
    },
    'gitrepo'    => $repo,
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

# the other request wins: it creates the directory, and our own make_path call
# then reports that it created nothing, exactly as a loser of the race does
my $make_path = \&File::Path::make_path;

{
    no warnings 'redefine';
    local *File::Path::make_path = sub ( $path, $options ) {
        $make_path->( $path, $options );
        return ();
    };

    my $dir   = eval { $grep->_build_cache };
    my $error = $@;

    is $error, '', 'the request that lost the race does not die';
    like $dir, qr{/cache/1[.]00/HEAD-}, 'and is given the cache directory';
    ok -d $dir, 'which exists on disk';
}

done_testing();
