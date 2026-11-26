# Real GNOME Shell for tests/shell/run.sh. BASE picks the version:
# ubuntu:24.04 = 46, fedora:41 = 47, fedora:42 = 48, fedora:43 = 49, fedora:44 = 50, fedora:45 = 51
ARG BASE=fedora:43
FROM ${BASE}
RUN if command -v dnf >/dev/null; then \
      dnf -y --setopt=install_weak_deps=False install gnome-shell mutter gjs glib2 glib2-devel dbus-daemon dbus-tools dconf mesa-dri-drivers procps-ng gnome-settings-daemon adwaita-icon-theme; \
    else \
      apt-get update && apt-get -y --no-install-recommends install gnome-shell gnome-shell-extension-prefs gjs libglib2.0-bin libglib2.0-dev-bin dbus dbus-x11 dconf-gsettings-backend dconf-service libgl1-mesa-dri procps adwaita-icon-theme; \
    fi
RUN useradd -m tester
USER tester
