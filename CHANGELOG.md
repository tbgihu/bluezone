# Changelog

All notable changes to Bluezone are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and Bluezone uses
[Semantic Versioning](https://semver.org/).

## 0.1.0 - 2026-12-20

The first release. Download `Bluezone-0.1.0.dmg`, drag Bluezone to Applications, and follow the steps in the
[README](https://github.com/tbgihu/bluezone#install): macOS asks you to allow it once in Privacy & Security, and
Bluezone asks once for an administrator's password.

### Added

- Fan control by the chip's own temperature, with the presets Off, 24/7 Sustained Load, Everyday and Custom.
- A fan check that proves Bluezone can control the fans and hand them back before it does.
- An independent guard that hands the fans back to macOS when the controller can't.
- sniffler, which notices when this Mac's cooling gets worse.
- Automatic updates, without a password. A new version that doesn't start is replaced by the previous one and tried
  again up to 3 times, further apart each time, and an update cut off halfway, as by a power cut, is put right.
- Updates install only what the publisher signed with a key pinned at install, and never an older version.
- What runs as root lives in folders only root can change, for a download and a build from source alike.
- A disk image to download, with `SHA256SUMS` and its signature, or `make install` to build it from source.
- One place for Bluezone, `/Applications/Bluezone.app`, and one copy: opened from anywhere else, it offers **Move to
  Applications**, and older copies go to the Trash.
- One kind installed at a time, the release or a build from source, shown in Settings as **Installed from**. Switching
  either way keeps your settings and history
  ([Switch between the two](https://github.com/tbgihu/bluezone#switch-between-the-two)).
