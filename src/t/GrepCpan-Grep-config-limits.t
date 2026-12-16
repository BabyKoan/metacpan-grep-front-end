use v5.36;

use Test2::Bundle::Extended;
use Test2::Tools::Explain;
use Test2::Plugin::NoWarnings;

use GrepCpan::Grep;
use File::Temp ();

# The four integer limits live under config->{limit} and reach the search code
# through the Simple::Accessor accessors named after them. Pin what they must
# do, whatever shape the _build_<name> methods reading them take in the source.

my @limits = qw{
    distros_per_page
    search_context
    search_context_distro
    search_context_file
};

# A temporary directory, never written by these accessors: they must not need
# the disk, and the path must never be one cache_cleanup() could purge.
my $tmp
    = File::Temp->newdir( "grep-limits-XXXXXX", DIR => q[/tmp], UNLINK => 1 );
my $tmpdir = $tmp->dirname;

# an object whose config holds exactly the given keys, plus a gitrepo
sub grep_with ($config) {

    return GrepCpan::Grep->new(
        config => {
            gitrepo => '/metacpan-cpan-extracted',
            cache   => { directory => "$tmpdir/cache", version => '0' },
            %{$config},
        }
    );
}

# every limit is read from its own key under 'limit', as an integer
my $grep = grep_with(

    # same-named keys outside 'limit' must not be used instead
    {
        distros_per_page      => '999',
        search_context        => '999',
        search_context_distro => '999',
        search_context_file   => '999',
        limit                 => {
            distros_per_page      => '30',
            search_context        => '5',
            search_context_distro => '10',
            search_context_file   => '60',
        }
    }
);

is scalar $grep->distros_per_page, 30, "distros_per_page comes from limit";
is scalar $grep->search_context,   5,  "search_context comes from limit";
is scalar $grep->search_context_distro, 10,
    "search_context_distro comes from limit";
is scalar $grep->search_context_file, 60,
    "search_context_file comes from limit";

# a fractional value is truncated like int() does, never rounded
is grep_with( { limit => { map { $_ => '12.9' } @limits } } )->$_, 12,
    "$_ truncated to 12"
    for @limits;

# a YAML scalar read as a padded string still gives its number
is grep_with( { limit => { map { $_ => "  7  " } @limits } } )->$_, 7,
    "$_ of a padded string is 7"
    for @limits;

# zero is a legitimate limit: returned, not treated as missing
is grep_with( { limit => { map { $_ => '0' } @limits } } )->$_, 0,
    "$_ of 0 is 0"
    for @limits;

# a missing limit is a configuration error: the accessor dies, naming the key,
# whether the key or the whole 'limit' section is absent
foreach my $key (@limits) {
    my %limit = map { $_ => '5' } @limits;
    delete $limit{$key};

    foreach my $config ( { limit => \%limit }, {} ) {
        my $description
            = $config->{limit}
            ? "without the $key key"
            : 'without a limit section';

        eval { grep_with($config)->$key };
        my $error = $@;

        like $error, qr{\QMissing configuration for limit.$key\E},
            "$key dies $description";
    }
}

done_testing;
