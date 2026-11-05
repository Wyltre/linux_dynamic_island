// A real fullscreen client for the shell tests
import Gtk from 'gi://Gtk?version=4.0';

const app = new Gtk.Application({application_id: 'test.DynamicIsland.Fullscreen'});
app.connect('activate', () => {
    const window = new Gtk.ApplicationWindow({application: app, title: 'fullscreen test'});
    window.fullscreen();
    window.present();
});
app.run([]);
