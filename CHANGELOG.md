# Changelog

All notable changes to Bluezone are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and Bluezone uses
[Semantic Versioning](https://semver.org/).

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
