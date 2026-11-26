import Clutter from 'gi://Clutter';
import GLib from 'gi://GLib';
import GObject from 'gi://GObject';
import Pango from 'gi://Pango';
import Shell from 'gi://Shell';
import St from 'gi://St';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const ORANGE = '#ff9f0a';
const MODES = {focus: ['Focus', 'focus-minutes', 5, 90], break: ['Break', 'break-minutes', 1, 30]};
const MAX_TODOS = 5;

const mmss = seconds => `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, '0')}`;

function iconButton(iconName, styleClass, callback, accessibleName) {
    const button = new St.Button({style_class: styleClass, accessible_name: accessibleName, child: new St.Icon({icon_name: iconName})});
    button.connect('clicked', callback);
    return button;
}

// Pomodoro timer on the left, to-do list on the right. The timer keeps running with the nook closed
// and shows its countdown as an indicator chip on the notch.
export const FocusView = GObject.registerClass(
class FocusView extends St.BoxLayout {
    _init(island, settings) {
        super._init({style_class: 'di-focus'});
        this._island = island;
        this._settings = settings;
        this._mode = 'focus';
        this._remaining = this._minutes() * 60;
        this._endAt = 0;
        this._tickId = 0;
        this._grab = null;

        this.add_child(this._buildTimer());
        this.add_child(this._buildTodos());
        this._syncTimer();
        this._buildList();
        settings.connectObject('changed::todos', () => this._buildList(), this);
        this.connect('destroy', () => {
            this._endEdit(false);
            if (this._tickId)
                GLib.source_remove(this._tickId);
            settings.disconnectObject(this);
        });
    }

    // ---- timer

    _buildTimer() {
        const box = new St.BoxLayout({style_class: 'di-timer', y_align: Clutter.ActorAlign.CENTER});
        box.layout_manager.orientation = Clutter.Orientation.VERTICAL;
        const modes = new St.BoxLayout({style_class: 'di-timer-modes', x_align: Clutter.ActorAlign.CENTER});
        this._modeButtons = {};
        for (const [key, [title]] of Object.entries(MODES)) {
            const button = new St.Button({style_class: 'di-timer-mode', label: title});
            button.connect('clicked', () => this._setMode(key));
            modes.add_child(button);
            this._modeButtons[key] = button;
        }
        box.add_child(modes);

        const clock = new St.BoxLayout({style_class: 'di-timer-clock', x_align: Clutter.ActorAlign.CENTER});
        this._less = iconButton('list-remove-symbolic', 'di-timer-adjust', () => this._adjust(-1), 'Shorter');
        this._time = new St.Label({style_class: 'di-timer-time', y_align: Clutter.ActorAlign.CENTER});
        this._more = iconButton('list-add-symbolic', 'di-timer-adjust', () => this._adjust(1), 'Longer');
        clock.add_child(this._less);
        clock.add_child(this._time);
        clock.add_child(this._more);
        box.add_child(clock);

        const actions = new St.BoxLayout({style_class: 'di-timer-actions', x_align: Clutter.ActorAlign.CENTER});
        this._startButton = new St.Button({style_class: 'di-timer-start'});
        this._startButton.connect('clicked', () => this._tickId ? this._pause() : this._start());
        this._resetButton = iconButton('view-refresh-symbolic', 'di-timer-reset', () => this._reset(), 'Reset');
        actions.add_child(this._startButton);
        actions.add_child(this._resetButton);
        box.add_child(actions);
        return box;
    }

    _minutes() {
        return this._settings.get_int(MODES[this._mode][1]);
    }

    get running() {
        return !!this._tickId;
    }

    _setMode(mode) {
        if (this._tickId)
            return;
        this._mode = mode;
        this._remaining = this._minutes() * 60;
        this._syncTimer();
    }

    // ±5 minutes for focus, ±1 for a break
    _adjust(direction) {
        const [, key, min, max] = MODES[this._mode];
        const step = this._mode === 'focus' ? 5 : 1;
        this._settings.set_int(key, Math.max(min, Math.min(max, this._minutes() + direction * step)));
        this._remaining = this._minutes() * 60;
        this._syncTimer();
    }

    _start() {
        // Monotonic end time: a slow or suspended main loop can't make the timer drift
        this._endAt = GLib.get_monotonic_time() + this._remaining * 1e6;
        this._tickId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 250, () => this._tick());
        this._syncTimer();
    }

    _pause() {
        GLib.source_remove(this._tickId);
        this._tickId = 0;
        this._syncTimer();
    }

    _reset() {
        if (this._tickId)
            GLib.source_remove(this._tickId);
        this._tickId = 0;
        this._remaining = this._minutes() * 60;
        this._syncTimer();
    }

    _tick() {
        const left = Math.max(0, Math.ceil((this._endAt - GLib.get_monotonic_time()) / 1e6));
        if (left !== this._remaining) {
            this._remaining = left;
            this._syncTimer();
        }
        if (left > 0)
            return GLib.SOURCE_CONTINUE;
        this._tickId = 0;
        const finished = this._mode;
        this._setMode(finished === 'focus' ? 'break' : 'focus');
        global.display.get_sound_player().play_from_theme('complete', 'Timer finished', null);
        this._island.toast('alarm-symbolic', finished === 'focus' ? 'Focus done · time for a break' : 'Break over · back to focus',
            {color: ORANGE, duration: 4000});
        return GLib.SOURCE_REMOVE;
    }

    _syncTimer() {
        const running = !!this._tickId;
        this._time.text = mmss(this._remaining);
        this._startButton.label = running ? 'Pause' : this._remaining < this._minutes() * 60 ? 'Resume' : 'Start timer';
        this._less.visible = this._more.visible = !running && this._remaining === this._minutes() * 60;
        for (const [key, button] of Object.entries(this._modeButtons)) {
            if (key === this._mode)
                button.add_style_pseudo_class('checked');
            else
                button.remove_style_pseudo_class('checked');
        }
        // Live countdown on the notch while it runs
        this._island.setIndicator('focus', running ? {icon: 'alarm-symbolic', text: mmss(this._remaining), color: ORANGE} : null);
    }

    // ---- to-dos, stored as "0|text" / "1|text" (done) in the todos setting

    _buildTodos() {
        const box = new St.BoxLayout({style_class: 'di-todos', x_expand: true});
        box.layout_manager.orientation = Clutter.Orientation.VERTICAL;
        const header = new St.BoxLayout({style_class: 'di-todos-header'});
        header.add_child(new St.Label({text: 'To-dos', x_expand: true, style_class: 'di-todos-title'}));
        this._count = new St.Label({style_class: 'di-todos-count'});
        header.add_child(this._count);
        box.add_child(header);
        this._list = new St.BoxLayout({style_class: 'di-todos-list'});
        this._list.layout_manager.orientation = Clutter.Orientation.VERTICAL;
        box.add_child(this._list);

        this._addButton = new St.Button({style_class: 'di-todos-add', label: '+  Add a task', x_align: Clutter.ActorAlign.START});
        this._addButton.connect('clicked', () => this._startEdit());
        this._entry = new St.Entry({style_class: 'di-todos-entry', hint_text: 'New task', visible: false, can_focus: true});
        this._entry.clutter_text.connect('activate', () => this._endEdit(true));
        this._entry.clutter_text.connect('key-press-event', (actor, event) => {
            if (event.get_key_symbol() !== Clutter.KEY_Escape)
                return Clutter.EVENT_PROPAGATE;
            this._endEdit(false);
            return Clutter.EVENT_STOP;
        });
        box.add_child(this._addButton);
        box.add_child(this._entry);
        return box;
    }

    _todos() {
        return this._settings.get_strv('todos').map(raw => ({done: raw.startsWith('1|'), text: raw.slice(2)}));
    }

    _saveTodos(todos) {
        this._settings.set_strv('todos', todos.map(todo => `${todo.done ? 1 : 0}|${todo.text}`));
    }

    _buildList() {
        this._list.destroy_all_children();
        const todos = this._todos();
        const open = todos.filter(todo => !todo.done).length;
        this._count.text = open ? String(open) : '';
        // Open tasks first, then the done ones, as many as fit
        const order = todos.map((todo, index) => ({...todo, index})).sort((a, b) => a.done - b.done).slice(0, MAX_TODOS);
        for (const todo of order)
            this._list.add_child(this._row(todo));
        if (!todos.length)
            this._list.add_child(new St.Label({style_class: 'di-todos-empty', text: 'Nothing to do'}));
    }

    _row({done, text, index}) {
        const row = new St.BoxLayout({style_class: 'di-todo', track_hover: true, reactive: true});
        const check = new St.Button({
            style_class: done ? 'di-todo-check di-todo-done' : 'di-todo-check',
            accessible_name: done ? 'Mark as not done' : 'Mark as done',
            child: new St.Icon({icon_name: 'object-select-symbolic', opacity: done ? 255 : 0}),
        });
        check.connect('clicked', () => {
            const todos = this._todos();
            todos[index].done = !todos[index].done;
            this._saveTodos(todos);
        });
        const label = new St.Label({style_class: done ? 'di-todo-text di-todo-text-done' : 'di-todo-text', text, x_expand: true, y_align: Clutter.ActorAlign.CENTER});
        label.clutter_text.ellipsize = Pango.EllipsizeMode.END;
        const remove = iconButton('window-close-symbolic', 'di-todo-remove', () => {
            const todos = this._todos();
            todos.splice(index, 1);
            this._saveTodos(todos);
        }, 'Remove task');
        remove.opacity = 0;
        row.connect('notify::hover', () => (remove.opacity = row.hover ? 255 : 0));
        row.add_child(check);
        row.add_child(label);
        row.add_child(remove);
        return row;
    }

    // Typing needs a modal grab: without it the keyboard stays with the focused window
    get editing() {
        return !!this._grab;
    }

    _startEdit() {
        if (this._grab)
            return;
        this._grab = Main.pushModal(this, {actionMode: Shell.ActionMode.POPUP});
        this._addButton.visible = false;
        this._entry.visible = true;
        this._entry.text = '';
        this._entry.grab_key_focus();
        // A click outside the view ends the edit, keeping what was typed
        this._captureId = this.connect('captured-event', (actor, event) => {
            if (event.type() === Clutter.EventType.BUTTON_PRESS && !this._contains(event))
                this._endEdit(true);
            return Clutter.EVENT_PROPAGATE;
        });
    }

    _contains(event) {
        const [x, y] = event.get_coords();
        const [ax, ay] = this.get_transformed_position();
        const [w, h] = this.get_transformed_size();
        return x >= ax && x < ax + w && y >= ay && y < ay + h;
    }

    _endEdit(save) {
        if (!this._grab)
            return;
        const text = this._entry.text.trim();
        this.disconnect(this._captureId);
        Main.popModal(this._grab);
        this._grab = null;
        this._entry.visible = false;
        this._addButton.visible = true;
        if (save && text)
            this._saveTodos([...this._todos(), {done: false, text: text.replace(/\n/g, ' ')}]);
    }

    onClosed() {
        this._endEdit(true);
    }
});
