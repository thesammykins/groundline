# Groundline

Plans photogrammetry flights for DJI Fly drones and puts them on a DJI RC over USB. Flights hold their height above the
ground itself, so on a hill the drone can climb well past 120 m above take-off while staying under 120 m above the ground.

`FlightCore` does the work and `groundline` is its command line. There is no app window yet.

```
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
- **DJI Fly does not write the format DJI documents.** It uses the `uav.com` namespace, one photo per waypoint and
  `parallel` action groups. A camera tilt and a photo at the same waypoint give a photo at the wrong angle.
- **DJI Fly has no import.** It only lists missions it made, so `Controller` replaces the file of one of those, after backing
  it up, and copies the drone's model code from it.

## Ground heights

Both datasets are from Geoscience Australia, so Groundline works in Australia only. One mission never mixes them.

| Dataset | Used when | Kept clear of the ceiling |
| --- | --- | --- |
| 5 m LiDAR | It covers the whole site | 2 m |
| 30 m radar | LiDAR has any gap | 10 m (90% of tested heights are within 9.8 m) |

- The LiDAR service returns 0 m where it has no data, right beside real hills.
- Requests must line up with a dataset's own grid. Otherwise the service shifts heights by up to half a cell, which was
  24 m on a steep hill.
- Neither has trees, buildings or wires. The clearance setting has to cover those.
