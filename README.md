# Bluezone

Cooler Macs under heavy load. Bluezone gives Apple silicon Macs the airflow macOS holds back, on a fan curve that
follows the chip's own temperature. Native macOS, no dependencies.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/hero-dark.png">
  <img src="docs/hero-light.png" width="680" alt="Bluezone's window: the chip at 83 °C, the fan at 3,430 rpm, 70 % of its maximum, and the line Bluezone is controlling the fan. Below, the presets Off, 24/7 Sustained Load, Everyday and Custom, with 24/7 Sustained Load chosen, and its curve over those of Everyday and macOS: it reaches full speed at 88 °C, where macOS runs the fan at about half.">
</picture>

macOS keeps the fan quiet first: under sustained load it holds it at about 60 %. Bluezone uses the rest. On an M4 Mac
mini at full load, the SSD ran **9 °C cooler** and the Mac sustained **11 % more power**, on average.

- **Full speed, always.** Bluezone only drives the fan. It never throttles or limits your Mac.
- **Safe by design.** If anything goes wrong, macOS takes the fan back. An independent guard checks every 10 seconds.
- **Tells you when to clean.** Its sniffler learns how your Mac cools and notices when dust or wear makes it worse.
- **Light.** About 0.04 % of one core, and nothing in the menu bar.

## Install

You need macOS 27 or later, an Apple silicon Mac with a fan, and an administrator account.

1. **Download** `Bluezone-<version>.dmg` from the newest [release](https://github.com/tbgihu/bluezone/releases/latest).
2. **Open it**, and drag **Bluezone** onto **Applications** in the window that appears. Then eject the disk image.
   Bluezone runs only from Applications: opened from anywhere else, it offers **Move to Applications**.
3. **Open Bluezone** from Applications. macOS doesn't open it yet: it says **“Bluezone” Not Opened**, as it does for
   every app it can't check with Apple. Click **Done**.
4. **Allow it.** Open **System Settings › Privacy & Security** and scroll down to **Security**. Next to
   **“Bluezone” was blocked to protect your Mac**, click **Open Anyway**, then **Open Anyway** again, and enter
   your password. Bluezone opens, and macOS won't ask again.
5. **Set it up.** Click **Continue** and enter an administrator's password. Bluezone asks for it this once, and
   updates itself without it. macOS may say **Background Items Added**: there is nothing to do. They stay listed in
   **System Settings › General › Login Items & Extensions**, where you could switch them off. Within a few seconds the
   window shows the chip's temperature and the fan.
6. **Check the fan.** Click **Check Fan**. It takes about 20 seconds and proves that Bluezone can control the fan
   and hand it back. Then choose a preset.

Until you choose one, macOS keeps controlling the fan.

### Verify the download

Optional. Each release has `SHA256SUMS`, which names the disk image's checksum, and `SHA256SUMS.sig`, its signature
by the publisher's key in [`Support/allowed_signers`](Support/allowed_signers). With all four in one folder:

```sh
shasum -a 256 -c SHA256SUMS
ssh-keygen -Y verify -f allowed_signers -I publisher -n file -s SHA256SUMS.sig < SHA256SUMS
```

The first says `OK`, the second `Good "file" signature`.

### Build it from source

You need the Xcode Command Line Tools too (`xcode-select --install`).

```sh
git clone https://github.com/tbgihu/bluezone && cd bluezone && make install
```

Bluezone is built on your Mac, and updates itself from this repository. Then open it and do step 6.

### Switch between the two

Your settings and history stay, and macOS controls the fans until the new copy runs.

- **To the download:** open it. Bluezone asks whether to **Switch to Release** or **Keep Source Build**. To switch,
  click **Switch to Release**, enter your password to move it to Applications, then click **Continue** and enter
  your password again. **Keep Source Build** quits, and leaves Bluezone as it is. An older copy
  than the one installed is never used.
- **To a build from source:** run `make install SWITCH=1` in your clone. Without `SWITCH=1`, `make install` changes
  nothing where the download is installed.

One of the two is installed at a time, and Settings says which: **Installed from** a source build or a release from
GitHub.

## Presets

| Preset | For |
| --- | --- |
| **Off** | macOS controls the fan. |
| **24/7 Sustained Load** | Full load around the clock. Full speed from 88 °C. |
| **Everyday** | Everyday use. 5 °C warmer than 24/7, and quieter. |
| **Custom** | Your own curve. |

Every curve, yours too, reaches full speed by 98 °C.

## Updates

Bluezone updates itself. In **Settings** (`⌘,`), choose **Automatically**, **Download Only** or **Manually**, and use
**Check Now** or **Install Update** to update at once. It installs only versions signed by its publisher, never an
older one. If a new version doesn't start, the previous one is put back, the window says so, and **Automatically** tries
again up to 3 times, over about a day and a half.

Update from Settings rather than by copying a new download over Bluezone: if you copy one, open it and click
**Use This Copy**. An older copy is never used. Settings says where updates come from: the signed releases for a
download, the signed commits of the repository you installed from for a build from source. Built from source, `make update` updates at once too.

## Privacy and security

Everything stays on your Mac. Bluezone connects only to this repository, for updates. Only root can control the fans,
so its controller runs as root: [SECURITY.md](SECURITY.md) says what it may do, [DESIGN.md](DESIGN.md) how it works.

## Uninstall

Downloaded, in Terminal:

```sh
zsh "/Library/Application Support/Bluezone/source/scripts/uninstall.sh"
```

Built from source, in your clone:

```sh
make uninstall
```

Either hands the fans back to macOS, then removes Bluezone and its data (and the clone, for `make uninstall`), and
puts any other copy of the app in Applications or ~/Applications in the Trash. It lists everything and asks first. If it fails even after a restart,
[remove Bluezone by hand](SECURITY.md#removing-bluezone-by-hand).

## License

[Apache License 2.0](LICENSE)
