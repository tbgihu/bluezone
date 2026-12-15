# Changelog

All notable changes to Bluezone are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and Bluezone uses
[Semantic Versioning](https://semver.org/).

## 0.1.2 - 2026-12-15

Let Bluezone update itself, or download `Bluezone-0.1.2.dmg` and drag it to Applications over Bluezone. See
[Switch between the two](https://github.com/tbgihu/bluezone#switch-between-the-two) in the README.

### Added

- Settings says where Bluezone was installed from: a source build or a release from GitHub.

### Changed

- A release opened where Bluezone is built from source asks first: **Switch to Release** or **Keep Source Build**.
  Keeping it leaves the source build as it is, and puts the new copy in the Trash.
- `make install` replaces a release only as `make install SWITCH=1`, and says so. `make update` says a release
  updates from Settings.
- Bluezone records where it was installed from beside its version, and keeps it through updates and rollbacks.

## 0.1.1 - 2026-12-15

Download `Bluezone-0.1.1.dmg` and drag it to Applications over Bluezone, or let Bluezone update itself. See
[Switch between the two](https://github.com/tbgihu/bluezone#switch-between-the-two) in the README.

### Added

- **Move to Applications**: opened from the disk image or any other folder, Bluezone moves itself to Applications
  and opens from there.
- Step-by-step sheets for allowing Bluezone in Login Items, for using a new copy with an administrator's password,
  and for dragging Bluezone to Applications by hand. Each closes by itself once the step is done.
- Settings says where updates come from.

### Changed

- Older copies of Bluezone in Applications or ~/Applications go to the Trash, and only one copy runs at a time.
  Uninstalling puts them in the Trash too.
- An older download never replaces a newer version built from source.
- Secondary text, warnings and the state light have more contrast in light mode.

## 0.1.0 - 2026-12-14

The first release. Download `Bluezone-0.1.0.dmg`, drag Bluezone to Applications, and follow the steps in the
[README](https://github.com/tbgihu/bluezone#install): macOS asks you to allow it once in Privacy & Security, and once
in Login Items.

### Added

- Fan control by the chip's own temperature, with the presets Off, 24/7 Sustained Load, Everyday and Custom.
- A fan check that proves Bluezone can control the fans and hand them back before it does.
- An independent guard that hands the fans back to macOS when the controller can't.
- sniffler, which notices when this Mac's cooling gets worse.
- Automatic updates, with the previous version put back if a new one doesn't start.
- Updates install only what the publisher signed with a key pinned at install, and never an older version.
- A disk image to download, with `SHA256SUMS` and its signature, or `make install` to build it from source.
- Switching between the two either way, keeping your settings and history.
