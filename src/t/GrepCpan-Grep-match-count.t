use v5.36;

use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;
use File::Find  ();
use File::Path  ();
use File::Spec  ();
use File::Temp  ();
use POSIX       ();
use Time::HiRes qw{ sleep };

# A search wider than limit.files_per_search is answered from its raw cache
# file on the next call. The background child ends that file with a padding
# newline before the end marker, so counting the entries of the list instead of
# the lines that carry a path adds one phantom matching file, and makes
# is_incomplete read its line cap one file early.

my ($git) = grep { -x $_ } map {"$_/git"} File::Spec->path
    or skip_all 'missing git binary';

$grepcpan::VERSION = q[0.01];

my $tmp     = File::Temp->newdir( 'grep-count-XXXXXX', TMPDIR => 1 );
my $tmpdir  = $tmp->dirname;
my $repo    = "$tmpdir/repo";
my $pattern = 'BUILD';

# five matching files spread over two distributions
my @paths = (
    'distros/A/Alpha-1.00/Build.PL',
    'distros/A/Alpha-1.00/lib/Alpha.pm',
    'distros/A/Alpha-1.00/lib/Alpha/Extra.pm',
    'distros/B/Beta-2.00/Build.PL',
    'distros/B/Beta-2.00/lib/Beta.pm',
);

foreach my $path (@paths) {
    my $full = "$repo/$path";
    File::Path::make_path( $full =~ s{/[^/]+$}{}r );
    open( my $fh, '>', $full ) or die "cannot write $full: $!";
    print {$fh} "package X;\n\n# $pattern\n\n1;\n";
    close($fh) or die "cannot close $full: $!";
}

foreach my $cmd (
    [ 'init', '-q' ],
    [ 'add',  '.' ],
    [
        '-c',     'user.name=t', '-c', 'user.email=t@t',
        'commit', '-q',          '-m', 'fixture'
    ],
    )
{
    system( $git, '-C', $repo, @$cmd ) == 0 or die "git @$cmd failed";
}

# files_per_search below our five matches: the first answer is partial and the
# full list can only come back from the raw cache file
sub make_grep ( $cache_dir, %limit ) {
    return GrepCpan::Grep->new(
        config => {
            binaries   => { git       => $git },
            cache      => { directory => $cache_dir, version => '1' },
            gitrepo    => $repo,
            maxworkers => 2,
            nocache    => 0,
            limit      => {
                distros_per_page      => 30,
                files_git_run_bg      => 2000,
                files_per_search      => 2,
                search_context        => 3,
                search_context_distro => 10,
                search_context_file   => 60,
                %limit,
            },
            timeout => { grep_search => 30, user_search => 10 },
        }
    );
}

# the detached child finishes the raw cache once the parent stopped reading:
# wait for its end marker before asking the same search a second time
sub cache_settled ($cache_dir) {
    my $marker = GrepCpan::Grep::END_OF_FILE_MARKER();
    foreach ( 1 .. 100 ) {
        my @raw;
        File::Find::find(
            sub {
                push @raw, $File::Find::name if /\.cache\.raw\z/;
            },
            $cache_dir
        );
        foreach my $file (@raw) {
            open( my $fh, '<', $file ) or next;
            local $/;
            return 1 if ( <$fh> // '' ) =~ m{\Q$marker\E\n\z};
        }
        sleep 0.1;
    }

    return 0;
}

my $cache_dir = "$tmpdir/cache-count";
my $grep      = make_grep($cache_dir);

my $cold = $grep->do_search( search => $pattern );
is $cold->{search_in_progress}, 1,
    'a search wider than files_per_search is answered in progress';
is $cold->{match}{files}, 2,
    'its first answer holds the files it could read within the limit';

ok cache_settled($cache_dir), 'the background search finished its raw cache'
    or diag "no settled raw cache under $cache_dir";

my $warm = $grep->do_search( search => $pattern );
is $warm->{search_in_progress}, 0,
    'the answer from the raw cache is complete';
is $warm->{match}{files}, 5,
    'the padding newline of the raw cache is not counted as a matching file';
is $warm->{match}{distros}, 2, 'both matching distributions are counted';
is $warm->{is_incomplete}, 0,
    '5 files under a 2000 line cap is not truncated';

my $saved = $grep->do_search( search => $pattern );
is $saved->{match}{files},   5, 'the saved cache keeps the same file count';
is $saved->{match}{distros}, 2, 'and the same distro count';

# the file count stops at the line cap of the background search, and a cap the
# match count only reaches stays flagged: a line count can not tell a search of
# exactly its size from a truncated one
foreach my $case (
    [ 4, 4, 1, 'a cap under the match count truncates the search' ],
    [ 5, 5, 1, 'a cap equal to the match count is still flagged' ],
    [ 6, 5, 0, 'a cap above the match count is a complete search' ],
    )
{
    my ( $cap, $files, $incomplete, $name ) = @$case;
    my $capped_dir  = "$tmpdir/cache-cap-$cap";
    my $capped_grep = make_grep( $capped_dir, files_git_run_bg => $cap );

    $capped_grep->do_search( search => $pattern );
    ok cache_settled($capped_dir), "the raw cache capped at $cap settled"
        or diag "no settled raw cache under $capped_dir";

    my $capped = $capped_grep->do_search( search => $pattern );
    is $capped->{match}{files},  $files,      "$name: the file count";
    is $capped->{is_incomplete}, $incomplete, "$name: the truncation flag";
}

# each caching child writes inside the temp directory: let it finish before
# File::Temp removes the tree under its open handle
foreach ( 1 .. 200 ) {
    my $kid = waitpid( -1, POSIX::WNOHANG() );
    last       if $kid == -1;    # no child of ours left
    sleep 0.05 if $kid == 0;     # still caching in the background
}

done_testing;
