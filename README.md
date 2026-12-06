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

## Application catalog

```perl
use PXDE::DesktopEntry::Catalog;

my $catalog = PXDE::DesktopEntry::Catalog->new;
for my $entry ($catalog->applications) {
    say $entry->id . ': ' . $entry->name;
}
my @matches = $catalog->search('text editor');
```

The catalog searches `$XDG_DATA_HOME/applications` first, followed by each
`applications` directory in `$XDG_DATA_DIRS`. Defaults are
`$HOME/.local/share`, `/usr/local/share` and `/usr/share`. Relative XDG paths
are ignored. Flatpak export paths work when included in XDG_DATA_DIRS;
they are not hard-coded or added outside that search order.

For isolated tests or a custom catalog, pass `data_dirs => ['/my/data']`.
These are data directories, not their `applications` subdirectories.
`locale`, `desktop` (a colon-separated desktop list) and `path` (TryExec's
executable search path) may also be supplied. Defaults come from the
environment. The data paths and desktop selection are captured at construction.

Results are sorted by desktop-file ID. The highest-priority file wins before
filtering. Hidden tombstones, malformed overrides and NoDisplay entries do
not reveal a lower-priority application. A collision between `foo-bar.desktop`
and `foo/bar.desktop` in one root is resolved by lexical pathname order.
Unreadable files are reported by `errors` and skipped.

`applications` excludes malformed entries, non-Application types, Hidden,
NoDisplay, desktop-environment mismatches and unavailable TryExec programs.
`entry($id)` returns the winning entry even when filtered out; it may be
invalid, so check `valid`. `visible($entry)` applies the display filter.
`search($text)` matches every whitespace-separated term, without case,
against names, generic names, comments, keywords and categories. Menu layout
and category presentation are left to consumers.

`errors` returns a hash reference keyed by path. `refresh` rescans explicitly
and returns a changes hash containing sorted `added`, `removed` and `updated`
ID arrays. A change in which file supplies an ID counts as an update.

## Launching

Install Linux::Event 0.120 or newer to use launching or monitoring. Parsing,
Exec expansion and catalog discovery require only Perl core modules.

```perl
use Linux::Event::Loop;
my $loop = Linux::Event::Loop->new;
my $process = $entry->launch(
    loop => $loop,
    on_exit => sub ($process) {
        say 'exit: ' . ($process->exit_code // 'signal');
        $loop->stop;
    },
);
$loop->run;
```

`launch` returns a `Linux::Event::Kernel::Process`. It uses direct argument
execution and the entry's `Path` as the child's working directory. The
parent's current directory does not change. Setup failures throw exceptions.
Linux::Event owns reaping: keep the loop running until the child exits, and
do not independently call waitpid for that child. An `on_exit` callback is
optional; the default still allows cleanup. Dropping the process reference
does not stop monitoring, and destroying the loop does not kill the child.

The method accepts the `files`, `urls` and `action` options used by `argv`.
For Terminal=true entries, supply a terminal command prefix, for example
`terminal => ['xfce4-terminal', '--disable-server', '--execute']`. Choose
options suitable for your terminal; the library does not guess its interface.
The process object follows the terminal process, whose lifetime may differ
from the program inside it.

`stdin`, `stdout`, `stderr`, `on_stdout`, `on_stderr`, `on_stdout_eof`,
`on_stderr_eof`, `on_error` and `env` are passed to Linux::Event. Standard
streams default to inheritance. `env`, when supplied, replaces the complete
child environment. Executable lookup follows Linux::Event/posix_spawnp's
parent PATH; use an absolute executable if changing PATH for the child.

Character arguments are encoded using the process locale's codeset. Supply
`encoding => 'UTF-8'` when appropriate. Already encoded byte filenames remain
bytes. Encoding failures throw before starting a child. `argv` itself returns
Perl strings; callers executing those independently must handle encoding.

D-Bus activation is not implemented. A DBusActivatable entry fails clearly
unless `exec_fallback => 1` explicitly requests its Exec compatibility path.
An entry or action without Exec cannot use that fallback. Hidden entries
cannot be launched. Startup notification, activation tokens, remote downloads
and GPU hints are not implemented in this initial version.

## Event-driven updates

```perl
my $watch = $catalog->watch(
    loop => $loop,
    on_change => sub ($catalog, $changes) {
        say 'added: ' . join(', ', $changes->{added}->@*);
        say 'removed: ' . join(', ', $changes->{removed}->@*);
        say 'updated: ' . join(', ', $changes->{updated}->@*);
    },
);
$loop->run;
# Later: $catalog->unwatch;   # or $watch->cancel
```

One catalog can have one active watcher. The catalog owns it; retaining the
returned handle is optional. `active` reports whether the handle is running.
The callback receives the same ID-array structure as `refresh`, describing
changes to the visible application catalog. Identical metadata rewrites and
comment changes do not notify. The first `watch` call refreshes current state
without an initial callback.

Inotify watches application directories and their ancestors, covering missing
roots, atomic replacements and newly created subdirectories. Events are
coalesced for 50 ms; override this with `coalesce => 0.02`. Changed files are
reread individually. Directory changes rescan only affected subtrees. Queue
overflow triggers a recovery scan. There is no periodic polling.

Symlinked desktop files are read normally. Exported links and their target
paths are monitored, including target replacement and deletion. TryExec
executables and environment changes are not watched; use `refresh` for executable availability changes and a new catalog
for different XDG paths, locale or desktop settings.

Watch setup errors throw. Runtime watch errors stop monitoring and throw,
or call an optional `on_error => sub ($watch, $message) { ... }`. Exceptions
from consumer callbacks propagate through the loop. `unwatch` or catalog
destruction cancels watches and pending coalescing timers.

## Local testing

```sh
git switch feature/initial-distribution
perl Makefile.PL
make test
```

Without Linux::Event, launch and monitor tests skip. To require all tests:

```sh
cpanm 'Linux::Event@0.120'
PXDE_REQUIRE_ASYNC=1 make test
PXDE_REQUIRE_ASYNC=1 make disttest
make dist
perl tools/check-dist.pl PXDE-DesktopEntry-0.001.tar.gz
```

Tests create isolated temporary fixtures and launch only fixture programs.
They do not depend on installed desktop applications, X11 or a GUI. CI tests
Perl 5.36, 5.40 and 5.44, with archive and staged-installation checks.
