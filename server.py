import json
import os
import socket
import threading
import time
from datetime import datetime
from queue import Queue, Empty

from flask import Flask, Response, jsonify, render_template, request

try:
    from pymavlink import mavutil
except ImportError:
    mavutil = None


HTTP_PORT = int(os.environ.get("HTTP_PORT", "8765"))
MAVLINK_ENDPOINT = os.environ.get("MAVLINK_ENDPOINT", "udpin:0.0.0.0:14551")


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
                "connected": self.connected,
            }


drone_state = DroneState()
hits = []  # list of recorded target hits, newest first
hits_lock = threading.Lock()
subscribers = []  # SSE client queues
subscribers_lock = threading.Lock()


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


@app.post("/hit")
def hit():
    data = request.get_json(silent=True) or {}
    target = (data.get("target") or "").strip()
    if not target:
        return jsonify({"error": "missing target"}), 400

    pos = drone_state.snapshot()
    entry = {
        "id": int(time.time() * 1000),
        "timestamp": datetime.now().isoformat(timespec="seconds"),
        "target": target,
        "lat": pos["lat"],
        "lon": pos["lon"],
        "alt": pos["alt"],
        "relative_alt": pos["relative_alt"],
        "heading": pos["heading"],
        "connected": pos["connected"],
    }
    with hits_lock:
        hits.insert(0, entry)
    print(f"[hit] {entry['target']} @ ({entry['lat']}, {entry['lon']})")
    broadcast({"type": "hit", "hit": entry})
    return jsonify({"ok": True, "hit": entry})


@app.get("/hits")
def list_hits():
    with hits_lock:
        return jsonify(list(hits))


@app.post("/hits/clear")
def clear_hits():
    with hits_lock:
        hits.clear()
    broadcast({"type": "clear"})
    return jsonify({"ok": True})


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
            with hits_lock:
                initial = list(hits)
            yield f"data: {json.dumps({'type': 'snapshot', 'hits': initial})}\n\n"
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
    return render_template("index.html")


def main():
    threading.Thread(target=mavlink_loop, daemon=True).start()
    ip = get_local_ip()
    print("=" * 60)
    print(f"  UAS Remote server")
    print(f"  Dashboard:   http://{ip}:{HTTP_PORT}/")
    print(f"  iPhone host: {ip}      port: {HTTP_PORT}")
    print(f"  MAVLink:     {MAVLINK_ENDPOINT}")
    print("=" * 60)
    app.run(host="0.0.0.0", port=HTTP_PORT, threaded=True)


if __name__ == "__main__":
    main()
