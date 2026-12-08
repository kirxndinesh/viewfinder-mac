#!/usr/bin/env python3
"""A simulated Nikon ZR on PTP-IP, for testing Viewfinder without a camera.

It speaks the same wire format OpenCine's parsers expect (CIPA DC-005 PTP-IP plus the Nikon
vendor operations Viewfinder uses): the two-socket Init handshake, pairing with a PIN, the
app-control switch, property reads and writes, live view (1024-byte header + JPEG), movie
record start/stop with record events, AF-area moves, storage info and CloseSession.

It is a test double, not a model of the real body: values, option lists and the pairing
confirmation delay are plausible stand-ins. Run it, then connect Viewfinder to 127.0.0.1.

    python3 Tools/fake_zr.py                 # unpaired camera: the app goes through pairing
    python3 Tools/fake_zr.py --paired        # already paired: the app connects straight away
    kill -USR1 <pid>                         # turn the ISO dial on the "body"
    kill -USR2 <pid>                         # turn the "body" a quarter turn (orientation)

Port 15740 is fixed because the app always dials the PTP-IP port.
"""

import argparse
import glob
import os
import signal
import socket
import struct
import subprocess
import sys
import threading
import time

PORT = 15740

# PTP-IP packet types.
INIT_CMD_REQ, INIT_CMD_ACK, INIT_EVT_REQ, INIT_EVT_ACK, INIT_FAIL = 1, 2, 3, 4, 5
OP_REQ, OP_RESP, EVENT, START_DATA, DATA, CANCEL, END_DATA = 6, 7, 8, 9, 10, 11, 12
PROBE_REQ, PROBE_RESP = 13, 14

# Response codes.
OK = 0x2001
OP_NOT_SUPPORTED = 0x2005
PROP_NOT_SUPPORTED = 0x200A
INVALID_STATUS = 0xA004
NOT_LIVE_VIEW = 0xA00B

OP_NAMES = {
    0x1001: "GetDeviceInfo", 0x1002: "OpenSession", 0x1003: "CloseSession",
    0x1004: "GetStorageIDs", 0x1005: "GetStorageInfo", 0x1014: "GetDevicePropDesc",
    0x1015: "GetDevicePropValue", 0x1016: "SetDevicePropValue", 0x9201: "StartLiveView",
    0x9202: "EndLiveView", 0x9205: "ChangeAfArea", 0x9209: "GetVendorStorageIDs",
    0x920A: "StartMovieRecInCard", 0x920B: "EndMovieRec", 0x90C1: "AfDrive",
    0x90C8: "DeviceReady", 0x941C: "GetEventEx", 0x9428: "GetLiveViewImageEx",
    0x9439: "GetVendorCodes", 0x943A: "GetDevicePropDescEx", 0x943B: "GetDevicePropValueEx",
    0x943C: "SetDevicePropValueEx", 0x952B: "GetPairingInfo", 0x935A: "ConfirmPairing",
    0x9435: "ChangeApplicationMode",
}

SUPPORTED_OPS = sorted(OP_NAMES)

# Property codes (see OpenCineNikon PTPPropertyCode).
BATTERY = 0x5001
FOCAL_LENGTH = 0x5008
REC_PROHIBIT = 0xD0A4
LV_PROHIBIT = 0xD1A4
LV_SIZE = 0xD1AC
LV_COMPRESSION = 0xD1BC
MOVIE_ISO = 0xD1AA
EFFECTIVE_ISO = 0xD0B5
MOVIE_ISO_AUTO = 0xD0AD
MOVIE_FNUMBER = 0xD1A9
MOVIE_WB = 0xD23A
MOVIE_WB_KELVIN = 0xD21A
MOVIE_FILE_TYPE = 0xD0AF
MOVIE_FOCUS_MODE = 0xD1FA
AC_POWER = 0xD101
WARNING = 0xD102
LV_SELECTOR = 0xD1A6
SHUTTER_MODE = 0x0001D074
SHUTTER_ANGLE = 0x0001D075


def u8(v): return struct.pack("<B", v)
def u16(v): return struct.pack("<H", v)
def u32(v): return struct.pack("<I", v)
def i32(v): return struct.pack("<i", v)


# Current values, by property code.
INITIAL_PROPS = {
    BATTERY: u8(80),
    FOCAL_LENGTH: u32(5000),            # 50 mm x100
    REC_PROHIBIT: u32(0),
    LV_PROHIBIT: u32(0),
    LV_SIZE: u8(2),
    LV_COMPRESSION: u8(3),
    MOVIE_ISO: u32(800),
    EFFECTIVE_ISO: u32(800),            # ISO the body is applying (the app's ISO readout)
    MOVIE_ISO_AUTO: u8(0),
    MOVIE_FNUMBER: u16(280),            # f/2.8 x100
    MOVIE_WB: u16(0x0002),              # Auto
    MOVIE_WB_KELVIN: u16(5600),
    MOVIE_FILE_TYPE: u32(0x00010A00),   # H.265 10-bit MOV
    MOVIE_FOCUS_MODE: u8(2),            # AF-F
    AC_POWER: u8(0),
    WARNING: u8(0),
    LV_SELECTOR: u8(1),                 # video
    SHUTTER_MODE: u8(2),                # angle
    SHUTTER_ANGLE: i32(18000),          # 180.00 deg
}

# Enumerations for GetDevicePropDescEx: (data type, byte width, values).
ENUMS = {
    MOVIE_ISO: (0x0006, 4, [400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000,
                            5000, 6400, 8000, 10000, 12800]),
    MOVIE_FNUMBER: (0x0004, 2, [280, 320, 350, 400, 450, 500, 560, 630, 710, 800, 900, 1000,
                                1100, 1300, 1400, 1600]),
    SHUTTER_ANGLE: (0x0005, 4, [4500, 9000, 17280, 18000, 27000, 36000]),
    MOVIE_WB: (0x0004, 2, [0x0002, 0x8016, 0x0004, 0x8010, 0x8011, 0x0006, 0x0005, 0x8012]),
    MOVIE_FOCUS_MODE: (0x0002, 1, [0, 1, 2, 4]),
    MOVIE_FILE_TYPE: (0x0006, 4, [0x00010A00, 0x00020A02, 0x00100A00]),
}

GUID_NAME = "OpenZCine"


def log(msg):
    print(f"{time.strftime('%H:%M:%S')}.{int(time.time() * 1000) % 1000:03d} {msg}", flush=True)


def ptp_string(text):
    if not text:
        return b"\x00"
    return u8(len(text) + 1) + text.encode("utf-16-le") + b"\x00\x00"


def array16(values):
    return u32(len(values)) + b"".join(u16(v) for v in values)


def recv_exact(sock, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("peer closed")
        buf += chunk
    return bytes(buf)


def read_packet(sock):
    length, ptype = struct.unpack("<II", recv_exact(sock, 8))
    payload = recv_exact(sock, length - 8) if length > 8 else b""
    return ptype, payload


def send_packet(sock, ptype, payload=b""):
    sock.sendall(struct.pack("<II", 8 + len(payload), ptype) + payload)


class Camera:
    def __init__(self, frames, paired, confirm_after, pin):
        self.lock = threading.RLock()
        self.frames = frames
        self.paired = set()
        if paired:
            self.paired.add("*")
        self.confirm_after = confirm_after
        self.pin = pin
        self.props = dict(INITIAL_PROPS)
        self.recording = False
        self.af_center = (3024, 1700)
        self.orientation = 0   # header byte 839: 0 landscape, 1 grip up, 2 grip down, 3 upside down
        self.next_conn = 1
        self.active = None           # connection number holding the session
        self.event_socks = {}        # connection number -> socket
        self.event_lock = threading.Lock()
        self.started = time.time()

    # Pairing

    def is_paired(self, guid):
        with self.lock:
            return "*" in self.paired or guid in self.paired

    def confirm_later(self, guid):
        def confirm():
            time.sleep(self.confirm_after)
            with self.lock:
                self.paired.add(guid)
            log(f"[camera] operator pressed OK on the body: initiator {guid.hex()[:8]}… now paired")
        threading.Thread(target=confirm, daemon=True).start()

    # Events

    def push_event(self, conn, code, params=()):
        with self.event_lock:
            sock = self.event_socks.get(conn)
            if not sock:
                return
            payload = u16(code) + u32(0) + b"".join(u32(p) for p in params)
            try:
                send_packet(sock, EVENT, payload)
                log(f"  -> event 0x{code:04X} {['0x%X' % p for p in params]}")
            except OSError:
                pass

    # Data sets

    def device_info(self):
        props = sorted(p for p in self.props if p <= 0xFFFF)
        data = u16(100) + u32(0x0A) + u16(100) + ptp_string("") + u16(0)
        data += array16(SUPPORTED_OPS)
        data += array16([0x4006, 0xC105, 0xC108, 0xC10A])
        data += array16(props)
        data += array16([0x3801])
        data += array16([0x3801, 0x300D])
        data += ptp_string("Nikon Corporation") + ptp_string("ZR")
        data += ptp_string("V1.00 (simulated)") + ptp_string("SIM0001")
        return data

    def descriptor(self, code):
        dtype, width, values = ENUMS[code]
        fmt = {1: "<B", 2: "<H", 4: "<i" if dtype == 0x0005 else "<I"}[width]
        current = self.props.get(code, struct.pack(fmt, values[0]))
        data = u32(code) + u16(dtype) + u8(1) + current + current
        data += u8(0x02) + u16(len(values)) + b"".join(struct.pack(fmt, v) for v in values)
        return data

    def live_view_object(self):
        frame_index = int((time.time() - self.started) * 24) % len(self.frames)
        jpeg = self.frames[frame_index]
        header = bytearray(1024)
        struct.pack_into("<I", header, 12, len(jpeg))
        struct.pack_into(">HH", header, 16, 6048, 3400)       # AF coordinate space
        header[42] = 2                                         # focused
        header[44] = 1                                         # one AF box
        cx, cy = self.af_center
        struct.pack_into(">HHHH", header, 48, 600, 600, cx, cy)
        header[828] = 1 if self.recording else 0
        now = time.localtime()
        header[831] = 1                                        # timecode running
        header[832], header[833], header[834] = now.tm_hour, now.tm_min, now.tm_sec
        header[835] = int((time.time() % 1) * 24)
        header[839] = self.orientation
        return bytes(header) + jpeg


class Session(threading.Thread):
    """One command connection from an initiator."""

    def __init__(self, camera, sock, addr):
        super().__init__(daemon=True)
        self.cam = camera
        self.sock = sock
        self.addr = addr
        self.conn = None
        self.guid = b""
        self.session_open = False
        self.live_view = False
        self.confirmed_here = False
        self.frames_sent = 0
        self.next_frame_at = 0.0

    def respond(self, code, tid, params=()):
        send_packet(self.sock, OP_RESP, u16(code) + u32(tid) + b"".join(u32(p) for p in params))

    def send_data(self, tid, data):
        send_packet(self.sock, START_DATA, u32(tid) + struct.pack("<Q", len(data)))
        send_packet(self.sock, END_DATA, u32(tid) + data)

    def receive_data(self):
        """Reads an initiator data-out phase: StartData, then Data/EndData packets."""
        data = bytearray()
        while True:
            ptype, payload = read_packet(self.sock)
            if ptype == START_DATA:
                continue
            if ptype in (DATA, END_DATA):
                data += payload[4:]
                if ptype == END_DATA:
                    return bytes(data)
            else:
                raise ConnectionError(f"unexpected packet {ptype} in data phase")

    def run(self):
        try:
            self.handshake()
            while True:
                ptype, payload = read_packet(self.sock)
                if ptype == OP_REQ:
                    self.operation(payload)
                elif ptype == PROBE_REQ:
                    send_packet(self.sock, PROBE_RESP)
                else:
                    log(f"[{self.conn}] ignoring packet type {ptype}")
        except (ConnectionError, OSError) as error:
            log(f"[{self.conn}] command channel closed ({error})")
        finally:
            self.release()

    def release(self):
        with self.cam.lock:
            if self.cam.active == self.conn:
                self.cam.active = None
                log(f"[{self.conn}] session slot released")
        with self.cam.event_lock:
            sock = self.cam.event_socks.pop(self.conn, None)
        for s in (sock, self.sock):
            try:
                if s:
                    s.close()
            except OSError:
                pass

    def handshake(self):
        ptype, payload = read_packet(self.sock)
        if ptype != INIT_CMD_REQ:
            raise ConnectionError(f"expected Init_Command_Request, got {ptype}")
        self.guid = payload[:16]
        name_bytes = payload[16:]
        end = 0
        while end + 1 < len(name_bytes) and name_bytes[end:end + 2] != b"\x00\x00":
            end += 2
        name = name_bytes[:end].decode("utf-16-le", "replace")
        with self.cam.lock:
            if self.cam.active is not None:
                log(f"init from {name!r}: camera busy with connection {self.cam.active}")
                send_packet(self.sock, INIT_FAIL, u32(2))
                raise ConnectionError("busy")
            self.conn = self.cam.next_conn
            self.cam.next_conn += 1
            self.cam.active = self.conn
        known = self.cam.is_paired(self.guid)
        log(f"[{self.conn}] Init_Command_Request from {name!r} guid={self.guid.hex()} "
            f"({'paired' if known else 'not paired'})")
        ack = u32(self.conn) + b"\x5A" * 16 + "Nikon ZR (simulated)".encode("utf-16-le") + b"\x00\x00"
        ack += u32(0x00010000)
        send_packet(self.sock, INIT_CMD_ACK, ack)

    def operation(self, payload):
        phase, op, tid = struct.unpack_from("<IHI", payload, 0)
        params = [struct.unpack_from("<I", payload, 10 + 4 * i)[0]
                  for i in range((len(payload) - 10) // 4)]
        name = OP_NAMES.get(op, f"0x{op:04X}")
        quiet = op in (0x9428, 0x941C, 0x90C8)
        if not quiet:
            log(f"[{self.conn}] {name} {['0x%X' % p for p in params]}")
        cam = self.cam

        if op == 0x1002:  # OpenSession
            self.session_open = True
            return self.respond(OK, tid)
        if op == 0x1003:  # CloseSession
            self.session_open = False
            self.respond(OK, tid)
            log(f"[{self.conn}] session closed by initiator after {self.frames_sent} live-view frames")
            return
        if op == 0x1001:
            self.send_data(tid, cam.device_info())
            return self.respond(OK, tid)
        if op == 0x952B:  # GetPairingInfo
            if cam.is_paired(self.guid):
                return self.respond(INVALID_STATUS, tid)
            log(f"[{self.conn}] camera shows pairing code {cam.pin}")
            self.send_data(tid, cam.pin.encode("ascii"))
            return self.respond(OK, tid)
        if op == 0x935A:  # ConfirmPairing
            self.confirmed_here = True
            log(f"[{self.conn}] waiting {cam.confirm_after:.0f}s for the operator to press OK on the body")
            cam.confirm_later(self.guid)
            return self.respond(OK, tid)
        if op == 0x9435:  # ChangeApplicationMode
            allowed = cam.is_paired(self.guid) or self.confirmed_here
            log(f"[{self.conn}]   app-control {'granted' if allowed else 'refused (profile not confirmed)'}")
            return self.respond(OK if allowed else INVALID_STATUS, tid)
        if op == 0x9439:  # GetVendorCodes
            codes = sorted(cam.props) + sorted(ENUMS)
            codes = sorted(set(c for c in codes if c > 0xCFFF))
            self.send_data(tid, u32(len(codes)) + b"".join(u32(c) for c in codes))
            return self.respond(OK, tid)
        if op in (0x1015, 0x943B):  # GetDevicePropValue(Ex)
            code = params[0] if params else 0
            value = cam.props.get(code)
            if value is None:
                return self.respond(PROP_NOT_SUPPORTED, tid)
            self.send_data(tid, value)
            return self.respond(OK, tid)
        if op in (0x1014, 0x943A):  # GetDevicePropDesc(Ex)
            code = params[0] if params else 0
            if code not in ENUMS:
                return self.respond(PROP_NOT_SUPPORTED, tid)
            self.send_data(tid, cam.descriptor(code))
            return self.respond(OK, tid)
        if op in (0x1016, 0x943C):  # SetDevicePropValue(Ex)
            code = params[0] if params else 0
            data = self.receive_data()
            if code not in cam.props:
                log(f"[{self.conn}]   write to unknown property 0x{code:X} refused")
                return self.respond(PROP_NOT_SUPPORTED, tid)
            if code in ENUMS:
                _, width, values = ENUMS[code]
                fmt = {1: "<B", 2: "<H", 4: "<i" if ENUMS[code][0] == 0x0005 else "<I"}[width]
                if len(data) < width or struct.unpack_from(fmt, data)[0] not in values:
                    log(f"[{self.conn}]   value {data.hex()} not in the enumeration, refused")
                    return self.respond(0x201C, tid)  # Invalid_DeviceProp_Value
            cam.props[code] = data
            log(f"[{self.conn}]   property 0x{code:X} := {data.hex()}")
            self.respond(OK, tid)
            cam.push_event(self.conn, 0x4006, [code])
            if code == MOVIE_ISO:
                cam.props[EFFECTIVE_ISO] = data
                cam.push_event(self.conn, 0x4006, [EFFECTIVE_ISO])
            return
        if op == 0x9201:  # StartLiveView
            self.live_view = True
            return self.respond(OK, tid)
        if op == 0x9202:  # EndLiveView
            self.live_view = False
            return self.respond(OK, tid)
        if op == 0x9428:  # GetLiveViewImageEx
            if not self.live_view:
                return self.respond(NOT_LIVE_VIEW, tid)
            # A real body hands out a new frame at its own rate; pace requests to ~30 fps.
            wait = self.next_frame_at - time.time()
            if wait > 0:
                time.sleep(wait)
            self.next_frame_at = max(time.time(), self.next_frame_at) + 1 / 30
            self.send_data(tid, cam.live_view_object())
            self.frames_sent += 1
            if self.frames_sent in (1, 100) or self.frames_sent % 500 == 0:
                log(f"[{self.conn}] live view: {self.frames_sent} frames sent")
            return self.respond(OK, tid)
        if op == 0x920A:  # StartMovieRecInCard
            cam.recording = True
            self.respond(OK, tid)
            log(f"[{self.conn}]   RECORDING")
            cam.push_event(self.conn, 0xC10A)
            return
        if op == 0x920B:  # EndMovieRec
            cam.recording = False
            self.respond(OK, tid)
            log(f"[{self.conn}]   recording stopped")
            cam.push_event(self.conn, 0xC108)
            return
        if op == 0x9205:  # ChangeAfArea
            if len(params) >= 2:
                cam.af_center = (params[0], params[1])
            return self.respond(OK, tid)
        if op in (0x90C1, 0x90C8):  # AfDrive, DeviceReady
            return self.respond(OK, tid)
        if op == 0x941C:  # GetEventEx (events go out on the event channel instead)
            self.send_data(tid, u32(0))
            return self.respond(OK, tid)
        if op in (0x9209, 0x1004):  # storage IDs
            self.send_data(tid, u32(1) + u32(0x00010001))
            return self.respond(OK, tid)
        if op == 0x1005:  # GetStorageInfo: 128 GB card, 97 GB free
            info = u16(4) + u16(2) + u16(0) + struct.pack("<QQ", 128_000_000_000, 97_000_000_000)
            info += u32(0xFFFFFFFF) + ptp_string("") + ptp_string("")
            self.send_data(tid, info)
            return self.respond(OK, tid)
        log(f"[{self.conn}]   not supported: {name}")
        return self.respond(OP_NOT_SUPPORTED, tid)


def event_channel(camera, sock, payload):
    conn = struct.unpack_from("<I", payload, 0)[0] if len(payload) >= 4 else 0
    with camera.event_lock:
        camera.event_socks[conn] = sock
        send_packet(sock, INIT_EVT_ACK)
    log(f"[{conn}] event channel open")
    try:
        while True:
            ptype, _ = read_packet(sock)
            if ptype == PROBE_REQ:
                with camera.event_lock:
                    send_packet(sock, PROBE_RESP)
    except (ConnectionError, OSError):
        pass
    with camera.event_lock:
        if camera.event_socks.get(conn) is sock:
            camera.event_socks.pop(conn, None)


def accept(camera, sock, addr):
    try:
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        sock.settimeout(None)
        # Peek the first packet type to route the socket.
        header = sock.recv(8, socket.MSG_PEEK | socket.MSG_WAITALL)
        if len(header) < 8:
            sock.close()
            return
        ptype = struct.unpack("<I", header[4:8])[0]
        if ptype == INIT_CMD_REQ:
            Session(camera, sock, addr).start()
        elif ptype == INIT_EVT_REQ:
            _, payload = read_packet(sock)
            threading.Thread(target=event_channel, args=(camera, sock, payload), daemon=True).start()
        else:
            log(f"unexpected first packet {ptype} from {addr}")
            sock.close()
    except OSError as error:
        log(f"accept error: {error}")


def load_frames(directory):
    paths = sorted(glob.glob(os.path.join(directory, "*.jpg")))
    if not paths:
        here = os.path.dirname(os.path.abspath(__file__))
        log(f"rendering test frames into {directory}")
        subprocess.run(["swift", os.path.join(here, "make_frames.swift"), directory, "48"], check=True)
        paths = sorted(glob.glob(os.path.join(directory, "*.jpg")))
    frames = []
    for path in paths:
        with open(path, "rb") as handle:
            frames.append(handle.read())
    return frames


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--host", default="127.0.0.1", help="address to listen on")
    parser.add_argument("--paired", action="store_true", help="start already paired with any initiator")
    parser.add_argument("--confirm-after", type=float, default=5.0,
                        help="seconds before the simulated operator confirms pairing on the body")
    parser.add_argument("--pin", default="4821", help="pairing code the body shows")
    parser.add_argument("--frames", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "frames"),
                        help="directory of JPEG frames to stream")
    parser.add_argument("--orientation", type=int, choices=range(4), default=0,
                        help="how the body is held: 0 landscape, 1 vertical grip up, 2 vertical grip down, 3 upside down")
    args = parser.parse_args()

    camera = Camera(load_frames(args.frames), args.paired, args.confirm_after, args.pin)
    camera.orientation = args.orientation

    def turn_iso_dial(signum, frame):
        """kill -USR1 <pid>: the operator turns the ISO dial on the body."""
        values = ENUMS[MOVIE_ISO][2]
        current = struct.unpack("<I", camera.props[MOVIE_ISO])[0]
        new = values[(values.index(current) + 1) % len(values)] if current in values else values[0]
        camera.props[MOVIE_ISO] = camera.props[EFFECTIVE_ISO] = u32(new)
        log(f"[camera] operator set ISO {new} on the body")
        if camera.active is not None:
            camera.push_event(camera.active, 0x4006, [EFFECTIVE_ISO])

    def turn_body(signum, frame):
        """kill -USR2 <pid>: the operator turns the body to the next orientation."""
        camera.orientation = (camera.orientation + 1) % 4
        names = ["landscape", "vertical grip up", "vertical grip down", "upside down"]
        log(f"[camera] operator turned the body: {names[camera.orientation]}")

    signal.signal(signal.SIGUSR1, turn_iso_dial)
    signal.signal(signal.SIGUSR2, turn_body)
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind((args.host, PORT))
    server.listen(8)
    log(f"simulated Nikon ZR listening on {args.host}:{PORT} "
        f"({'paired' if args.paired else 'unpaired'}, {len(camera.frames)} frames)")
    try:
        while True:
            sock, addr = server.accept()
            accept(camera, sock, addr)
    except KeyboardInterrupt:
        log("stopped")


if __name__ == "__main__":
    sys.exit(main())
