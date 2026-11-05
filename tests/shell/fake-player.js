// Minimal MPRIS player for the shell tests
// args: name identity title artUrl steps, where steps is ms:Status,... and ms:exit ends it
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
const [name, identity, title, art, steps] = ARGV;
const xml = `<node><interface name="org.mpris.MediaPlayer2"><property name="Identity" type="s" access="read"/><property name="CanRaise" type="b" access="read"/><property name="DesktopEntry" type="s" access="read"/></interface>
<interface name="org.mpris.MediaPlayer2.Player"><property name="PlaybackStatus" type="s" access="read"/><property name="Metadata" type="a{sv}" access="read"/><property name="CanPlay" type="b" access="read"/></interface></node>`;
let status = 'Stopped';
const meta = () => { const m = {}; if (title) m['xesam:title'] = new GLib.Variant('s', title); if (art) m['mpris:artUrl'] = new GLib.Variant('s', art); return m; };
const nodeInfo = Gio.DBusNodeInfo.new_for_xml(xml);
const conn = Gio.DBus.session;
const get = (p) => { switch (p) { case 'Identity': return new GLib.Variant('s', identity); case 'CanRaise': return new GLib.Variant('b', false); case 'DesktopEntry': return new GLib.Variant('s', ''); case 'PlaybackStatus': return new GLib.Variant('s', status); case 'Metadata': return new GLib.Variant('a{sv}', meta()); case 'CanPlay': return new GLib.Variant('b', true); } return null; };
for (const iface of nodeInfo.interfaces)
    conn.register_object('/org/mpris/MediaPlayer2', iface, (c, s, o, i, m, p, inv) => inv.return_value(null), (c, s, o, i, prop) => get(prop), null);
const loop = new GLib.MainLoop(null, false);
Gio.DBus.own_name(Gio.BusType.SESSION, name, Gio.BusNameOwnerFlags.NONE, null, null, null);
let last = 0;
for (const step of steps.split(',')) {
    const [ms, st] = step.split(':'); last = Math.max(last, +ms);
    GLib.timeout_add(GLib.PRIORITY_DEFAULT, +ms, () => {
        if (st === 'exit') { loop.quit(); return GLib.SOURCE_REMOVE; }
        status = st;
        conn.emit_signal(null, '/org/mpris/MediaPlayer2', 'org.freedesktop.DBus.Properties', 'PropertiesChanged',
            new GLib.Variant('(sa{sv}as)', ['org.mpris.MediaPlayer2.Player', {PlaybackStatus: new GLib.Variant('s', status)}, []]));
        return GLib.SOURCE_REMOVE;
    });
}
loop.run();
