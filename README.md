# PXDE::DesktopEntry

A read-only desktop-entry library for Linux and Perl 5.36 or newer.
Version 0.001 is under development. It has no X11, GUI or panel dependency.

```perl
use v5.36;
use PXDE::DesktopEntry;

my $entry = PXDE::DesktopEntry->new(file => '/usr/share/applications/example.desktop');
die join("\n", $entry->errors) unless $entry->valid;
say $entry->name;
my @argv = $entry->argv(files => ['/home/me/report.txt']);
```

`new(file => ...)` reads UTF-8. `new(text => ...)` accepts UTF-8 bytes or a
Perl character string. File I/O errors throw exceptions. Malformed content
returns an object with `valid` false and messages from `errors`. `diagnostics`
also includes invalid action diagnostics. An invalid action does not disable
an otherwise valid application.

Names, generic names, comments, icons and keywords use the message locale.
Pass `locale => 'fr_FR'` to the constructor to override the environment.
Metadata accessors are `name`, `generic_name`, `comment`, `icon`, `type`,
`hidden`, `no_display`, `terminal`, `dbus_activatable`, `categories` and
`keywords`. The last two return lists. `get($key)` returns a decoded scalar
or a copied array reference for list keys. `list($key)` returns a list.
`get` and `list` accept `group` and `locale` options.

`raw($key, $group)` returns the original value after whitespace around `=`
is removed; the default group is `Desktop Entry`. Unknown keys and groups
are retained. Unknown values are not interpreted. `groups` and `keys($group)`
return sorted names. There is no writing API.

`actions` returns usable action IDs in file order. Use `action_name($id)`,
`action_icon($id)` and `argv(action => $id)` to read and invoke an action.

`argv` returns a list, never a shell command. It accepts `files => [...]`
or `urls => [...]`. Singular placeholders reject multiple inputs: call once
per item. File placeholders require local paths; callers must download or
convert URLs themselves. Undefined quoting cases are rejected. Expansion
never reparses supplied data. A program explicitly named in Exec, including
a shell or interpreter, remains a program the application author chose.

Run the tests with `prove -lr t`, or `perl Makefile.PL && make test`.

See [specification notes](docs/specifications.md). Licensed under the
[MIT license](LICENSE). No CPAN publication is planned without explicit approval.
