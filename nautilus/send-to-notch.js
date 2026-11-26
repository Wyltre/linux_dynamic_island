// Sends the files selected in Nautilus to the Dynamic Island tray
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

const uris = (GLib.getenv('NAUTILUS_SCRIPT_SELECTED_URIS') ?? '').split('\n').filter(Boolean);
if (uris.length) {
    Gio.DBus.session.call_sync('org.gnome.Shell.Extensions.DynamicIsland', '/org/gnome/Shell/Extensions/DynamicIsland/Tray',
        'org.gnome.Shell.Extensions.DynamicIsland.Tray', 'Add', new GLib.Variant('(as)', [uris]), null,
        Gio.DBusCallFlags.NO_AUTO_START, 5000, null);
}
