package PXDE::DesktopEntry::Catalog;
use v5.36;
use Carp qw(croak);
use File::Spec ();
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
        records => {}, directories => {}, winners => {}, signatures => {}, io_errors => {},
    }, $class;
    $self->refresh;
    return $self;
}
sub roots ($self) { @{ $self->{roots} } }
sub _within ($path, $parent) { $path eq $parent || index($path, $parent eq "/" ? "/" : "$parent/") == 0 }
sub _scan ($self, $path, $rank, $visit = undef, $ancestors = {}) {
    my $root = $self->{roots}[$rank];
    if (-d $path) {
        my @st = stat $path;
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
    $self->{records} = {}; $self->{directories} = {}; $self->{io_errors} = {};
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
        for my $table (qw(records directories io_errors)) {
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
