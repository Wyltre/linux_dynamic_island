// Invisible window the extension puts over the notch while a file is being dragged: GNOME Shell itself
// can't receive drops from apps on Wayland, a regular GTK window can. Dropped files go to the tray.
// Usage: gjs -m drop-target.js WIDTH HEIGHT
import Gdk from 'gi://Gdk?version=4.0';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Gtk from 'gi://Gtk?version=4.0';

const [width = '560', height = '200'] = ARGV;

const app = new Gtk.Application({application_id: 'org.gnome.Shell.Extensions.DynamicIsland.DropTarget', flags: Gio.ApplicationFlags.NON_UNIQUE});
app.connect('activate', () => {
    const css = new Gtk.CssProvider();
    // Not fully transparent: a window with nothing to draw is never mapped, and can't take the drop
    css.load_from_string('window { background: rgba(0, 0, 0, 0.01); }');
    Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
    const win = new Gtk.ApplicationWindow({application: app, title: 'dynamic-island-drop-target', decorated: false, default_width: +width, default_height: +height});
    const target = Gtk.DropTarget.new(Gdk.FileList.$gtype, Gdk.DragAction.COPY);
    target.connect('drop', (t, value) => {
        const uris = value.get_files().map(file => file.get_uri());
        try {
            Gio.DBus.session.call_sync('org.gnome.Shell.Extensions.DynamicIsland', '/org/gnome/Shell/Extensions/DynamicIsland/Tray',
                'org.gnome.Shell.Extensions.DynamicIsland.Tray', 'Add', new GLib.Variant('(as)', [uris]), null,
                Gio.DBusCallFlags.NO_AUTO_START, 5000, null);
        } catch (e) {
            printerr(`drop target: ${e.message}`);
        }
        app.quit();
        return true;
    });
    win.add_controller(target);
    win.present();
});
app.run([]);
