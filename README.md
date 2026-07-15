# UAS4STEM Ground Station

One app for the whole competition: the **UAS4STEM Map** iPad app plus this
laptop server. The iPad shows a full-screen satellite map of the field where
you can:

- **Plan (guess)** — pick *Tower*, *Unknown Pickup*, or *Moving Target* and
  tap the map to drop a planned pin at that lat/lon. Pins sync to this server
  (and retry automatically if Wi-Fi hiccups).
- **Confirm (overhead)** — when the drone is directly over a target, tap
  *Tower*, *Claw Hammer*, *Ball-peen Hammer*, or *Moving Target* and the
  server records the drone's live MAVLink position.

Planned pins show dashed with a **?** badge, confirmed pins solid with a
**✓** badge — on the iPad map, in the iPad list, and on the dashboard.
Waypoints can be deleted from the iPad or the dashboard, and everything is
persisted to `waypoints.json` so a server restart loses nothing.

The iPad app lives in `UAS4STEM Map.xcodeproj` (build it in Xcode; the
field's lat/lon/zoom are at the top of `UAS4STEM Map/AppConfig.swift`).
The original UAS Remote iPhone app still works too — its `POST /hit` records
a confirmed waypoint.

## 1. Navigate to folder and start environment

I am fairly certain that the "UAS Remote" folder is in Documents on the Mission Planner laptop.

Start environment with all requirements installed:

```bash
.venv\Scripts\activate
```

(First time on a new laptop: `python -m venv .venv`, activate it, then
`pip install -r requirements.txt`.)

## 2. Tell Mission Planner to forward MAVLink to this server

If you are trying to use Mavlink Mirror, click the corresponding part of the Ctrl+F menu and input "UDP Client," with host 127.0.0.1 and port 14551.

If you want to try a different port, the only line you need to change is in the server.py code: `MAVLINK_ENDPOINT=udpin:0.0.0.0:14551 python server.py`.

## 3. Start the server

```bash
python server.py
```

You should see:

```
============================================================
  UAS4STEM ground-station server
  Dashboard:   http://192.168.1.42:8765/
  iPad host:   192.168.1.42      port: 8765
  MAVLink:     udpin:0.0.0.0:14551
============================================================
```

And any connection messages.

You may want to change udpin:0.0.0.0:14551 to udpin:127.0.0.1:14551 in the code as well.

## 4. Configure the iPad

1. Same Wi-Fi network as the laptop.
2. Open the **UAS4STEM Map** app, tap the gear at the top of the Targets
   panel, and enter the IP address and port from the server output.
3. The status capsule at the top of the map turns green when connected, and
   shows the drone link state once MAVLink is flowing.

## 5. Open the dashboard

`http://localhost:8765/` on the laptop. Every waypoint appears live with a
PLANNED/CONFIRMED badge, timestamp, latitude (Y), longitude (X), altitude,
**Copy** buttons for pasting into Mission Planner, and a **Delete** button.
The drone's live position is shown at the top so you can confirm MAVLink is
flowing before the run starts.

## HTTP API

| Method & path | Body | Effect |
|---|---|---|
| `POST /waypoints` | `{"kind": "planned", "target": "Tower", "lat": 43.9, "lon": -88.5, "id": "optional"}` | Records a planned (guess) waypoint at the given coordinates. |
| `POST /waypoints` | `{"kind": "confirmed", "target": "Tower", "id": "optional"}` | Snapshots the drone's current MAVLink position into a confirmed waypoint. |
| `GET /waypoints` | — | Returns all waypoints, newest first. |
| `DELETE /waypoints/<id>` | — | Deletes one waypoint (404 if unknown). |
| `POST /waypoints/clear` | — | Deletes all waypoints. |
| `POST /hit` | `{"target": "Tower"}` | Legacy UAS Remote endpoint — same as a confirmed waypoint. |
| `GET /status` | — | Latest drone position snapshot (includes `age` in seconds). |
| `GET /events` | — | Server-Sent Events stream the dashboard uses for live updates. |

Posting a waypoint with an `id` the server already has returns the existing
entry instead of duplicating it, so the iPad can safely retry over flaky Wi-Fi.
