#!/usr/bin/env python3
"""Drives a VM that `vm/drive.py ui` or `ui-disk` is holding.

    vm/ctl.py shot FILE.png | click X Y | key NAME[+NAME] | type TEXT | sh COMMAND | off
"""
import json, os, socket, sys, time

RUN = os.path.abspath(f"{os.path.dirname(os.path.abspath(__file__))}/../../../de/target/crucible/run/ui")


def qmp(*commands):
    s = socket.socket(socket.AF_UNIX)
    s.connect(f"{RUN}/mon.sock")
    f = s.makefile("rw")
    f.readline()
    for execute, arguments in (("qmp_capabilities", {}), *commands):
        f.write(json.dumps({"execute": execute, "arguments": arguments}) + "\n")
        f.flush()
        while True:
            r = json.loads(f.readline())
            if "error" in r:
                sys.exit(r["error"]["desc"])
            if "return" in r:
                break
        time.sleep(0.05)
    return r["return"]


def keys(*names):
    return ("send-key", {"keys": [{"type": "qcode", "data": n} for n in names], "hold-time": 5})


def size(path):
    with open(path, "rb") as f:
        head = f.read(24)
    return int.from_bytes(head[16:20], "big"), int.from_bytes(head[20:24], "big")


def main():
    verb, *rest = sys.argv[1:]
    if verb == "shot":
        qmp(("screendump", {"filename": os.path.abspath(rest[0]), "format": "png"}))
        print(*size(rest[0]))
    elif verb == "click":
        probe = f"{RUN}/size.png"
        qmp(("screendump", {"filename": probe, "format": "png"}))
        w, h = size(probe)
        move = [{"type": "abs", "data": {"axis": a, "value": int(v) * 32767 // n}} for a, v, n in (("x", rest[0], w), ("y", rest[1], h))]
        press = lambda down: ("input-send-event", {"events": [{"type": "btn", "data": {"button": "left", "down": down}}]})
        qmp(("input-send-event", {"events": move}), press(True), press(False))
    elif verb == "key":
        for name in rest:
            qmp(keys(*name.split("+")))
    elif verb == "type":
        names = {" ": "spc", "-": "minus", "\n": "ret", ".": "dot", "/": "slash", "_": "shift+minus"}
        qmp(*[keys(*(["shift", c.lower()] if c.isupper() else names.get(c, c).split("+"))) for c in rest[0]])
    elif verb == "sh":
        s = socket.socket(socket.AF_UNIX)
        s.connect(f"{RUN}/shell.sock")
        # The answer ends at a mark the command line doesn't hold as written.
        s.sendall(b"\n" + rest[0].encode() + b"\necho MARK-$((6*7))\n")
        seen, end = b"", time.time() + 90
        s.settimeout(2)
        while time.time() < end and b"MARK-42" not in seen:
            try:
                seen += s.recv(65536)
            except socket.timeout:
                pass
        print(seen.decode(errors="replace")[-6000:])
    elif verb == "off":
        qmp(("quit", {}))


if __name__ == "__main__":
    main()
