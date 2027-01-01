use v5.036;

use Test2::V0;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;

use File::Path qw(make_path);
use File::Temp ();

use GrepCpan::Grep;

# 'qd' becomes a git pathspec. A '..' component moves that pathspec out of
# distros/: 'distros/./../*' is the whole repository, so the filter that should
# narrow the search widens it to everything the checkout holds.

my $git = '/usr/bin/git';

my $repo_dir  = File::Temp->newdir( 'grep-repo-XXXXXX',  TMPDIR => 1 );
my $cache_dir = File::Temp->newdir( 'grep-cache-XXXXXX', TMPDIR => 1 );

# one matching file under distros/, two outside it: the deep one is four
# components long, so massage_filepath would read it as a distro
for my $file ( 'distros/F/Foo-1.0/lib/Foo.pm',
    'outside/deep/tree/private.pm', 'README.md' )
{
    my $path = $repo_dir->dirname . "/$file";
    my ($base) = $path =~ m{^(.*)/};
    make_path($base) if defined $base;
    open my $fh, '>', $path or die "cannot write $path: $!";
    print {$fh} "my \$needle_here = 1;\n";
    close $fh;
}

system( $git, 'init', '-q', $repo_dir->dirname ) == 0
    or die "git init failed: $?";
system( $git, '-C', $repo_dir->dirname, 'add', '-A' ) == 0
    or die "git add failed: $?";
system(
    $git,                '-C', $repo_dir->dirname, '-c',
    'user.email=t@cpan', '-c', 'user.name=t',      'commit',
    '-q',                '-m', 'fixture'
    ) == 0
    or die "git commit failed: $?";

my $config = {
    binaries => { 'git' => $git },
    cache   => { directory => $cache_dir->dirname, version => "pathspec-$$" },
    gitrepo => $repo_dir->dirname,
    limit   => {
        'distros_per_page'      => '30',
        'files_git_run_bg'      => '2000',
        'files_per_search'      => '60',
        'search_context'        => '5',
        'search_context_distro' => '10',
        'search_context_file'   => '60'
    },
    maxworkers => '2',
    nocache    => '1',
    timeout    => { 'grep_search' => '900', 'user_search' => '18' }
};

my $grep = GrepCpan::Grep->new( config => $config );

# run the engine with git itself replaced by a recorder, so we read the exact
# arguments the pathspec builder produced
sub argv_for ( $grep, $distro, $filetype = undef, $ignore = undef ) {
    my @argv;
    no warnings 'redefine';
    local *GrepCpan::Grep::run_git_cmd_limit = sub ( $self, %opts ) {
        @argv = $opts{cmd}->@*;
        return [];
    };

    my $cache = $grep->_get_match_cache( 'needle_here', '--fixed-string',
        $distro, $filetype, 0, $ignore );

    return \@argv, $cache;
}

sub pathspecs ($argv) {
    my ( $seen, @paths ) = (0);
    for my $arg ( $argv->@* ) {
        if ($seen) { push @paths, $arg }
        else       { $seen = 1 if $arg eq '--' }
    }
    die "no -- separator in the git grep argv\n" unless $seen;
    return @paths;
}

subtest 'a distro filter cannot move the pathspec out of distros/' => sub {
    for my $distro ( '..', '^..', './..', '../*', '*/..', '../..' ) {
        my ( $argv, $cache ) = argv_for( $grep, $distro );
        my @paths = pathspecs($argv);

        is [ grep { !m{\Adistros/} } @paths ], [],
            "qd='$distro': the pathspec stays under distros/";
        is [ grep {m{(?:\A|/)\.\.(?:/|\z)}} @paths ], [],
            "qd='$distro': no '..' component reaches git";
    }
};

subtest 'a rejected filter is reported instead of silently ignored' => sub {
    for my $distro ( '..', '^..' ) {
        my ( $argv, $cache ) = argv_for( $grep, $distro );

        is [ pathspecs($argv) ], ['distros/'],
            "qd='$distro': a broken filter does not narrow the search";

        like $cache->{adjusted_request}->{qd}->{error} // '', qr{\.\.},
            "qd='$distro': the notice says why the filter was refused";
    }
};

subtest 'a real distro name still narrows the search' => sub {
    for my $case (
        [ 'Foo-1.0', 'distros/F/Foo-1.0/*' ],
        [ 'F..oo',   'distros/F/F..oo/*' ],
        [ '^Foo.*',  'distros/F/Foo*/*' ],
        )
    {
        my ( $distro, $want )  = $case->@*;
        my ( $argv,   $cache ) = argv_for( $grep, $distro );

        is [ pathspecs($argv) ], [$want], "qd='$distro': pathspec unchanged";
        ok !exists $cache->{adjusted_request}->{qd},
            "qd='$distro': no notice";
    }
};

sub show ($value) {
    return '-' unless defined $value;
    ( my $shown = $value ) =~ s{\n}{\\n}g;
    return "'$shown'";
}

# one git argument cannot carry a newline: q is stripped, the filters are refused
subtest 'no newline reaches git' => sub {
    my @cases = (
        [ "Foo-1.0\n", undef,         undef ],
        [ "*.pm\n",    undef,         undef ],
        [ undef,       "*.pm\n",      undef ],
        [ undef,       "*.pm, *.t\n", undef ],
        [ undef,       undef,         "*.md\n" ],
    );
    for my $case (@cases) {
        my ( $distro, $filetype, $ignore ) = $case->@*;
        my $label = join ' ',
            map { show($_) } ( $distro, $filetype, $ignore );
        my ( $argv, $cache ) = argv_for( $grep, $distro, $filetype, $ignore );
        is [ grep {/\n/} $argv->@* ], [], "no newline reaches git: $label";
    }
};

subtest 'the search itself stays inside distros/' => sub {

    # no recorder here: git really runs, so this is what a visitor would get
    my $cache
        = $grep->_get_match_cache( 'needle_here', '--fixed-string', '..',
        undef, 0, undef );

    is [ sort keys $cache->{distros}->%* ], ['Foo-1.0'],
        "qd='..': only a real distro is matched, nothing from outside";
    is $cache->{match}{files}, 1,
        "qd='..': the count is the filtered search, not the whole checkout";
};

done_testing;
