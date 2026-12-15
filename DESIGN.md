# Bluezone design

How Bluezone drives the fans, why its curves are what they are, and what keeps it safe.

## The parts

| Part | Runs | Does |
| --- | --- | --- |
| The controller, `bluezoned` | always, as root | reads the temperature and drives the fans, once a second |
| The guard, `bluezone-guard` | every 10 s, as root | hands the fans back to macOS when no controller is well |
| The updater, `scripts/update.sh` | every 2 hours, as root | fetches new versions, checks their signatures, and installs them |
| The app | while its window is open | shows the controller's status and asks it for changes |

Bluezone writes two kinds of SMC key and nothing else: a fan's mode (`F<i>Md`: 0 is macOS, 1 is Bluezone) and its
target speed (`F<i>Tg`). `SMC.writable` refuses every other key. The chip's own protections and frequency management
are never touched.

There is no table of models. The controller finds the fans, their ranges and the sensors in the SMC (`Discovery`), and
never writes to a Mac whose fans it doesn't understand. `bluezoned probe` prints what it finds, read-only.

## The control law

Once a second (`Controller`):

1. **Read** the chip's highest temperature, the SMC's `TCMz`. Monitors that average a few sensors show less.
2. **Smooth** it: the median of 3 readings, then a 2 s average.
3. **Look up** the curve, which gives a percent of the fan's maximum. A rise counts at once, a fall only after 4 °C.
4. **Move** the target towards it: up by 16 % of the maximum a second, down by 0.8 %.
5. **Write** the target if it moved by 20 rpm or more, and read it back.

A curve is a direct map, with nothing that accumulates: where full speed can't hold a temperature, the fan stays at
full speed, silently. On simulated heatsinks, curves steeper than about 25 % per °C made the fan hunt, so none may rise
by more than 20 %.

The SSD has a curve of its own, up to full speed at 60 °C, which can only raise the fan.

## Presets

| Preset | Curve: °C to % of the fan's maximum |
| --- | --- |
| Off | none: macOS controls the fan |
| 24/7 Sustained Load | (60, 27) (75, 37) (80, 53) (85, 78) (88, 100) |
| Everyday | (65, 27) (80, 37) (85, 53) (90, 78) (93, 100) |
| Custom | 2 to 8 points of your own |

**24/7** trades fan life and noise, which are cheap, for a cooler logic board, which costs about as much as the Mac.
Wear driven by heat slows roughly 2.5 to 3 times from 100 °C to 85 °C (Arrhenius, 0.7 to 0.9 eV), so the curve puts all
the airflow there is between 80 and 88 °C. Changes of temperature wear solder too, so the fan slows down gently.

**Everyday** is the same curve 5 °C warmer, so that short bursts don't chase the fan.

### The limit

No curve runs the fan slower than (70, 20) (85, 37) (90, 53) (95, 78) (98, 100). Both presets lie above it, so only a
Custom curve can meet it. In 206 recorded minutes of real load on an M4 Mac mini it asked for more than macOS did in
every one.

## Defaults

These are constants in the code, not settings, so an update that improves one reaches every Mac.

| | |
| --- | --- |
| Hysteresis | 4 °C |
| Ramp | up 16 %, down 0.8 % of the maximum a second |
| SSD curve | (49, 20) (50, 27) (60, 100) |
| Tick | 1 s |

## Safety

A fan stays at its last target for good when the program that set it dies, so handing it back is never left to chance.

- **Proven first.** The fan check raises each fan, sees it follow, hands it back and sees macOS set it again. Bluezone
  controls no fan until that has passed on this Mac and this version of macOS.
- **Every way out releases.** Off, sleep, a fault, a stop, an update and uninstalling each write mode 0 to every fan and
  read it back until it stays. Starting releases first, too.
- **Faults hold.** Sensor readings that stop, refused writes, a fan that doesn't follow, or something else changing it:
  macOS gets the fans, and Bluezone tries again after 1 minute, then 2, up to 30.
- **Sleep.** The fans are macOS's before the Mac sleeps, and Bluezone takes them again 5 s after it wakes.
- **A hang.** A watchdog releases the fans and restarts the controller when no tick ran for 10 s.
- **The guard.** A program of its own that launchd starts every 10 s. The controller holds a lock and posts a heartbeat
  after each tick. Without both, the guard hands every fan back.
- **Updates.** A new version is placed only if it can drive this Mac's fans, and the previous one returns if it doesn't
  keep running. Nothing is uninstalled before every fan is confirmed back with macOS.

The tests run all of this on a simulated SMC that applies modes late, ignores writes and fails at any moment.

## sniffler

sniffler compares this Mac only with itself: its first 14 days against its last 14, at the same fan speed, power and
curve. A finding has to be significant (Mann-Whitney, p < 0.001), large, and there for 7 days in a row.

| Finds | When |
| --- | --- |
| Weaker cooling | the chip warms 15 % more per watt, and by more than 10 °C |
| A warmer chip | more than 10 °C warmer at the same power on the same curve |
| A worn or blocked fan | it follows its target less closely, or stalls |
| A faulty sensor | its readings freeze or drift |
| Thermal pressure | macOS slows the chip at a power where it didn't before |

10 °C is more than a room's seasons explain. A high temperature alone is never a finding.

## Files

| Path | Holds |
| --- | --- |
| `/Applications/Bluezone.app` | the app |
| `/Applications/Bluezone.app/Contents/Library/LaunchDaemons` | a downloaded copy's launchd jobs, run from the app |
| `/Library/PrivilegedHelperTools/io.github.tbgihu.bluezone.*` | built from source: the controller and the guard |
| `/Library/LaunchDaemons/io.github.tbgihu.bluezone.*.plist` | built from source: their launchd jobs, and the updater's |
| `/Library/Application Support/Bluezone` | settings, history, where Bluezone was installed from, the copy of the source updates are built from, and the keys they must be signed by |
| `/Library/Logs/Bluezone` | the updater's log |

## Code

`Sources/Core` holds the logic, tested without hardware; `Sources/Daemon` the controller's process; `Sources/Guard` the
guard; `Sources/App` the window, in AppKit; `scripts` what installs, updates and uninstalls, and what builds a release (`make dmg`).
