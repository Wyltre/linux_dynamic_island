import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const SCRIPT = Gio.File.new_for_uri(import.meta.url).get_parent().get_child('drop-target.js').get_path();
const WIDTH = 580;
const HEIGHT = 170;

// While something is dragged from an app, opens the tray and lays an invisible GTK window
// (drop-target.js) over the notch to catch the drop. Notch only.
export class DropHelper {
    constructor(island, openView) {
        this._island = island;
        this._openView = openView;
        this._proc = null;
        this._endId = 0;
        Main.xdndHandler.connectObject('drag-begin', () => this._begin(), 'drag-end', () => this._end(), this);
        global.display.connectObject('window-created', (display, win) => this._onWindow(win), this);
    }

    get active() {
        return !!this._proc;
    }

    _begin() {
        if (this._endId)
            GLib.source_remove(this._endId);
        this._endId = 0;
        if (this._proc || !this._openView('tray'))
            return;
        try {
            this._proc = Gio.Subprocess.new(['gjs', '-m', SCRIPT, String(WIDTH), String(HEIGHT)], Gio.SubprocessFlags.NONE);
        } catch (e) {
            console.warn(`dynamic-island: drop target failed to start: ${e.message}`);
            return;
        }
        const proc = this._proc;
        proc.wait_async(null, () => {
            if (this._proc === proc)
                this._proc = null;
        });
    }

    // The drop (or a cancelled drag) ends it; a moment later so the drop still reaches the window
    _end() {
        if (!this._proc || this._endId)
            return;
        this._endId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 1500, () => {
            this._endId = 0;
            this._proc?.force_exit();
            this._proc = null;
            return GLib.SOURCE_REMOVE;
        });
    }

    // Our helper's window: over the open tray, above everything, on every workspace
    _onWindow(win) {
        if (!this._proc || String(win.get_pid()) !== this._proc.get_identifier())
            return;
        const place = () => {
            const clock = Main.panel.statusArea.dateMenu.container;
            const [cx] = clock.get_transformed_position();
            const monitor = Main.layoutManager.primaryMonitor;
            const x = Math.max(monitor.x, Math.round(cx + clock.width / 2 - WIDTH / 2));
            // Mutter keeps windows below the top bar, which is where the open tray is anyway
            win.move_resize_frame(false, x, monitor.y + Main.panel.height, WIDTH, HEIGHT);
            win.make_above();
            win.stick();
        };
        // The actor doesn't exist yet when the window is created; 'shown' comes once it is mapped
        win.connectObject('shown', place, this);
    }

    destroy() {
        Main.xdndHandler.disconnectObject(this);
        global.display.disconnectObject(this);
        if (this._endId)
            GLib.source_remove(this._endId);
        this._proc?.force_exit();
        this._proc = null;
    }
}
