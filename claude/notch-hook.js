// Claude Code hook: sends permission requests and notifications to the Dynamic Island notch.
// Register it for PermissionRequest (and optionally Notification and Stop) in ~/.claude/settings.json:
//   {"type": "command", "command": "gjs -m <extension dir>/claude/notch-hook.js"}
// When the extension isn't running, or nobody answers, it prints nothing and Claude asks in the terminal.
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

const BUS_NAME = 'org.gnome.Shell.Extensions.DynamicIsland';
const PATH = '/org/gnome/Shell/Extensions/DynamicIsland';
const IFACE = `${BUS_NAME}.Agents`;
const CALL_TIMEOUT_MS = 10 * 60 * 1000;

function readStdin() {
    const [, bytes] = Gio.File.new_for_path('/dev/stdin').load_contents(null);
    return new TextDecoder().decode(bytes);
}

function call(method, arg, timeout) {
    return Gio.DBus.session.call_sync(BUS_NAME, PATH, IFACE, method, new GLib.Variant('(s)', [arg]),
        method === 'Ask' ? new GLib.VariantType('(s)') : null, Gio.DBusCallFlags.NO_AUTO_START, timeout, null);
}

// Only gnome-shell may answer: any other program owning the name could approve Claude's requests
function ownerIsShell() {
    const bus = Gio.DBus.session;
    const [owner] = bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'GetNameOwner',
        new GLib.Variant('(s)', [BUS_NAME]), new GLib.VariantType('(s)'), Gio.DBusCallFlags.NONE, 2000, null).deepUnpack();
    const [pid] = bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'GetConnectionUnixProcessID',
        new GLib.Variant('(s)', [owner]), new GLib.VariantType('(u)'), Gio.DBusCallFlags.NONE, 2000, null).deepUnpack();
    const [, comm] = GLib.file_get_contents(`/proc/${pid}/comm`);
    return new TextDecoder().decode(comm).trim() === 'gnome-shell';
}

const raw = readStdin();
let event = {};
try {
    event = JSON.parse(raw);
} catch {}

try {
    if (!ownerIsShell())
        throw new Error(`${BUS_NAME} is not owned by gnome-shell, ignoring it`);
    switch (event.hook_event_name) {
    case 'PermissionRequest': {
        const [decision] = call('Ask', raw, CALL_TIMEOUT_MS).deepUnpack();
        if (decision === 'allow' || decision === 'deny') {
            const answer = {behavior: decision};
            if (decision === 'deny')
                answer.message = 'The user denied this from the Dynamic Island notch.';
            print(JSON.stringify({hookSpecificOutput: {hookEventName: 'PermissionRequest', decision: answer}}));
        }
        break;
    }
    case 'Notification':
        // permission_prompt is already in the notch as a request card
        if (event.notification_type !== 'permission_prompt')
            call('Notify', raw, 5000);
        break;
    case 'Stop':
        call('Notify', JSON.stringify({cwd: event.cwd, message: 'Done, your turn'}), 5000);
        break;
    }
} catch (e) {
    // Extension off or not answering: stay silent so Claude Code behaves as if there were no hook
    printerr(`dynamic-island hook: ${e.message}`);
}
