# Groundline

Plans photogrammetry flights for DJI Fly drones and puts them on a DJI RC over USB. Flights hold their height above the
ground itself, so on a hill the drone can climb well past 120 m above take-off while staying under 120 m above the ground.

The app asks where you are flying, then what you are capturing:

| In the app | In the code | Flies |
| --- | --- | --- |
| Land | `Survey`, `map` | Lines over an area, and two tilted lines that cross it unless `Tilted Pass` is off |
| Block | `Survey`, `model` | Two crossed sets of lines over an area, with the camera tilted |
| Road | `Survey`, `road` | At least three lines along a road, creek or fence, around its bends |
| House | `Orbit` | Rings around a house or tank, for a 3D model or a Gaussian splat |
| Tower | `Tower` | Rings up a mast or silo |
| Wall | `Facade` | Rows past one side of a building |
| Points | `PointRoute` | Points placed by hand |

`FlightCore` does the work. `GroundlineApp` is the Mac app and `groundline` is a command line over the same code.

```
App/build.sh                                     # builds App/build/Groundline.app
swift run groundline plan site.json flights/     # one KMZ per battery
swift run groundline controller                  # list the missions on a plugged-in DJI RC; changes nothing
swift run groundline send site.json 1 <mission>  # replace a mission with flight 1
```

## What is easy to get wrong

- **DJI Fly heights are above take-off, and consumer drones cannot follow terrain live.** Every waypoint height is worked
  out from the ground at that waypoint and the ground at take-off, so the drone must take off from the planned spot.
- **Every flight starts and ends above take-off.** DJI Fly climbs straight up to the first waypoint's height. If that
  waypoint is up a hill, the climb alone can break the ceiling.
- **Return to Home flies a straight line**, not the route. `FlightCheck.returnAboveGround` says how high that gets.
- **`Planner.fix` only offers what it has planned again.** It moves take-off to lower ground, or flies less of a tower that is too
  tall. On a steep hill no take-off point may keep Return to Home under the ceiling. Then it offers the best one if that is at
  least 15% lower, and the warning stays.
- **DJI Fly does not write the format DJI documents.** It uses the `uav.com` namespace, one photo per waypoint and
  `parallel` action groups. A camera tilt and a photo at the same waypoint give a photo at the wrong angle.
- **DJI Fly has no import.** It only lists missions it made, so `Controller` replaces the file of one of those, after backing
  it up, and copies the drone's model code from it.
- **DJI Fly keeps the camera out of the mission.** Lens, photo or video mode, photo size, shutter and white balance are all set
  by hand, once for the whole route. `Mission.camera` works them out and the send sheet lists them. A mission can only take
  photos and start or stop a recording, so for timed photos the pilot starts the timer.
- **A lens changes the distance, not the detail.** `Subject.detail` is what one pixel covers; a longer lens moves the passes out.
  A survey stores its height, so `PlanEditor` moves that when the lens or drone changes, as far as the limits allow.
- **A timed survey only has waypoints at the ends of lines** and where the ground bends, so it needs far fewer flights. The timer
  keeps its own pace, so the whole line flies at the speed its closest two photos need. It also fires in the turns.
- **Photos that all look straight down can bend flat ground into a dome.** `Survey.cross` adds two lines with the camera 60° down,
  about a tenth of the photos. They come last, in the order that adds the least flying. A map saved without `cross` opens without it.
- **Rings and rows go below the clearance setting**, down to 5 m above LiDAR ground or 15 m above radar ground, because they
  have to see under the eaves. `Mission.lowPasses` warns, since the ground data has no trees, buildings or wires. The trips there
  and back, and Return Height, keep the clearance and also clear the subject: see `FlightPlan.tripLimits`.
- **A facade holds one compass heading along each row** (`smoothTransition`). None of the DJI Fly missions its files were checked
  against uses that mode, so fly a short facade before relying on it.
- **DJI Fly may refuse two waypoints in the same place.** On a low wall or a steep slope one pass can start exactly where the last
  one ended, so it starts 1 m higher.
- **Flights stop at 150 waypoints.** DJI Fly holds 200, but pilots report the RC 2 freezing on missions of 100 to 200.
- **MTP cannot overwrite**, so a cable pulled mid-copy leaves the mission's folder empty. `Controller` notes the backup before
  it deletes anything, lists that mission as unfinished, and finishes the job when it is replaced again.
- **One Return Height covers every flight in a mission**, because it is one setting in DJI Fly. Use `Mission.returnHeight` and
  `Mission.returnAboveGround`; a single flight's own numbers can be lower.

Backups are in `~/Library/Application Support/Groundline/Backups`.

## Ground heights

Both datasets are from Geoscience Australia, so Groundline works in Australia only. One mission never mixes them.

| Dataset | Used when | Kept clear of the ceiling |
| --- | --- | --- |
| 5 m LiDAR | It covers the whole site | 2 m |
| 30 m radar | LiDAR has any gap | 10 m (90% of tested heights are within 9.8 m) |

- A plan's file keeps the heights it was planned over (`SavedPlan`), so it opens, changes and sends without a connection.
  Nothing on the site can move more than about 50 m outside the area it covered, because that needs new heights. Files from
  before this get theirs the next time they open with a connection. The satellite picture is Apple's and is not kept.
- The LiDAR service returns 0 m where it has no data, right beside real hills.
- The LiDAR service can take 1 second or 30 for the same request.
- Requests must line up with a dataset's own grid. Otherwise the service shifts heights by up to half a cell, which was
  24 m on a steep hill.
- Neither has trees, buildings or wires. The clearance setting has to cover those.
