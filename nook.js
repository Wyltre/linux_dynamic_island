import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GObject from 'gi://GObject';
import St from 'gi://St';

import {AgentsView, BUS_NAME} from './nook/agents.js';
import {CalendarView} from './nook/calendar.js';
import {DropHelper} from './nook/drop.js';
import {FocusView} from './nook/focus.js';
import {MusicView} from './nook/music.js';
import {TrayView} from './nook/tray.js';

// The expanded notch: one view at a time, picked from the tab pill under it.
// onSwitch(key) lets the island spring to the new view's size; openView(key) opens the nook by itself
// (a Claude request, files sent to the tray) and returns false when there's no notch to open.
export const Nook = GObject.registerClass(
class Nook extends St.BoxLayout {
    _init(island, onSwitch, openView) {
        super._init({style_class: 'di-nook', visible: false, x_expand: true});
        this.layout_manager.orientation = Clutter.Orientation.VERTICAL;
        this._stack = new St.Widget({layout_manager: new Clutter.BinLayout(), x_expand: true});
        this.add_child(this._stack);
        this._tabs = new St.BoxLayout({style_class: 'di-nook-tabs', x_align: Clutter.ActorAlign.CENTER});
        this.add_child(this._tabs);

        this.music = new MusicView(island);
        this.calendar = new CalendarView();
        this.focus = new FocusView(island, island._settings);
        this.tray = new TrayView(island._settings, count => {
            if (!openView('tray'))
                island.toast('folder-download-symbolic', count === 1 ? 'Added to the tray' : `${count} files added to the tray`);
        });
        this.agents = new AgentsView(island, () => openView('agents'));
        this.drop = new DropHelper(island, openView);
        // Claude Code hooks and the Nautilus script reach the views through this name
        this._ownerId = Gio.bus_own_name_on_connection(Gio.DBus.session, BUS_NAME, Gio.BusNameOwnerFlags.NONE, null, null);
        this.connect('destroy', () => {
            Gio.bus_unown_name(this._ownerId);
            this.drop.destroy();
        });
        this._views = new Map();
        for (const [key, label, iconName, view] of [
            ['music', 'Music', 'media-playback-start-symbolic', this.music],
            ['calendar', 'Calendar', 'x-office-calendar-symbolic', this.calendar],
            ['focus', 'Focus', 'alarm-symbolic', this.focus],
            ['tray', 'Tray', 'folder-download-symbolic', this.tray],
            ['agents', 'Claude', 'utilities-terminal-symbolic', this.agents],
        ]) {
            view.visible = false;
            this._stack.add_child(view);
            const box = new St.BoxLayout({style_class: 'di-nook-tab-box'});
            box.add_child(new St.Icon({icon_name: iconName, style_class: 'di-nook-tab-icon'}));
            const text = new St.Label({text: label, visible: false, y_align: Clutter.ActorAlign.CENTER});
            box.add_child(text);
            const button = new St.Button({style_class: 'di-nook-tab', accessible_name: label, child: box});
            button.connect('clicked', () => onSwitch(key));
            this._tabs.add_child(button);
            this._views.set(key, {view, button, text});
        }
        this.current = null;
    }

    get tabCount() {
        return this._views.size;
    }

    show(key) {
        this.current = key;
        for (const [k, {view, button, text}] of this._views) {
            const active = k === key;
            view.visible = active;
            text.visible = active;
            if (active)
                button.add_style_pseudo_class('checked');
            else
                button.remove_style_pseudo_class('checked');
        }
        this._views.get(key).view.onShown?.();
    }

    // Typing a to-do or a Claude request waiting: the nook stays open when the pointer wanders off
    get busy() {
        // the drop window covers the notch while dragging, so the pointer "leaves" the island
        return this.focus.editing || this.agents.pending > 0 || this.drop.active;
    }

    closed() {
        this.focus.onClosed();
    }

    // Last used view for this session, else music when something plays
    open(hasMusic) {
        this.show(this.current ?? (hasMusic ? 'music' : 'calendar'));
    }
});
