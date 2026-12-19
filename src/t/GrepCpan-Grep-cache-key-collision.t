use v5.036;

use Test2::V0;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;

use File::Temp ();
use File::Path ();
use File::Spec ();

# two searches whose fields hold the same text: q=/hel+o|Multi-Match/ in the
# distro Foo-Bar, and q=/hel+o/ in the distro glob Multi-Match|Foo-Bar. A cache
# key that joins the fields with '|' cannot tell them apart, so the second one
# is answered with the counts — and the file list — of the first.

my ($git) = grep { -x $_ } map {"$_/git"} File::Spec->path
    or skip_all 'missing git binary';

$grepcpan::VERSION = q[0.01];

my $tmp  = File::Temp->newdir( "grep-cache-key-XXXXXX", TMPDIR => 1 );
my $repo = $tmp->dirname . '/repo';

my %files = (
    'distros/M/Multi-Match/lib/Multi.pm' => <<'PERL',
package Multi;

sub hello {
    return "hello from Multi";
}

1;
PERL
    'distros/F/Foo-Bar/lib/Foo/Bar.pm' => <<'PERL',
package Foo::Bar;

sub hello {
    return "hello from Foo";
}

1;
PERL
);

foreach my $path ( sort keys %files ) {
    my $full = "$repo/$path";
    File::Path::make_path( $full =~ s{/[^/]+$}{}r );
    open( my $fh, '>', $full ) or die "Cannot write $full: $!";
    print {$fh} $files{$path};
    close $fh;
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

sub grep_with_cache ($cache_dir) {

    return GrepCpan::Grep->new(
        config => {
            binaries => { git => $git },
            cache    => {
                directory => $cache_dir,
                version   => '1'
            },
            gitrepo    => $repo,
            maxworkers => '1',
            nocache    => '0',
            limit      => {
                distros_per_page      => '30',
                files_git_run_bg      => '2000',
                files_per_search      => '60',
                search_context        => '3',
                search_context_distro => '10',
                search_context_file   => '60',
            },
            timeout => { grep_search => '30', user_search => '10' },
        }
    );
}

# what the page shows: the distros it lists, and the counts next to them
sub answer_for ( $grep, %opts ) {

    my $query = $grep->do_search(%opts);

    return {
        distros => [ sort map { $_->{distro} } $query->{results}->@* ],
        match   => [ $query->{match}{distros}, $query->{match}{files} ],
    };
}

my %narrow = (
    search        => 'hel+o|Multi-Match',
    search_distro => 'Foo-Bar'
);

my %wide = (
    search        => 'hel+o',
    search_distro => 'Multi-Match|Foo-Bar'
);

# each search on a cache of its own: the answer it deserves
my $narrow_alone
    = answer_for( grep_with_cache( $tmp->dirname . '/cache-narrow' ),
    %narrow );
my $wide_alone
    = answer_for( grep_with_cache( $tmp->dirname . '/cache-wide' ), %wide );

isnt $narrow_alone->{match}, $wide_alone->{match},
    'two searches, two answers, and different counts';

# the wide one reaches the shared cache first, the narrow one afterwards
my $shared = grep_with_cache( $tmp->dirname . '/cache-shared' );

is answer_for( $shared, %wide ), $wide_alone,
    'the search that filled the cache still answers as itself';

is answer_for( $shared, %narrow ), $narrow_alone,
    'the other search is not answered from that cache';

done_testing;
