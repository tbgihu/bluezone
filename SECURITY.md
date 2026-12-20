# Security

## Reporting a vulnerability

Please report a vulnerability privately through
[GitHub's security advisories](https://github.com/tbgihu/bluezone/security/advisories/new), not in a public issue.
Include what you found, how to reproduce it, and the commit you tested.

## Supported versions

Only the newest commit on `main`, which Bluezone updates itself to.

## What runs as root

Only root can control the fans. Four things run as root, each from files only root can change, never from your clone
or your account:

- **The controller**, always. It writes a fan's mode and target speed to the SMC, and refuses to write anything else.
- **The guard**, every 10 seconds. It hands the fans back to macOS when no controller is well, and nothing else.
- **The updater**, every 2 hours, from Bluezone's own copy of the source or of the release's scripts.
- **Installing and uninstalling**, when you run them and enter an administrator's password.

Nothing that runs on its own as root runs from `/Applications`: any administrator's program can rename or replace an app
there, even one root owns. So both kinds of install copy the controller and the guard to
`/Library/PrivilegedHelperTools`, and the updater's scripts to `/Library/Application Support/Bluezone`, where every
folder above them is root's alone. An install or update checks that, and goes no further if it isn't so.

Setting up a downloaded copy is the one time root starts from a file in `/Applications`: the script in the app you just
opened, once you enter the password. It first copies the app where only root can write, without
the download quarantine, checks the copy's signature,
which covers every program in it, and installs from that copy. The signature shows the app is whole, not who made it, as
Bluezone has no Apple Developer ID: [check the download](README.md#verify-the-download) to know that.

Bluezone runs only from `/Applications`. Opened anywhere else, its Move to Applications copies it there only when the
copy's signature is the one you opened, and takes macOS's download quarantine off that copy alone, as you already
allowed it to open. A copy root owns is replaced only once an administrator agrees.

The controller answers only the app it was installed with, pinned by its code signature, and takes changes only from an
administrator. Only an update that passed every check below pins a new one.

## Where it connects

Only to this repository on GitHub, over HTTPS and without credentials, to update: a copy built from source fetches the
repository it was installed from, and a downloaded copy reads the newest release. It sends nothing about your
Mac. A fan check's report leaves your Mac only if you submit it.

## What updates trust

Updates install, as root, only what the publisher signed with a key in `Support/allowed_signers`. Installing copies
that file to `/Library/Application Support/Bluezone`, where only root can change it, and no update changes it: a new
key takes a new install.

- **Built from source**, an update builds what is on this repository's `main`, and only when git's SSH signature
  verification finds every new commit signed by one of those keys. An unsigned commit, one signed by any other key,
  one that changes the keys, and a rewritten history are refused, and nothing of them is built.
- **Downloaded**, an update reads the newest release's `SHA256SUMS` and installs the disk image it names only when
  `SHA256SUMS.sig` is its signature by one of those keys, the disk image matches it, the app in it is Bluezone with a
  valid signature, and its version is newer. Anything else is refused, and Bluezone never goes back to an older
  version.

A refused update says **Update not installed: not signed by a trusted key**, in Settings and in the updater's log. To
read each change first, set updates to **Manually**.

## What it keeps

In `/Library/Application Support/Bluezone`: your settings, a record a minute of temperature, power and fan speed, the fan
check's result, whether Bluezone was installed from source or a release, the copy of the source (built from source),
and the keys updates must be signed by. In `/Library/Logs/Bluezone`: the updater's log. Nothing names you, and
uninstalling removes it all.

## Removing Bluezone by hand

Uninstalling removes nothing until every fan is confirmed back with macOS. If it can't confirm that even after a
restart, this removes Bluezone. Restart the Mac afterwards: it starts with macOS controlling the fans.

```sh
for job in controller updater guard; do
  sudo launchctl bootout system/io.github.tbgihu.bluezone.$job
  sudo rm -f /Library/LaunchDaemons/io.github.tbgihu.bluezone.$job.plist \
    /Library/PrivilegedHelperTools/io.github.tbgihu.bluezone.$job
done
sudo rm -rf /Applications/Bluezone.app "/Library/Application Support/Bluezone" /Library/Logs/Bluezone \
  /etc/newsyslog.d/bluezone.conf
```
