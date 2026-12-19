use strict;
use warnings;

use Test2::Bundle::Extended;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;

# A cache of distros, three files per page. No git needed: _page_count and
# get_list_of_files_to_search only read this table.
my $config = {
    'binaries' => { 'git' => '/usr/bin/git' },
    'cache'    => {
        'directory' => '/tmp/grepcpan-test-pagecount',
        'version'   => '0.01'
    },
    'gitrepo' => '/nonexistent',
    'nocache' => 1,
    'limit'   => {
        'distros_per_page'      => 3,
        'files_git_run_bg'      => 2000,
        'files_per_search'      => 60,
        'search_context'        => 5,
        'search_context_distro' => 10,
        'search_context_file'   => 60,
    },
};

my $grep = GrepCpan::Grep->new( config => $config );

sub make_cache {
    my (%distros) = @_;
    return {
        distros => {
            map {
                my $files = $distros{$_};
                $_ => {
                    prefix => "distros/$_",
                    files  => [ map {"lib/His/Part$_.pm"} 1 .. $files ],
                };
            } keys %distros
        },
    };
}

my $seven = make_cache( map { ( "Distro$_" => 1 ) } 1 .. 7 );

is $grep->_page_count( $seven, undef, 0, undef ), 3,
    'seven distros, three per page: three pages';

my $six = make_cache( map { ( "Distro$_" => 1 ) } 1 .. 6 );

is $grep->_page_count( $six, undef, 0, undef ), 2,
    'a list that fills its pages exactly does not add an empty page';

is $grep->_page_count( make_cache( One => 1 ), undef, 0, undef ), 1,
    'one page holds a short list';

is $grep->_page_count( make_cache(), undef, 0, undef ), 1,
    'no result is still one page';

# A known distro is paginated by its files, not by the distro count.
my $big = make_cache( 'Acme-Foo' => 7, 'Other' => 1 );

is $grep->_page_count( $big, 'Acme-Foo', 1, undef ), 3,
    'a distro with seven files is three pages, not one';

is $grep->_page_count( $big, 'Acme-Foo', 0, 'lib/His/Part1.pm' ), 1,
    'the single-file view is one page';

# A glob distro filter counts only the distros it lets through.
my $glob = make_cache( 'Mojo-7' => 1, 'MojoX-1' => 1, 'Catalyst' => 1 );

is $grep->_page_count( $glob, 'Mojo*', 0, undef ), 1,
    'a glob counts the distros it matches: Mojo-7 and MojoX-1 on one page';

# The MetaCPAN spelling of a distro is the cached name: '::' reads as '-', a
# leading '^' is dropped, and '.*' is the regex spelling of '*'.
my @spellings = (
    [ 'Acme::Foo'       => 'Acme-Foo' ],
    [ '^Acme::Foo'      => 'Acme-Foo' ],
    [ 'Acme.*'          => 'Acme*' ],
    [ 'Acme-Foo'        => 'Acme-Foo' ],
    [ 'Mojo::Base::IOL' => 'Mojo-Base-IOL' ],
);

for my $spelling (@spellings) {
    my ( $raw, $expected ) = @$spelling;
    is GrepCpan::Grep::_normalize_distro_filter($raw), $expected,
        "'$raw' is the distro '$expected'";
}

is GrepCpan::Grep::_normalize_distro_filter(undef), undef,
    'no distro filter stays no distro filter';

# The spelling reaches the file list, so ::-spelled distros show all their files
# instead of the single candidate the unknown-distro branch picks.
{
    my $distro = GrepCpan::Grep::_normalize_distro_filter('Acme::Foo');

    my @sizes = map {
        scalar $grep->get_list_of_files_to_search( $big, 'test', $_, $distro,
            undef, undef )->@*
    } 0 .. 2;

    is \@sizes, [ 3, 3, 1 ],
        'a ::-spelled distro shows every page of its files, not one candidate';
}

done_testing;
