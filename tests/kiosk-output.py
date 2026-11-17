#!/usr/bin/env python3
"""Read wl_output/xdg-output geometry; never request output configuration changes."""
import json
import os
import socket
import struct


def output_state(path):
    with socket.socket(socket.AF_UNIX) as connection:
        connection.settimeout(5)
        connection.connect(path)
        buffer = b""
        next_id = 3

        def send(obj, opcode, payload=b""):
            connection.sendall(struct.pack("II", obj, ((8 + len(payload)) << 16) | opcode) + payload)

        def string(value):
            data = value.encode() + b"\0"
            return struct.pack("I", len(data)) + data + b"\0" * (-len(data) % 4)

        def read_string(data, offset=0):
            length = struct.unpack_from("I", data, offset)[0]
            return data[offset + 4:offset + 4 + length - 1].decode(), offset + 4 + ((length + 3) // 4) * 4

        def roundtrip(callback):
            nonlocal buffer, next_id
            sync_id = next_id
            next_id += 1
            send(1, 0, struct.pack("I", sync_id))
            while True:
                while len(buffer) < 8:
                    data = connection.recv(65536)
                    if not data:
                        raise RuntimeError("Wayland connection closed")
                    buffer += data
                obj, word = struct.unpack_from("II", buffer)
                size, opcode = word >> 16, word & 65535
                while len(buffer) < size:
                    data = connection.recv(65536)
                    if not data:
                        raise RuntimeError("Wayland message truncated")
                    buffer += data
                payload, buffer = buffer[8:size], buffer[size:]
                if obj == 1 and opcode == 0:
                    raise RuntimeError(f"Wayland error: {payload!r}")
                if obj == sync_id:
                    return
                callback(obj, opcode, payload)

        globals_ = []
        send(1, 1, struct.pack("I", 2))

        def registry(obj, opcode, data):
            if obj == 2 and opcode == 0:
                name = struct.unpack_from("I", data)[0]
                interface, offset = read_string(data, 4)
                version = struct.unpack_from("I", data, offset)[0]
                globals_.append((name, interface, version))

        roundtrip(registry)
        outputs = {}
        manager = None
        for name, interface, version in globals_:
            if interface not in ("wl_output", "zxdg_output_manager_v1"):
                continue
            obj = next_id
            next_id += 1
            send(2, 0, struct.pack("I", name) + string(interface) + struct.pack(
                "II", min(version, 4 if interface == "wl_output" else 3), obj))
            if interface == "wl_output":
                outputs[obj] = {}
            else:
                manager = obj

        def output_event(obj, opcode, data):
            if obj not in outputs:
                return
            output = outputs[obj]
            if opcode == 0:
                output["transform"] = struct.unpack_from("i", data, len(data) - 4)[0]
            elif opcode == 1:
                flags, width, height, refresh = struct.unpack("Iiii", data)
                if flags & 1:
                    output["mode"] = [width, height, refresh]
            elif opcode == 3:
                output["scale"] = struct.unpack("i", data)[0]
            elif opcode == 4:
                output["name"] = read_string(data)[0]

        roundtrip(output_event)
        xdg = {}
        if manager is not None:
            for obj, output in list(outputs.items()):
                xdg[next_id] = output
                send(manager, 1, struct.pack("II", next_id, obj))
                next_id += 1

            def xdg_event(obj, opcode, data):
                if obj in xdg and opcode == 1:
                    xdg[obj]["logicalSize"] = list(struct.unpack("ii", data))

            roundtrip(xdg_event)
        return list(outputs.values())


if __name__ == "__main__":
    path = os.path.join(os.environ["XDG_RUNTIME_DIR"], os.environ.get("WAYLAND_DISPLAY", "wayland-0"))
    print(json.dumps(output_state(path)))
