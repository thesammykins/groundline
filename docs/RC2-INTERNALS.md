# How DJI Fly keeps missions on an RC 2

DJI Fly has no import, and DJI documents none of this. These are the notes from working out how to put missions on an RC 2 from a
Mac: what is stored where, how a new mission gets into DJI Fly's list, and what didn't work.

**This is a hack.** It depends on root access DJI meant to keep closed and on private parts of DJI Fly. Any update from DJI can break it.
Overwriting a mission you saved for that purpose needs none of it. See [RC2-SETUP.md](RC2-SETUP.md) for both, and
[RC2-ROOT.md](RC2-ROOT.md) for root.

Everything here was seen on one RC 2 unless it is marked:

- **(inferred)** fits what we saw, but nothing proves it.
- **(reported)** comes from someone else, linked at the end. We didn't check it.

| | Version |
| --- | --- |
| Controller | DJI RC 2, `rc331`, Android 11 (SDK 30) |
| System build | `V00.01.16.94 test-keys`, which is firmware 10.00.1000 |
| DJI Fly | 1.21.22, a 32-bit app (`armeabi-v7a`), package `dji.go.v5` |

## Files

A mission is a folder named with an uppercase UUID. All of these are in shared storage, so they can be read and written over USB file
transfer. The paths start with `/storage/emulated/0/Android/data/dji.go.v5/files/`.

| What | Path |
| --- | --- |
| Mission | `waypoint/<ID>/<ID>.kmz` |
| Photo of each point | `waypoint/<ID>/image/`, with `ShotSnap.json` and `WP_<epoch ms>.jpg` |
| Picture in the list | `waypoint/map_preview/<ID>/<ID>.jpg` |
| Being unpacked | `waypoint/kmzTemp/<ID>.kmz` |
| What the drone can do | `waypoint/capability/`, JSON for gimbal pitch and roll, speed, zoom and lost signal |
| Logs | `LOG/CACHE/<module>/log-YYYY-MM-DD.log` |

- A mission loads without `ShotSnap.json`. The log notes that it is missing and carries on.
- The KMZ is a ZIP of `wpmz/template.kml` and `wpmz/waylines.wpml`. Entries that aren't compressed work.
- DJI Fly writes the namespace `http://www.uav.com/wpmz/1.0.2`. DJI's documents say `http://www.dji.com/wpmz/1.0.2`, and files that
  use it were on the controller too. The [README](../README.md) lists the other differences from DJI's documents.
- MTP can't overwrite a file. Groundline deletes the old one, then adds the new one and reads it back.
- MTP gives file times in the controller's own time zone, without saying which. If the computer is set to another one, the times are wrong.

## The mission list

**DJI Fly lists rows in a database, not files.** A mission folder copied over USB never showed up, even after DJI Fly restarted.

The list is `/data/user_de/0/dji.go.v5/databases/wp_database`, an unencrypted SQLite file made by Android's Room library.
`user_version` is 4 and the journal mode is `delete`. Only DJI Fly itself can open it.

```sql
CREATE TABLE `way_point_main_table` (
  `missionID` TEXT NOT NULL, `filePath` TEXT, `name` TEXT, `author` TEXT,
  `createTime` INTEGER, `updateTime` INTEGER, `coverImagePaths` TEXT, `pointImagePathStr` TEXT,
  `startPointLocation` TEXT, `wpCount` INTEGER, `elapsedTimeSec` INTEGER, `wpVoyage` INTEGER,
  `lastSyncTime` INTEGER, `deleteTime` INTEGER, `pointPosition` TEXT, PRIMARY KEY(`missionID`));
```

| Column | What it holds |
| --- | --- |
| `missionID` | The UUID, the same as the folder |
| `filePath`, `coverImagePaths` | Full paths of the KMZ and the picture |
| `name` | The title in the list. DJI Fly's own look like `YYYY-MM-DD HH:MM:SS` |
| `author` | A 19-digit number, the pilot's DJI account (inferred) |
| `createTime`, `updateTime` | Epoch milliseconds. The list shows the newest `updateTime` first, except that a mission you have just opened moved to the top |
| `pointImagePathStr` | Empty in every row we saw |
| `startPointLocation` | The first point, as plain `latitude,longitude` |
| `wpCount` | Number of points, shown as the 19 in `1.07km(19)` |
| `elapsedTimeSec` | Flying time in seconds (inferred) |
| `wpVoyage` | Length in metres |
| `lastSyncTime` | When DJI Fly last uploaded it, or -1 |
| `deleteTime` | -1, or when it was deleted. See [Deleting a mission](#deleting-a-mission) |
| `pointPosition` | `[{"a":…,"b":…},…]`, where `a` is latitude and `b` is longitude |

DJI Fly reads the table again each time the list opens. Its own query is
`SELECT * FROM way_point_main_table ORDER BY updateTime DESC`, and it saves with `INSERT OR REPLACE`. Both are in plain text in
`libdatajar.so` in DJI's phone app.

### Adding a mission

1. Copy the KMZ and the picture over USB, and read both back.
2. Insert the row, with `lastSyncTime` and `deleteTime` at -1. `author` is copied from a mission that is already there, so the
   controller needs at least one.
3. Open the list. The mission is there, with no restart.

The row goes last because DJI Fly may start uploading as soon as it sees it.

### Changing a mission

Write the new files, then update the row. Leave `author`, `createTime` and `lastSyncTime` as they are, and always change
`updateTime`: the picture in the list only changed when that did.

**DJI Fly has to restart after a change.** The list is right straight away, but a mission that was already open still loaded its old
19 points instead of the new 25. Pressing SAVE there would probably write the old flight back (inferred). It restarts with:

```
am force-stop dji.go.v5
monkey -p dji.go.v5 -c android.intent.category.LAUNCHER 1
```

Use a plain `INSERT` and `UPDATE`. After `INSERT OR REPLACE`, SQLite's `changes()` is 1 whether it added a row or replaced one, so
there is no way to tell which happened.

### Deleting a mission

In DJI Fly's History, the tick at the top right selects missions and the bin deletes them. It asks first: "Flight tasks will be deleted from
both local and cloud storage". We deleted five test missions that way with automatic sync on:

1. DJI Fly sets `deleteTime` and `updateTime` to now, and removes the mission's folder and its picture. The row is still there, but the
   list no longer shows it.
2. The row itself goes 1.4 to 2.4 seconds later, once the account has confirmed (inferred: the log doesn't show the request).

They didn't come back after DJI Fly restarted and synced again. We haven't tried removing only the row or only the folder.

With no internet, only the first step happens. DJI Fly deletes the mission from the account later, 1.2 to 1.7 seconds after its next
sync starts.

**Give a mission a new `missionID` if you add it again after it was deleted.** Under the old ID, what happens depends on that second step:

- Deleted with internet, then added again: it works. The account took both uploads, and three more syncs deleted nothing.
- Deleted without internet, then added again: DJI Fly shows it until the internet is back, then runs the delete it still owed and the
  mission vanishes. This happened both times we tried it. The missions came back when we next opened History with internet.
  Once, restarting DJI Fly before the internet was back prevented it.

DJI Fly's log shows each sync sorting missions into an `uploadList`, `updateList`, `forbiddenList`, `deleteList` and `downloadList`.

Groundline makes a new ID each time it adds a mission. We deleted missions without internet and added them again this way twice. About 5
seconds after the internet was back, DJI Fly deleted only the old IDs, and the new missions stayed and uploaded.

The one exception is a mission Groundline was cut off adding, which keeps its ID because DJI Fly may already have the row.

### Replacing only the file

This is what Groundline does unless the experimental setting is on. The list keeps the old name, picture, distance and number of
points, because those are in the row. After a restart, DJI Fly opens the new flight all the same: one of our test missions says
`1.07km(19)` in the list and opens with its new 69 points. Opening a mission without saving it writes nothing to the database.

### The picture

DJI Fly's own is a 1200 × 900 JPEG. The list shows it at 265 × 180, so it loses about 42 pixels from the top and the bottom. The
sync cloud covers the top left, from about x 68 to 213 and y 123 to 223. Groundline puts the flight, such as B1a, at the top right for that reason.

## Cloud sync

With automatic sync on, DJI Fly checks for changes while the list is open.

| What changed | What DJI Fly did |
| --- | --- |
| A new row and its files | Uploaded the KMZ and picture, then set `lastSyncTime` |
| The KMZ, picture and row | Uploaded both again |
| The name, picture and time | Synced the row and uploaded no files |
| Only the KMZ, over USB | Nothing |

So a change to the KMZ seems to be what makes it upload files again (inferred). We never saw it download a mission or replace one from
the cloud. DJI says mission upload needs DJI Fly 1.17.0 and isn't offered in the US (reported).

## Getting in

The RC 2 has a USB debugging interface, but DJI's version of the program behind it never answers. An app that waits for it has to give
up by itself, and Groundline does after 3 seconds.

**The simplest way in is to set `ro.boot.dbg_cnt`.** DJI's own program then answers as root, with no key. [RC2-ROOT.md](RC2-ROOT.md) covers
that, and it is what Groundline sets up. Groundline also accepts OpenKatmai's access, which is Android's system user, and leaves either one
on after a send.

The system user can do everything Groundline needs, with one trap: `pidof dji.go.v5` finds nothing, because Android hides other apps'
processes from it. `dumpsys activity processes dji.go.v5` works for both.

### DJI's service app

This was the first way we found, before root. Groundline used it until version `1a9d2ab` and doesn't any more, because it needed two
downloads we can't include, and a command typed on the RC 2 after every start. It is OpenKatmai's (reported), changed to stay off the
network.

1. **DJI's service app runs shell commands.** `DJI-Factory-Assistant.apk`, called 开发助手 on the controller, installs as an
   update to the one in `/vendor/app/dpad_fuli` and runs as Android's system user, UID 1000. Its page SHELL命令测试 runs whatever is typed.
2. **That user may replace the debugging program.** `adbd-root` is DJI's own `adbd`, with the check that locks it on retail
   controllers patched to say no. We compared that check but didn't audit the rest of the program.
3. **The new one answers over USB** about 6 seconds later, with no key and no prompt. It runs as UID 1000, not root.

| File | Size | SHA-256 |
| --- | --- | --- |
| `DJI-Factory-Assistant.apk` 1.0.08.29, `com.dpad.fuli` | 8,849,471 | `58b176eb1e17cacb7522914d282a69a677603ea9026993fc143c6a390211e44f` |
| `adbd-root`, 64-bit ARM | 1,497,232 | `f45e7917c094e6905557057b8f2af516c658458e675c23eb00de7fe34cb6b3ab` |

The APK's signing certificate has the SHA-256 `a4aa1cdd2ea580cbbe67486b5f6f3cfea83f488889995afa70793daa516687da`. The same APK is in
DJI's signed 07.00.0100 firmware (reported). The bootloader stays locked and no firmware changes.

DJI turns the service app off each time the controller starts. We saw its setting go from default to disabled across a restart.

UID 1000 can install apps, start and stop them, take screenshots and write to `/data/app`. It can't read DJI Fly's private folder or
its shared files, and it can't use `run-as` or `/data/local/tmp`. USB file transfer covers the shared files, and works at the same time.

### The script

Groundline copied a script to `/sdcard/g` for the pilot to run. Its text is in
[the last version that had it](https://github.com/thesammykins/groundline/blob/1a9d2ab/Sources/FlightCore/Controller/ControllerSetup.swift).
It took three discoveries to make it safe:

- **OpenKatmai's script opens port 5555 on every network interface**, with no password. Ours clears `service.adb.tcp.port`, then checks
  that nothing listens there, and turns access off if something does. Port 5037 can still be reached over Wi-Fi, but it refused all six
  requests we tried.
- **Opening Camera View ends the service app and everything it started.** That killed the debugging program and took the RC 2 off USB
  for over three minutes. The script now moves itself to its own process group, under `/dev/memcg/apps/uid_1000/`, before it starts.
- **A timer that shares the app's output freezes the app.** The 30-minute timer is now a separate process. We tested it at 20 seconds
  and haven't waited out the full 30 minutes.

The script works again after a restart. Until then `groundline-status.txt` still holds the last run's `READY`, so it can't show whether
access is on.

To turn access off early, stop the replacement, then run `setprop ctl.start adbd`. DJI's own comes back about a second later, and the
cable can stay in.

### Changing the database from outside

Android's `am attach-agent dji.go.v5 '<library>=<options>'` loads a native library into DJI Fly, where it runs as DJI Fly and can open
its database. It works because the RC 2's build has `ro.debuggable=1` (inferred), though DJI Fly itself isn't marked debuggable.

- The library has to be 32-bit, and somewhere DJI Fly can read. `/data/app/groundline-agent` works. Android may clear unknown folders
  there when it starts (reported), and Groundline removes it after each send. The one time we loaded an agent from `/data/local/tmp`, DJI
  Fly crashed.
- When DJI Fly is closed, `am attach-agent` exits with 255. Just after it opens, an answer can take 10 seconds.
- Android runs an agent a second time if the first run reports a failure, so it must be safe to run twice.
- We don't know whether DJI can tell.

Groundline's is [agent.c](../App/Agent/agent.c). It runs one statement in a transaction and commits only if exactly one row changed.
Each statement also checks that the columns are the ones above, so if DJI changes the table, nothing is written and the app goes back to
replacing files.

It has added and updated missions on the RC 2 with root access, including an update while the old flight was open in DJI Fly and one while
DJI Fly was still starting. The other rows were identical before and after. It has also worked through OpenKatmai's access.

### Checking for a drone

Changing a mission restarts DJI Fly, so Groundline doesn't send while a drone is connected. It reads
`uav.midware.data.manager.P3.UAVPackManager.getInstance().curCameraEvent`, using DJI Fly's own class loader. `ConnectOK` means a drone
is connected. Anything else, including no answer, lets the flight go. We read `ConnectLose` with no drone in four different states. We
have seen `ConnectOK` in the log, but haven't read it live.

These looked right and aren't:

- `isConnected()` and `isOK()` are both true with no drone.
- `ServiceManager.isRemoteOK()` gives the same answer here, but other connection types in DJI Fly always say true.
- `dji.prop.uav.motor_up` is only used by DJI's updater.

## Reading the logs

Each line is base64, then AES-128-CBC with one fixed key.
[Digital Forensic Research for Analyzing Drone Pilot](https://pmc.ncbi.nlm.nih.gov/articles/PMC10647491) gives the key and how DJI
makes it, in section 6.2.3. It studied the first DJI RC, and we found the same key works on an RC 2 with DJI Fly 1.21.22. `Waypoint`
covers the list, loading and sync. `ConnectDebug` covers the drone connection.

**Logs hold your location, serial numbers and account.** Before you share anything from a controller, take those out, along with
mission IDs, `author`, `startPointLocation` and `pointPosition`. The controller's USB name ends with part of its serial number.

## USB

| Mode | Interfaces |
| --- | --- |
| `2CA3:1021`, file transfer | 0 is DJI's own (255/67/1), 1 is MTP (6/1/1), 2 is debugging (255/66/1) |
| `18D1:4EE7` | Debugging only. The RC 2 shows this for about 16 seconds while it starts, before `2CA3:1021` |
| `18D1:4EE1` | File transfer only |

The RC 2 leaves USB more than once while it starts. In one restart with Groundline Link on it, it showed up as `18D1:4EE7` after 11 seconds
and as `2CA3:1021` after 28, then dropped out once more when `adbd` restarted, and was ready as root after 33. Wait for it to settle.

- On macOS, matching the USB device on `idVendor` alone finds nothing. Put it inside `IOPropertyMatch`.
- An `adb` server that was already running never saw the controller. A new one on another port did:
  `ANDROID_ADB_SERVER_PORT=5038 adb devices`. Groundline speaks the protocol itself and doesn't need `adb`.
- An `adb` server that does see the controller keeps the debugging interface to itself, so Groundline can't get in until it stops.

## What didn't work

| Tried | Result |
| --- | --- |
| Copying a new mission folder over USB | Never listed |
| DJI's own USB debugging, as it comes | Stays `offline`. It stops before it checks any key, until `ro.boot.dbg_cnt` is set |
| DJI Fly's file providers | Only reach shared storage |
| Android backup | The phone app turns it off, and we didn't get a copy of the list this way |
| Unlocking the bootloader | **Don't.** It can't be undone and can stop DJI Fly working (reported) |
| Rooting with rc2-unlock-toolkit | Not tried. A linker restriction on this build should block it (reported) |

## Not tested

- The full 30-minute timer in our old script.
- Not sending while a drone is connected. That has only been tested on a simulated RC 2.
- Flying an added mission.
- Pulling the cable while a mission is being added. That has only been tested on a simulated RC 2.
- Any other controller, system build or DJI Fly version.
- Once, Waypoint disappeared from DJI Fly after it restarted with the drone on. It came back 3 seconds after the drone reconnected. We
  don't know why.

## Where this came from

| Source | What it told us |
| --- | --- |
| [OpenKatmai](https://github.com/hazim5-stack/OpenKatmai) | The service app, the replacement `adbd`, and that Camera View ends it |
| [rc331_helper](https://github.com/azwhikaru/rc331_helper) | That `ro.boot.dbg_cnt` can be set on the RC 2 |
| [rc2-unlock-toolkit](https://github.com/456erddgr/rc2-unlock-toolkit) | Hosts both files. Says DJI turns the service app off at every start |
| [DJI-RC2-Mini5Pro-Research](https://github.com/Sapphire-Rapids/DJI-RC2-Mini5Pro-Research) | Why DJI's `adbd` stops, the APK in DJI's firmware, and `/data/app` being cleared |
| [Dronelink](https://support.dronelink.com/hc/en-us/articles/4410621290387-Onboard-DJI-Waypoint-Missions-Convert-and-Export-to-KMZ) | Replacing a placeholder's file, then restarting DJI Fly |
| [DronePoint Sync](https://dronepoint.app/sync) | Also replaces placeholders, and can't add missions |
| [Litchi forum](https://forum.flylitchi.com/t/issue-with-mission-export-on-new-hub/28021) and [Mavic Pilots](https://mavicpilots.com/threads/new-dji-air-deletes-saved-waypoint-flights.151817) | That DJI Fly keeps an index in a database |
| [Ryan Sajdak](https://www.ryansajdak.com/mavic-3-waypoints) | The KMZ's name has to match its folder. An older DJI Fly kept its list in shared storage, in `wayline_mission/mission_db` |
| [DJI-KMZ-Injector](https://github.com/hdrpano/DJI-KMZ-Injector) | Adds missions on iOS, and replaces them on an RC 2 |
| [droneroute](https://github.com/fcsonline/droneroute/tree/main/packages/cli) | Says DJI Fly finds a new folder by itself. Ours didn't |
