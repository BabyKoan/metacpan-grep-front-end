package GrepCpan::Grep;

use v5.036;
use GrepCpan::std;

use Git::Repository ();
use Sereal          ();

=pod

git grep -l to a file to cache the result ( limit it to 200 files and run it in background after ?? )
use this list for pagination
then do a query for a set of files with context

grepcpan@grep.cpan.me [~/minicpan_grep.git]# time git grep -C15 -n xyz HEAD | head -n 200

=cut

use Simple::Accessor qw{
    config git cache distros_per_page search_context
    search_context_file search_context_distro
    git_binary root HEAD
};

use POSIX              qw{:sys_wait_h setsid};
use Time::HiRes        ();
use File::Path         ();
use File::Slurper      ();
use IO::Handle         ();
use IO::Select         ();
use Fcntl              qw(:flock SEEK_END);
use Errno              qw(EWOULDBLOCK);

use FindBin;
use utf8;

use Digest::MD5 qw( md5_hex );
use Encode      ();

use constant END_OF_FILE_MARKER => qq{##______END_OF_FILE_MARKER______##};
use constant TOO_BUSY_MARKER    => qq{##______TOO_BUSY_MARKER______##};

# a run that answered nothing because git itself failed, followed by git's message
use constant GREP_ERROR_MARKER => qq{##______GREP_ERROR______##};

use constant CACHE_IS_ENABLED => 1;

sub _build_git($self) {

    my $gitdir = $self->massage_path( $self->config()->{'gitrepo'} );
    die qq{Invalid git directory $gitdir}
        unless defined $gitdir && -d $gitdir;

    return Git::Repository->new(
        work_tree => $gitdir,
        { git => $self->git_binary }
    );
}

sub _build_git_binary($self) {

    my $git = $self->config()->{'binaries'}->{'git'};
    return $git if $git && -x $git;
    $git = qx{which git};
    chomp $git;

    return $git;
}

sub _build_HEAD($self) {

    my $head = $self->git()->run(qw{rev-parse --short HEAD});
    chomp $head if defined $head;
    die unless length($head);

    return $head;
}

sub cpan_index_at($self) {

    my $now          = time();
    my $last_refresh = $self->{_cpan_index_last_refresh_at} // 0;

    # cache the value for 90 minutes
    if ( !$last_refresh || ( $now - $last_refresh ) > ( 60 * 90 ) ) {
        $self->{_cpan_index_last_refresh_at} = $now;
        $self->{_cpan_index_at}              = $self->_build_cpan_index_at();
    }

    return $self->{_cpan_index_at};
}

sub _build_cpan_index_at($self) {

    # git log -n1 --date=format:'%B %-d %Y' --pretty=format:'%ad'
    my $out = $self->git()->run(
        'log',                        '-n1',
        q[--date=format:'%B %-d %Y'], q[--pretty=format:'%ad']
    ) // '';
    chomp $out;
    $out =~ s{['"]}{}g;

    return $out;
}

sub _build_cache($self) {

    my $dir
        = $self->_current_cache_version_directory() . '/HEAD-' . $self->HEAD;

    $dir = $self->massage_path($dir);

    return $dir if -d $dir;

    File::Path::make_path( $dir, { mode => oct(711), } )
        or die "Failed to create $dir: $!";
    die unless -d $dir;

    # cleanup after directory structure creation
    $self->cache_cleanup($dir);

    return $dir;
}

sub _current_cache_version_directory($self) {

    return ( $self->config()->{'cache'}->{'directory'} ) . '/'
        . ( $self->config()->{'cache'}->{'version'} || 0 );
}

sub _build_root($self) {

    # hard code root dir in production
    return $self->config()->{'root_dir'} if $self->config()->{'root_dir'};

    return $FindBin::Bin . '/';
}

sub cache_cleanup( $self, $current_cachedir = undef ) {    # aka tmpwatch

    return unless $current_cachedir;

    my @path = split qr{/}, $current_cachedir;

    if ( my $cache_root = $self->config()->{'cache'}->{'directory'} ) {

        # purge old cache versions
        if ( opendir( my $tmp_dh, $cache_root ) ) {
            foreach my $dir ( readdir($tmp_dh) ) {
                next if $dir eq '.' || $dir eq '..';
                my $fdir = $cache_root . '/' . $dir;
                next
                    if $dir eq
                    ( $self->config()->{'cache'}->{'version'} || 0 );
                next if -l $fdir;
                next unless -d $fdir;
                next unless length $fdir > 5;

         # kind of dangerous but should be ok, we are controlling these values
                File::Path::remove_tree( $fdir, { safe => 1 } )
                    or warn "Failed to remove $fdir: $!";
            }
        }
    }

    if ( my $version_cache = $self->_current_cache_version_directory() ) {

        # purge old HEAD directories for the same version
        if ( opendir( my $tmp_dh, $version_cache ) ) {
            foreach my $dir ( readdir($tmp_dh) ) {
                next if $dir eq '.' || $dir eq '..';
                my $fdir = $version_cache . '/' . $dir;
                next if -l $fdir;
                next unless -d $fdir;
                next if $fdir eq $current_cachedir;

                # purge old cache, in the same weird fashion
                File::Path::remove_tree( $fdir, { safe => 1 } )
                    or warn "Failed to remove $fdir: $!";
            }
        }
    }

    return;
}

sub massage_path ( $self, $s ) {

    return unless length $s;

    my $appdir = $self->root;
    $appdir =~ s{/(?:bin|t)/?$}{};

    $s =~ s{~APPDIR~}{$appdir}g;

    return $s;
}

# The four builders below turn one key of the 'limit' section of the config
# into an integer. A key that is not configured is a mistake, so each one dies
# instead of inventing a default.
sub _build_distros_per_page($self) {

    my $v = $self->config()->{limit}{distros_per_page};
    die "Missing configuration for limit.distros_per_page" unless defined $v;

    return int($v);
}

sub _build_search_context($self) {

    my $v = $self->config()->{limit}{search_context};
    die "Missing configuration for limit.search_context" unless defined $v;

    return int($v);
}

sub _build_search_context_distro($self) {

    my $v = $self->config()->{limit}{search_context_distro};
    die "Missing configuration for limit.search_context_distro"
        unless defined $v;

    return int($v);
}

sub _build_search_context_file($self) {

    my $v = $self->config()->{limit}{search_context_file};
    die "Missing configuration for limit.search_context_file"
        unless defined $v;

    return int($v);
}

# Strip newlines and NULs, which one git argument cannot carry: rewriting any
# other character would change the regex. git runs without a shell.
sub _sanitize_search($s) {

    return undef unless defined $s;
    $s =~ s{[\n\0]}{}g;

    return $s;
}

sub _get_git_grep_flavor($s) {

    # regular characters
    return q{--fixed-string}
        if !defined $s || $s =~ qr{^[\p{L}\p{M}0-9&_'"~:;<>,/ =]+$};
    return q{-P};
}

# idea use git rev-parse HEAD to include it in the cache name

sub do_search ( $self, %opts ) {

    my ( $search, $search_distro, $search_file, $filetype,
        $caseinsensitive, $ignore_files, )
        = (
        $opts{search},          $opts{search_distro},
        $opts{search_file},     $opts{filetype},
        $opts{caseinsensitive}, $opts{ignore_files},
        );

    # one spelling of the distro filter everywhere it is used: the git
    # pathspec, the cached distro lookup, and the page count below
    $search_distro = $opts{search_distro}
        = _normalize_distro_filter($search_distro);

    my $t0 = [Time::HiRes::gettimeofday];

    # an empty pattern would make git grep list every file of CPAN
    return $self->_no_search_result($t0)
        unless defined $search && $search =~ m{\S};

    $search = _sanitize_search($search);

    # pick the flavor from characters: most UTF-8 bytes are not \p{L}
    $opts{flavor} = _get_git_grep_flavor($search);

    # git and md5_hex take bytes, and the files hold UTF-8
    $opts{search} = Encode::encode( 'UTF-8', $search );
    my $results = $self->_do_search(%opts);

    my $cache             = $results->{cache};
    my $output            = $results->{output};
    my $is_a_known_distro = $results->{is_a_known_distro};

    # git refused the pattern (or failed): say so, never answer "no results"
    if ( my $error = $cache->{search_error} ) {
        my $what = $error =~ m{-e option} ? 'Invalid regular expression'
            :                                'Search failed';
        return $self->_no_search_result(
            $t0, { q => { error => "$what: $error", value => $search } } );
    }

    my $elapsed = sprintf( "%.3f",
        Time::HiRes::tv_interval( $t0, [Time::HiRes::gettimeofday] ) );

    return {
        is_incomplete      => $cache->{is_incomplete}      || 0,
        search_in_progress => $cache->{search_in_progress} || 0,
        is_too_busy        => $cache->{is_too_busy}        || 0,
        match              => $cache->{match},
        adjusted_request   => $cache->{adjusted_request} // {},
        results            => $output,
        time_elapsed       => $elapsed,
        is_a_known_distro  => $is_a_known_distro,
        page_count         => $self->_page_count( $cache, $search_distro,
            $is_a_known_distro, $search_file ),
        version            => $self->current_version(),
    };
}

# the do_search answer for a search that never runs git
sub _no_search_result ( $self, $t0, $adjusted_request = {} ) {
    return {
        is_incomplete      => 0,
        search_in_progress => 0,
        is_too_busy        => 0,
        match              => { files => 0, distros => 0 },
        adjusted_request   => $adjusted_request,
        results            => [],
        time_elapsed       => sprintf( "%.3f",
            Time::HiRes::tv_interval( $t0, [Time::HiRes::gettimeofday] ) ),
        is_a_known_distro => 0,
        page_count        => 1,
        version           => $self->current_version(),
    };
}

sub _do_search ( $self, %opts ) {

    my ( $search, $flavor, $page, $search_distro, $search_file,
        $filetype, $caseinsensitive, $ignore_files )
        = (
        $opts{search},          $opts{flavor},
        $opts{page},            $opts{search_distro},
        $opts{search_file},     $opts{filetype},
        $opts{caseinsensitive}, $opts{ignore_files}
        );

    $page //= 0;
    $page = 0 if $page < 0;

    #
    my $cache
        = $self->_get_match_cache( $search, $flavor, $search_distro,
        $filetype, $caseinsensitive, $ignore_files );

    my $is_a_known_distro
        = defined $search_distro
        && length $search_distro
        && exists $cache->{distros}->{$search_distro};

    my $context = $self->search_context();    # default context
    if ( defined $search_file ) {
        $context = $self->search_context_file();
    }
    elsif ($is_a_known_distro) {
        $context = $self->search_context_distro();
    }

    my $files_to_search
        = $self->get_list_of_files_to_search( $cache, $search, $page,
        $search_distro, $search_file, $filetype );    ## notidy

    # can also probably simply use Git::Repo there
    my $matches;

    if ( scalar @$files_to_search ) {
        my @git_cmd = ('grep');
        push @git_cmd, '-i' if $caseinsensitive;
        push @git_cmd,
            (
            '-n', '--heading', '-C', $context, $flavor, '-e', $search, '--',
            @$files_to_search
            );
        my @out = $self->git->run(@git_cmd);
        $matches = \@out;
    }

    my $output = _parse_git_grep_output( $matches, $cache );

    return {
        cache             => $cache,
        output            => $output,
        is_a_known_distro => $is_a_known_distro
    };
}

sub _parse_git_grep_output ( $matches, $cache ) {

    my @output;
    my $current_file;
    my @diffblocks;
    my $diff = '';
    my $line_number;
    my $start_line;
    my @matching_lines;

    my $add_block = sub {
        return unless $diff && length($diff);
        push @diffblocks,
            {
            code       => $diff,
            start_at   => $start_line || 1,
            matchlines => [@matching_lines]
            };
        return;
    };

    my $process_file = sub {
        return unless defined $current_file;
        $add_block->();

        my ( $where, $distro, $shortpath ) = massage_filepath($current_file);
        return unless length $shortpath;

        my $result = $cache->{distros}->{$distro} // {};
        $result->{distro}  //= $distro;
        $result->{matches} //= [];

        push @{ $result->{matches} },
            { file => $shortpath, blocks => [@diffblocks] };

        # same distro hash from the cache: add it once
        return
            if scalar @output
            && $output[-1] eq $result;
        push @output, $result;

        return;
    };

    my $qr_match_line = qr{^([0-9]+)([-:])};

    foreach my $line (@$matches) {

        # new file header (--heading mode: appears once per file)
        if ( $line =~ m{^distros/} ) {
            $process_file->() if defined $current_file;
            $current_file = $line;
            @diffblocks   = ();
            $diff         = '';
            undef $start_line;
            undef $line_number;
            @matching_lines = ();
            next;
        }

        if ( $line eq '--' ) {

            # block separator within the same file — save current block
            $add_block->();
            $diff = '';
            undef $start_line;
            undef $line_number;
            @matching_lines = ();
            next;
        }

        next unless $line =~ s/$qr_match_line//;
        my ( $new_line, $prefix ) = ( $1, $2 );

        $start_line //= $new_line;

        # git prints bytes: decode before cutting so no character is split
        $line = Encode::decode( 'UTF-8', $line );

        # cap long lines (minified js and the like)
        if ( length($line) > 250 ) {
            $line = substr( $line, 0, 250 ) . '...';
        }
        if ( !defined $line_number || $new_line == $line_number + 1 ) {
            push @matching_lines, $new_line if $prefix eq ':';
            $diff .= $line . "\n";
        }
        else {
            $add_block->();
            $diff = $line . "\n";
        }
        $line_number = $new_line;
    }
    $process_file->();

    return \@output;
}

sub current_version($self) {
    my $now       = time();
    my $cache_ttl = 600;      # 10 minutes in seconds

    # Check if we need to refresh the cache
    if (   !exists $self->{__version__}
        || !exists $self->{__version_timestamp__}
        || ( $now - $self->{__version_timestamp__} ) > $cache_ttl )
    {

        $self->{__version__} = join(
            '-',
            $grepcpan::VERSION,
            'cache' => $self->config()->{'cache'}->{'version'},
            'cpan'  =>
                eval { scalar $self->git->run(qw{rev-parse --short HEAD}) }
                // '',
        );

        $self->{__version_timestamp__} = $now;
    }

    return $self->{__version__};
}

# The distro filter is a glob: '::' reads as '-', a leading '^' anchors it,
# '*' and '.*' match anything, and every other character is literal.
sub _distro_filter_regex($distro) {
    return undef unless defined $distro && length $distro;
    $distro =~ s{::+}{-}g;
    my $anchor = $distro =~ s{^\^}{} ? '^' : '';
    my $re     = join '',
        map { m{^\.?\*$} ? '.*' : quotemeta } split m{(\.?\*)}, $distro;
    return qr{$anchor$re}i;
}

# Turn the MetaCPAN spelling of a distro filter into the name the cached distro
# table uses: '::' reads as '-', a leading '^' is dropped (the directory
# structure already anchors it) and '.*' is the regex spelling of '*'.
sub _normalize_distro_filter ($distro) {
    return $distro unless defined $distro;
    $distro =~ s{::+}{-}g;
    $distro =~ s{^\^}{};
    $distro =~ s{\.\*}{*}g;
    return $distro;
}

# Pages the pager has to offer, counting the list get_list_of_files_to_search
# actually walks: every file of a known distro, otherwise one candidate file per
# distro matching the glob. A single file (the ?f= view) is one page.
sub _page_count ( $self, $cache, $distro, $is_a_known_distro, $search_file ) {

    return 1 if defined $search_file && length $search_file;

    my $total;
    if ($is_a_known_distro) {
        $total = scalar $cache->{distros}{$distro}{files}->@*;
    }
    else {
        my $distro_re = _distro_filter_regex($distro);
        my @distros   = $distro_re
            ? grep { $_ =~ $distro_re } keys $cache->{distros}->%*
            : keys $cache->{distros}->%*;
        $total = @distros;
    }

    return int( ( $total - 1 ) / $self->distros_per_page ) + 1;
}

sub get_list_of_files_to_search( $self, $cache, $search, $page, $distro,
    $search_file, $filetype )
{

# try to get one file per distro except if we do not have enough distros matching
# maybe sort the files by distros having the most matches ??

    my @flat_list;    # full flat list before pagination

    # if we have enough distros
    my $limit = $self->distros_per_page;
    if ( defined $distro && exists $cache->{distros}->{$distro} ) {

        # let's pick all the files for this distro: as we are looking for it
        return [] unless exists $cache->{distros}->{$distro};
        my $prefix = $cache->{distros}->{$distro}->{prefix};
        @flat_list = map { $prefix . '/' . $_ }
            @{ $cache->{distros}->{$distro}->{files} };    # all the files
        if ( defined $search_file ) {
            @flat_list = grep { $_ eq $prefix . '/' . $search_file }
                @flat_list;    # make sure the file is known and sanitize
        }
    }
    else {                     # pick one single file per distro
        my $distro_re = _distro_filter_regex($distro);
        @flat_list = map {
            my $distro = $_;  # warning this is over riding the input variable
            my $prefix        = $cache->{distros}->{$distro}->{prefix};
            my $list_of_files = $cache->{distros}->{$distro}->{files};
            my $candidate     = $list_of_files->[0];    # only the first file
            if ( scalar @$list_of_files > 1 ) {

                # try to find a more perlish file first
                foreach my $f (@$list_of_files) {
                    if ( $f =~ qr{\.p[lm]$} ) {
                        $candidate = $f;
                        last;
                    }
                }
            }

            # use our best candidate ( and add our prefix )
            $prefix . '/' . $candidate;
            }
            grep {
            my $key  = $_;
            my $keep = 1;

            # check if there is a distro filter and apply it
            if ($distro_re) {
                $keep = $key =~ $distro_re ? 1 : 0;
            }
            $keep;
            }
            sort keys %{ $cache->{distros} };
    }

    # now do the pagination
    # page 0: from 0 to limit - 1
    # page 1: from limit to 2 * limit - 1
    # page 2: from 2*limit to 3 * limit - 1

    my @short;
    my $offset = $page * $limit;
    if ( $offset <= scalar @flat_list ) {    # offset protection
        @short = splice( @flat_list, $page * $limit, $limit );
    }

    return \@short;
}

sub _save_cache ( $self, $cache_file, $cache ) {

    # cache is disabled
    return if $self->config()->{nocache};

    # write aside then rename: a reader sees no file or a complete one
    my $tmp_file = "$cache_file.tmp.$$";
    Sereal::write_sereal( $tmp_file, $cache );
    rename( $tmp_file, $cache_file )
        or die "Cannot rename $tmp_file to $cache_file: $!";

    my $raw_cache_file = $cache_file . '.raw';
    unlink($raw_cache_file) if -e $raw_cache_file;

    return;
}

sub _get_cache_file ( $self, $keys, $type = undef ) {

    $type //= q[search-ls];
    $type .= '-';

    my $cache_file
        = ( $self->cache() // '' ) . '/'
        . $type
        . md5_hex( join( q{|}, map { defined $_ ? $_ : '' } @$keys ) )
        . '.cache';

    return $cache_file;
}

sub _load_cache ( $self, $cache_file ) {

    return unless CACHE_IS_ENABLED;

    # cache is disabled
    return if $self->config()->{nocache};

    return unless defined $cache_file && -e $cache_file;

    my $data;
    eval { $data = Sereal::read_sereal($cache_file); 1 } or do {
        warn "Corrupt cache file $cache_file: $@";
        unlink $cache_file;
        return;
    };

    return $data;
}

sub _parse_and_check_query_filetype ( $self, $query_filetype,
    $adjusted_request = {} )
{

    return unless length $query_filetype;

    my $rules = $self->_parse_query_filetype($query_filetype);

    my $r     = $rules // [];
    my $value = join( ',', @$r );
    $query_filetype =~ s{\s+}{}g;
    if ( $query_filetype ne $value ) {
        $adjusted_request->{'qft'} = {
            error =>
                "Incorrect search filter: invalid characters - $query_filetype",
            value => $value,
        };
    }

    return $rules;
}

sub _parse_query_filetype ( $self, $query_filetype ) {

    return unless defined $query_filetype;
    return unless length $query_filetype;

    my @filetypes = split( /\s*,\s*/, $query_filetype );
    @filetypes
        = grep { length($_) && m{^ [a-zA-Z0-9_\-\.\*\[\]\?]+ $}x } @filetypes;

    # ignore rules using '..'
    return if grep {m{\.\.}} @filetypes;

    return \@filetypes;
}

sub _parse_and_check_ignore_files ( $self, $ignore_files,
    $adjusted_request = {} )
{

    return unless length $ignore_files;

    my $rules = $self->_parse_ignore_files($ignore_files);

    if ( !$rules ) {
        $adjusted_request->{'qifl'} = {
            error => "Incorrect ignore files: invalid characters.",
            value => $ignore_files,    # not updated
        };
    }

    return $rules;
}

# convert a string of patterns (file to exclude) to a list of git rules to ignore the path
# t/*, *.md, *.json, *.yaml, *.yml, *.conf, cpanfile, LICENSE, MANIFEST, INSTALL, Changes, Makefile.PL, Build.PL, Copying, *.SKIP, *.ini, README
sub _parse_ignore_files ( $self, $ignore_files ) {

    return unless length $ignore_files;

    my @ignorelist = grep { length($_) && m{^ [a-zA-Z0-9_\-\.\*/\[\]\?]+ $}x }
        split( /\s*,\s*/, $ignore_files );

    # ignore rules using '..'
    return if grep {m{\.\.}} @ignorelist;

    return unless scalar @ignorelist;

    my @rules;
    foreach my $ignore (@ignorelist) {
        $ignore = '/*' . $ignore unless $ignore =~ m{^\*};
        push @rules, qq[:!$ignore];
    }

    return \@rules;
}

sub _get_match_cache(
    $self, $search, $flavor, $search_distro, $query_filetype,
    $caseinsensitive = 0,
    $ignore_files = undef
    )
{

    $caseinsensitive //= 0;

    my $gitdir = $self->git()->work_tree;
    my $limit  = $self->config()->{limit}->{files_per_search} or die;

    my @git_cmd = qw{grep -l};
    push @git_cmd, q{-i} if $caseinsensitive;
    push @git_cmd, $flavor, '-e', $search, q{--}, q{distros/};

    my @keys_for_cache = (
        $flavor,          $caseinsensitive ? 1 : 0,
        $search,          $search_distro, $query_filetype,
        $caseinsensitive, $ignore_files // ''
    );

    # use the full cache when available -- need to filter it later
    my $request_cache_file = $self->_get_cache_file( \@keys_for_cache );
    if ( my $load = $self->_load_cache($request_cache_file) ) {
        return $load if $load;
    }

    my $adjusted_request = {};

    $search_distro = _normalize_distro_filter($search_distro);

    # the distro can either come from url or the query with some glob
    if (   defined $search_distro
        && length($search_distro)
        && $search_distro =~ qr{^([0-9a-zA-Z_\*\.])[0-9a-zA-Z_\*\.\-]*$} )
    {
        # replace the disros search
        $git_cmd[-1]
            = q{distros/}
            . $1 . '/'
            . $search_distro
            . '/*';    # add a / to do not match some other distro
    }

    # filter on some type files distro + query filetype
    if (
        my $rules = $self->_parse_and_check_query_filetype(
            $query_filetype, $adjusted_request
        )
        )
    {
        my $base_search   = $git_cmd[-1];
        my $is_first_rule = 1;
        foreach my $rule (@$rules) {

            my $search = $base_search . '*' . $rule;

            if ($is_first_rule) {
                $git_cmd[-1] = $search;
                $is_first_rule = 0;
                next;
            }

            push @git_cmd, $search;
        }
    }

    if (
        my $rules = $self->_parse_and_check_ignore_files(
            $ignore_files, $adjusted_request
        )
        )
    {
        push @git_cmd, $rules->@*;
    }

    # fallback to a shorter search ( and a different cache )
    my $cache_file = $self->_get_cache_file( [@git_cmd] );
    if ( my $load = $self->_load_cache($cache_file) ) {
        return $load if $load;
    }

    my $raw_cache_file = $cache_file . q{.raw};

    my $raw_limit = $self->config()->{limit}->{files_git_run_bg};

    my $list_files = $self->run_git_cmd_limit(
        cache_file       => $raw_cache_file,
        cmd              => [@git_cmd],     # git command
        limit            => $limit,
        limit_bg_process => $raw_limit,     #files_git_run_bg
                                            #pre_run => sub { chdir($gitdir) }
    );

    # remove the final marker if there
    my $search_in_progress = 1;

    if ( scalar @$list_files && $list_files->[-1] eq END_OF_FILE_MARKER() ) {
        pop @$list_files;
        $search_in_progress = 0;
    }

    # every worker slot was taken: no search started, so no later request will
    # answer better than this one, and nothing here is worth caching
    my $too_busy
        = !!( scalar @$list_files && $list_files->[0] eq TOO_BUSY_MARKER() );
    if ($too_busy) {
        @$list_files = ();
        $search_in_progress = 0;
    }

    # git answered nothing because it failed: keep its message, the run is over
    my $search_error = q{};
    if (    @$list_files
        && substr( $list_files->[-1], 0, length GREP_ERROR_MARKER() )
        eq GREP_ERROR_MARKER() )
    {
        $search_error = substr( pop @$list_files, length GREP_ERROR_MARKER() );
        $search_in_progress = 0;
    }

    my $cache = {
        distros            => {},
        search             => $search,
        search_in_progress => $search_in_progress,
        is_too_busy        => $too_busy,
    };
    $cache->{search_error} = $search_error if length $search_error;
    my $match_files = scalar @$list_files;
    $cache->{is_incomplete} = 1 if $match_files >= $raw_limit;

    my $last_distro;
    foreach my $line (@$list_files) {
        my ( $where, $distro, $shortpath ) = massage_filepath($line);
        next unless defined $shortpath;
        $last_distro = $distro;
        my $prefix = join '/', $where, $distro;
        $cache->{distros}->{$distro} //= { files => [], prefix => $prefix };
        push @{ $cache->{distros}->{$distro}->{files} }, $shortpath;
    }

    if ( $cache->{is_incomplete} )
    {    # flag the last distro as potentially incomplete
        $cache->{distros}->{$last_distro}->{'is_incomplete'} = 1;
    }

    $cache->{match} = {
        files   => $match_files,
        distros => scalar keys $cache->{distros}->%*,
    };
    $cache->{adjusted_request} = $adjusted_request;

    # neither a failed run nor a refused one is an answer: caching either would
    # repeat it until the cache version changes, so only a search that ran is
    # worth saving
    if (   !$search_in_progress
        && !length $search_error
        && !$too_busy )
    {

        # a cache the disk refuses is not a failed search either: the results
        # are already here, so answer them and let the log name the disk
        eval {
            $self->_save_cache( $request_cache_file, $cache );
            $self->_save_cache( $cache_file,         $cache );
            1;
        } or do {
            my $why = $@ || 'unknown error';
            chomp $why;
            warn "Cannot cache this search, answering it uncached: $why";
        };
        unlink $raw_cache_file if -e $raw_cache_file;
    }

    return $cache;
}

sub massage_filepath ($line) {
    my ( $where, $letter, $distro, $shortpath ) = split( q{/}, $line, 4 );
    $where  //= '';
    $letter //= '';
    $where .= '/' . $letter;
    return ( $where, $distro, $shortpath );
}

# Is a grep still writing this cache file? Its writer locks the file for its
# whole life, and the kernel drops that lock the moment the writer dies, so a
# lock we can take ourselves proves the search is over without its marker.
# The age of the file cannot: a killed search leaves a young file behind.
sub _grep_is_running ( $self, $cache_file ) {

    return 0 unless -e $cache_file;

    # The writer stops itself after grep_search seconds, so past that age no
    # lock can be held by a live one. This is the bound for the two cases the
    # probe below cannot answer — a file we cannot open for writing, and a
    # filesystem where flock is refused — which would else look like a search
    # that never ends.
    my $age     = time() - ( ( stat($cache_file) )[9] // 0 );
    my $max_age = $self->config->{timeout}->{grep_search} // 600;
    return 0 if $age > $max_age;

    # +< keeps the bytes: opening must not truncate a search we are reading
    open( my $fh, '+<', $cache_file ) or return 1;

    return 0 if flock( $fh, LOCK_EX | LOCK_NB );

    # held by a live writer, or locking is refused here: either way we cannot
    # prove the writer died, so leave the partial result alone
    return 1;
}

sub run_git_cmd_limit ( $self, %opts ) {

    my $cache_file = $opts{cache_file};
    my $cmd        = $opts{cmd} // die;
    ref $cmd eq 'ARRAY' or die "cmd should be an ARRAY ref";
    my $limit            = $opts{limit}            || 10;
    my $limit_bg_process = $opts{limit_bg_process} || $limit;

    my @lines;

    if ( $cache_file && -e $cache_file && !$self->config()->{nocache} ) {

        while ( waitpid( -1, WNOHANG ) > 0 ) {
            1;
        };    # catch any zombies we could have from previous run

        # latin-1 keeps the bytes git wrote; read_lines dies on error
        my @from_cache = File::Slurper::read_lines( $cache_file, 'latin-1' );

        # the marker is the writer's own word that the search is over
        return \@from_cache
            if @from_cache && $from_cache[-1] eq END_OF_FILE_MARKER();

        # without the marker the search may still be running, or its writer
        # may have died mid-write: only the lock on the file tells them apart
        return \@from_cache if $self->_grep_is_running($cache_file);

        # an interrupted search: run it again, the child truncates the file
    }

    local $| = 1;
    local $SIG{'USR1'} = sub {exit}; # avoid a race condition and exit cleanly

    #my $child_pid = open( my $from_kid, "-|" ) // die "Can't fork: $!";

    local $SIG{'CHLD'} = 'DEFAULT';

    my ( $from_kid, $CW ) = ( IO::Handle->new(), IO::Handle->new() );
    pipe( $from_kid, $CW ) or die "Fail to pipe $!";
    $CW->autoflush(1);

    my $child_pid = fork();
    die "Fork failed" unless defined $child_pid;

    local $SIG{'ALRM'} = sub { die "Alarm signal triggered - $$" };

    if ($child_pid) {    # parent process
        close($CW);      # the pipe reaches EOF as soon as the child exits
        my $c = 1;
        alarm( $self->config->{timeout}->{user_search} );
        eval {
            while ( my $line = readline($from_kid) ) {
                chomp $line;
                if ( $c == 1 && $line eq TOO_BUSY_MARKER() ) {
                    push @lines, $line;    # the caller tells the user
                    last;
                }
                push @lines, $line;
                last if ++$c > $limit;

                last if $line eq END_OF_FILE_MARKER();

                # keep the error line: the caller turns it into a message
                last if substr( $line, 0, length GREP_ERROR_MARKER() )
                    eq GREP_ERROR_MARKER();
            }
            1;
        };
        alarm(0);    # also on the too-busy and the timeout paths
        close($from_kid);
        kill 'USR1' => $child_pid;
        while ( waitpid( -1, WNOHANG ) > 0 ) {
            1;
        };    # catch what we can at this step... the process is running in bg
    }
    else {
        # in kid process
        close($from_kid);
        local $| = 1;
        my $current_pid       = $$;
        my $can_write_to_pipe = 1;

        # stop writing once the parent stops reading; a caught signal,
        # unlike 'IGNORE', goes back to its default when git is exec'd
        local $SIG{'PIPE'} = sub { $can_write_to_pipe = 0 };
        local $SIG{'USR1'} = sub {
            $can_write_to_pipe = 0;
            close($CW);
            open STDIN,  '<', '/dev/null';
            open STDOUT, '>', '/dev/null';
            open STDERR, '>', '/dev/null';
            setsid();

            return;
        };

        my $run;

        local $SIG{'ALRM'} = sub {
            warn "alarm triggered while running git command";

            if ( ref $run ) {
                my $pid;
                local $@;
                $pid = eval { $run->pid };
                if ($pid) {
                    warn "killing 'git' process $pid...";
                    if ( kill( 0, $pid ) ) {
                        sleep 2;
                        kill( 9, $pid );
                    }
                }
            }

            die
                "alarm triggered while running git command: git grep too long...";
        };

        # limit our search in time...
        alarm( $self->config->{timeout}->{grep_search} // 600 )
            ;    # make sure we always have a value set
        $opts{pre_run}->() if ref $opts{pre_run} eq 'CODE';

        my $lock = $self->check_if_a_worker_is_available();
        if ( !$lock ) {
            print {$CW} TOO_BUSY_MARKER() . "\n";
            exit 42;
        }

        say "Running in kid command: " . join( ' ', 'git', @$cmd );
        say "KID is caching to file ", $cache_file;

        my $to_cache;

        if ($cache_file) {
            $to_cache = IO::Handle->new;
            open( $to_cache, q{>}, $cache_file )
                or do {
                    # a cache we cannot open must not cost the answer: git runs
                    # anyway, the results go through the pipe only
                    warn "Cannot open cache file $cache_file: $!";
                    $to_cache = undef;
                };
            if ($to_cache) {
                $to_cache->autoflush(1);

                # hold the lock until we exit: a reader that can take it
                # instead knows we died and runs the search again. Best
                # effort, because a filesystem without flock must not stop
                # searches, and a lock held for the moment by a reader's probe
                # is not worth a line of log.
                flock( $to_cache, LOCK_EX | LOCK_NB )
                    or warn "Cannot lock $cache_file: $!"
                    unless $!{EWOULDBLOCK};
            }
        }

        $run = $self->git->command(@$cmd);
        my $log     = $run->stdout;
        my $counter = 1;

        while ( readline $log ) {
            print {$CW} $_
                if $can_write_to_pipe;    # return the line to our parent
            if ($to_cache) {
                print {$to_cache} $_
                    or do {
                        # a half written raw cache has no end marker, so no
                        # reader will take it for a result: drop the cache
                        warn "Cannot write cache file $cache_file: $!";
                        $to_cache = undef;
                    };
            }
            last if ++$counter > $limit_bg_process;
        }
        # git's stderr goes to a pipe close() would throw away, so take it now
        # — without ever blocking: a run we stopped early can leave git waiting
        # on a full stdout pipe, and waiting on its stderr would hang the kid
        my $stderr = q{};
        if ( my $err_fh = $run->stderr ) {
            my $poll  = IO::Select->new($err_fh);
            my $chunk = q{};
            $stderr .= $chunk
                while $poll->can_read(0) && sysread( $err_fh, $chunk, 1024 );
        }
        $run->close;

        # git grep answers 0 (a match) or 1 (none); a killed run keeps its
        # "search in progress" path, so report only a clean non-answer
        if ( !$run->signal && $run->exit > 1 ) {
            my ($why) = grep {length} split m{\n}, $stderr;
            $why //= 'git grep exited with status ' . $run->exit;
            $why =~ s{\A(?:fatal|error): \s*}{};
            $why = substr $why, 0, 200;

            close $to_cache if defined $to_cache;
            unlink $cache_file
                if $cache_file;    # a failed run must not look like a search
            print {$CW} GREP_ERROR_MARKER() . $why . "\n" if $can_write_to_pipe;
            exit 1;
        }

        if ($to_cache) {
            print {$to_cache}
                qq{\n};    # in case of the last line did not had a newline
            print {$to_cache} END_OF_FILE_MARKER() . qq{\n};
        }
        print {$CW} END_OF_FILE_MARKER() . qq{\n} if $can_write_to_pipe;
        say "-- Request finished by kid: $counter lines - "
            . join( ' ', 'git', @$cmd );
        exit $?;
    }

    return \@lines;
}

sub check_if_a_worker_is_available($self) {

    my $maxworkers = $self->config->{maxworkers} || 1;

    my $dir = $self->cache();
    return unless -d $dir;

    foreach my $id ( 1 .. $maxworkers ) {
        my $f = $dir . '/worker-id-' . $id;
        open( my $fh, '>', $f ) or next;
        if ( flock( $fh, LOCK_EX | LOCK_NB ) ) {
            seek( $fh, 0, SEEK_END );
            print {$fh} "$$\n";
            return $fh;
        }
    }

    return;
}

1;
