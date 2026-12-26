# Putting flights on an RC 2

DJI Fly has no import. Groundline has two ways round that:

| | Overwrite saved missions | Add new missions (experimental) |
| --- | --- | --- |
| Before the first flight | Nothing | Install one app on the RC 2 |
| For each plan | Save a two-point mission for each flight, and reopen DJI Fly afterwards | Nothing |
| In DJI Fly's list | The old name and picture | Your name and a picture of the route |
| What it changes | Files the RC 2 already shares over USB | DJI Fly's private list, with [root access](RC2-ROOT.md) |

## Overwrite saved missions

1. In DJI Fly, save a few missions with two points each. You need one for each flight in a plan.
2. Plug the RC 2 into your Mac and choose **File Transfer** on its screen.
3. In Groundline, press **Send to Controller**. It picks the two-point missions by itself, and keeps a copy of what it replaces.
4. Press **Replace**.
5. Close DJI Fly on the controller and open it again.

DJI Fly keeps the old name, picture and distance of each mission. Groundline shows which flight went into which one.

## Add new missions (experimental)

**This is a hack, and DJI doesn't support it.** It adds missions to DJI Fly's list by changing its private database.

- **It is for the DJI RC 2 only.** Adding, updating and renaming missions from the app has worked on one RC 2, on system build V00.01.16.94
  with DJI Fly 1.21.22.
- **While access is on, any computer you plug the RC 2 into can change anything on it, without asking.** Read the
  [warnings](RC2-ROOT.md#before-you-start) first.
- **It could affect your warranty**, and any update from DJI could stop it working.
- **Save at least one mission in DJI Fly first.** Groundline copies your account number from it.

### Set it up, once

1. In Groundline, open **Settings** and turn on **Add new missions to an RC 2**.
2. Plug in the RC 2 and choose **File Transfer** on its screen.
3. Open a plan and press **Send to Controller**, then **Copy It to the RC 2**. That puts an app called Groundline Link in the RC 2's
   Download folder.
4. On the RC 2, open **Settings**, **Storage**, **Music & audio**, then **Audio files**. Tap the three lines at the top left, then
   **Downloads**.
5. Tap **GroundlineLink.apk**, then **Continue**, **Install** and **Open**.

Your flights send by themselves as soon as Link is open.

### Send

Press **Send to Controller**. There is nothing to do on the RC 2, and nothing else to press unless Groundline has a question:

- It asks before it sends a flight whose Return to Home goes too high, or one that flies low.
- It asks before it replaces a mission you saved.
- It waits, and says why, if the RC 2 isn't plugged in, is still starting, has Link turned off, or has a drone connected. Then it sends
  by itself.

If the cable comes out part-way, plug it back in and it carries on.

The names tell you when to swap batteries. B1a and B1b share your first battery, so fly both before you swap. B2 has the second to itself,
and the send sheet says **Swap Battery** above it. A plan with one flight has just your name for it.

If you send the same plan again, Groundline updates its missions, then restarts DJI Fly so it can't open the old flight. To put flights
somewhere else, press **Choose Missions** instead. To give them another name, change it at the top of the sheet after they have sent and
press **Rename**.

If automatic sync is on in DJI Fly, it uploads these missions to your DJI account like any others.

### Turn access off

Groundline adds a **Link** tile to the panel you pull down from the top of the RC 2. Tap it before you plug into someone else's computer.
Groundline can't add missions until you turn it on again. Hold it to open Link.

Groundline can also send through [OpenKatmai](https://github.com/hazim5-stack/OpenKatmai)'s access, and leaves that on afterwards.

### If something goes wrong

| What you see | What to do |
| --- | --- |
| The APK isn't in Downloads | Open the three lines again and look in **Internal Storage**, then **Download** |
| Groundline Link isn't letting this Mac in | Tap Link's tile on the RC 2 so it turns white. Without the tile, [open Link again](RC2-ROOT.md#open-link-again) |
| Another app is using USB debugging | Quit Android Studio, or run `adb kill-server` |
| No controller is plugged in, or it isn't sharing files | Wait until it has started, then choose **File Transfer** on the RC 2 again |
| DJI Fly's last update changed its list | Overwrite saved missions instead, until Groundline catches up |

### Remove it

Turn the setting off in Groundline, then [remove Link](RC2-ROOT.md#undo-it). Missions you added stay in DJI Fly.
