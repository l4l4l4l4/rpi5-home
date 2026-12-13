#!/usr/bin/env python3
"""Minimal MQTT bridge from Meshtastic JSON uplink topics to Home Assistant / Domovoy discovery."""

from __future__ import annotations

from collections import OrderedDict, deque
import json
import os
from pathlib import Path
import re
import signal
import sys
import time
from typing import Any

NODE_ID_RE = re.compile(r"^![0-9a-fA-F]{8}$")

METRIC_SPECS: dict[str, tuple[str, str | None, str | None]] = {
    "rssi": ("RSSI", "dBm", "signal_strength"),
    "snr": ("SNR", "dB", None),
    "battery_level": ("Battery", "%", "battery"),
    "voltage": ("Voltage", "V", "voltage"),
    "channel_utilization": ("Channel Utilization", "%", None),
    "air_util_tx": ("Air Util TX", "%", None),
    "uptime_seconds": ("Uptime", "s", "duration"),
    "temperature": ("Temperature", "°C", "temperature"),
    "relative_humidity": ("Humidity", "%", "humidity"),
    "barometric_pressure": ("Pressure", "hPa", "atmospheric_pressure"),
    "position": ("Position", None, None),
    "latitude": ("Latitude", "°", None),
    "longitude": ("Longitude", "°", None),
    "altitude": ("Altitude", "m", None),
}


def _parse_csv_set(raw: str) -> set[str]:
    return {item.strip() for item in raw.split(",") if item.strip()}


def _clean_node_hex(node_id: str) -> str:
    return node_id.lstrip("!").lower()


class MeshtasticBridge:
    def __init__(
        self,
        *,
        root_topic: str = "msh",
        region: str = "EU_868",
        discovery_prefix: str = "homeassistant",
        discover_channels: set[str] | None = None,
        tracked_nodes: set[str] | None = None,
        ignore_node_ids: set[str] | None = None,
        max_tracked_nodes: int = 32,
        state_file: Path | None = None,
    ) -> None:
        self.root_topic = root_topic.strip("/")
        self.region = region.strip("/")
        self.discovery_prefix = discovery_prefix.strip("/")
        self.discover_channels = (
            set(discover_channels) if discover_channels is not None else {"Srbija", "MediumFast"}
        )
        self.tracked_allowlist = {n.lower() for n in (tracked_nodes or set())}
        self.ignore_node_ids = {n.lower() for n in (ignore_node_ids or set())}
        self.max_tracked_nodes = max(1, int(max_tracked_nodes))
        self.state_file = state_file

        self.node_info: dict[str, dict[str, str]] = {}
        # Maps canonical node_id ("!deadbeef") -> set of published metric keys.
        self.tracked: OrderedDict[str, set[str]] = OrderedDict()
        self.recent_messages: deque[str] = deque(maxlen=5)
        self.recent_messages_discovered = False

        if self.state_file is not None:
            self._load_state()

    def _load_state(self) -> None:
        assert self.state_file is not None
        if not self.state_file.exists():
            return
        try:
            data = json.loads(self.state_file.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            return
        nodes = data.get("node_info")
        if isinstance(nodes, dict):
            for nid, meta in nodes.items():
                if isinstance(nid, str) and isinstance(meta, dict):
                    self.node_info[nid.lower()] = {
                        "short_name": str(meta.get("short_name", "")),
                        "long_name": str(meta.get("long_name", "")),
                    }

    def _save_state(self) -> None:
        if self.state_file is None:
            return
        try:
            self.state_file.parent.mkdir(parents=True, exist_ok=True)
            tmp = self.state_file.with_suffix(".tmp")
            tmp.write_text(
                json.dumps({"node_info": self.node_info}, ensure_ascii=False, sort_keys=True),
                encoding="utf-8",
            )
            os.replace(tmp, self.state_file)
        except OSError:
            pass

    def _display_name(self, node_id: str) -> str:
        meta = self.node_info.get(node_id, {})
        short = meta.get("short_name", "").strip()
        long_name = meta.get("long_name", "").strip()
        if short and long_name and short != long_name:
            return f"{short} ({long_name})"
        return long_name or short or node_id

    def _short_label(self, node_id: str) -> str:
        meta = self.node_info.get(node_id, {})
        return meta.get("short_name", "").strip() or node_id

    def _discovery_topic(self, node_id: str, metric: str) -> str:
        return f"{self.discovery_prefix}/sensor/mesh_{_clean_node_hex(node_id)}/{metric}/config"

    def _state_topic(self, node_id: str, metric: str) -> str:
        return f"meshtastic-bridge/{_clean_node_hex(node_id)}/{metric}"

    def _build_discovery_payload(self, node_id: str, metric: str) -> str:
        label, unit, device_class = METRIC_SPECS[metric]
        node_hex = _clean_node_hex(node_id)
        cfg: dict[str, Any] = {
            "name": f"{self._short_label(node_id)} {label}",
            "unique_id": f"meshtastic_bridge_{node_hex}_{metric}",
            "state_topic": self._state_topic(node_id, metric),
            "device": {
                "identifiers": [f"meshtastic_{node_hex}"],
                "name": f"Mesh {self._display_name(node_id)}",
                "manufacturer": "Meshtastic",
                "model": "Remote LoRa Node",
            },
        }
        if unit is not None:
            cfg["unit_of_measurement"] = unit
        if device_class is not None:
            cfg["device_class"] = device_class
        return json.dumps(cfg, ensure_ascii=False)

    def _should_track_node(self, node_id: str, channel: str, gateway_id: str) -> bool:
        if node_id in self.ignore_node_ids:
            return False
        if gateway_id and node_id == gateway_id:
            return False
        if self.tracked_allowlist:
            return node_id in self.tracked_allowlist
        return not self.discover_channels or channel in self.discover_channels

    def _touch_node(self, node_id: str, out: list[tuple[str, str, bool]]) -> None:
        if node_id in self.tracked:
            self.tracked.move_to_end(node_id)
            return
        while len(self.tracked) >= self.max_tracked_nodes:
            evicted_id, evicted_metrics = self.tracked.popitem(last=False)
            for metric in sorted(evicted_metrics):
                out.append((self._discovery_topic(evicted_id, metric), "", True))
        self.tracked[node_id] = set()

    def _emit_metric(
        self,
        node_id: str,
        metric: str,
        value: str,
        out: list[tuple[str, str, bool]],
        force_discovery: bool = False,
    ) -> None:
        published = self.tracked[node_id]
        if force_discovery or metric not in published:
            out.append((self._discovery_topic(node_id, metric), self._build_discovery_payload(node_id, metric), True))
            published.add(metric)
        out.append((self._state_topic(node_id, metric), value, True))

    def handle_message(self, topic: str, payload_bytes: bytes) -> list[tuple[str, str, bool]]:
        prefix = f"{self.root_topic}/{self.region}/2/json/"
        if not topic.startswith(prefix):
            return []
        rest = topic[len(prefix) :].split("/")
        if len(rest) != 2:
            return []
        channel, gateway_raw = rest
        if gateway_raw == "tx":
            return []
        gateway_id = gateway_raw.lower() if NODE_ID_RE.match(gateway_raw) else ""

        try:
            doc = json.loads(payload_bytes.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            return []
        if not isinstance(doc, dict):
            return []

        sender_raw = doc.get("sender")
        if not isinstance(sender_raw, str) or not NODE_ID_RE.match(sender_raw):
            from_num = doc.get("from")
            if isinstance(from_num, int) and 0 <= from_num <= 0xFFFFFFFF:
                sender_raw = f"!{from_num:08x}"
            else:
                return []
        sender = sender_raw.lower()
        msg_type = str(doc.get("type", "")).lower()
        payload = doc.get("payload")
        if not isinstance(payload, dict):
            payload = {}

        out: list[tuple[str, str, bool]] = []

        # Always learn NodeInfo names (even before/without tracking metrics).
        if msg_type == "nodeinfo":
            short_name = str(payload.get("shortname", "")).strip()
            long_name = str(payload.get("longname", "")).strip()
            prev = self.node_info.get(sender)
            updated = {"short_name": short_name, "long_name": long_name}
            if updated != prev and (short_name or long_name):
                self.node_info[sender] = updated
                self._save_state()
                if sender in self.tracked:
                    for metric in sorted(self.tracked[sender]):
                        out.append(
                            (
                                self._discovery_topic(sender, metric),
                                self._build_discovery_payload(sender, metric),
                                True,
                            )
                        )

        # Rolling feed of recent text messages on allowed channels.
        if msg_type == "text" and (not self.discover_channels or channel in self.discover_channels):
            text = str(payload.get("text", "")).strip()
            if text:
                if not self.recent_messages_discovered:
                    cfg = {
                        "name": "Recent Messages",
                        "unique_id": "meshtastic_bridge_recent_messages",
                        "state_topic": "meshtastic-bridge/recent_messages",
                        "device": {
                            "identifiers": ["meshtastic_bridge"],
                            "name": "Meshtastic Bridge",
                            "manufacturer": "Meshtastic",
                            "model": "MQTT Telemetry Bridge",
                        },
                    }
                    out.append(
                        (
                            f"{self.discovery_prefix}/sensor/meshtastic_bridge/recent_messages/config",
                            json.dumps(cfg, ensure_ascii=False),
                            True,
                        )
                    )
                    self.recent_messages_discovered = True
                self.recent_messages.appendleft(f"[{channel}] {self._short_label(sender)}: {text}")
                out.append(("meshtastic-bridge/recent_messages", " | ".join(self.recent_messages), True))

        if not self._should_track_node(sender, channel, gateway_id):
            return out

        metrics: dict[str, str] = {}
        rssi = doc.get("rssi")
        if isinstance(rssi, (int, float)) and rssi != 0:
            metrics["rssi"] = f"{rssi:.0f}"
        snr = doc.get("snr")
        if isinstance(snr, (int, float)):
            metrics["snr"] = f"{snr:.1f}"

        if msg_type == "telemetry":
            if isinstance(payload.get("battery_level"), (int, float)):
                batt = min(100, max(0, int(payload["battery_level"])))
                metrics["battery_level"] = str(batt)
            if isinstance(payload.get("voltage"), (int, float)) and payload["voltage"] > 0:
                metrics["voltage"] = f"{float(payload['voltage']):.2f}"
            if isinstance(payload.get("channel_utilization"), (int, float)):
                metrics["channel_utilization"] = f"{float(payload['channel_utilization']):.1f}"
            if isinstance(payload.get("air_util_tx"), (int, float)):
                metrics["air_util_tx"] = f"{float(payload['air_util_tx']):.1f}"
            if isinstance(payload.get("uptime_seconds"), (int, float)) and payload["uptime_seconds"] > 0:
                metrics["uptime_seconds"] = str(int(payload["uptime_seconds"]))
            if isinstance(payload.get("temperature"), (int, float)):
                metrics["temperature"] = f"{float(payload['temperature']):.1f}"
            if isinstance(payload.get("relative_humidity"), (int, float)):
                metrics["relative_humidity"] = f"{float(payload['relative_humidity']):.1f}"
            if isinstance(payload.get("barometric_pressure"), (int, float)) and payload["barometric_pressure"] > 0:
                metrics["barometric_pressure"] = f"{float(payload['barometric_pressure']):.1f}"
        elif msg_type == "position":
            lat_i = payload.get("latitude_i")
            lon_i = payload.get("longitude_i")
            if isinstance(lat_i, int) and isinstance(lon_i, int) and (lat_i != 0 or lon_i != 0):
                lat = lat_i * 1e-7
                lon = lon_i * 1e-7
                alt = payload.get("altitude")
                metrics["latitude"] = f"{lat:.5f}"
                metrics["longitude"] = f"{lon:.5f}"
                if isinstance(alt, (int, float)):
                    metrics["altitude"] = f"{int(alt)}"
                    metrics["position"] = f"{lat:.5f}, {lon:.5f} ({int(alt)}m)"
                else:
                    metrics["position"] = f"{lat:.5f}, {lon:.5f}"

        if metrics:
            self._touch_node(sender, out)
            for key, val in metrics.items():
                self._emit_metric(sender, key, val, out)

        return out


def main() -> int:
    import paho.mqtt.client as mqtt  # type: ignore[import-not-found]

    host = os.environ.get("MQTT_HOST", "127.0.0.1")
    port = int(os.environ.get("MQTT_PORT", "1883"))
    root_topic = os.environ.get("ROOT_TOPIC", "msh")
    region = os.environ.get("REGION", "EU_868")
    discovery_prefix = os.environ.get("DISCOVERY_PREFIX", "homeassistant")
    discover_channels = _parse_csv_set(os.environ.get("DISCOVER_CHANNELS", "Srbija,MediumFast"))
    tracked_nodes = _parse_csv_set(os.environ.get("TRACKED_NODES", ""))
    ignore_node_ids = _parse_csv_set(os.environ.get("IGNORE_NODE_IDS", ""))
    max_tracked_nodes = int(os.environ.get("MAX_TRACKED_NODES", "32"))
    state_dir = os.environ.get("STATE_DIRECTORY")
    state_file = Path(state_dir) / "nodes.json" if state_dir else None

    bridge = MeshtasticBridge(
        root_topic=root_topic,
        region=region,
        discovery_prefix=discovery_prefix,
        discover_channels=discover_channels,
        tracked_nodes=tracked_nodes,
        ignore_node_ids=ignore_node_ids,
        max_tracked_nodes=max_tracked_nodes,
        state_file=state_file,
    )

    subscribe_topic = f"{bridge.root_topic}/{bridge.region}/2/json/#"
    client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2, client_id="meshtastic-bridge")

    def on_connect(c: Any, _userdata: Any, _flags: Any, reason_code: Any, _props: Any = None) -> None:
        print(f"meshtastic-bridge: connected ({reason_code}), subscribing to {subscribe_topic}", flush=True)
        c.subscribe(subscribe_topic, qos=1)

    def on_message(c: Any, _userdata: Any, msg: Any) -> None:
        for pub_topic, pub_payload, retain in bridge.handle_message(msg.topic, msg.payload):
            c.publish(pub_topic, pub_payload, qos=1, retain=retain)

    client.on_connect = on_connect
    client.on_message = on_message

    stop = False

    def handle_signal(_signum: int, _frame: Any) -> None:
        nonlocal stop
        stop = True
        client.disconnect()

    signal.signal(signal.SIGINT, handle_signal)
    signal.signal(signal.SIGTERM, handle_signal)

    while not stop:
        try:
            client.connect(host, port, keepalive=60)
            client.loop_forever()
        except Exception as exc:
            if stop:
                break
            print(f"meshtastic-bridge: MQTT error ({exc}), retrying in 5s", file=sys.stderr, flush=True)
            time.sleep(5)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
