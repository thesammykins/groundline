# Putting flights on an RC 2

DJI Fly has no import. There are two ways round that, and **the first is the one to use**.

## Overwrite missions you saved for this

This works without setting anything up.

1. In DJI Fly, save a few missions with two points each. You need one for each battery a plan takes.
2. Plug the RC 2 into your Mac and choose **File Transfer** on its screen.
3. In Groundline, press **Send to Controller**. It picks the two-point missions by itself and keeps a copy of what it replaces.
4. Close DJI Fly on the controller and open it again.

DJI Fly keeps the old name, picture and distance of each mission. Groundline shows which flight went into which one.

## Add new missions (experimental)

**This is a hack, and DJI doesn't support it.** It adds missions to DJI Fly's list by changing its private database. What you get for that
is missions with your own names and a picture of the route, and no placeholders to save first.

- **It is for the DJI RC 2 only.** Adding and updating missions from the app has worked on one RC 2, on system build V00.01.16.94 with DJI
  Fly 1.21.22.
- **It could affect your warranty**, and any update from DJI could stop it working.
- **It doesn't unlock the controller or change its firmware.** Never run `fastboot flashing unlock`, which some other guides use. That
  can't be undone.
- **Save at least one mission in DJI Fly first.** Groundline copies your account number from it.

Groundline needs access to the RC 2 first. There are two ways to give it that:

| | With Groundline Link | With DJI's service app |
| --- | --- | --- |
| Once | Build and install one app | Download two files and install one of them |
| Each time you turn the RC 2 on | Nothing | Type a command on it |
| Groundline runs as | Root | Android's system user |
| Access lasts | As long as the RC 2 is on | Until Groundline has sent, or 30 minutes |

## With Groundline Link

1. Follow [RC2-ROOT.md](RC2-ROOT.md) to put Groundline Link on the RC 2. **Read its warnings first**: any computer you plug the RC 2 into
   will be able to change anything on it.
2. In Groundline, open **Settings** and turn on **Add new missions to an RC 2**.
3. Turn the drone off. Plug in the RC 2 with **File Transfer** on, open a plan and press **Send to Controller**. Each flight says **New
   Mission**.
4. Press **Send**.

New missions are in DJI Fly's list the next time you open it. If you send the same plan again, Groundline updates those missions, then
restarts DJI Fly so it can't open the old flight. Groundline won't send while the drone is on.

If automatic sync is on in DJI Fly, it uploads these missions to your DJI account like any others.

## With DJI's service app

This was the first way we found. Groundline shows these steps when it can't get in. It uses a DJI service app and a modified system program
that other people published, takes about 10 minutes once, then one command each time you turn the controller on.
[RC2-INTERNALS.md](RC2-INTERNALS.md) explains how it works.

### 1. Download two files

| File | What it is |
| --- | --- |
| [DJI-Factory-Assistant.apk](https://github.com/456erddgr/rc2-unlock-toolkit/releases/download/v7.19/DJI-Factory-Assistant.apk) | DJI's own service app, signed by DJI |
| [adbd-root](https://raw.githubusercontent.com/456erddgr/rc2-unlock-toolkit/5db29f5/app/assets/rc331-root-adb/adbd-root) | A modified copy of the controller's USB debugging, without DJI's lock |

Groundline isn't allowed to include them. Both come from
[rc2-unlock-toolkit](https://github.com/456erddgr/rc2-unlock-toolkit), which has no connection to DJI or Groundline. Groundline only
copies these exact versions, and it doesn't matter if your browser renames them.

### 2. Copy them to the controller

1. Turn the drone off. Plug the RC 2 into your Mac and choose **File Transfer** on its screen.
2. In Groundline, open **Settings** and turn on **Add new missions to an RC 2**.
3. Open a plan, press **Send to Controller** and choose **New Mission** for a flight.
4. Drop both files on the picture of the controller.

Groundline checks both files, copies them with a short script called `g`, and reads each one back. The sheet then shows each step below
and moves on by itself.

### 3. Install the assistant

1. On the RC 2, turn on **USB debugging** in Developer options. If Developer options is missing, open About and tap the build number
   seven times.
2. Open **Settings**, **Storage**, **Audio**, then **Download**.
3. Tap **DJI-Factory-Assistant.apk**, install it and open it. It is called **开发助手**.

### 4. Turn on access

Do this each time you turn the RC 2 on and want to add missions.

1. Open **开发助手** and tap **SHELL命令测试**, the third button in the second row. **Leave the other buttons alone.** They are factory
   tools.
2. The box starts with `ls -l`. Clear it and type:

   ```
   sh /sdcard/g
   ```

3. Tap **发送** once. The keyboard moves it up beside the box.
4. Wait for **Ready. Go back to the Mac.** in green. It takes about 10 seconds.

Access ends when Groundline has sent your flights, after 30 minutes, or when the controller restarts. **While it is on, anything plugged
into the RC 2's USB port can control it**, so only plug it into your own Mac.

### 5. Send

Press **Send**. The rest is the same as with Groundline Link.

## If something goes wrong

| What you see | What to do |
| --- | --- |
| The APK is grey or missing in Audio | Check that it is in **Download** on the controller itself, not on an SD card |
| **开发助手** has disappeared | DJI can turn it off when the controller restarts. Install the APK again |
| Failed: debugging | Turn on USB debugging, then run the command again |
| Failed: anything else | Restart the RC 2, then run the command again |
| Another app is using USB debugging | Quit Android Studio, or run `adb kill-server` |
| Groundline can't find the controller, or says it isn't sharing files | Wait until it has started, then choose **File Transfer** on the RC 2 again |
| DJI Fly's last update changed its list | Overwrite saved missions instead, until Groundline catches up |

`swift run groundline setup ~/Downloads` does the copying without the app, and `swift run groundline setup` says how far the controller
has got.

## Remove it

Turn the setting off in Groundline. Missions you added stay in DJI Fly.

- **Groundline Link:** uninstall it, then restart the RC 2.
- **DJI's service app:** restart the RC 2, uninstall **开发助手**, and delete `g` from its storage, and `DJI-Factory-Assistant.apk`,
  `adbd-root` and `groundline-status.txt` from Download.
