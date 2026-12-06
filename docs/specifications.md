# Specification decisions

Reviewed on 2026-12-06 against the official latest editions:

- [Desktop Entry 1.5](https://specifications.freedesktop.org/desktop-entry/latest/)
- [XDG Base Directory 0.8](https://specifications.freedesktop.org/basedir/latest/)
- [Desktop Menu 1.1](https://specifications.freedesktop.org/menu/latest/)

The parser retains extension fields, validates known value types and uses
POSIX message-locale fallback. It tolerates CRLF line endings. Duplicate
keys/groups are errors. A Hidden tombstone may omit ordinary required fields.
Incomplete or invalid desktop actions are excluded from `actions`.

Exec uses desktop string decoding before command quoting. It is not shell
syntax. Unknown codes, incomplete quotes, repeated file/URL placeholders,
embedded list placeholders and field codes in quotes are rejected. Literal
percent escaping is supported inside quotes. Relative executable paths with
slashes are rejected; use an absolute path or a bare executable name.

Single-input expansion is explicit: multiple inputs produce an error rather
than silently dropping selections. Remote downloading is outside this
library. `%f`/`%F` accept local `files`; `%u`/`%U` accept `urls` or local
`files`. Missing input removes the placeholder without losing later arguments.

Discovery will follow XDG data path precedence and recursive desktop IDs.
Menu XML, category placement and icon-theme lookup belong to consumers.

D-Bus activation requires `org.freedesktop.Application` on the session bus.
The desktop filename determines the service name; its object path replaces
dots with slashes and hyphens with underscores. Launch requests use Activate,
Open or ActivateAction. This version will not implement a bus transport.
Exec fallback will require an explicit opt-in for DBusActivatable entries;
bus-only entries will report that activation is unsupported. Startup
notification and GPU-selection hints will be exposed but not implemented.
