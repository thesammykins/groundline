# Set up an RC 2 for new missions

**Groundline can't add new missions yet.** This part is being built and tested, so there's nothing to gain from it today.

Normally Groundline can only replace a mission you already saved in DJI Fly. After this setup, Groundline can add new ones. You
do the first part by hand because it needs two files that Groundline isn't allowed to include.

It takes about 10 minutes once, then one command each time you turn the controller on.

## Before you start

- **This is for the DJI RC 2 only.** It has worked on one RC 2, on system build V00.01.16.94 with DJI Fly 1.21.22.
- **DJI doesn't support it.** It could affect your warranty, and a DJI Fly or controller update could stop it working.
- **It doesn't unlock the controller or change its firmware.** Never run `fastboot flashing unlock`, which some other guides use.
  That can't be undone.
- **Save at least one mission in DJI Fly first.** Two points are enough. Groundline copies your account details from it.
- Turn the drone off.

## 1. Download two files

| File | What it is |
| --- | --- |
| [DJI-Factory-Assistant.apk](https://github.com/456erddgr/rc2-unlock-toolkit/releases/download/v7.19/DJI-Factory-Assistant.apk) | DJI's own service app, signed by DJI |
| [adbd-root](https://raw.githubusercontent.com/456erddgr/rc2-unlock-toolkit/5db29f5/app/assets/rc331-root-adb/adbd-root) | A replacement for the controller's locked USB debugging |

Both come from [rc2-unlock-toolkit](https://github.com/456erddgr/rc2-unlock-toolkit), which has no connection to DJI or Groundline.
Groundline only copies these exact versions. It doesn't matter if your browser renames them.

## 2. Copy them to the controller

1. On the RC 2, turn on **USB debugging** in Developer options. If Developer options is missing, open About and tap the build
   number seven times.
2. Plug the RC 2 into your Mac and choose **File Transfer** on its screen.
3. On the Mac, run this in the Groundline folder:

   ```
   swift run groundline setup ~/Downloads
   ```

This checks both files, copies them with a short script called `g`, and reads each one back.

## 3. Install the assistant

1. On the RC 2, open **Settings**, **Storage**, **Audio**, then **Download**.
2. Tap **DJI-Factory-Assistant.apk**, install it and open it. It is called **开发助手**.

## 4. Turn on access

Do this each time you turn the RC 2 on and want to add missions.

1. Open **开发助手** and tap **SHELL命令测试**.
2. Clear the box and type:

   ```
   sh /sdcard/g
   ```

3. Tap **发送** once and wait 10 seconds. A blank screen is normal.
4. On the Mac, check that it worked:

   ```
   swift run groundline setup
   ```

Access lasts 30 minutes. It ends sooner if you restart the controller or open Camera View. While it is on, anything plugged into the
RC 2's USB port can control it, so only plug it into your own Mac. It doesn't open the controller to your Wi-Fi.

## If something goes wrong

| What you see | What to do |
| --- | --- |
| The APK is grey or missing in Audio | Check that it is in **Download** on the controller itself, not on an SD card |
| **开发助手** has disappeared | DJI can turn it off when the controller restarts. Install the APK again |
| `groundline setup` says not set up yet | The command didn't run. Check the spelling, then send it once more |
| `groundline setup` can't find the controller | Choose **File Transfer** on the RC 2 again |

## Remove it

Restart the RC 2, uninstall **开发助手**, and delete `g` from its storage, and
`DJI-Factory-Assistant.apk`, `adbd-root` and `groundline-status.txt` from Download. Missions you added stay in DJI Fly.

The method comes from [OpenKatmai](https://github.com/hazim5-stack/OpenKatmai).
