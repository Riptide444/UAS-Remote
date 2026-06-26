## 1. Navigate to folder and start environment

I am fairly certain that the "UAS Remote" folder is in Documents on the Mission Planner laptop.

Start environment with all requirements installed:

```bash
.venv\Scripts\activate
```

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
  UAS Remote server
  Dashboard:   http://192.168.1.42:8765/
  iPhone host: 192.168.1.42      port: 8765
  MAVLink:     udpin:0.0.0.0:14551
============================================================
```

And any connection messages.

You may want to change udpin:0.0.0.0:14551 to udpin:127.0.0.1:14551 in the code as well.
