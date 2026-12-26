# Root on an RC 2

**A DJI RC 2 already runs its USB debugging as root. DJI keeps it from answering with a check on one property, and an ordinary app can
set that property.** Groundline Link is that app. It doesn't unlock the bootloader, change the firmware or write to a system partition.

This has been done on one RC 2, with system build `V00.01.16.94` (firmware 10.00.1000) and DJI Fly 1.21.22. Everything here was seen on
that controller unless it is marked **(inferred)**, which means it fits what we saw but nothing proves it.

## Before you do this

- **Any computer you plug the RC 2 into gets root, without asking you.** That lasts until you
  [turn it off](#turn-it-off-for-a-while) or the RC 2 shuts down, and the app turns it on again at every start. Only plug it into computers
  you trust.
- **Leave Wireless debugging off.** The check that holds back USB also seems to hold back debugging over Wi-Fi (inferred), and we haven't
  tried what happens with it on.
- It could affect your warranty, and any update from DJI could stop it working.
- Only use it on a controller you own.

## Get root

You need a computer with a JDK and Android's SDK (`build-tools` and `platforms/android-30`), and an app that can copy files to an Android
device. macOS can't do that by itself.

1. Build the app:

   ```
   ANDROID_HOME=~/Library/Android/sdk Link/build.sh
   ```

   The first build makes a signing key at `~/.groundline-link.p12`. Keep it, because Android only updates an app that has the same key.
2. Plug in the RC 2, choose **File Transfer** on its screen and copy `Link/build/GroundlineLink.apk` to **Download**.
3. On the RC 2, turn on **USB debugging** in Developer options. If Developer options is missing, open About and tap the build number seven
   times.
4. Open **Settings**, **Storage**, **Audio**, then **Download**. Tap **GroundlineLink.apk**, install it and open it.
5. Wait for **Ready. Go back to the Mac.** USB drops for about a second.

Open the app once. After that it runs by itself each time the RC 2 starts. Ours was ready 33 seconds after a restart, with nothing touched.

Press Back to leave Developer options, not Home. Left open, it kept nearly 2 of the RC 2's 8 processor cores busy, even behind other apps.

## Use it

[Install adb](https://developer.android.com/tools/releases/platform-tools), then check that you have root:

```
$ adb -d shell id
uid=0(root) gid=0(root) … context=u:r:su:s0
```

If `adb` was already running it may not see the RC 2. Start another one on its own port with `export ANDROID_ADB_SERVER_PORT=5038`.

| To | Run |
| --- | --- |
| Open a root shell | `adb -d shell` |
| Copy DJI Fly's mission list | `adb -d exec-out cat /data/user_de/0/dji.go.v5/databases/wp_database > wp_database` |
| Install or update an app | `adb -d install -r app.apk` |
| Take a screenshot | `adb -d exec-out screencap -p > screen.png` |
| Restart the controller | `adb -d reboot` |

There is no `sqlite3` on the RC 2, so open the mission list on your computer. It holds your DJI account number and the places you fly, so
take those out before you share it. [RC2-INTERNALS.md](RC2-INTERNALS.md) explains what is in it.

Groundline uses the same access to add missions: see [RC2-SETUP.md](RC2-SETUP.md). It doesn't need `adb`, and can't get in while an `adb`
server is using the RC 2. `adb kill-server` stops that.

### Turn it off for a while

Turn off **USB debugging** in Developer options, for example before you plug into someone else's computer. Computers can still copy files,
but they can't get root. Turn it back on and root returns in about 2 seconds, with no prompt. We did this by changing the
setting from a computer and from an app, not by tapping the switch.

We haven't restarted the RC 2 on purpose while it was off, so check the setting after a restart.

### What not to do

- **Don't unlock the bootloader.** It can't be undone and can stop DJI Fly working, according to people who have tried.
- **Don't remount or write to a system partition.** Verified boot is still on, so a changed partition could stop the RC 2 starting
  (inferred).
- **Don't load an agent into DJI Fly from `/data/local/tmp`.** DJI Fly crashed the one time we did. A folder in `/data/app` works.
- **Don't write to `/sys/class/udc/…/soft_connect`** to imitate unplugging. The RC 2 restarted the one time we did. Its missions were fine.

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

Android lets a property that starts with `ro.` be set only once. DJI never sets `dbg_cnt`, so the app can:

```
setprop ro.boot.dbg_cnt 1
setprop ctl.restart adbd
```

The restart matters because `adbd` decides whether to ask for a key when it starts (inferred, from reading its code). It then answers over
USB as `uid=0(root)`, in the context `u:r:su:s0`. The app is an ordinary one with no special permissions, and its source is in
[Link](../Link/src/au/sammykins/groundline/link/Access.java). Any other app installed on an RC 2 could probably do the same (inferred).

The property is held in memory, so it is gone after a restart. The app asks Android to run it when the RC 2 has started, and sets it again.

### USB debugging doesn't have to be on

With root already set up, an ordinary app with no permissions turned debugging on and off by itself. It sets `sys.usb.config`, which
decides what the RC 2 offers over USB:

| To | Set `sys.usb.config` to |
| --- | --- |
| Turn it on | `none`, then `mtp,bulk,adb` |
| Turn it off | `none`, then `mtp` |

- `none` is the step that stops `adbd`. Without it, `mtp` on its own left root on, even though `sys.usb.state` said `mtp`.
- We left 2.5 seconds between the two. Waiting for `sys.usb.state` to say `none` should be enough (inferred).
- Don't run these from `adb shell`. `none` ends the shell, so the second one never runs and the RC 2 would stay off USB
  (inferred).
- Android's setting doesn't follow. Developer options goes on showing USB debugging as it was.
- It stayed as we left it when the computer reset the USB port. We haven't tried a real unplug, or sleep.

Groundline Link doesn't do this yet, so it still needs USB debugging on. A new RC 2 may not need Developer options at all, but ours had
them on already.

### What stays as it was

We checked these with root on:

- The bootloader is locked: `ro.boot.flash.locked` is `1` and `ro.boot.vbmeta.device_state` is `locked`.
- Verified boot is on: `ro.boot.verifiedbootstate` is `green` and `ro.boot.veritymode` is `enforcing`.
- `/`, `/system_ext`, `/product`, `/vendor` and `/odm` are mounted read-only.
- There is no `su`, so apps on the RC 2 don't get root. Only a computer on USB does.

## Undo it

Uninstall Groundline Link, then restart the RC 2. Without the app nothing sets the property, so DJI's check applies again (inferred: we
have seen the restart clear it, but haven't uninstalled the app).

## Not tested

- Uninstalling the app.
- Unplugging, sleep or a planned restart while access is off.
- An RC 2 fresh from the factory.
- A system update from DJI, with the app installed or before it.
- Any other controller or firmware.
- Letting in only computers you have approved. `adbd` may ask for a key if the property is set without restarting it.

## Where this came from

| Source | What it told us |
| --- | --- |
| [OpenKatmai](https://github.com/hazim5-stack/OpenKatmai) and [DJI-RC2-Mini5Pro-Research](https://github.com/Sapphire-Rapids/DJI-RC2-Mini5Pro-Research) | DJI's check, and the two properties it reads |
| [rc331_helper](https://github.com/azwhikaru/rc331_helper) | That `setprop` can set `ro.boot.dbg_cnt` on an RC 2 |

rc331_helper has no licence, so Groundline Link shares no code with it.
