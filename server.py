import json
import os
import socket
import threading
import time
import uuid
from datetime import datetime
from queue import Queue, Empty

from flask import Flask, Response, jsonify, make_response, render_template, request

try:
    from pymavlink import mavutil
except ImportError:
    mavutil = None


# Shown in the dashboard header and startup banner so a stale/cached page is
# obvious at a glance. Bump when the dashboard <-> server protocol changes.
SERVER_VERSION = "2.0"

HTTP_PORT = int(os.environ.get("HTTP_PORT", "8765"))
MAVLINK_ENDPOINT = os.environ.get("MAVLINK_ENDPOINT", "udpin:0.0.0.0:14551")
WAYPOINTS_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "waypoints.json")


class DroneState:

    def __init__(self):
        self._lock = threading.Lock()
        self.lat = None
        self.lon = None
        self.alt = None
        self.relative_alt = None
        self.heading = None
        self.last_update = None
        self.connected = False

    def update(self, lat, lon, alt, relative_alt, heading):
        with self._lock:
            self.lat = lat
            self.lon = lon
            self.alt = alt
            self.relative_alt = relative_alt
            self.heading = heading
            self.last_update = time.time()
            self.connected = True

    def snapshot(self):
        with self._lock:
            return {
                "lat": self.lat,
                "lon": self.lon,
                "alt": self.alt,
                "relative_alt": self.relative_alt,
                "heading": self.heading,
                "last_update": self.last_update,
                "age": (time.time() - self.last_update) if self.last_update else None,
                "connected": self.connected,
            }


drone_state = DroneState()

# Waypoints, newest first. Two kinds:
#   "planned"   - a guess pin placed by tapping the iPad map (lat/lon from iPad)
#   "confirmed" - recorded when the drone is directly overhead (lat/lon from MAVLink)
waypoints = []
waypoints_lock = threading.Lock()
subscribers = []  # SSE client queues
subscribers_lock = threading.Lock()


def load_waypoints():
    global waypoints
    try:
        with open(WAYPOINTS_FILE, "r") as f:
            data = json.load(f)
        if isinstance(data, list):
            waypoints = data
            print(f"[store] loaded {len(waypoints)} waypoint(s) from {WAYPOINTS_FILE}")
    except FileNotFoundError:
        pass
    except Exception as e:
        print(f"[store] could not load {WAYPOINTS_FILE}: {e}")


def save_waypoints():
    # Called with waypoints_lock held.
    try:
        tmp = WAYPOINTS_FILE + ".tmp"
        with open(tmp, "w") as f:
            json.dump(waypoints, f, indent=1)
        os.replace(tmp, WAYPOINTS_FILE)
    except Exception as e:
        print(f"[store] could not save {WAYPOINTS_FILE}: {e}")


def mavlink_loop():
    if mavutil is None:
        print("[mavlink] pymavlink is not installed; drone coordinates will be unavailable.")
        return

    while True:
        try:
            print(f"[mavlink] connecting to {MAVLINK_ENDPOINT} ...")
            conn = mavutil.mavlink_connection(MAVLINK_ENDPOINT)
            conn.wait_heartbeat(timeout=30)
            print(f"[mavlink] heartbeat from system {conn.target_system}, component {conn.target_component}")
            while True:
                msg = conn.recv_match(type="GLOBAL_POSITION_INT", blocking=True, timeout=5)
                if msg is None:
                    # no position for 5s - keep looping, MAVLink may resume
                    continue
                drone_state.update(
                    lat=msg.lat / 1e7,
                    lon=msg.lon / 1e7,
                    alt=msg.alt / 1000.0,
                    relative_alt=msg.relative_alt / 1000.0,
                    heading=msg.hdg / 100.0 if msg.hdg != 65535 else None,
                )
        except Exception as e:
            print(f"[mavlink] error: {e}; retrying in 3s")
            time.sleep(3)


def broadcast(event):
    payload = json.dumps(event)
    with subscribers_lock:
        dead = []
        for q in subscribers:
            try:
                q.put_nowait(payload)
            except Exception:
                dead.append(q)
        for q in dead:
            subscribers.remove(q)


def get_local_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        return s.getsockname()[0]
    except Exception:
        return "127.0.0.1"
    finally:
        s.close()


app = Flask(__name__)


def make_confirmed(target, wp_id=None):
    """Snapshot the drone's live position into a confirmed waypoint."""
    pos = drone_state.snapshot()
    return {
        "id": wp_id or uuid.uuid4().hex,
        "kind": "confirmed",
        "timestamp": datetime.now().isoformat(timespec="seconds"),
        "target": target,
        "lat": pos["lat"],
        "lon": pos["lon"],
        "alt": pos["alt"],
        "relative_alt": pos["relative_alt"],
        "heading": pos["heading"],
        "connected": pos["connected"],
    }


def store_waypoint(entry):
    """Insert (idempotently by id), persist, and broadcast. Returns the stored entry."""
    with waypoints_lock:
        existing = next((w for w in waypoints if w["id"] == entry["id"]), None)
        if existing is not None:
            return existing, False
        waypoints.insert(0, entry)
        save_waypoints()
    broadcast({"type": "add", "waypoint": entry})
    return entry, True


@app.post("/waypoints")
def create_waypoint():
    data = request.get_json(silent=True) or {}
    kind = (data.get("kind") or "").strip().lower()
    target = (data.get("target") or "").strip()
    if kind not in ("planned", "confirmed"):
        return jsonify({"error": "kind must be 'planned' or 'confirmed'"}), 400
    if not target:
        return jsonify({"error": "missing target"}), 400
    wp_id = str(data.get("id") or uuid.uuid4().hex)

    if kind == "planned":
        lat = data.get("lat")
        lon = data.get("lon")
        if lat is None or lon is None:
            return jsonify({"error": "planned waypoints need lat and lon"}), 400
        entry = {
            "id": wp_id,
            "kind": "planned",
            "timestamp": datetime.now().isoformat(timespec="seconds"),
            "target": target,
            "lat": float(lat),
            "lon": float(lon),
            "alt": None,
            "relative_alt": None,
            "heading": None,
            "connected": None,
        }
    else:
        entry = make_confirmed(target, wp_id)

    entry, created = store_waypoint(entry)
    if created:
        print(f"[waypoint] {entry['kind']} {entry['target']} @ ({entry['lat']}, {entry['lon']})")
    return jsonify({"ok": True, "waypoint": entry})


@app.get("/waypoints")
def list_waypoints():
    with waypoints_lock:
        return jsonify(list(waypoints))


@app.delete("/waypoints/<wp_id>")
def delete_waypoint(wp_id):
    with waypoints_lock:
        before = len(waypoints)
        waypoints[:] = [w for w in waypoints if w["id"] != wp_id]
        if len(waypoints) == before:
            return jsonify({"error": "not found"}), 404
        save_waypoints()
    print(f"[waypoint] deleted {wp_id}")
    broadcast({"type": "delete", "id": wp_id})
    return jsonify({"ok": True})


@app.post("/waypoints/clear")
def clear_waypoints():
    with waypoints_lock:
        waypoints.clear()
        save_waypoints()
    broadcast({"type": "clear"})
    return jsonify({"ok": True})


@app.post("/hit")
def hit():
    """Compatibility with the original UAS Remote phone app: records a confirmed waypoint."""
    data = request.get_json(silent=True) or {}
    target = (data.get("target") or "").strip()
    if not target:
        return jsonify({"error": "missing target"}), 400
    entry, _ = store_waypoint(make_confirmed(target))
    print(f"[hit] {entry['target']} @ ({entry['lat']}, {entry['lon']})")
    return jsonify({"ok": True, "hit": entry})


@app.get("/status")
def status():
    return jsonify(drone_state.snapshot())


@app.get("/events")
def events():
    q = Queue(maxsize=64)
    with subscribers_lock:
        subscribers.append(q)

    def stream():
        try:
            with waypoints_lock:
                initial = list(waypoints)
            yield f"data: {json.dumps({'type': 'snapshot', 'waypoints': initial})}\n\n"
            while True:
                try:
                    payload = q.get(timeout=15)
                    yield f"data: {payload}\n\n"
                except Empty:
                    yield ": keepalive\n\n"
        finally:
            with subscribers_lock:
                if q in subscribers:
                    subscribers.remove(q)

    return Response(stream(), mimetype="text/event-stream")


@app.get("/")
def index():
    # no-store: the old UAS Remote dashboard lived at this same URL, and a
    # browser-cached copy of it can't understand the new event protocol.
    resp = make_response(render_template("index.html", version=SERVER_VERSION))
    resp.headers["Cache-Control"] = "no-store"
    return resp


def main():
    load_waypoints()
    threading.Thread(target=mavlink_loop, daemon=True).start()
    ip = get_local_ip()
    print("=" * 60)
    print(f"  UAS4STEM ground-station server v{SERVER_VERSION}")
    print(f"  Dashboard:   http://{ip}:{HTTP_PORT}/")
    print(f"  iPad host:   {ip}      port: {HTTP_PORT}")
    print(f"  MAVLink:     {MAVLINK_ENDPOINT}")
    print("=" * 60)
    app.run(host="0.0.0.0", port=HTTP_PORT, threaded=True)


if __name__ == "__main__":
    main()
