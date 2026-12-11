#!/usr/bin/env python3
"""Fetch a Stadia/Valhalla route and replay it on a booted iOS Simulator for CarPlay testing."""

import argparse
import json
import math
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROUTING_ENDPOINT = "https://api.stadiamaps.com/route/v1"
REPO_ROOT = Path(__file__).resolve().parent.parent

PRESETS = {
    "montreal": (
        "Montréal · Rachel & Saint-Denis → Marché Jean-Talon",
        (45.5205, -73.5795),
        (45.5362, -73.6140),
    ),
    "montreal-museum": (
        "Montréal · Rachel & Saint-Denis → Musée des beaux-arts",
        (45.5205, -73.5795),
        (45.4987, -73.5793),
    ),
    "montreal-park": (
        "Montréal · Rachel & Saint-Denis → Parc La Fontaine",
        (45.5205, -73.5795),
        (45.5264, -73.5690),
    ),
    "toronto": (
        "Toronto · Bremner Blvd → St. Lawrence Market",
        (43.6426, -79.3871),
        (43.6487, -79.3715),
    ),
}


def load_stadia_api_key() -> str:
    env_key = os.environ.get("STADIA_MAPS_API_KEY", "").strip()
    if env_key:
        return env_key
    xcconfig = REPO_ROOT / "Configuration/Local.xcconfig"
    if xcconfig.exists():
        for raw_line in xcconfig.read_text(encoding="utf-8").splitlines():
            line = raw_line.split("//", 1)[0].strip()
            if line.startswith("STADIA_MAPS_API_KEY"):
                _, _, value = line.partition("=")
                key = value.strip().strip('"').strip("'")
                if key and not key.startswith("$("):
                    return key
    raise SystemExit(
        "Missing STADIA_MAPS_API_KEY. Set it in Configuration/Local.xcconfig or the environment."
    )


def parse_coord(text: str) -> tuple[float, float]:
    parts = [p.strip() for p in text.split(",")]
    if len(parts) != 2:
        raise argparse.ArgumentTypeError(f"Expected LAT,LON, got: {text!r}")
    try:
        lat, lon = float(parts[0]), float(parts[1])
    except ValueError as exc:
        raise argparse.ArgumentTypeError(f"Invalid coordinate numbers in {text!r}") from exc
    if not (-90.0 <= lat <= 90.0 and -180.0 <= lon <= 180.0):
        raise argparse.ArgumentTypeError(f"Coordinate out of range: {text!r}")
    return lat, lon


def haversine_meters(a: tuple[float, float], b: tuple[float, float]) -> float:
    r = 6_371_000.0
    lat1, lon1 = math.radians(a[0]), math.radians(a[1])
    lat2, lon2 = math.radians(b[0]), math.radians(b[1])
    dlat = lat2 - lat1
    dlon = lon2 - lon1
    h = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
    return 2 * r * math.asin(min(1.0, math.sqrt(h)))


def decode_polyline6(encoded: str) -> list[tuple[float, float]]:
    points: list[tuple[float, float]] = []
    idx = 0
    lat = 0
    lon = 0
    length = len(encoded)

    def next_component() -> int:
        nonlocal idx
        result = 0
        shift = 0
        while idx < length:
            byte = ord(encoded[idx]) - 63
            idx += 1
            result |= (byte & 0x1F) << shift
            if byte < 0x20:
                return ~(result >> 1) if (result & 1) else (result >> 1)
            shift += 5
        raise ValueError("Truncated polyline6 payload")

    while idx < length:
        lat += next_component()
        lon += next_component()
        points.append((lat / 1e6, lon / 1e6))
    return points


def deduplicate(points: list[tuple[float, float]], min_gap_m: float = 0.5) -> list[tuple[float, float]]:
    if not points:
        return []
    result = [points[0]]
    for pt in points[1:]:
        if haversine_meters(result[-1], pt) >= min_gap_m:
            result.append(pt)
    if len(points) > 1 and result[-1] != points[-1]:
        result.append(points[-1])
    return result


def inject_detour(
    points: list[tuple[float, float]],
    offset_meters: float = 150.0,
    detour_span_meters: float = 250.0,
) -> tuple[list[tuple[float, float]], int]:
    if len(points) < 4:
        return points, 0

    cumulative = [0.0]
    for i in range(1, len(points)):
        cumulative.append(cumulative[-1] + haversine_meters(points[i - 1], points[i]))
    total = cumulative[-1]
    if total < 200.0:
        return points, 0

    start_dist = total * 0.35
    end_dist = min(total * 0.85, start_dist + max(detour_span_meters, total * 0.10))
    indices = [i for i, d in enumerate(cumulative) if start_dist <= d <= end_dist]
    if len(indices) < 2:
        mid = max(1, int(len(points) * 0.35))
        indices = list(range(mid, min(len(points) - 1, mid + 3)))

    out = list(points)
    for pos, i in enumerate(indices):
        prev_pt = points[max(0, i - 1)]
        next_pt = points[min(len(points) - 1, i + 1)]
        lat_rad = math.radians(points[i][0])
        cos_lat = max(0.1, math.cos(lat_rad))
        # East / North tangent vector in meters
        east = (next_pt[1] - prev_pt[1]) * 111_320.0 * cos_lat
        north = (next_pt[0] - prev_pt[0]) * 111_320.0
        norm = math.hypot(east, north)
        if norm < 1e-3:
            continue
        # Right-hand perpendicular unit vector
        perp_east = north / norm
        perp_north = -east / norm
        # Smooth ramp on entry/exit points so turns stay realistic
        if len(indices) >= 4 and (pos == 0 or pos == len(indices) - 1):
            scale = 0.5
        else:
            scale = 1.0
        dlat = (perp_north * offset_meters * scale) / 111_320.0
        dlon = (perp_east * offset_meters * scale) / (111_320.0 * cos_lat)
        out[i] = (points[i][0] + dlat, points[i][1] + dlon)
    return out, len(indices)


def fetch_route(
    origin: tuple[float, float],
    destination: tuple[float, float],
    mode: str,
    api_key: str,
) -> tuple[list[tuple[float, float]], float, float, list[str]]:
    payload = {
        "locations": [
            {"lat": origin[0], "lon": origin[1]},
            {"lat": destination[0], "lon": destination[1]},
        ],
        "costing": mode,
        "directions_options": {"units": "kilometers", "language": "en-US"},
    }
    request = urllib.request.Request(
        ROUTING_ENDPOINT,
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "Authorization": f"Stadia-Auth {api_key}",
            "X-Client-Id": "com.musaraj.harta",
            "User-Agent": "Harta-Simulator/1.0",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=25) as response:
            data = json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")
        raise SystemExit(f"Routing failed with HTTP {exc.code}: {body}") from exc
    except urllib.error.URLError as exc:
        raise SystemExit(f"Routing network error: {exc.reason}") from exc

    trip = data.get("trip") or {}
    if trip.get("status") != 0:
        raise SystemExit(f"Routing error from Valhalla: {trip.get('status_message', data)}")

    points: list[tuple[float, float]] = []
    instructions: list[str] = []
    for leg in trip.get("legs", []):
        decoded = decode_polyline6(leg["shape"])
        points.extend(decoded)
        for maneuver in leg.get("maneuvers", []):
            text = maneuver.get("instruction", "").strip()
            if text:
                instructions.append(text)

    summary = trip.get("summary") or {}
    kilometers = float(summary.get("length", 0.0))
    seconds = float(summary.get("time", 0.0))
    return deduplicate(points), kilometers, seconds, instructions


def resolve_device(device_arg: str) -> tuple[str, str]:
    if device_arg != "booted":
        return device_arg, device_arg
    raw = subprocess.check_output(
        ["xcrun", "simctl", "list", "devices", "booted", "--json"],
        text=True,
    )
    devices = json.loads(raw).get("devices", {})
    booted = [d for group in devices.values() for d in group if d.get("state") == "Booted"]
    if not booted:
        raise SystemExit("No booted simulator found. Boot a simulator first or pass --device <UDID>.")
    chosen = booted[0]
    if len(booted) > 1:
        print(f"Multiple booted simulators found; using {chosen['name']} ({chosen['udid']}).")
    return chosen["udid"], chosen["name"]


def simctl_location(device_udid: str, *args: str, stdin_text: str | None = None) -> None:
    subprocess.run(
        ["xcrun", "simctl", "location", device_udid, *args],
        input=stdin_text,
        text=True,
        check=True,
    )


def format_duration(seconds: float) -> str:
    mins = int(round(seconds / 60))
    return f"{mins} min ({int(round(seconds))} s)"


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Simulate a live car/bike/walk trip in the iOS & CarPlay Simulator."
    )
    parser.add_argument(
        "--preset",
        choices=sorted(PRESETS.keys()),
        default="montreal",
        help="Built-in route preset (default: montreal)",
    )
    parser.add_argument("--from", dest="origin", type=parse_coord, help="Custom origin LAT,LON")
    parser.add_argument("--to", dest="destination", type=parse_coord, help="Custom destination LAT,LON")
    parser.add_argument(
        "--mode",
        choices=["auto", "bicycle", "pedestrian"],
        default="auto",
        help="Valhalla travel costing profile (default: auto)",
    )
    parser.add_argument(
        "--speed",
        type=float,
        default=14.0,
        help="Playback speed in meters/second (default: 14.0 ~= 50 km/h)",
    )
    parser.add_argument(
        "--interval",
        type=float,
        default=1.0,
        help="GPS update interval in seconds (default: 1.0)",
    )
    parser.add_argument(
        "--device",
        default="booted",
        help="Simulator UDID or 'booted' (default: booted)",
    )
    parser.add_argument(
        "--detour",
        action="store_true",
        help="Inject a ~150 m lateral detour mid-route to trigger off-route rerouting",
    )
    parser.add_argument(
        "--park-only",
        action="store_true",
        help="Set the starting location only without starting movement",
    )
    parser.add_argument(
        "--start-delay",
        type=float,
        default=0.0,
        help="Seconds to wait at the origin before starting movement (default: 0)",
    )
    parser.add_argument(
        "--stop",
        action="store_true",
        help="Clear simulated location playback on the simulator and exit",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Fetch and decode route without sending updates to Simulator",
    )
    args = parser.parse_args()

    if args.speed <= 0 or args.interval <= 0 or args.start_delay < 0:
        raise SystemExit("--speed and --interval must be > 0, and --start-delay >= 0.")

    if args.stop:
        udid, name = resolve_device(args.device)
        simctl_location(udid, "clear")
        print(f"Cleared simulated location on {name} ({udid}).")
        return

    preset_label, preset_origin, preset_dest = PRESETS[args.preset]
    origin = args.origin or preset_origin
    destination = args.destination or preset_dest
    label = "Custom route" if (args.origin or args.destination) else preset_label

    api_key = load_stadia_api_key()
    points, kilometers, seconds, instructions = fetch_route(origin, destination, args.mode, api_key)
    detour_count = 0
    if args.detour:
        points, detour_count = inject_detour(points)

    print(f"Route: {label} [{args.mode}]")
    print(f"Origin -> Destination: {origin[0]:.5f},{origin[1]:.5f} -> {destination[0]:.5f},{destination[1]:.5f}")
    print(f"Distance: {kilometers:.1f} km · Route ETA: {format_duration(seconds)} · Waypoints: {len(points)}")
    if args.detour:
        print(f"Detour injected: ~150 m off-route across {detour_count} waypoints (~35% into route)")
    print(f"Replay speed: {args.speed:.1f} m/s ({args.speed * 3.6:.0f} km/h), interval {args.interval:.1f} s")
    if instructions:
        print("First maneuvers:")
        for step in instructions[:4]:
            print(f"  - {step}")

    if args.dry_run:
        return

    udid, name = resolve_device(args.device)
    simctl_location(udid, "set", f"{points[0][0]:.6f},{points[0][1]:.6f}")
    print(f"Set starting location on {name} ({udid}) to {points[0][0]:.6f},{points[0][1]:.6f}.")

    if args.park_only:
        print("Parked at origin (--park-only). Start navigation in Harta/CarPlay, then re-run without --park-only.")
        return

    if args.start_delay > 0:
        print(f"Waiting {args.start_delay:.1f} s before starting movement…")
        time.sleep(args.start_delay)

    waypoint_lines = "".join(f"{lat:.6f},{lon:.6f}\n" for lat, lon in points)
    simctl_location(
        udid,
        "start",
        f"--speed={args.speed}",
        f"--interval={args.interval}",
        "-",
        stdin_text=waypoint_lines,
    )
    print(
        f"Started simulated trip on {name}. To stop early: "
        f"python3 scripts/simulate-drive.py --device {udid} --stop"
    )


if __name__ == "__main__":
    main()
