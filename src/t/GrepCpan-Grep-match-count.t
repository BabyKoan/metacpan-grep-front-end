use v5.36;

use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;
use Git::Repository ();
use File::Temp      ();
use File::Path      ();

# A finished background search leaves a file list behind, and the next identical
# search is answered from it. The writer appends a padding newline before the
# end marker, so that list carries one empty entry, and the count counted lines
# instead of files: 327 files where git grep finds 326, and a search with no
# match at all reporting one file.

my $git_bin = ( grep { -x $_ } qw{ /usr/bin/git /opt/homebrew/bin/git } )[0];
skip_all("no git binary available") unless $git_bin;

# current_version() puts the app version in the footer string
$grepcpan::VERSION = q{1.00};

my $tmp = File::Temp->newdir(
    "grep-match-count-XXXXXX",
    DIR    => '/tmp',
    UNLINK => 1
);
my $tmpdir    = $tmp->dirname;
my $cache_dir = "$tmpdir/cache";
my $repo      = "$tmpdir/repo";

sub write_file ( $file, $content ) {
    File::Path::make_path( $file =~ s{/[^/]+$}{/}r );
    open( my $fh, '>', $file ) or die "cannot write $file: $!";
    print {$fh} $content;
    close($fh) or die "cannot close $file: $!";
    return;
}

File::Path::make_path( $cache_dir, "$repo/distros/A/Al/lib",
    "$repo/distros/B/Bb/lib" );
write_file( "$repo/distros/A/Al/lib/Al.pm", "FINDME\n" );
write_file( "$repo/distros/B/Bb/lib/Bb.pm", "FINDME\n" );

Git::Repository->run( 'init', '-q', $repo );
my $r = Git::Repository->new( work_tree => $repo, { git => $git_bin } );
$r->run( 'add', '-A' );
$r->run( '-c', 'user.email=test@example.com', '-c', 'user.name=Test',
    'commit', '-q', '-m', 'init' );

my $grep = GrepCpan::Grep->new(
    config => {
        'binaries'   => { 'git'       => $git_bin },
        'cache'      => { 'directory' => $cache_dir, 'version' => '1.00' },
        'gitrepo'    => $repo,
        'maxworkers' => '2',
        'nocache'    => '0',
        'limit'      => {
            'distros_per_page'      => 30,
            'files_git_run_bg'      => 2000,
            'files_per_search'      => 60,
            'search_context'        => 5,
            'search_context_distro' => 10,
            'search_context_file'   => 60,
        },
        'timeout' => { 'grep_search' => 60, 'user_search' => 10 },
    }
);

my $marker = GrepCpan::Grep::END_OF_FILE_MARKER();

# A search answered from the raw cache file a finished background search leaves
# behind: one line per file, a padding newline, then the end marker.
sub search_answered_from_raw ( $self, $search, $raw_content ) {
    my @git_cmd = ( qw{grep -l --fixed-string -e}, $search, qw{-- distros/} );
    my $raw     = $self->_get_cache_file( [@git_cmd] ) . q{.raw};
    write_file( $raw, $raw_content );
    return $self->_get_match_cache( $search, q{--fixed-string}, q{}, q{} );
}

my $two_files = search_answered_from_raw( $grep, 'FINDME',
    join( qq{\n}, 'distros/A/Al/lib/Al.pm', 'distros/B/Bb/lib/Bb.pm' )
        . qq{\n\n$marker\n} );

is $two_files->{match}{files}, 2, 'a background answer counts the two files';
is $two_files->{match}{distros}, 2, 'and the two distros';
ok !$two_files->{search_in_progress}, 'and is a finished search';

my $no_match = search_answered_from_raw( $grep, 'NOMATCH', qq{\n$marker\n} );

is $no_match->{match}{files},   0, 'a search with no match counts no file';
is $no_match->{match}{distros}, 0, 'and no distro';

done_testing;
