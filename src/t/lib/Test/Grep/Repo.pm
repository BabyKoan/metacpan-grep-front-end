package Test::Grep::Repo;

# What a test needs from the outside world: a git binary to run, and a repository
# to search. The repository is the extracted CPAN when one is on disk — $GREPCPAN_TEST_REPO,
# the lite clone `make` puts next to this repository (AGENTS.md), or the path
# `make test` mounts inside Docker — and a throwaway repository with one commit
# when none is.

use v5.036;

use Exporter 'import';
use File::Path          ();
use File::Spec          ();
use File::Temp          ();
use FindBin             ();
use Git::Repository     ();
use Test2::Tools::Basic qw( skip_all );

our @EXPORT_OK
    = qw( git_bin cpan_extract need_cpan_extract temp_repo test_repo );

my @GIT_CANDIDATES = qw(
    /usr/bin/git
    /usr/local/bin/git
    /opt/homebrew/bin/git
    /opt/local/bin/git
);

# The lite clone `make` puts next to this repository, seen from src/t.
my $LITE_CLONE = "$FindBin::Bin/../../../metacpan-cpan-extracted-lite";

# Temp directories behind temp_repo(), held until the test process exits.
my @temp_dirs;

sub git_bin () {
    return ( grep { -x $_ } @GIT_CANDIDATES )[0];
}

# The extracted CPAN to search, or undef when none of the candidates is a git
# repository: $GREPCPAN_TEST_REPO, the lite clone beside this repository, the path
# the test container mounts.
sub cpan_extract () {
    for my $path ( $ENV{GREPCPAN_TEST_REPO},
        $LITE_CLONE, '/metacpan-cpan-extracted' )
    {
        next unless defined $path && length $path;
        return $path if -d $path  && -d File::Spec->catdir( $path, '.git' );
    }
    return;
}

# The extracted CPAN, or a skip naming where it was looked for. A test that asserts
# real CPAN content calls this as its first test.
sub need_cpan_extract () {
    my $extract = cpan_extract();
    skip_all 'no CPAN extract found — set GREPCPAN_TEST_REPO, clone '
        . '../metacpan-cpan-extracted-lite (AGENTS.md), or run `make test`'
        unless defined $extract;
    return $extract;
}

# A throwaway repository: the layout of the extract (distros/<letter>/<distro>/)
# with one distro, committed, so HEAD and git grep both work.
sub temp_repo () {
    my $git = git_bin();
    skip_all 'no git binary available' unless defined $git;

    my $dir = File::Temp->newdir(
        'grep-repo-XXXXXX',
        DIR    => '/tmp',
        UNLINK => 1
    );
    my $repo = File::Spec->catdir( $dir->dirname, 'extract' );
    my $lib = File::Spec->catdir( $repo, 'distros', 'A', 'Acme-1.00', 'lib' );

    File::Path::make_path($lib);
    my $file = File::Spec->catfile( $lib, 'Acme.pm' );
    open my $fh, '>', $file or die "cannot write $file: $!";
    print {$fh} "package Acme;\n# a match for a test search\n1;\n";
    close $fh or die "cannot close $file: $!";

    Git::Repository->run( 'init', '-q', $repo, { git => $git } );
    my $r = Git::Repository->new( work_tree => $repo, { git => $git } );
    $r->run( 'add', '-A' );
    $r->run(
        '-c',     'user.email=test@example.com',
        '-c',     'user.name=Test',
        'commit', '-q',
        '-m',     'test fixture'
    );

    push @temp_dirs, $dir;
    return $repo;
}

# A repository for a test that only needs one to exist: the extract when it is on
# disk, else temp_repo().
sub test_repo () {
    return cpan_extract() // temp_repo();
}

1;
