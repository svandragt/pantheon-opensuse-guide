# Pantheon on openSUSE

![Pantheon desktop on openSUSE Tumbleweed with Fastfetch in a terminal](images/pantheon-desktop.png)

Install the elementary OS desktop on Leap 16.0 or Tumbleweed. These commands use X11:Pantheon and the Pacifika OBS branch. Priority 90 makes zypper prefer the branch packages where the two repositories overlap.

## Leap 16.0

```sh
sudo zypper ar -f https://download.opensuse.org/repositories/X11:/Pantheon/16.0/X11:Pantheon.repo
sudo zypper ar -f -p 90 https://download.opensuse.org/repositories/home:/Pacifika:/branches:/X11:/Pantheon/16.0/home:Pacifika:branches:X11:Pantheon.repo
sudo zypper --gpg-auto-import-keys ref
sudo zypper in -t pattern pantheon
sudo systemctl set-default graphical.target
```

Reboot and choose Secure Session (Wayland) or Classic Session (X11) at the login screen.

## Tumbleweed (rolling)

```sh
sudo zypper ar -f https://download.opensuse.org/repositories/X11:/Pantheon/openSUSE_Factory/X11:Pantheon.repo
sudo zypper ar -f -p 90 https://download.opensuse.org/repositories/home:/Pacifika:/branches:/X11:/Pantheon/openSUSE_Factory/home:Pacifika:branches:X11:Pantheon.repo
sudo zypper --gpg-auto-import-keys ref
sudo zypper in -t pattern pantheon
sudo systemctl set-default graphical.target
```

Reboot and choose Secure Session (Wayland) at the login screen.

## Existing desktops

You can keep your current login screen and choose Pantheon from its session menu. To switch to the Pantheon login screen, run the following after installation and reboot.

```sh
sudo update-alternatives --set default-displaymanager /usr/lib/X11/displaymanagers/lightdm
```

To restore automatic selection, run `sudo update-alternatives --auto default-displaymanager` and reboot.

## Build and test

To rebuild Gala locally with Docker and your OBS account, run `./build.sh home:Pacifika:branches:X11:Pantheon gala openSUSE_Factory x86_64`.

To test a fresh install in a temporary LXD VM, run `./smoke-test.sh` for Leap 16.0 or `./smoke-test.sh images:opensuse/tumbleweed` for Tumbleweed. The script installs the pattern, checks the available desktop sessions and deletes the VM.
