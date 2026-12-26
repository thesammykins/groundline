# How to root a DJI RC 2

**Install one small app, open it once, and any computer you plug the RC 2 into gets a root shell.** The app is Groundline Link. It
doesn't unlock the bootloader, change the firmware or write to a system partition, and uninstalling it and restarting should undo it.

It works because an RC 2 already runs its USB debugging as root. DJI keeps it from answering with a check on one property, and an
ordinary app can set that property. [How it works](#how-it-works) has the details.

**We have only done this on one RC 2**, with system build `V00.01.16.94` (firmware 10.00.1000) and DJI Fly 1.21.22. We installed Link there
by following the steps below, but that RC 2 had been used for other experiments first. Nobody has followed them on one fresh from the box.
Where we are going by what fits rather than what we saw, it says **(inferred)**.

## Before you start

- **While access is on, any computer you plug in gets root, without asking you.** That includes someone else's laptop. Turn it off first,
  or only plug the RC 2 into computers you trust.
- **Leave Wireless debugging off.** The check that holds back USB also seems to hold back debugging over Wi-Fi (inferred), and we haven't
  tried what happens with it on.
- It could affect your warranty, and any update from DJI could stop it working.
- Only do this to a controller you own.

## Get root

You need a computer and a USB-C cable that carries data. Turn the drone off.

1. **Download [GroundlineLink.apk](https://github.com/thesammykins/groundline/releases/download/link-2.0/GroundlineLink.apk).** Its
   SHA-256 is on the [release page](https://github.com/thesammykins/groundline/releases/tag/link-2.0). To check it, run
   `shasum -a 256 GroundlineLink.apk` on a Mac or `certutil -hashfile GroundlineLink.apk SHA256` on Windows.
2. **Copy it to the RC 2.** Plug the RC 2 in, choose **File Transfer** on its screen, and put the file in its **Download** folder.
   Windows shows the RC 2 in File Explorer. macOS can't open it by itself, so use an app that copies files to Android. Groundline can also
   do this step for you: see [RC2-SETUP.md](RC2-SETUP.md).
3. **Find it on the RC 2.** Open **Settings**, **Storage**, **Music & audio**, then **Audio files**. Tap the three lines at the top left,
   then **Downloads**.

   <img src="images/downloads.png" width="420" alt="The RC 2's file browser with its side menu open, showing Downloads under Audio">

4. **Install it.** Tap **GroundlineLink.apk**. The RC 2 warns you about unknown apps, so tap **CONTINUE**, then **INSTALL**. Ours didn't ask
   for permission to install apps, but had installed some before. If yours asks, allow it.
5. **Tap OPEN.** Link turns access on by itself the first time. USB drops for about a second, then the big button is white and says **On**.

   <img src="images/link.png" width="640" alt="Groundline Link on the RC 2, turned on">

6. **Check it from the computer.** [Install adb](https://developer.android.com/tools/releases/platform-tools), then run:

   ```
   $ adb -d shell id
   uid=0(root) gid=0(root) … context=u:r:su:s0
   ```

You have to open Link once. Android won't start an app by itself until you have, and Groundline can't see it on the RC 2 before then.
After that it turns access on each time the RC 2 starts, unless you left it off. Ours was ready about 35 seconds after a restart, with
nothing touched.

### If it doesn't work

| What you see | What to do |
| --- | --- |
| The APK isn't in Downloads | Open the three lines again and look in **Internal Storage**, then **Download** |
| Link says **This didn't work on this controller** | Open Link, tap **About phone** and tap the build number seven times. Go back, tap **Developer options** and turn on **USB debugging**. Then tap the big button |
| `adb` lists nothing, or says `offline` | An `adb` that was already running may not see the RC 2. Run `adb kill-server`, or start another with `export ANDROID_ADB_SERVER_PORT=5038` |
| It worked, then stopped after a DJI update | DJI may have closed the way in. Check this repository's issues |

## Turn it off and on

Tap the big button in Link. Computers can still copy files while access is off, but they can't get root.

Link also has a tile for the panel you pull down from the top. White is on and grey is off. Tap it to switch, or hold it to open Link.
Groundline puts the tile there the first time it sends a flight. Without Groundline, run these once while access is on:

```
adb -d shell pm grant au.sammykins.groundline.link android.permission.WRITE_SECURE_SETTINGS
adb -d shell cmd statusbar add-tile au.sammykins.groundline.link/.LinkTile
```

The first lets Link change Android's own USB debugging setting. Android then keeps access the way you left it when USB changes (inferred).

If a tap on the tile does nothing, close the panel and open it again. That can happen once the panel has been open for over a minute.

Link remembers your choice. If you left access off, it stays off when Link runs at start-up.

### Open Link again

The RC 2 has no page of app icons, so hold Link's tile. Without the tile, find **GroundlineLink.apk** in Downloads again and tap it, then
**CONTINUE**, **INSTALL** and **OPEN**. That installs the same version over itself, and access stays as it was.

## Use it

| To | Run |
| --- | --- |
| Open a root shell | `adb -d shell` |
| Copy DJI Fly's mission list | `adb -d exec-out cat /data/user_de/0/dji.go.v5/databases/wp_database > wp_database` |
| Install or update an app | `adb -d install -r app.apk` |
| Take a screenshot | `adb -d exec-out screencap -p > screen.png` |
| Restart the controller | `adb -d reboot` |

There is no `sqlite3` on the RC 2, so open the mission list on your computer. It holds your DJI account number and the places you fly, so
take those out before you share it. [RC2-INTERNALS.md](RC2-INTERNALS.md) explains what is in it.

**Groundline uses the same access to put flights in DJI Fly's list with one click.** [RC2-SETUP.md](RC2-SETUP.md) covers that. It doesn't
need `adb`, and can't get in while an `adb` server is using the RC 2. `adb kill-server` stops that.

Link's screen also opens **About phone**, **Developer options** and its own **App info**. It copies two commands: the one for a root
shell, and the one that starts [OpenKatmai](https://github.com/hazim5-stack/OpenKatmai) if you use that. Opening Developer options from
Link matters, because it closes when you leave. Opened from Settings and left with Home, it kept nearly 2 of the RC 2's 8 processor cores
busy.

### What not to do

- **Don't unlock the bootloader.** It can't be undone and can stop DJI Fly working, according to people who have tried.
- **Don't remount or write to a system partition.** Verified boot is still on, so a changed partition could stop the RC 2 starting
  (inferred).
- **Don't load an agent into DJI Fly from `/data/local/tmp`.** DJI Fly crashed the one time we did. A folder in `/data/app` works.
- **Don't write to `/sys/class/udc/…/soft_connect`** to imitate unplugging. The RC 2 restarted the one time we did. Its missions were fine.

## Undo it

1. Open Link, tap **App info**, then **UNINSTALL** and **OK**. The RC 2's own Settings has no list of apps, so this is the only way we
   found by hand. With access on, `adb -d uninstall au.sammykins.groundline.link` does the same.
2. Restart the RC 2.
3. Turn off **USB debugging** in Developer options if it is on.

Nothing sets the property without the app, so DJI's check applies again. We have seen a restart clear the property, but haven't undone the
whole thing on ours (inferred). Missions that Groundline added stay in DJI Fly.

## How it works

DJI's `adbd` is the program behind USB debugging. When a computer connects, it stops before it answers if `ro.boot.mp_state` is
`production` and `ro.boot.dbg_cnt` is less than 1. That is why a retail RC 2 stays `offline` in `adb`, whatever Developer options says.

| Property | On a retail RC 2 | What it means |
| --- | --- | --- |
| `ro.boot.mp_state` | `production` | DJI's check applies |
| `ro.boot.dbg_cnt` | Not there | The check fails, so nothing is answered |
| `ro.secure` | `0` | `adbd` stays root (inferred) |
| `ro.adb.secure` | `0` | No key and no prompt (inferred) |
| `ro.debuggable` | `1` | Agents can be loaded into other apps (inferred) |
| SELinux | Permissive | An ordinary app may set the property (inferred) |

Android lets a property that starts with `ro.` be set only once. DJI never sets `dbg_cnt`, so Link can:

```
setprop ro.boot.dbg_cnt 1
```

`adbd` then has to start again, because it decides whether to ask for a key as it starts (inferred, from reading its code). It answers over
USB as `uid=0(root)`, in the context `u:r:su:s0`. Setting the property needs no special permission, and the code is in
[Access.java](../Link/src/au/sammykins/groundline/link/Access.java). Any other app on an RC 2 could probably do the same (inferred).

The property is held in memory, so a restart clears it. Link asks Android to run it when the RC 2 has started, and sets it again.

### Turning access on and off

Link has two ways to start and stop `adbd`.

**With `WRITE_SECURE_SETTINGS`**, which the `pm grant` command above gives it, Link changes `adb_enabled`. That is the switch in Developer
options, so the two always agree.

**Without it**, Link sets `sys.usb.config`, which decides what the RC 2 offers over USB:

| To | Set `sys.usb.config` to |
| --- | --- |
| Turn it on | `none`, then `mtp,bulk,adb` |
| Turn it off | `none`, then `mtp` |

- `none` is the step that stops `adbd`. Without it, `mtp` on its own left root on, even though `sys.usb.state` said `mtp`.
- Wait for `sys.usb.state` to say `none` before you set the second one.
- Don't run these from `adb shell`. `none` ends the shell, so the second one never runs and the RC 2 would stay off USB (inferred).
- Developer options goes on showing USB debugging as it was.

**`adbd` starts twice when `adb_enabled` turns on.** It ran for 11 to 18 ms, stopped while USB reset, then started for good about half a
second later. An app that looks too early thinks it failed, so Link waits until the state has held for half a second.

**Android 11 keeps only three added tiles connected.** With a fourth in the panel, it drops the one that changed last. In an early version
of Link, a tap on a dropped tile took about 2 seconds or did nothing, and once access switched by itself when the panel was next opened.
Any update from a tile makes Android share out the connections again, and a tile with a tap waiting goes first. So Link sends an update
four times a second while it is dropped, for up to a minute. With that, all 36 taps we tried worked, the slowest in 0.83 seconds.
Android's `ACTIVE_TILE` setting doesn't solve this: the other three tiles connect when the panel opens, so the first tap waits for one of
them (inferred, from Android's source).

### What stays as it was

We checked these with root on:

- The bootloader is locked: `ro.boot.flash.locked` is `1` and `ro.boot.vbmeta.device_state` is `locked`.
- Verified boot is on: `ro.boot.verifiedbootstate` is `green` and `ro.boot.veritymode` is `enforcing`.
- `/`, `/system_ext`, `/product`, `/vendor` and `/odm` are mounted read-only.
- There is no `su`, so apps on the RC 2 don't get root. Only a computer on USB does.

## Not tested

- An RC 2 fresh from the box, or any other controller or firmware.
- Uninstalling Link and restarting.
- A system update from DJI, with Link installed or before it.
- Unplugging the cable or letting the RC 2 sleep, then using access again.
- Restarting with access off. We sent Link the start-up message by hand and it stayed off, but we haven't restarted ours that way.
- Letting in only computers you have approved. `adbd` may ask for a key if the property is set without restarting it.

## Build it yourself

You need a JDK and Android's SDK, with `build-tools` and `platforms/android-30`:

```
ANDROID_HOME=~/Library/Android/sdk Link/build.sh
```

The first build makes a signing key at `~/.groundline-link.p12`. Android only updates an app that has the same key, so uninstall the
released Link before you install your own.

## Where this came from

| Source | What it told us |
| --- | --- |
| [OpenKatmai](https://github.com/hazim5-stack/OpenKatmai) and [DJI-RC2-Mini5Pro-Research](https://github.com/Sapphire-Rapids/DJI-RC2-Mini5Pro-Research) | DJI's check, and the two properties it reads |
| [rc331_helper](https://github.com/azwhikaru/rc331_helper) | That `setprop` can set `ro.boot.dbg_cnt` on an RC 2 |

rc331_helper has no licence, so Groundline Link shares no code with it.
