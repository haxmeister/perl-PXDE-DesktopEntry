package PXDE::DesktopEntry::Catalog;
use v5.36;
use Carp qw(croak);
use File::Spec ();
use File::Basename qw(dirname basename);
use Cwd qw(abs_path);
use JSON::PP ();
use PXDE::DesktopEntry;
our $VERSION = '0.001';

sub new ($class, %option) {
    my $dirs = delete $option{data_dirs};
    my $locale = delete $option{locale};
    my $desktop = delete($option{desktop}) // ($ENV{XDG_CURRENT_DESKTOP} // '');
    my $path = delete($option{path}) // ($ENV{PATH} // '/usr/bin:/bin');
    croak 'Unknown catalog options: ' . join(', ', sort keys %option) if %option;
    if (!defined $dirs) {
        my $home = $ENV{XDG_DATA_HOME};
        $home = ($ENV{HOME} // '') . '/.local/share' if !defined($home) || $home eq '';
        $dirs = [$home, split /:/, ($ENV{XDG_DATA_DIRS} || '/usr/local/share:/usr/share')];
    }
    croak 'data_dirs must be an array reference' unless ref($dirs) eq 'ARRAY';
    my %seen;
    my @roots;
    for my $dir (@$dirs) {
        next unless defined($dir) && !ref($dir) && $dir =~ m{\A/} && $dir !~ /\0/;
        my $root = File::Spec->canonpath("$dir/applications");
        push @roots, $root unless $seen{$root}++;
    }
    my $self = bless {
        roots => \@roots, locale => $locale, desktop => $desktop, path => $path,
        records => {}, directories => {}, links => {}, winners => {}, signatures => {}, io_errors => {},
    }, $class;
    $self->refresh;
    return $self;
}
sub roots ($self) { @{ $self->{roots} } }
sub _within ($path, $parent) { $path eq $parent || index($path, $parent eq "/" ? "/" : "$parent/") == 0 }
sub _scan ($self, $path, $rank, $visit = undef, $ancestors = undef) {
    my $root = $self->{roots}[$rank];
    if (!defined $ancestors) {
        $ancestors = {};
        # Incremental subtree scans need the same cycle guard as a root scan.
        my $parent = dirname($path);
        while (_within($parent, $root)) {
            my @st = stat $parent;
            $ancestors->{"$st[0]:$st[1]"} = 1 if @st;
            last if $parent eq $root;
            $parent = dirname($parent);
        }
    }
    if (-l $path) {
        my (@targets, %seen);
        my $link = $path;
        while (-l $link && !$seen{$link}++) {
            my $target = readlink $link;
            last unless defined $target;
            $target = File::Spec->rel2abs($target, dirname($link));
            my $parent = abs_path(dirname($target));
            $target = "$parent/" . basename($target) if defined $parent;
            push @targets, $target;
            $link = $target;
        }
        $self->{links}{$path} = \@targets if @targets;
    }
    if (-d $path) {
        my @st = stat $path;
        return unless @st;
        my $identity = "$st[0]:$st[1]";
        return if $ancestors->{$identity};
        $self->{directories}{$path} = $identity;
        $visit->($path) if $visit;
        opendir my $dh, $path or do { $self->{io_errors}{$path} = "Cannot read directory: $!"; return };
        my @names = sort grep { $_ ne '.' && $_ ne '..' } readdir $dh;
        closedir $dh;
        my %below = (%$ancestors, $identity => 1);
        $self->_scan("$path/$_", $rank, $visit, \%below) for @names;
        return;
    }
    return unless $path =~ /\.desktop\z/ && -f $path;
    my $relative = substr($path, length($root) + 1);
    (my $id = $relative) =~ s{/}{-}g;
    my $entry = eval { PXDE::DesktopEntry->new(file => $path, locale => $self->{locale}) };
    if (!$entry) { $self->{io_errors}{$path} = "$@"; return }
    $entry->{id} = $id;
    $self->{records}{$path} = { rank => $rank, id => $id, entry => $entry };
}
sub _rebuild ($self) {
    my %winner;
    for my $path (sort {
        $self->{records}{$a}{rank} <=> $self->{records}{$b}{rank} || $a cmp $b
    } keys %{ $self->{records} }) {
        my $record = $self->{records}{$path};
        $winner{$record->{id}} //= $record->{entry};
    }
    $self->{winners} = \%winner;
    my %next;
    my $json = JSON::PP->new->canonical;
    for my $entry ($self->applications) {
        $next{$entry->id} = $json->encode([$entry->file, $entry->{raw}]);
    }
    my $old = $self->{signatures};
    my $changes = {
        added => [sort grep { !exists $old->{$_} } keys %next],
        removed => [sort grep { !exists $next{$_} } keys %$old],
        updated => [sort grep { exists($old->{$_}) && $old->{$_} ne $next{$_} } keys %next],
    };
    $self->{signatures} = \%next;
    return $changes;
}
sub refresh ($self) {
    $self->{records} = {}; $self->{directories} = {}; $self->{links} = {}; $self->{io_errors} = {};
    for my $rank (0 .. $#{ $self->{roots} }) { $self->_scan($self->{roots}[$rank], $rank) }
    return $self->_rebuild;
}
sub _refresh_paths ($self, $paths, $visit = undef) {
    # Parent paths subsume dirty children. Ordinary file writes read one file.
    my @minimal;
    for my $path (sort { length($a) <=> length($b) || $a cmp $b } @$paths) {
        push @minimal, $path unless grep { _within($path, $_) } @minimal;
    }
    for my $path (@minimal) {
        for my $table (qw(records directories links io_errors)) {
            delete $self->{$table}{$_} for grep { _within($_, $path) } keys %{ $self->{$table} };
        }
        for my $rank (0 .. $#{ $self->{roots} }) {
            my $root = $self->{roots}[$rank];
            if (_within($path, $root)) { $self->_scan($path, $rank, $visit) }
            elsif (_within($root, $path)) { $self->_scan($root, $rank, $visit) }
        }
    }
    return $self->_rebuild;
}
sub _executable ($program, $path) {
    return 0 unless defined($program) && length($program) && $program !~ /\0/;
    return -f $program && -x _ if $program =~ m{\A/};
    return 0 if $program =~ m{/};
    for my $dir (split /:/, $path, -1) {
        my $file = (length($dir) ? $dir : '.') . "/$program";
        return 1 if -f $file && -x _;
    }
    return 0;
}
sub visible ($self, $entry) {
    return 0 unless $entry->valid && ($entry->type // '') eq 'Application';
    return 0 if $entry->hidden || $entry->no_display;
    my $try = $entry->get('TryExec');
    return 0 if defined($try) && !_executable($try, $self->{path});
    my %only = map { $_ => 1 } $entry->list('OnlyShowIn');
    my %not = map { $_ => 1 } $entry->list('NotShowIn');
    for my $desktop (split /:/, $self->{desktop}) {
        return 1 if $only{$desktop};
        return 0 if $not{$desktop};
    }
    return !defined($entry->raw('OnlyShowIn'));
}
sub entry ($self, $id) { $self->{winners}{$id} }
sub applications ($self) {
    return grep { $self->visible($_) } map { $self->{winners}{$_} } sort keys %{ $self->{winners} };
}
sub search ($self, $query) {
    my @words = grep { length } split /\s+/, fc($query);
    return grep {
        my $entry = $_;
        my $text = fc join ' ', map { $_ // '' }
            ($entry->name, $entry->generic_name, $entry->comment, $entry->keywords, $entry->categories);
        !grep { index($text, $_) < 0 } @words;
    } $self->applications;
}
sub errors ($self) {
    my %errors = %{ $self->{io_errors} };
    for my $record (values %{ $self->{records} }) {
        my @issues = $record->{entry}->diagnostics;
        $errors{$record->{entry}->file} = join('; ', @issues) if @issues;
    }
    return \%errors;
}
sub watch ($self, %option) {
    croak 'Catalog is already being watched' if $self->{monitor};
    require PXDE::DesktopEntry::Monitor;
    $self->{monitor} = PXDE::DesktopEntry::Monitor->new(catalog => $self, %option);
    return $self->{monitor};
}
sub unwatch ($self) {
    my $monitor = delete $self->{monitor};
    $monitor->cancel if $monitor;
    return;
}
sub DESTROY ($self) { $self->unwatch }
1;

__END__

=head1 NAME

PXDE::DesktopEntry::Catalog - Discover and monitor XDG applications

=head1 SYNOPSIS

    use v5.36;
    use PXDE::DesktopEntry::Catalog;
    my $catalog = PXDE::DesktopEntry::Catalog->new;
    say $_->name for $catalog->applications;
    my @found = $catalog->search('text editor');

=head1 METHODS

=head2 new(%options)

Options: C<data_dirs> (array of data roots, without the applications suffix),
C<locale>, C<desktop> (colon-separated environments), C<path> (TryExec search
path). Defaults use XDG and locale environment variables. Relative XDG roots
are ignored. First root wins. Results are sorted by desktop ID.

=head2 applications, search($query)

Return visible application entries. Search requires all whitespace-separated
terms to match metadata without case. Hidden, NoDisplay, malformed,
non-Application, unavailable TryExec and desktop mismatches are filtered.

=head2 entry($id), visible($entry), roots

Read the winning entry, apply visibility rules, or list application roots.
C<entry> can return an invalid or hidden entry. Filtering never exposes an
otherwise shadowed lower-priority entry.

=head2 errors

Return a hash reference of path-to-diagnostic strings.

=head2 refresh

Explicit full scan. Returns a hash reference with sorted ID arrays under
C<added>, C<removed> and C<updated>. Only visible catalog changes are reported.

=head2 watch(loop => $loop, on_change => $callback, %options)

Requires Linux::Event 0.120. One watcher per catalog. Callback arguments are
the catalog and a changes hash as above. Optional C<coalesce> is a positive
number of seconds (default 0.05). Optional C<on_error> receives the watcher
and an error string after monitoring stops. Without it, errors throw.

Uses inotify, not periodic polling. File changes reread individual entries;
directory changes scan affected subtrees. Atomic replacement, new directories,
missing roots and overflow recovery are handled. Comment-only edits do not
notify. Watch startup refreshes without a callback. See README.md for symlink
target, environment and TryExec monitoring boundaries.

The catalog owns the returned watcher; callers need not retain it. It offers
C<active> and C<cancel>. The watcher does not keep its catalog alive.

=head2 unwatch

Stop watching and cancel pending notifications. Catalog destruction also
stops its watcher.

=head1 LICENSE

MIT. Copyright 2026 Joshua S. Day.

=cut
