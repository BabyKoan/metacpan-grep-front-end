use v5.36;

use Test2::V0;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;

use File::Spec      ();
use File::Temp      ();
use Git::Repository ();

use Test::Grep::Repo qw( git_bin cpan_extract temp_repo test_repo );

my $git = git_bin();
ok( defined $git && -x $git, 'git_bin returns an executable git' )
    or note 'no git binary here';

my $own = temp_repo();
{
    local $ENV{GREPCPAN_TEST_REPO} = $own;
    is cpan_extract(), $own, 'GREPCPAN_TEST_REPO names the extract used';
}

my $plain
    = File::Temp->newdir( 'grep-plain-XXXXXX', DIR => '/tmp', UNLINK => 1 );
{
    local $ENV{GREPCPAN_TEST_REPO} = $plain->dirname;
    isnt cpan_extract(), $plain->dirname,
        'a directory that is not a git repository is not taken for an extract';
}

ok -d File::Spec->catdir( $own, '.git' ), 'temp_repo builds a git repository';

my $r = Git::Repository->new( work_tree => $own, { git => $git } );
like $r->run(qw{rev-parse --short HEAD}), qr{^[0-9a-f]{4,}$},
    'temp_repo has a commit, so HEAD resolves';
is [ $r->run(qw{grep -l match}) ], ['distros/A/Acme-1.00/lib/Acme.pm'],
    'temp_repo holds a distro in the layout of the extract, searchable by git grep';

ok -d File::Spec->catdir( test_repo(), '.git' ),
    'test_repo returns a git repository whether or not an extract is present';

done_testing;
