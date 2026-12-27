# Groundline

Plans photogrammetry flights for DJI Fly drones and puts them on a DJI RC over USB. Flights hold their height above the
ground itself, so on a hill the drone can climb well past 120 m above take-off while staying under 120 m above the ground.

The app asks where you are flying, then what you are capturing:

| In the app | In the code | Flies |
| --- | --- | --- |
| Land | `Survey`, `map` | Lines over an area, and two tilted lines that cross it unless `Tilted Pass` is off |
| Block | `Survey`, `model` | Two crossed sets of lines over an area, with the camera tilted |
| Road | `Survey`, `road` | At least three lines along a road, creek or fence, around its bends |
| House | `Orbit` | Rings around a house or tank, for a 3D model or a Gaussian splat. Each can be pulled in, out, up or down by itself. Once Groundline knows what stands there, close-ups of its walls and roof edges too |
| Tower | `Tower` | Rings up a mast or silo |
| Wall | `Facade` | Rows past one side of a building |
| Points | `PointRoute` | Points placed by hand |
| Custom | `PathRoute` | As many paths as you like around whatever is there, one after another, each with its own distance, height, speed and aim |

After the flight, Add Footage takes the drone's card, finds which clips or photos are from the plan and what they missed, and exports
images for a splat or a 3D model.

`FlightCore` does the work. `GroundlineApp` is the Mac app and `groundline` is a command line over the same code.

```
App/build.sh                                     # builds App/build/Groundline.app; needs Xcode, not just its command line tools
swift run groundline plan site.json flights/     # one KMZ per flight
swift run groundline controller                  # list the missions on a plugged-in DJI RC; changes nothing
swift run groundline send site.json 1 <mission>  # replace a mission with flight 1
swift run groundline footage site.json card/ out/ # match a card to a plan and export its images
```

[docs/RC2-SETUP.md](docs/RC2-SETUP.md) is how a pilot gets flights onto an RC 2. [docs/RC2-ROOT.md](docs/RC2-ROOT.md) is how to root one
with Groundline Link, the app in `Link`. Its APK is on the [releases page](https://github.com/thesammykins/groundline/releases).
[docs/RC2-INTERNALS.md](docs/RC2-INTERNALS.md) is everything we know about how DJI Fly keeps missions there, for anyone building on it.

## What is easy to get wrong

- **DJI Fly heights are above take-off, and consumer drones cannot follow terrain live.** Every waypoint height is worked
  out from the ground at that waypoint and the ground at take-off, so the drone must take off from the planned spot.
- **Every flight starts and ends above take-off.** DJI Fly climbs straight up to the first waypoint's height. If that
  waypoint is up a hill, the climb alone can break the ceiling.
- **A waypoint's speed lasts until the next waypoint.** The last photo's slow speed would last all the way home, so a point 2 m past it
  speeds the drone up to 10 m/s.
- **DJI Fly can't resume a mission where it stopped.** Each flight is a mission of its own that starts and ends at take-off. After
  landing early, the pilot can set Start Point in DJI Fly to a later waypoint.
- **A flight isn't a battery.** Flights stop at 150 waypoints, often long before the battery does. `Mission.batteries` puts flights on
  one battery, in order, while they fit in 21/36 of the time DJI quotes, with a minute between them. `Mission.label` names them for the
  app and for DJI Fly: B1a and B1b share the first battery, and B2 has the second to itself.
- **Return to Home flies a straight line**, not the route. `Mission.wayHome` is the line that goes furthest over the ceiling, or over
  the 45 m or 90 m of a zone it crosses. That warns, and doesn't stop the flight.
- **`Planner.fixes` only offers what it has planned again.** It moves take-off, flies less of a tower that is too
  tall, flies lower in a zone with a height limit, with less clearance if it has to, or cuts an area back to 25 m outside a zone.
- **Flying lower in a zone also keeps Return to Home under its limit**, unless that more than doubles the flying time. When only
  Return to Home is over, it tries a new take-off point first, then flying lower, then less clearance. Return Height is the highest
  ground plus the clearance, so flying lower often isn't enough. On a hill nothing may be. Then it offers the best take-off point if
  that is at least 15% lower, and the warning stays.
- **DJI Fly does not write the format DJI documents.** It uses the `uav.com` namespace, one photo per waypoint and
  `parallel` action groups. A camera tilt and a photo at the same waypoint give a photo at the wrong angle.
- **`waypointHeadingAngleEnable` is 1 where the drone stops and 0 where it flies through**, whatever the heading mode. DJI doesn't
  document it. All 103 waypoints in four files DJI Fly wrote follow that, one of them on a real RC 2.
- **DJI Fly has no import.** It only lists missions in its own database, so `Controller` replaces the file of one of those, after
  backing it up, and copies the drone's model code from it. The app only picks two-point missions by itself, and asks before it
  replaces anything the pilot saved.
- **Adding missions to that database is a hack**, off until the pilot turns it on in Settings, and for an RC 2 only. The app in `Link`
  gets access. `MissionList` changes one row at a time through `App/Agent/agent.c`, and the plan's `sent` remembers which missions it
  made so it can update them. If DJI changes the table, nothing is written and the app replaces files instead.
- **Send to Controller sends by itself.** `SendModel.need` is what it is waiting for: the pilot's answer, the controller, Link, or the
  drone being off. It only asks about a risk, about replacing a mission the pilot saved, and before Link goes on for the first time.
- **`Link/GroundlineLink.apk` is built by hand and committed**, because the Mac app carries it. Run `Link/build.sh` after changing
  Link, with the key the last one was signed with. Android won't update it otherwise.
- **The files go on before the row, and DJI Fly restarts after a mission changes.** Otherwise it can upload a mission that isn't there
  yet, or open the old flight and save it back.
- **DJI Fly keeps the camera out of the mission.** Lens, photo or video mode, photo size, shutter and white balance are all set
  by hand, once for the whole route. `Mission.camera` works them out and the send sheet lists them. A mission can only take
  photos and start or stop a recording, so for timed photos the pilot starts the timer.
- **New plans take a photo at each waypoint**, so the pilot only sets the camera to Photo, Single Shot. Pilots report
  that a photo asked for too soon is skipped without a warning, so each gets 15% longer than the shortest interval DJI publishes
  (`Camera.pace`). A timed plan takes fewer flights, but the pilot has to start the timer.
- **A lens changes the distance, not the detail.** `Subject.detail` is what one pixel covers; a longer lens moves the passes out.
  A survey stores its height, so `PlanEditor` moves that when the lens or drone changes, as far as the limits allow.
- **A timed survey only has waypoints at the ends of lines** and where the ground bends, so it needs far fewer flights. The timer
  keeps its own pace, so the whole line flies at the speed its closest two photos need. It also fires in the turns.
- **Photos that all look straight down can bend flat ground into a dome.** `Survey.cross` adds two lines with the camera 60° down,
  about a tenth of the photos. They come last, in the order that adds the least flying. A map saved without `cross` opens without it.
- **Rings and rows go below the clearance setting**, down to 5 m above LiDAR ground or 15 m above radar ground, because they
  have to see under the eaves. `Mission.lowFlying` warns, since the ground data has no trees, buildings or wires. A site model has the first two. The trips there
  and back, and Return Height, keep the clearance and also clear the subject: see `FlightPlan.tripLimits`.
- **A facade holds one compass heading along each row** (`smoothTransition`). The files match a DJI Fly mission that uses that mode,
  but no facade has been flown yet, so fly a short one before relying on it.
- **DJI Fly may refuse two waypoints in the same place.** On a low wall or a steep slope one pass can start exactly where the last
  one ended, so it starts 1 m higher. A ring can also start or end right over take-off.
- **Flights stop at 150 waypoints.** DJI Fly holds 200, but pilots report the RC 2 freezing on missions of 100 to 200.
- **MTP cannot overwrite**, so a cable pulled mid-copy leaves the mission's folder empty. `Controller` notes the backup before
  it deletes anything, lists that mission as unfinished, and finishes the job when it is replaced again.
- **One Return Height covers every flight in a mission**, because it is one setting in DJI Fly. Use `Mission.returnHeight` and
  `Mission.wayHome`; a single flight's own numbers can be lower.

Backups are in `~/Library/Application Support/Groundline/Backups`.

## Close-ups

The rings show a house from about 25 m. Close-ups go round it again 5 to 12 m from the walls, then along the edges of the roof, as flights
of their own in the same plan. They need to know what stands around the house, which can come from either of two places. In a House plan,
press Add beside Close-ups.

**From footage.** Fly the rings, press Add Footage and choose the drone's card. The Mac makes a model from the photos or video with Apple's
Object Capture. That took 3 minutes on an M-series Mac for 187 images, and it carries on while the pilot is back at the plan.

**From LiDAR.**

1. Press Save Area and Open ELVIS. That puts the area in Downloads as one JSON file.
2. In [ELVIS](https://elevation.fsdf.org.au), press Order Data, then Load File, and choose it. Search, tick the newest Point Clouds, and wait for
   its email. Files can be several GB.
3. Press Add LiDAR File and choose the ZIP as it came. Groundline keeps only what is around the plan, and saves it with the plan.

Every point can be changed, in 3D or from above. Drag one to move it, pull its arrow for height, or type how far east and north it goes and
how high it is. Click the line between two points to add one, which only goes that way and takes no photo. Dragging stops at the
distances below. When the way between two points comes too close to something, it turns orange and Clear It raises a point or adds one.
Fly Higher lifts all of it, and clicking a wall leaves it out.

| Key | With a point chosen |
| --- | --- |
| Arrows | Moves it 0.5 m, or 0.1 m with Option |
| Shift and up or down | Changes its height |
| `[` and `]` | Chooses the one before or after |
| Delete | Takes it out |

**Nobody has flown this close with Groundline yet.** Every planned flight has been held against the raw LiDAR points around one real
house and one made-up one, along the curves the drone flies as well as straight lines. None planned from LiDAR came more than 5 cm closer
than the distances below, and none planned from footage came within 4.4 m of anything. Of 710 flights from plans with points moved, raised,
added and deleted at random, none came closer either. Fly the first one with a thumb on the sticks.

- **How far a close-up keeps from things depends on the drone** (`Aircraft.clearance`), and it stays about 5 m above bare ground. It climbs
  over a tree or shed in the way. How Close starts at least 0.6 m further out than that, because roofs stick out past walls.

  | | From buildings in LiDAR | From anything else, for each year since the survey | From everything in footage |
  | --- | --- | --- | --- |
  | Mini 4 Pro, Mini 5 Pro | 4.2 m | 0.3 m more | 6 m |
  | Air 3, Air 3S, Mavic 3 Pro | 4.3 m | 0.3 m more | 6 m |
  | Mavic 4 Pro | 4.4 m | 0.3 m more | 6 m |

- **That covers 99 flights in 100 with something that close all the way round**, and about 799 in 800 beside one wall. It adds up how far out
  the satellites put the drone (3.9 m), how far it strays from its curve (0.6 m) and how far out the survey is (0.25 m), as squares, then the
  drone's own size out to its propeller tips.
- **Only the size is different for each drone.** DJI publishes the same hover figure for all of them and nothing about where they think they
  are, so 3.9 m comes from an ordinary satellite receiver's datasheet. The 0.6 m was measured on one Mini 5 Pro flight.
- **Drones fly curves, not straight lines** (`FlownCurve`). On that flight the straight line between waypoints was up to 2.3 m out, so every
  route beside a building is checked along both.
- **Footage doesn't show wires, and can miss branches.** LiDAR can miss both too. Neither shows anything new. The app says so, and when it is
  from.
- **Footage puts everything as far out as the drone was that day.** For one real house that was 1.4 m. Planned from its footage, close-ups
  stayed 4.9 m from its LiDAR, and 4.6 m with the drone another 2 m out.
- **Only what is inside the loop the drone flew is kept from footage.** Further than 8 m outside it, whole trees were missing at that house.
  So the plan needs the rings the footage was taken on, or smaller ones.
- **Footage still misses things inside the loop.** At that house, trees and roofs up to 6 m tall were missing near its edge, about 30 m from
  the middle, where close-ups don't go. A 5 m bush against a wall came out 3 m tall. The 6 m is for that as well.
- **A model needs 85% of its images to match each other**, and to put the cameras where GPS did, usually within 1.5 m. Otherwise the app
  asks for LiDAR.
- **A `PointEdit` remembers where the plan had the point**, or which two planned points a new one came between. How Close moves every
  point, and each change then goes with the nearest. Only the changed point moves, never the ones beside it.
- **A plan goes right over a tree, and a point set by hand can pass beside it** (`byHand` in `SiteModel.lowest`). Both keep the same distance.
- **The overhead photo is there to see by. The drone goes by the LiDAR.** Lining the photo up never moves a point.
- **Apple's photo and LiDAR don't quite agree.** At one real house the photo was 0.3 m too far west and 0.4 m too far south. The app slides
  the edges in the photo over the edges of each roof (`SiteModel.shift`), which there came within 0.1 m of the same sum done from the raw
  points. It needs three roofs that agree. Without them, as with most footage, the photo stays put until the pilot lines it up.
- **The far side of a shadow is often a stronger edge than the roof.** Matched on strength alone, the photo went 2 m off on a drawn street.
  So strong and weak edges count nearly the same, and which way they run counts too.
- **Apple's photo never comes finer than about 25 cm a point.** Ask for a smaller area and it sends a bigger one without saying so.
  `MissionPicture.satellite` gives back the area it really shows.
- **On some displays Apple's photo has 16 bits a channel**, which Metal's texture loader can't read. `OverheadPhoto` redraws it with 8.
- **`SiteModel` is the highest thing over every half metre**, and the ground under it. Its heights are only ever used as differences from
  the ground at take-off, the same as `ElevationGrid`.
- **With either, the rings use its ground too**, and climb over trees in their way. It has to reach take-off and everywhere the plan goes.
  Otherwise none of it is used and close-ups are stopped, with a better take-off point if there is one.
- **Take-off has to be on open ground.** The survey's ground under a roof or a tree is a guess, and every height is counted from it.
- **GPS and a survey don't agree on where things are.** Australia moves 7 cm a year, so a GDA94 survey is about 2 m from where a drone finds
  things. `MapGrid` moves it. A file that doesn't name its grid goes by its file name, and the app warns that it could be 2 m out.
- **The newest survey that covers the site is used**, not a mix. Trees in an old one would be too short.
- **A survey has to say what is a building.** Some older ones don't, and the app asks for a newer one.
- **Footage has nothing to say what is ground or a building.** `FootageSite` takes ground to be what a wide square fits under, and a roof to
  be anything raised with flat pieces of a few metres.
- `Sources/LazPerf` is the reading half of Hobu's [laz-perf](https://github.com/hobuinc/laz-perf) 3.4.0, under its own licence.

## Custom flights

Add puts another path on the map: round one building or several, along a wall, a ring, or point by point. They are flown in the order they
are listed. Drag a path's line to move all of it in or out, a point to move only that point, and the circle it looks at to aim it somewhere
else. Click the line to add a point. The strip under the map does the same for heights. The picture shows what the camera would see from the
chosen point, and dragging it looks around.

Round Buildings and Along a Wall need to know where the walls are, from LiDAR, from footage of the site, or from a building the pilot put on
the map. Walls the camera sees at 1 cm or finer are green, coarser ones are white, and ones it misses are red.

**Nobody has flown one yet.** Of 180 flights from random paths around one real house and one made-up one, none came more than 5 cm closer
to a raw LiDAR point than the distances in the table above.

- **A path goes where the pilot puts it.** Only new ones are raised over what is in their way. After that a leg too close to something turns
  red, the flight can't be sent, and Clear It raises the points at both ends (`Planner.cleared`).
- **Without a survey, Groundline only knows of what is on the map**, and checks nothing else.
- **A `PathRoute.Spot` is kept as a place on the wall and a way out from it**, so changing Out moves every point, and one moved by hand keeps
  how far it was moved.
- **Between two paths the drone goes straight if that is clear**, and otherwise over the top, at 5 m/s. Without a survey it goes over whenever
  that is 10 m or more.
- **In Photos, there is a photo at every point and more between them**, 80% overlapped at the closest thing the camera looks at. Waypoints run
  out at 150, so long paths go on to another flight. Video needs far fewer.

## Things to avoid

Add also puts a tree, a building or a power line on the map, for what no survey or map shows. A tree starts 8 m wide and 12 m tall, a building
9 m wide and 7 m tall. Drag them, or type how wide and tall they are. Every kind of plan keeps 6 m from them, the same as from power lines.
Rings, rows and lines climb over, and the panel says which. Points and paths wait for Clear It.

- `Thing` is what the pilot put there. `MarkedRoom` is the room that those and power lines need, for a plan with a survey or without.
- **A building has square corners and is as tall as it says from the highest ground under it**, so on a slope it counts as a little taller.

## Footage

An export is one folder in Movies:

```
images/          # the photos as they were, or video frames spread evenly along each ring, row or line
positions.csv    # image, latitude, longitude, altitude, height_above_takeoff, ring, source, source_seconds
```

In `ring`, close-ups carry on from the rings: with five rings, the walls are 6 and the roof edges 7.

COLMAP, RealityScan, Metashape and Postshot all start from a folder of images. Frames carry their place, time and lens in EXIF, where
the place is rounded to within 15 cm. The table has all of it.

- **Files are matched by where the drone was**, never by name or date. `Course` is the plan as the drone flies it, cut into its rings, rows
  or lines. `Footage` finds the way along it that stays closest to what the drone recorded, within 3 m and without going back. Rows that
  share their places are told apart by the camera's tilt.
- **Adding LiDAR or footage of the site can lower rings that were already flown**, because the ground is known better. `Planner.flown` also
  gives the rings as they were before that, and the footage goes with whichever shows more of it. Close-ups nobody has flown yet aren't
  reported as missing.
- **A clip is from this flight once it follows 30 m of the route in a row**, or three quarters of a flight shorter than 40 m.
- **A clip's positions are in its `djmd` track**, a Protocol Buffers message for every frame. DJI doesn't document it. A number
  that is zero is left out, so a missing tilt is a level camera and not an unknown one.
- **`djmd` heights above sea level can be tens of metres out.** Frames use the height above take-off, on the ground height there.
- **Frames are spread by distance, not time.** The drone waits between rings and slows for corners, so a frame every two seconds bunches
  up there. A ring gets as many frames as the plan has photos, and a line gets 80% overlap.
- **The camera's direction isn't exported.** On a real Mini 5 Pro flight the recorded heading was about 49° off, and splat apps work it out
  from the pictures.
- A clip can cover several flights if the plan went from Timed to Photos after it was flown. It has to go from the end of one straight to
  the start of the next, because the way home can pass over another flight's lines.
- Matching has been checked on two clips from a Mini 5 Pro. Reading photos has been checked on published ones from five DJI cameras,
  but no real flight's photos have been matched yet.
- **Edit photos if you like, but keep their location.** Lightroom renames DJI's tags, which is fine. A photo saved without its location
  can't be matched.

## Agents

`groundline mcp` lets an agent ask about flights that have footage. It is off until the pilot turns on Let Agents Read Flights in
Settings. Copy Command there gives the command for any MCP client, such as Claude Code:

```
claude mcp add groundline -- /Applications/Groundline.app/Contents/Helpers/groundline mcp
```

| Tool | Answers |
| --- | --- |
| `list_flights` | Which flights have footage |
| `find_footage` | Which clip shows each ring, row or line, and when |
| `check_photos` | What is missing |
| `pick_frames` | Which frames or photos to use, and where the drone was |

- **It only reads.** It can't change a plan, export or send anything.
- **Places are metres from take-off** until the pilot also turns on Include Locations. Without it an agent gets no coordinates, no folders,
  and "House" in place of an address. File names stay, and DJI puts the date and time in those.
- Both settings are read before every answer, so turning one off works at once.
- Adding footage saves what these tools read in `~/Library/Application Support/Groundline/Flights`, with coordinates, whether or not agents
  are allowed. It stays on the Mac. Adding the same flight again replaces what was saved, unless less of it fits the plan by then.

## Ground heights

Both datasets are from Geoscience Australia, so Groundline works in Australia only. One mission never mixes them.

| Dataset | Used when | Kept clear of the ceiling |
| --- | --- | --- |
| 5 m LiDAR | It covers the whole site | 2 m |
| 30 m radar | LiDAR has any gap | 10 m (90% of tested heights are within 9.8 m) |

- A plan's file keeps the heights it was planned over and the zones near it (`SavedPlan`), so it opens, changes and sends
  without a connection. Nothing on the site can move more than about 50 m outside the area it covered, because that needs new
  heights. Files from before this get theirs the next time they open with a connection. The satellite picture is Apple's and is
  not kept.
- The LiDAR service returns 0 m where it has no data, right beside real hills.
- The LiDAR service can take 1 second or 30 for the same request.
- Requests must line up with a dataset's own grid. Otherwise the service shifts heights by up to half a cell, which was
  24 m on a steep hill.
- Neither has trees, buildings or wires. Power lines come from other maps, below. The clearance setting has to cover the rest.

## Power lines

Every flight keeps 6 m from the power lines two open maps know. It climbs over one in its way, and Return Height clears them too. A take-off
beside a line stops the flight and offers a move. Points placed by hand stay where they are until the pilot presses Clear It.

| Lines | From | Asked for |
| --- | --- | --- |
| Any the volunteers have drawn | OpenStreetMap, through Overpass, ODbL | For each site |
| 66 kV and up | Geoscience Australia, CC BY 4.0 | For each site |

- **Most lines along streets are on neither map.** No line on the map does not mean no wires. The pilot can draw one with Add, say one
  is Not There, or set its height. All three go in the plan's `wires`.
- **Neither map gives heights**, so `PowerLine.usual` goes by voltage, from what the network companies publish, and flights clear the tallest
  that is usual:

  | Voltage | Counted as |
  | --- | --- |
  | Up to 1 kV, and lines the pilot draws | 7 m |
  | 11 kV | 9 m |
  | Up to 66 kV | 20 m |
  | 132 kV | 40 m |
  | 275 kV | 60 m |
  | 330 kV | 65 m |
  | Higher | 80 m |
  | Not given | 20 m on poles, 65 m on towers |

  Nobody publishes heights for the 19 and 22 kV lines between farms, so those count as 20 m.
- **A line is a band, not a line.** It is as wide as its crossarms, plus 4 m to each side because the two maps put the same tower up to 9 m apart.
  One the pilot draws is 3 m to each side in all.
- **Wires count as tight from one corner to the next**, so over a gully they are high above the ground. Over radar ground they count as 10 m higher.
- **The maps have to be asked while there is internet.** The lines are saved with the plan. The panel says when they haven't been checked.
- Look Up and Live and SA Power Networks have the street lines. Neither lets an app use them without permission.

## No-fly zones

A flight that enters a zone it can't be in stops with a way out, and `MissionFile` won't write it. The pilot can say they have
approval, which goes in the plan's `approvals` and lasts until they remove it. `ZoneCheck` holds every 2 m of a route against the
zones.

| Zone | Shape | Closed to |
| --- | --- | --- |
| Controlled airport | 5,556 m around each runway | Every drone, except that a Mini may fly under 45 m |
| Its approaches | 1 km wide to 2 km past each runway end, and a wedge 15° to each side out to 7 km | Every drone |
| Far approach | The same wedge from 7 to 8.5 km | Drones over 90 m |
| Restricted area | As published, from its lower limit up | Every drone while it is in use |
| Park | As published | Drones without a permit, where the agency asks for one |
| Helipad | 1,389 m around it | None. The pilot is told to land if a helicopter comes |

The airport shapes follow Attachment C of CASA's RPAS Platform Operating Rules, 4.1. The 2 m and 10 m kept clear of the ceiling
are kept clear of the 45 m and 90 m limits too. Over radar ground that leaves a Mini 35 m, which is too close to the usual 30 m
clearance. The fix keeps as much clearance as fits, and at least 10 m on top of what the heights can be out. Flying lower can
take twice as long or more, so the panel gives the new flying time and batteries above Stay Under and Lower Clearance.

| Data | From | Asked for |
| --- | --- | --- |
| Restricted areas and control zones | OpenAIP, kept by volunteers, CC BY-NC 4.0 | Weekly |
| Runways, towers and helipads | OurAirports, public domain | Weekly |
| Parks | CAPAD 2024, from the Australian Government, CC BY 4.0 | For each site |

- **This is not the official airspace data**, which Airservices Australia sells. OpenAIP does not allow commercial use, so selling
  Groundline would need another source. The app shows the age of the map once it is over 6 months old.
- **No warning does not mean no rule.** Airports without a tower, danger areas and temporary bans are not in the zones. The send
  sheet asks the pilot to look the spot up in ok2fly on the day.
- **Airport boundaries are not in the data either**, and a Mini may not cross one at any height. The panel and the send sheet tell
  its pilot to stay outside, but nothing stops a flight that doesn't.
- The app knows no tower's hours, so it closes an airport's zones day and night.
- Neither source knows every tower. An airport counts as controlled when OurAirports lists a tower frequency, or when it has the
  longest runway in a control zone that reaches the ground.
- Queensland allows drones up to 2 kg in its parks and Western Australia needs no approval, so theirs are left out. `Parks` has
  the other states' rules, which come from each agency's own pages.
- Return to Home flies a straight line, and can cross a no-fly zone that the route goes around. Nothing warns about that. Its
  height is held against the limits themselves, without the 2 m or 10 m that ground heights can be out.
- The airspace map is in `~/Library/Application Support/Groundline/Airspace.json`.
