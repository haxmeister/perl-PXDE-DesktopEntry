package PXDE::DesktopEntry;
use v5.36;
use Carp qw(croak);
use Encode qw(decode FB_CROAK);
use File::Spec ();
use PXDE::DesktopEntry::Exec ();
our $VERSION = '0.001';

my %boolean = map { $_ => 1 } qw(Hidden NoDisplay Terminal DBusActivatable StartupNotify PrefersNonDefaultGPU SingleMainWindow);
my %list = map { $_ => 1 } qw(OnlyShowIn NotShowIn Actions MimeType Categories Implements Keywords);
my %localized = map { $_ => 1 } qw(Name GenericName Comment Icon Keywords);
my %string = map { $_ => 1 } qw(Type Version Name GenericName Comment Icon TryExec Exec Path StartupWMClass URL);
my %escape = (s => ' ', n => "\n", t => "\t", r => "\r", '\\' => '\\', ';' => ';');

sub new ($class, %option) {
    my $file = delete $option{file};
    my $text = delete $option{text};
    my $locale = delete $option{locale};
    croak 'Unknown constructor options: ' . join(', ', sort keys %option) if %option;
    croak 'Supply exactly one of file or text' if defined($file) == defined($text);
    if (defined $file) {
        croak 'file must be a path without NUL' if ref($file) || $file =~ /\0/ || $file eq '';
        $file = File::Spec->rel2abs($file);
        open my $fh, '<:raw', $file or croak "Cannot read $file: $!";
        local $/;
        $text = <$fh>;
        close $fh or croak "Cannot close $file: $!";
    }
    croak 'text must be a scalar' if ref $text;
    my $self = bless { file => $file, locale => $locale, raw => {}, values => {}, issues => {}, commands => {} }, $class;
    # Comments are uninterpreted bytes under section 3.1, even when their
    # bytes are not UTF-8. Keep their line breaks for diagnostic positions.
    $text =~ s/^#[^\n]*//mg;
    if (!utf8::is_utf8($text)) {
        eval { $text = decode('UTF-8', $text, FB_CROAK); 1 } or do {
            $self->_error('', 'Invalid UTF-8');
            return $self;
        };
    }
    $self->_parse($text);
    $self->_validate;
    return $self;
}
sub _error ($self, $group, $message) { push @{ $self->{issues}{$group} }, $message; return }
sub _decode ($raw, $is_list = 0) {
    my @values;
    my $value = '';
    my @chars = split //, $raw;
    while (@chars) {
        my $char = shift @chars;
        if ($char eq '\\') {
            croak 'Trailing backslash' unless @chars;
            my $next = shift @chars;
            croak "Unknown escape \\$next" unless exists($escape{$next}) && ($is_list || $next ne ';');
            $value .= $escape{$next};
        }
        elsif ($char eq ';' && $is_list) { push @values, $value; $value = '' }
        else { $value .= $char }
    }
    return $value unless $is_list;
    push @values, $value if length($value);
    return \@values;
}
sub _parse ($self, $text) {
    my ($group, $line_number) = ('', 0);
    for my $line (split /\n/, $text, -1) {
        ++$line_number;
        $line =~ s/\r\z//; # tolerate CRLF files
        next if $line =~ /\A(?:#|[ \t]*\z)/;
        if ($line =~ /\A\[([\x20-\x5a\x5c\x5e-\x7e]+)\]\z/) {
            $group = $1;
            $self->_error('', "Line $line_number: Desktop Entry must be the first group")
                if !keys(%{ $self->{raw} }) && $group ne 'Desktop Entry';
            $self->_error('', "Line $line_number: duplicate group $group") if exists $self->{raw}{$group};
            $self->{raw}{$group} //= {};
            next;
        }
        if (!$group || $line !~ /\A([A-Za-z0-9-]+(?:\[[A-Za-z0-9_.@-]+\])?)[ \t]*=[ \t]*(.*)\z/) {
            $self->_error('', "Line $line_number: malformed entry");
            next;
        }
        my ($key, $raw) = ($1, $2);
        if (exists $self->{raw}{$group}{$key}) {
            $self->_error($group, "Line $line_number: duplicate key $key");
            next;
        }
        $self->{raw}{$group}{$key} = $raw;
        my ($base) = $key =~ /\A([^\[]+)/;
        next unless $boolean{$base} || $list{$base} || $string{$base};
        my $ok = eval {
            croak 'Localized variant is not allowed' if $key ne $base && !$localized{$base};
            croak 'Literal control character' if $raw =~ /[\x00-\x1f\x7f]/;
            croak 'Non-ASCII string value' if !$localized{$base} && $raw =~ /[^\x00-\x7f]/;
            my $value;
            if ($boolean{$base}) {
                croak 'Boolean must be true or false' unless $raw eq 'true' || $raw eq 'false';
                $value = $raw eq 'true' ? 1 : 0;
            }
            else { $value = _decode($raw, $list{$base}) }
            $self->{values}{$group}{$key} = $value;
            1;
        };
        $self->_error($group, "Line $line_number ($key): $@") unless $ok;
    }
}
sub _validate ($self) {
    my $main = 'Desktop Entry';
    if (!exists $self->{raw}{$main}) { $self->_error('', 'Missing Desktop Entry group'); return }
    for my $group (sort keys %{ $self->{raw} }) {
        for my $key (sort keys %{ $self->{raw}{$group} }) {
            if ($key =~ /\A(.+)\[.+\]\z/ && !exists $self->{raw}{$group}{$1}) {
                $self->_error($group, "Localized $key requires an unlocalized key");
            }
        }
    }
    # Hidden tombstones are sufficient to mask a lower-priority application.
    unless ($self->hidden) {
        $self->_error($main, 'Missing Type') unless length($self->type // '');
        $self->_error($main, 'Missing Name') unless length($self->get('Name', locale => 'C') // '');
        my $type = $self->type // '';
        $self->_error($main, "Unknown Type $type") if $type && $type !~ /\A(?:Application|Link|Directory)\z/;
        $self->_error($main, 'Missing URL') if $type eq 'Link' && !length($self->get('URL') // '');
        $self->_error($main, 'Missing Exec') if $type eq 'Application' && !$self->dbus_activatable && !length($self->get('Exec') // '');
    }
    my %only = map { $_ => 1 } $self->list('OnlyShowIn');
    $self->_error($main, 'Desktop appears in both OnlyShowIn and NotShowIn') if grep { $only{$_} } $self->list('NotShowIn');
    for my $group ($main, map { "Desktop Action $_" } $self->list('Actions')) {
        next unless exists $self->{raw}{$group};
        if ($group ne $main) {
            $self->_error($group, 'Missing action Name') unless length($self->get('Name', group => $group, locale => 'C') // '');
            $self->_error($group, 'Missing action Exec') unless $self->dbus_activatable || length($self->get('Exec', group => $group) // '');
        }
        my $exec = $self->get('Exec', group => $group);
        next unless defined $exec;
        eval { $self->{commands}{$group} = PXDE::DesktopEntry::Exec->compile($exec); 1 }
            or $self->_error($group, "Invalid Exec: $@");
    }
}
sub id ($self) { $self->{id} }
sub file ($self) { $self->{file} }
sub groups ($self) { sort keys %{ $self->{raw} } }
sub keys ($self, $group = 'Desktop Entry') { sort keys %{ $self->{raw}{$group} // {} } }
sub raw ($self, $key, $group = 'Desktop Entry') { ($self->{raw}{$group} // {})->{$key} }
sub errors ($self) { map { @{ $self->{issues}{$_} // [] } } ('', 'Desktop Entry') }
sub diagnostics ($self) { map { @{ $self->{issues}{$_} } } sort CORE::keys %{ $self->{issues} } }
sub valid ($self) { !scalar($self->errors) }
sub _locale_keys ($locale) {
    $locale =~ s/\.[^@]*//;
    return () if $locale eq 'C' || $locale eq 'POSIX';
    my ($lang, $country, $modifier) = $locale =~ /\A([^_@]+)(?:_([^@]+))?(?:@(.+))?\z/;
    return () unless defined $lang;
    return (
        (defined($country) && defined($modifier) ? "$lang\_$country\@$modifier" : ()),
        (defined($country) ? "$lang\_$country" : ()),
        (defined($modifier) ? "$lang\@$modifier" : ()), $lang,
    );
}
sub get ($self, $key, %option) {
    my $group = delete($option{group}) // 'Desktop Entry';
    my $locale = delete($option{locale}) // $self->{locale}
        // ($ENV{LC_ALL} || $ENV{LC_MESSAGES} || $ENV{LANG} || 'C');
    croak 'Unknown get options' if %option;
    my $values = $self->{values}{$group} // {};
    my $selected = $key;
    if ($localized{$key}) {
        for my $loc (_locale_keys($locale)) {
            if (exists $values->{"$key\[$loc\]"}) { $selected = "$key\[$loc\]"; last }
        }
    }
    my $value = $values->{$selected};
    return [@$value] if ref($value) eq 'ARRAY';
    return $value if exists $values->{$selected};
    return $self->raw($selected, $group) unless $string{$key} || $list{$key} || $boolean{$key};
    return undef;
}
sub list ($self, $key, %option) { my $v = $self->get($key, %option); return ref($v) eq 'ARRAY' ? @$v : () }
sub name ($self) { $self->get('Name') }
sub generic_name ($self) { $self->get('GenericName') }
sub comment ($self) { $self->get('Comment') }
sub icon ($self) { $self->get('Icon') }
sub type ($self) { $self->get('Type') }
sub hidden ($self) { $self->get('Hidden') // 0 }
sub no_display ($self) { $self->get('NoDisplay') // 0 }
sub terminal ($self) { $self->get('Terminal') // 0 }
sub dbus_activatable ($self) { $self->get('DBusActivatable') // 0 }
sub categories ($self) { $self->list('Categories') }
sub keywords ($self) { $self->list('Keywords') }
sub actions ($self) {
    return () unless ($self->type // '') eq 'Application';
    my %seen;
    return grep {
        /\A[A-Za-z0-9-]+\z/ && !$seen{$_}++ && exists($self->{raw}{"Desktop Action $_"})
            && !@{ $self->{issues}{"Desktop Action $_"} // [] }
    } $self->list('Actions');
}
sub action_name ($self, $id) { $self->get('Name', group => "Desktop Action $id") }
sub action_icon ($self, $id) { $self->get('Icon', group => "Desktop Action $id") }
sub argv ($self, %option) {
    croak 'Invalid desktop entry: ' . join('; ', $self->errors) unless $self->valid;
    croak 'Only Application entries have argv' unless ($self->type // '') eq 'Application';
    my $action = delete $option{action};
    croak 'Unknown argv options: ' . join(', ', sort grep { $_ ne 'files' && $_ ne 'urls' } CORE::keys %option)
        if grep { $_ ne 'files' && $_ ne 'urls' } CORE::keys %option;
    my $group = 'Desktop Entry';
    if (defined $action) {
        croak "Unknown or invalid action $action" unless grep { $_ eq $action } $self->actions;
        $group = "Desktop Action $action";
    }
    my $command = $self->{commands}{$group} // croak 'No usable Exec (D-Bus activation may be required)';
    return $command->expand(%option, name => $self->name, icon => $self->icon, file => $self->file);
}
sub launch ($self, %option) {
    require PXDE::DesktopEntry::Launch;
    return PXDE::DesktopEntry::Launch->start($self, %option);
}
1;

__END__

=head1 NAME

PXDE::DesktopEntry - Read Linux desktop entries and expand Exec arguments

=head1 SYNOPSIS

    use v5.36;
    use PXDE::DesktopEntry;
    my $entry = PXDE::DesktopEntry->new(file => '/path/app.desktop');
    die join("\n", $entry->errors) unless $entry->valid;
    say $entry->name;
    my @argv = $entry->argv(files => ['/path/report.txt']);

=head1 DESCRIPTION

Read-only UTF-8 desktop-entry support for Perl 5.36 and newer. No GUI or X11
libraries are required. See the distribution's README.md for the full guide.

=head1 METHODS

=head2 new(file => $path, locale => $locale)

Read a file. Alternatively pass C<text> containing UTF-8 bytes or decoded
characters. Supply exactly one of C<file> and C<text>. C<locale> is optional;
its default is LC_ALL, LC_MESSAGES, LANG, then C. I/O errors throw. Malformed
content produces an object whose C<valid> is false.

=head2 valid, errors, diagnostics

C<errors> returns main-entry error strings. C<diagnostics> also includes action
errors. Invalid actions are ignored without disabling a valid main entry.

=head2 name, generic_name, comment, icon, type

Scalar metadata accessors. Localizable values use locale fallback.

=head2 hidden, no_display, terminal, dbus_activatable

Boolean metadata, false when absent.

=head2 categories, keywords

Return lists of decoded strings. Keywords are localized.

=head2 get($key, group => $group, locale => $locale)

Decoded scalar or copied array reference. Group and locale are optional.
Unknown keys return uninterpreted raw values. Absent keys return undef.

=head2 list($key, %options)

Return decoded list values, or an empty list for an absent/non-list key.

=head2 raw($key, $group), groups, keys($group)

Read original values or sorted group/key names. Default group: Desktop Entry.
Unknown fields are retained. There is no editing API.

=head2 file, id

Absolute source filename, or undef for text input. C<id> is assigned only by
a L<PXDE::DesktopEntry::Catalog>.

=head2 actions, action_name($id), action_icon($id)

C<actions> returns usable action IDs in file order. Name and icon are localized.

=head2 argv(files => \@files, urls => \@urls, action => $id)

Return a direct-execution argument list. All options are optional; files and
URLs are mutually exclusive. C<action> selects a listed valid action.
Single-input field codes reject multiple inputs. File field codes accept
local files only. No shell parsing, downloading or interpolation occurs.
Malformed commands throw. This returns Perl strings; encode character data
before passing to byte-oriented execution APIs.

=head2 launch(loop => $loop, %options)

Return a Linux::Event::Kernel::Process. Requires Linux::Event 0.120. Supports
argv options, C<terminal> argument prefix, C<encoding>, C<exec_fallback>,
C<on_exit>, C<on_error>, and Linux::Event stdio options documented in README.md.
The loop owns reaping and must run until exit. Path sets the child's cwd.
D-Bus activation is unsupported; explicit C<exec_fallback =E<gt> 1> permits
Exec compatibility launching. Hidden entries cannot be launched.

=head1 LICENSE

MIT. Copyright 2026 Joshua S. Day.

=cut
