#!/usr/bin/env python3
"""A simulated Nikon ZR on PTP-IP, for testing Viewfinder without a camera.

It speaks the same wire format OpenCine's parsers expect (CIPA DC-005 PTP-IP plus the Nikon
vendor operations Viewfinder uses): the two-socket Init handshake, pairing with a PIN, the
app-control switch, property reads and writes, live view (1024-byte header + JPEG), movie
record start/stop with record events, AF-area moves, focus-by-wire drives, two cards' storage
info, the virtual horizon and audio meters in the live-view header, and CloseSession. Batches 5
and 6 add files on the cards (listing, thumbnails, partial reads including one clip over 4 GiB,
delete, star ratings) and photo mode (the shutter release, Bulb and Time, TerminateCapture).

It is a test double, not a model of the real body: values, option lists and the pairing
confirmation delay are plausible stand-ins. Run it, then connect Viewfinder to 127.0.0.1.

    python3 Tools/fake_zr.py                 # unpaired camera: the app goes through pairing
    python3 Tools/fake_zr.py --paired        # already paired: the app connects straight away
    python3 Tools/fake_zr.py --pairing-drops-link   # the body ends the link when OK is pressed
    kill -USR1 <pid>                         # turn the ISO dial on the "body"
    kill -USR2 <pid>                         # turn the "body" a quarter turn (orientation)
    kill -HUP <pid>                          # the body stops recording on its own (card full)

Port 15740 is fixed because the app always dials the PTP-IP port.
"""

import argparse
import math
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
DEVICE_BUSY = 0x2019
MF_DRIVE_STEP_END = 0xA00C

OP_NAMES = {
    0x1001: "GetDeviceInfo", 0x1002: "OpenSession", 0x1003: "CloseSession",
    0x1004: "GetStorageIDs", 0x1005: "GetStorageInfo", 0x1014: "GetDevicePropDesc",
    0x1015: "GetDevicePropValue", 0x1016: "SetDevicePropValue", 0x9201: "StartLiveView",
    0x9202: "EndLiveView", 0x9205: "ChangeAfArea", 0x9209: "GetVendorStorageIDs",
    0x920A: "StartMovieRecInCard", 0x920B: "EndMovieRec", 0x90C1: "AfDrive",
    0x90C8: "DeviceReady", 0x941C: "GetEventEx", 0x9428: "GetLiveViewImageEx",
    0x9439: "GetVendorCodes", 0x943A: "GetDevicePropDescEx", 0x943B: "GetDevicePropValueEx",
    0x943C: "SetDevicePropValueEx", 0x952B: "GetPairingInfo", 0x935A: "ConfirmPairing",
    0x9435: "ChangeApplicationMode", 0x9204: "MfDrive", 0x9206: "AfDriveCancel",
    0x9425: "EndTracking",
}

# Camera tools beyond the basic set. Whether a ZR lists them isn't known yet, so they are offered
# unless --no-camera-tools is given. Only FormatStore's parameters are sourced; the simulator
# logs every parameter it receives for the others.
CAMERA_TOOL_OPS = {
    0x100F: "FormatStore", 0x9422: "MonitorOff", 0x9424: "StartTracking", 0x9433: "PixelMapping",
    0x9436: "ResetMenu", 0x9463: "FlickerReductionShutter", 0x9464: "PowerZoom",
}
OP_NAMES.update(CAMERA_TOOL_OPS)
# Batch 5: files on the cards. Batch 6: the shutter release.
CARD_OPS = {
    0x1007: "GetObjectHandles", 0x1008: "GetObjectInfo", 0x1009: "GetObject", 0x100A: "GetThumb",
    0x100B: "DeleteObject", 0x101B: "GetPartialObject", 0x9421: "GetObjectSize",
    0x9431: "GetPartialObjectEx", 0x9803: "GetObjectPropValue", 0x9804: "SetObjectPropValue",
}
PHOTO_OPS = {0x9207: "InitiateCaptureRecInMedia", 0x920C: "TerminateCapture"}
OP_NAMES.update(CARD_OPS)
OP_NAMES.update(PHOTO_OPS)

SUPPORTED_OPS = sorted(OP_NAMES)

# Power-zoom travel in lens position units, and a pixel-mapping run in seconds.
ZOOM_TRAVEL = 1000
PIXEL_MAPPING_SECONDS = 1.5
MONITOR_OFF = 0xD1BA
ZOOM_POSITION = 0x0001D073
FLICKER_SHUTTER = 0x0001D03D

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
SHUTTER_SPEED = 0xD1A8
SHUTTER_LOCK = 0x0001D00F
SCREEN_SIZE = 0xD0A0
DATE_TIME = 0x5011
TONE_PRORES = 0x0001D000
TONE_H265 = 0x0001D001
TONE_NRAW = 0x0001D028
TONE_PRORES_RAW = 0x0001D029
AF_AREA = 0xD1F8
AF_SUBJECT = 0x0001D006
AUDIO_INPUT = 0x0001D04D
AUDIO_SENSITIVITY = 0x0001D070
WIND_FILTER = 0xD0AA
ATTENUATOR = 0xD23D
FLOAT_AUDIO = 0x0001D065
VR = 0xD1F9
ELECTRONIC_VR = 0xD314
EXPOSURE_NEEDLE = 0xD1B1
EXPOSURE_NEEDLE_OFF = 0xD1B3
WB_TUNE = [0xD212, 0xD213, 0xD215, 0xD216, 0xD218, 0xD219, 0xD21B, 0xD23C]

# Photo mode (batch 6).
IMAGE_SIZE = 0x5003
QUALITY = 0x5004
STILL_FNUMBER = 0x5007
METERING = 0x500B
FLASH = 0x500C
STILL_ISO = 0x500F
STILL_DRIVE = 0x5013
STILL_FOCUS = 0xD061
STILL_SHUTTER = 0xD100
BULB, TIME = 0xFFFFFFFF, 0xFFFFFFFD
BULB_BUSY = 0xA200
CONTINUOUS_DRIVES = {0x0002, 0x8010, 0x8019}

# Files on the cards (batch 5). Object format codes, a rating property and the size past which a
# clip needs Nikon's 64-bit operations.
FMT_UNDEFINED, FMT_JPEG, FMT_MOV, FMT_MP4 = 0x3000, 0x3801, 0x300D, 0xB982
RATING_PROP = 0xDC8A
RATING_STEPS = (0, 1, 25, 50, 75, 100)
LARGE_CLIP_SIZE = 5 * 1024 ** 3 + 12345
INVALID_HANDLE = 0x2009
NO_THUMBNAIL = 0x2010
ACCESS_DENIED = 0x200F


def u8(v): return struct.pack("<B", v)
def u16(v): return struct.pack("<H", v)
def u32(v): return struct.pack("<I", v)
def i32(v): return struct.pack("<i", v)
def i8(v): return struct.pack("<b", v)
def u64(v): return struct.pack("<Q", v)


def screen_size(width, height, fps):
    """MovScreenSize packing: width<<48 | height<<32 | fps<<16."""
    return (width << 48) | (height << 32) | (fps << 16)


def speed(numerator, denominator):
    """Movie shutter speed packing: numerator<<16 | denominator."""
    return (numerator << 16) | denominator


def clock_string(seconds):
    """The body's DateTime property text, YYYYMMDDThhmmss."""
    return time.strftime("%Y%m%dT%H%M%S", time.localtime(seconds))


# Frame sizes and rates per codec, from Nikon's ZR online manual, "Frame size and rate"
# (https://onlinemanual.nikonimglib.com/zr/en/19-02.html). The real list comes from the body; this
# only mirrors it. The rate byte here holds the whole number (24 for 23.976p, 30 for 29.97p, 60,
# 120, 240): an assumption, since how a ZR stores those rates is unverified. Slow-motion modes are
# left out, their encoding being unknown. Largest size first, fastest rate first.
NTSC_PAL_5 = (60, 50, 30, 25, 24)
RAW_SIZES = [((6048, 3402), NTSC_PAL_5), ((4032, 2268), NTSC_PAL_5),
             ((3984, 2240), (120, 100) + NTSC_PAL_5)]
PRORES_RAW_SIZES = [((6048, 3402), (30, 25, 24)), ((4032, 2268), NTSC_PAL_5),
                    ((3984, 2240), NTSC_PAL_5)]
PRORES_422_SIZES = [((5376, 3024), (30, 25, 24)), ((3840, 2160), NTSC_PAL_5),
                    ((1920, 1080), (120, 100, 60, 50))]
H265_SIZES = [((5376, 3024), NTSC_PAL_5), ((3840, 2160), (120, 100) + NTSC_PAL_5),
              ((1920, 1080), (240, 200, 120, 100) + NTSC_PAL_5)]
H264_SIZES = [((1920, 1080), NTSC_PAL_5)]


def size_list(table):
    return [screen_size(w, h, fps) for (w, h), rates in table for fps in rates]


SCREEN_SIZES_BY_FILE_TYPE = {
    0x00010A00: size_list(H265_SIZES),        # H.265 10-bit
    0x00010800: size_list(H265_SIZES),        # H.265 8-bit
    0x00000801: size_list(H264_SIZES),        # H.264 8-bit
    0x00100A00: size_list(PRORES_422_SIZES),  # ProRes 422 HQ
    0x00020C02: size_list(RAW_SIZES),         # N-RAW
    0x00110C00: size_list(PRORES_RAW_SIZES),  # ProRes RAW HQ
    0x00310C03: size_list(RAW_SIZES),         # R3D NE
}
SCREEN_SIZES = SCREEN_SIZES_BY_FILE_TYPE[0x00010A00]

# Codec byte, bit depth, container (0 MOV, 1 MP4, 2 NEV, 3 R3D).
FILE_TYPES = [0x00010A00,   # H.265 10-bit MOV
              0x00010800,   # H.265 8-bit MOV
              0x00000801,   # H.264 8-bit MP4
              0x00100A00,   # ProRes 422 HQ 10-bit MOV
              0x00020C02,   # N-RAW 12-bit NEV
              0x00110C00,   # ProRes RAW HQ 12-bit MOV
              0x00310C03]   # R3D NE 12-bit R3D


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
    SHUTTER_SPEED: u32(speed(1, 50)),
    SHUTTER_LOCK: u8(0),                # unlocked
    SCREEN_SIZE: u64(screen_size(3840, 2160, 25)),  # 4K UHD 25p, listed for H.265 10-bit
    TONE_H265: u8(1),                   # N-Log
    TONE_PRORES: u8(1),
    TONE_NRAW: u8(1),
    TONE_PRORES_RAW: u8(1),
    AF_AREA: u16(0x8011),               # Auto
    AF_SUBJECT: u8(1),                  # Auto
    AUDIO_INPUT: u8(1),                 # microphone
    AUDIO_SENSITIVITY: u8(0xFF),        # auto
    WIND_FILTER: u8(0),
    ATTENUATOR: u8(0),
    FLOAT_AUDIO: u8(0),
    VR: u8(1),                          # ON
    ELECTRONIC_VR: u8(0),
    EXPOSURE_NEEDLE: i8(-2),            # -1/3 EV
    EXPOSURE_NEEDLE_OFF: u8(0),         # 0 = lit
    QUALITY: u8(12),                    # RAW + JPEG fine
    STILL_FNUMBER: u16(400),
    METERING: u16(3),                   # Matrix
    FLASH: u16(2),                      # Flash off
    STILL_ISO: u16(400),
    STILL_DRIVE: u16(0x0001),           # Single frame
    STILL_FOCUS: u8(0),                 # AF-S
    STILL_SHUTTER: u32(speed(1, 250)),
    **{code: u16(612) for code in WB_TUNE},   # centre of the 13x13 tune grid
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
    MOVIE_FILE_TYPE: (0x0006, 4, FILE_TYPES),
    SHUTTER_SPEED: (0x0006, 4, [speed(1, d) for d in (25, 30, 48, 50, 60, 100, 120, 250, 500, 1000)]),
    SCREEN_SIZE: (0x0008, 8, SCREEN_SIZES),
    TONE_H265: (0x0002, 1, [0, 1, 2]),
    TONE_PRORES: (0x0002, 1, [0, 1, 2]),
    TONE_NRAW: (0x0002, 1, [1, 2]),
    TONE_PRORES_RAW: (0x0002, 1, [1]),
    AF_AREA: (0x0004, 2, [0x8010, 0x8011, 0x8018, 0x8019, 0x8033]),
    AF_SUBJECT: (0x0002, 1, [0, 1, 2, 3, 4, 5, 6]),
    VR: (0x0002, 1, [0, 1, 2]),
    ELECTRONIC_VR: (0x0002, 1, [0, 1]),
    LV_SELECTOR: (0x0002, 1, [0, 1]),
    QUALITY: (0x0002, 1, [0, 2, 4, 7, 8, 10, 12]),
    STILL_FNUMBER: (0x0004, 2, [180, 200, 280, 400, 560, 800, 1100, 1600]),
    METERING: (0x0004, 2, [2, 3, 4, 0x8010]),
    FLASH: (0x0004, 2, [2, 4, 0x8010, 0x8011, 0x8012]),
    STILL_ISO: (0x0004, 2, [100, 200, 400, 800, 1600, 3200, 6400, 12800]),
    STILL_DRIVE: (0x0004, 2, [0x0001, 0x8010, 0x0002, 0x8019, 0x8011]),
    STILL_FOCUS: (0x0002, 1, [0, 1, 4, 5]),
    STILL_SHUTTER: (0x0006, 4, [speed(1, d) for d in (8000, 4000, 2000, 1000, 500, 250, 125, 60, 30, 15, 8, 4)]
                    + [speed(1, 2), speed(1, 1), speed(2, 1), BULB, TIME]),
}

# Batch 3 settings: the full camera menu. Which code is which item comes from the RED study;
# the option lists and ranges below are stand-ins, since the real body's lists are not sourced.
LV_ZOOM = 0xD1BD
LENS_NUMBER = 0xD093
LENS_FOCAL = 0x0001D04A
LENS_APERTURE = 0x0001D04B
LENS_NAME = 0x0001D04C
CAMERA_ID = 0x0001D0C1
TEXT_PROPS = {CAMERA_ID: "A", LENS_NAME: "", 0xD072: "", 0xD073: "", 0xD090: "", IMAGE_SIZE: "6048x4032"}
NON_CPU_FOCALS = [600, 800, 1300, 1500, 1600, 1800, 2000, 2400, 2500, 2800, 3500, 4300, 4500, 5000,
                  5500, 5800, 7000, 8000, 8500, 8600, 10000, 10500, 13500, 18000, 20000, 30000,
                  36000, 40000, 50000, 60000, 80000, 120000, 140000, 160000, 200000, 250000,
                  280000, 320000, 400000]
NON_CPU_APERTURES = [120, 140, 180, 200, 250, 280, 330, 350, 400, 450, 500, 560, 630, 710, 800,
                     950, 1100, 1300, 1600, 2200]
ENUMS.update({
    0xD1FB: (0x0002, 1, [0, 1, 2]),         # record time codes
    0xD1FC: (0x0002, 1, [0, 1]),            # count-up method
    0xD1FE: (0x0002, 1, [0, 1]),            # drop frame
    0x0001D0C0: (0x0002, 1, [0, 1]),        # clip naming
    0x0001D0C4: (0x0002, 1, [0, 1]),        # clip numbers in sequence
    0xD237: (0x0002, 1, list(range(12))),   # movie Picture Control
    0xD23B: (0x0002, 1, [0, 1, 2, 3, 4, 5]),  # movie Active D-Lighting
    0x0001D018: (0x0002, 1, [0, 1, 2, 3]),  # skin softening
    0xD0A3: (0x0002, 1, [0, 1, 2]),         # destination
    0x0001D02A: (0x0002, 1, [0, 1]),        # N-RAW quality
    0x0001D060: (0x0002, 1, [0, 1, 2, 3]),  # video self-timer
    0xD1DE: (0x0002, 1, [0, 1]),            # HDMI external recorder control
    0xD17E: (0x0002, 1, [1, 2, 3, 4, 5, 6, 7]),  # AF tracking sensitivity
    0x0001D064: (0x0002, 1, [0, 1]),        # breathing compensation
    LV_ZOOM: (0x0002, 1, [0, 1, 2, 3, 4, 5, 6]),
    LENS_NUMBER: (0x0002, 1, list(range(1, 21))),
    LENS_FOCAL: (0x0006, 4, NON_CPU_FOCALS),
    LENS_APERTURE: (0x0004, 2, NON_CPU_APERTURES),
    0xD0AE: (0x0006, 4, [800, 1600, 3200, 6400, 12800, 25600]),   # Auto ISO maximum
    0xD1AB: (0x0003, 2, [-3000, -2667, -2333, -2000, -1667, -1333, -1000, -667, -333, 0,
                         333, 667, 1000, 1333, 1667, 2000, 2333, 2667, 3000]),  # exposure comp.
})
# Tile pages (exposure page): stand-ins so every tile has something to read. The real body's
# lists aren't sourced; only exposure mode's numbers are named in the catalogue.
ENUMS.update({
    0x500E: (0x0004, 2, [1, 2, 3, 4]),      # exposure mode: M, P, A, S
    0xD1AF: (0x0002, 1, [0, 1, 2, 3]),      # movie metering
    0xD236: (0x0002, 1, [0, 1, 2, 3]),      # movie high ISO NR
    0x0001D01B: (0x0002, 1, [0, 1]),        # extended shutter speeds (movie)
    0xD034: (0x0002, 1, [0, 1, 2]),         # movie flicker reduction
    0x0001D032: (0x0002, 1, [0, 1]),        # high-frequency flicker reduction (movie)
    0xD056: (0x0002, 1, [0, 1]),            # EV steps
    0xD20F: (0x0002, 1, [0, 1]),            # movie image area
})
INITIAL_PROPS.update({
    0x500E: u16(1), 0xD1AF: u8(1), 0xD236: u8(2), 0x0001D01B: u8(0), 0xD034: u8(0),
    0x0001D032: u8(0), 0xD056: u8(0), 0xD20F: u8(0),
})
# Ranges for GetDevicePropDesc: (data type, byte width, minimum, maximum, step).
RANGES = {
    0xD17C: (0x0001, 1, -5, 5, 1),          # AF speed
    0x0001D0C2: (0x0004, 2, 1, 999, 1),     # reel number
    0x0001D0C3: (0x0004, 2, 1, 999, 1),     # clip number
    0xD1DF: (0x0002, 1, 180, 255, 1),       # highlight display threshold
}
INITIAL_PROPS.update({
    0xD1FB: u8(1), 0xD1FC: u8(0), 0xD1FD: u32(0), 0xD1FE: u8(0),
    0x0001D0C0: u8(1), 0x0001D0C2: u16(1), 0x0001D0C3: u16(12), 0x0001D0C4: u8(1),
    0xD237: u8(0), 0xD23B: u8(0), 0x0001D018: u8(0), 0xD1DF: u8(250),
    0xD0A3: u8(0), 0x0001D02A: u8(0), 0x0001D060: u8(0), 0xD1DE: u8(0),
    0xD17C: i8(0), 0xD17E: u8(4), 0x0001D064: u8(1),
    LV_ZOOM: u8(0), LENS_NUMBER: u8(1), LENS_FOCAL: u32(5000), LENS_APERTURE: u16(140),
    0xD0AE: u32(12800), 0xD1AB: struct.pack("<h", 0),
    0xD15B: u16(100), 0xD0E1: u8(1), 0xD105: u8(0), 0xD104: u8(0),
    MONITOR_OFF: u8(0), ZOOM_POSITION: u16(250), FLICKER_SHUTTER: u32(10000),
})

# Data types of properties without a list whose type the value width does not tell.
PLAIN_TYPES = {DATE_TIME: 0xFFFF, EXPOSURE_NEEDLE: 0x0001, **{code: 0xFFFF for code in TEXT_PROPS}}

# Properties the body reports and the app cannot change.
READ_ONLY = {BATTERY, FOCAL_LENGTH, REC_PROHIBIT, LV_PROHIBIT, EFFECTIVE_ISO, AC_POWER, WARNING,
             EXPOSURE_NEEDLE, EXPOSURE_NEEDLE_OFF, 0xD15B, 0xD0E1, 0xD105, 0xD104,
             MONITOR_OFF, ZOOM_POSITION, FLICKER_SHUTTER}

# struct formats by PTP data type.
FORMATS = {0x0001: "<b", 0x0002: "<B", 0x0003: "<h", 0x0004: "<H", 0x0005: "<i",
           0x0006: "<I", 0x0008: "<Q"}

# Storage IDs of the two card slots: (capacity, free) in bytes.
CARDS = {0x00010001: (128_000_000_000, 97_000_000_000),
         0x00020001: (256_000_000_000, 241_000_000_000)}

# Focus-by-wire travel, in drive pulses from the near end.
FOCUS_TRAVEL = 12000

GUID_NAME = "OpenZCine"


def log(msg):
    print(f"{time.strftime('%H:%M:%S')}.{int(time.time() * 1000) % 1000:03d} {msg}", flush=True)


# Byte patterns for files too large to keep: byte o of a file is BLOCK[o % 65536] XOR (o >> 16),
# so any range, at any offset, can be produced quickly and checked by a test.
PATTERN_BLOCK = bytes(((i * 7) + (i >> 8) * 3 + 0x5A) & 0xFF for i in range(65536))
XOR_TABLES = [bytes(b ^ k for b in range(256)) for k in range(256)]


def pattern_bytes(offset, count):
    out = bytearray()
    while count > 0:
        segment = offset >> 16
        start = offset & 0xFFFF
        take = min(count, 65536 - start)
        out += PATTERN_BLOCK[start:start + take].translate(XOR_TABLES[segment & 0xFF])
        offset += take
        count -= take
    return bytes(out)


def make_clips(frames_dir, media_dir):
    """Two short H.264 clips from the test frames, made once with ffmpeg. None without ffmpeg."""
    os.makedirs(media_dir, exist_ok=True)
    clips = {}
    for ext in ("mov", "mp4"):
        path = os.path.join(media_dir, f"clip.{ext}")
        if not os.path.exists(path):
            try:
                subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-framerate", "24",
                                "-i", os.path.join(frames_dir, "frame_%03d.jpg"), "-c:v", "libx264",
                                "-pix_fmt", "yuv420p", "-g", "12", "-movflags", "+faststart", path],
                               check=True)
            except (OSError, subprocess.CalledProcessError):
                log("ffmpeg not available: card clips are byte patterns and won't play")
                return None
        with open(path, "rb") as handle:
            clips[ext] = handle.read()
    return clips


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
        self.props[DATE_TIME] = ptp_string(clock_string(time.time() - 240))
        for code, text in TEXT_PROPS.items():
            self.props[code] = ptp_string(text)
        # Non-CPU lens data, one record per lens number; the lens-data properties show the
        # record of the number chosen in LENS_NUMBER.
        self.lenses = {n: {LENS_FOCAL: u32(5000), LENS_APERTURE: u16(140), LENS_NAME: ptp_string("")}
                       for n in range(1, 21)}
        self.recording = False
        self.operations = list(SUPPORTED_OPS)   # --no-camera-tools removes CAMERA_TOOL_OPS
        self.firmware = "V1.00 (simulated)"     # --firmware: pose as a real body
        self.busy_until = 0.0                    # pixel mapping in progress until this time
        self.af_center = (3024, 1700)
        self.orientation = 0   # header byte 839: 0 landscape, 1 grip up, 2 grip down, 3 upside down
        self.describe_all = False   # --describe-all
        self.latency = 0.0          # --latency, in seconds
        self.pairing_drops_link = False   # --pairing-drops-link
        self.event_delivery = "socket"   # --event-delivery: socket, poll or both
        self.event_queues = {}       # connection number -> [(code, params)] for GetEventEx
        self.focus_position = FOCUS_TRAVEL // 2
        self.peaks = [0, 0]           # audio meter peak hold, left and right
        self.next_conn = 1
        self.active = None           # connection number holding the session
        self.event_socks = {}        # connection number -> socket
        self.event_lock = threading.Lock()
        self.started = time.time()
        self.objects = {}            # handle -> file on a card
        self.next_handle = 0x1001
        self.release = None          # the shutter release in progress, if any
        self.shots = 4               # next DSC_ number
        self.clips = None            # real H.264 clips, when ffmpeg made them

    # Files on the cards

    def add_object(self, storage, name, fmt, data=None, size=None, age=0, width=0, height=0,
                   thumb=None, protected=False):
        handle = self.next_handle
        self.next_handle += 1
        self.objects[handle] = {
            "storage": storage, "name": name, "fmt": fmt, "data": data,
            "size": len(data) if data is not None else size,
            "date": clock_string(time.time() - age), "width": width, "height": height,
            "thumb": thumb, "rating": 0, "protected": protected,
        }
        return handle

    def build_cards(self, clips):
        self.clips = clips
        f = self.frames
        mov = clips["mov"] if clips else None
        mp4 = clips["mp4"] if clips else None
        one, two = list(CARDS)
        self.add_object(one, "DSC_0001.NEF", FMT_UNDEFINED, size=24_500_000, age=3300,
                        width=6048, height=4032, thumb=f[5])
        self.add_object(one, "DSC_0001.JPG", FMT_JPEG, data=f[5], age=3300, width=1024, height=576, thumb=f[5])
        self.add_object(one, "DSC_0002.JPG", FMT_JPEG, data=f[12], age=3000, width=1024, height=576, thumb=f[12])
        self.add_object(one, "C0001.MOV", FMT_MOV, data=mov, size=None if mov else 3_000_000, age=2400,
                        width=1024, height=576, thumb=f[0])
        self.add_object(one, "C0002.MOV", FMT_MOV, size=LARGE_CLIP_SIZE, age=1800, width=6048, height=3402,
                        thumb=f[20])
        self.add_object(two, "A002_C046_0630SB.R3D", FMT_UNDEFINED, size=40_000_000, age=1200,
                        width=6048, height=3402, thumb=f[30])
        self.add_object(two, "A002_C046_0630SB.MP4", FMT_MP4, data=mp4, size=None if mp4 else 3_000_000,
                        age=1200, width=1024, height=576, thumb=f[30])
        self.add_object(two, "DSC_0003.NEF", FMT_UNDEFINED, size=24_000_000, age=600, width=6048,
                        height=4032, thumb=f[40], protected=True)

    def object_bytes(self, obj, offset, count):
        count = max(0, min(count, obj["size"] - offset))
        if obj["data"] is not None:
            return obj["data"][offset:offset + count]
        return pattern_bytes(offset, count)

    def object_info(self, handle):
        o = self.objects[handle]
        size = o["size"] if o["size"] < 0xFFFFFFFF else 0xFFFFFFFF
        thumb = o["thumb"] or b""
        data = u32(o["storage"]) + u16(o["fmt"]) + u16(1 if o["protected"] else 0) + u32(size)
        data += u16(FMT_JPEG if thumb else 0) + u32(len(thumb)) + u32(160 if thumb else 0) + u32(120 if thumb else 0)
        data += u32(o["width"]) + u32(o["height"]) + u32(0) + u32(0) + u16(0) + u32(0) + u32(0)
        data += ptp_string(o["name"]) + ptp_string(o["date"]) + ptp_string(o["date"]) + ptp_string("")
        return data

    # Photo mode

    def exposure_seconds(self):
        raw = struct.unpack("<I", self.props[STILL_SHUTTER])[0]
        if raw in (BULB, TIME):
            return 0
        numerator, denominator = raw >> 16, raw & 0xFFFF
        return numerator / denominator if denominator else 0

    def start_release(self, autofocus):
        shutter = struct.unpack("<I", self.props[STILL_SHUTTER])[0]
        now = time.time()
        if shutter in (BULB, TIME):
            self.release = {"open": True, "since": now}
            log(f"[camera] shutter open ({'Bulb' if shutter == BULB else 'Time'})")
        else:
            busy = min(self.exposure_seconds(), 2.0) + (0.15 if autofocus else 0.05)
            self.release = {"open": False, "until": now + busy}

    def finish_release(self, conn):
        """The frame is on the card: add its files and say so."""
        release, self.release = self.release, None
        if release is None:
            return
        name = f"DSC_{self.shots:04d}"
        self.shots += 1
        quality = self.props[QUALITY][0]
        jpeg = self.frames[int(time.time() * 24) % len(self.frames)]
        storage = list(CARDS)[0]
        added = []
        if quality >= 7:
            added.append(self.add_object(storage, name + ".NEF", FMT_UNDEFINED, size=24_000_000,
                                         width=6048, height=4032, thumb=jpeg))
        if quality != 7:
            added.append(self.add_object(storage, name + ".JPG", FMT_JPEG, data=jpeg,
                                         width=1024, height=576, thumb=jpeg))
        held = time.time() - release.get("since", time.time())
        log(f"[camera] frame {name} written{f' after {held:.1f}s open' if release['open'] else ''}")
        if conn is not None:
            for handle in added:
                self.push_event(conn, 0x4002, [handle])
            self.push_event(conn, 0x400D)

    # Pairing

    def is_paired(self, guid):
        with self.lock:
            return "*" in self.paired or guid in self.paired

    def confirm_later(self, guid, then=None):
        def confirm():
            time.sleep(self.confirm_after)
            with self.lock:
                self.paired.add(guid)
            log(f"[camera] operator pressed OK on the body: initiator {guid.hex()[:8]}… now paired")
            if then:
                then()
        threading.Thread(target=confirm, daemon=True).start()

    # Events

    def enum_values(self, code):
        """A property's listed values. The frame size list follows the current codec."""
        if code == SCREEN_SIZE:
            file_type = struct.unpack("<I", self.props[MOVIE_FILE_TYPE])[0]
            return SCREEN_SIZES_BY_FILE_TYPE.get(file_type, SCREEN_SIZES)
        return ENUMS[code][2]

    def fit_screen_size(self):
        """After a codec change, move to a frame size and rate the new codec lists: the same
        pair if listed, else the same rate at another size, else the first listed. Assumed
        behaviour: what a ZR does here is unverified. Returns True if the value changed."""
        current = struct.unpack("<Q", self.props[SCREEN_SIZE])[0]
        listed = self.enum_values(SCREEN_SIZE)
        if current in listed:
            return False
        rate = (current >> 16) & 0xFF
        same_rate = [v for v in listed if (v >> 16) & 0xFF == rate]
        self.props[SCREEN_SIZE] = u64(same_rate[0] if same_rate else listed[0])
        return True

    def push_event(self, conn, code, params=()):
        if self.event_delivery in ("poll", "both"):
            with self.event_lock:
                self.event_queues.setdefault(conn, []).append((code, list(params)))
            if self.event_delivery == "poll":
                log(f"  -> event 0x{code:04X} {['0x%X' % p for p in params]} (queued for GetEventEx)")
                return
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
        data += array16(self.operations)
        data += array16([0x4002, 0x4003, 0x4006, 0x400C, 0x400D, 0xC105, 0xC108, 0xC10A])
        data += array16(props)
        data += array16([0x3801])
        data += array16([FMT_UNDEFINED, FMT_JPEG, FMT_MOV, FMT_MP4])
        data += ptp_string("Nikon Corporation") + ptp_string("ZR")
        data += ptp_string(self.firmware) + ptp_string("SIM0001")
        return data

    def descriptor(self, code, code_width=4):
        """DevicePropDesc: the standard operation answers with a 16-bit code, the Ex one with 32.
        Properties with a list get an enumeration form; the rest are described with no form, the
        way a real body describes every property it advertises."""
        header = u32(code) if code_width == 4 else u16(code)
        if code in RANGES:
            dtype, width, low, high, step = RANGES[code]
            fmt = FORMATS[dtype]
            current = self.props[code]
            return (header + u16(dtype) + u8(1) + current + current + u8(0x01)
                    + struct.pack(fmt, low) + struct.pack(fmt, high) + struct.pack(fmt, step))
        if code not in ENUMS:
            current = self.props[code]
            dtype = PLAIN_TYPES.get(code) or {1: 0x0002, 2: 0x0004, 4: 0x0006, 8: 0x0008}[len(current)]
            writable = 0 if code in READ_ONLY else 1
            return header + u16(dtype) + u8(writable) + current + current + u8(0x00)
        dtype, width, _ = ENUMS[code]
        values = self.enum_values(code)
        fmt = FORMATS[dtype]
        current = self.props.get(code, struct.pack(fmt, values[0]))
        data = header + u16(dtype) + u8(1) + current + current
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
        t = time.time() - self.started
        # Audio meters at 824-827: peak-hold left/right, then current left/right, 0...14.
        level = [max(0, min(14, int(8 + 5 * math.sin(t * 2.1 + phase) + 2 * math.sin(t * 7.3))))
                 for phase in (0, 0.6)]
        for side in (0, 1):
            self.peaks[side] = level[side] if level[side] >= self.peaks[side] else max(
                level[side], self.peaks[side] - (1 if int(t * 24) % 12 == 0 else 0))
        header[824], header[825] = self.peaks
        header[826], header[827] = level
        # Virtual horizon at 840/844/848: big-endian signed 16.16 degrees, roll 0...360.
        roll = (2.5 * math.sin(t / 3)) % 360
        pitch = 1.5 * math.sin(t / 5)
        struct.pack_into(">iii", header, 840, int(roll * 65536), int(pitch * 65536), 0)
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
        self.ready_replies = []   # DeviceReady answers owed after a focus drive

    def respond(self, code, tid, params=()):
        if self.cam.latency:
            time.sleep(self.cam.latency)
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

    def drop_link(self):
        """--pairing-drops-link: the body ends the confirming connection once OK is pressed."""
        log(f"[{self.conn}] body ends the link after pairing; the initiator must dial again")
        socks = [self.sock]
        with self.cam.event_lock:
            socks.append(self.cam.event_socks.get(self.conn))
        for s in socks:
            try:
                if s:
                    s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
        self.release()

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
            cam.confirm_later(self.guid, then=self.drop_link if cam.pairing_drops_link else None)
            return self.respond(OK, tid)
        if op == 0x9435:  # ChangeApplicationMode
            # A body that drops the link never grants control on the confirming connection.
            allowed = cam.is_paired(self.guid) or (self.confirmed_here and not cam.pairing_drops_link)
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
            if code not in ENUMS and code not in RANGES and not (cam.describe_all and code in cam.props):
                return self.respond(PROP_NOT_SUPPORTED, tid)
            self.send_data(tid, cam.descriptor(code, 4 if op == 0x943A else 2))
            return self.respond(OK, tid)
        if op in (0x1016, 0x943C):  # SetDevicePropValue(Ex)
            code = params[0] if params else 0
            data = self.receive_data()
            if code not in cam.props:
                log(f"[{self.conn}]   write to unknown property 0x{code:X} refused")
                return self.respond(PROP_NOT_SUPPORTED, tid)
            if code in ENUMS:
                dtype, width, _ = ENUMS[code]
                values = cam.enum_values(code)
                fmt = FORMATS[dtype]
                if len(data) < width or struct.unpack_from(fmt, data)[0] not in values:
                    log(f"[{self.conn}]   value {data.hex()} not in the enumeration, refused")
                    return self.respond(0x201C, tid)  # Invalid_DeviceProp_Value
            if code in RANGES:
                dtype, width, low, high, step = RANGES[code]
                fmt = FORMATS[dtype]
                number = struct.unpack_from(fmt, data)[0] if len(data) >= width else None
                if number is None or not (low <= number <= high) or (number - low) % step:
                    log(f"[{self.conn}]   value {data.hex()} outside the range, refused")
                    return self.respond(0x201C, tid)
            if code in READ_ONLY:
                log(f"[{self.conn}]   write to read-only property 0x{code:X} refused")
                return self.respond(0x200F, tid)  # Access_Denied
            cam.props[code] = data
            if code == LENS_NUMBER:
                for item, value in cam.lenses[data[0]].items():
                    cam.props[item] = value
                    cam.push_event(self.conn, 0x4006, [item])
            elif code in (LENS_FOCAL, LENS_APERTURE, LENS_NAME):
                cam.lenses[cam.props[LENS_NUMBER][0]][code] = data
            log(f"[{self.conn}]   property 0x{code:X} := {data.hex()}")
            self.respond(OK, tid)
            cam.push_event(self.conn, 0x4006, [code])
            if code == MOVIE_ISO:
                cam.props[EFFECTIVE_ISO] = data
                cam.push_event(self.conn, 0x4006, [EFFECTIVE_ISO])
            if code == MOVIE_FILE_TYPE and cam.fit_screen_size():
                log(f"[{self.conn}]   frame size moved to {cam.props[SCREEN_SIZE].hex()} for the new codec")
                cam.push_event(self.conn, 0x4006, [SCREEN_SIZE])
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
        if op in CAMERA_TOOL_OPS:
            return self.camera_tool(op, params, tid)
        if op == 0x90C8:  # DeviceReady
            if cam.release is not None:
                if cam.release["open"]:
                    return self.respond(BULB_BUSY, tid)
                if time.time() < cam.release["until"]:
                    return self.respond(DEVICE_BUSY, tid)
                cam.finish_release(self.conn)
                return self.respond(OK, tid)
            if time.time() < cam.busy_until:
                return self.respond(DEVICE_BUSY, tid)
            if self.ready_replies:
                return self.respond(self.ready_replies.pop(0), tid)
            return self.respond(OK, tid)
        if op == 0x90C1:  # AfDrive
            return self.respond(OK, tid)
        if op == 0x9204:  # MfDrive: param 1 = 1 toward near, 2 toward infinity; param 2 = pulses
            if cam.props[MOVIE_FOCUS_MODE] in (u8(3), u8(4)):
                log(f"[{self.conn}]   refused: the body is in MF")
                return self.respond(DEVICE_BUSY, tid)
            toward_near = params[0] == 1 if params else True
            pulses = params[1] if len(params) > 1 else 0
            target = cam.focus_position + (-pulses if toward_near else pulses)
            cam.focus_position = max(0, min(FOCUS_TRAVEL, target))
            at_end = cam.focus_position != target
            # The lens moves for a moment (busy), then reports done or end of travel.
            self.ready_replies = [DEVICE_BUSY, MF_DRIVE_STEP_END if at_end else OK]
            log(f"[{self.conn}]   focus {'near' if toward_near else 'far'} {pulses} pulses -> "
                f"{cam.focus_position}/{FOCUS_TRAVEL}{' (end of travel)' if at_end else ''}")
            return self.respond(OK, tid)
        if op in (0x9206, 0x9425):  # AfDriveCancel, EndTracking
            self.ready_replies = []
            return self.respond(OK, tid)
        if op == 0x941C:  # GetEventEx: count, then per event code u16, parameter count u16, params u32
            with cam.event_lock:
                queued = cam.event_queues.pop(self.conn, [])
            data = u32(len(queued)) + b"".join(
                u16(code) + u16(len(params)) + b"".join(u32(p) for p in params) for code, params in queued)
            self.send_data(tid, data)
            return self.respond(OK, tid)
        if op in CARD_OPS:
            return self.card_operation(op, params, tid)
        if op == 0x9207:  # InitiateCaptureRecInMedia: param 1 = AF then release / release only, 2 = card
            if cam.props[LV_SELECTOR] != u8(0):
                log(f"[{self.conn}]   refused: the body is in video mode")
                return self.respond(INVALID_STATUS, tid)
            if cam.recording or cam.release is not None:
                return self.respond(DEVICE_BUSY, tid)
            autofocus = bool(params) and params[0] == 0xFFFFFFFE
            cam.start_release(autofocus)
            return self.respond(OK, tid)
        if op == 0x920C:  # TerminateCapture
            if cam.release is None:
                log(f"[{self.conn}]   nothing to end")
                return self.respond(OK, tid)
            log(f"[camera] release ended by TerminateCapture")
            cam.finish_release(self.conn)
            return self.respond(OK, tid)
        if op in (0x9209, 0x1004):  # storage IDs: two cards
            self.send_data(tid, u32(len(CARDS)) + b"".join(u32(i) for i in CARDS))
            return self.respond(OK, tid)
        if op == 0x1005:  # GetStorageInfo for one card
            card = CARDS.get(params[0] if params else 0)
            if card is None:
                return self.respond(0x2008, tid)  # Invalid_StorageID
            info = u16(4) + u16(2) + u16(0) + struct.pack("<QQ", *card)
            info += u32(0xFFFFFFFF) + ptp_string("") + ptp_string("")
            self.send_data(tid, info)
            return self.respond(OK, tid)
        log(f"[{self.conn}]   not supported: {name}")
        return self.respond(OP_NOT_SUPPORTED, tid)


    def card_operation(self, op, params, tid):
        cam = self.cam
        if op == 0x1007:  # GetObjectHandles: storage (0xFFFFFFFF all), format (0 all), folder
            storage = params[0] if params else 0xFFFFFFFF
            fmt = params[1] if len(params) > 1 else 0
            if storage != 0xFFFFFFFF and storage not in CARDS:
                return self.respond(0x2008, tid)
            handles = sorted(h for h, o in cam.objects.items()
                             if (storage == 0xFFFFFFFF or o["storage"] == storage) and (fmt == 0 or o["fmt"] == fmt))
            self.send_data(tid, u32(len(handles)) + b"".join(u32(h) for h in handles))
            return self.respond(OK, tid)
        handle = params[0] if params else 0
        obj = cam.objects.get(handle)
        if obj is None:
            return self.respond(INVALID_HANDLE, tid)
        if op == 0x1008:  # GetObjectInfo
            self.send_data(tid, cam.object_info(handle))
            return self.respond(OK, tid)
        if op == 0x100A:  # GetThumb
            if not obj["thumb"]:
                return self.respond(NO_THUMBNAIL, tid)
            self.send_data(tid, obj["thumb"])
            return self.respond(OK, tid)
        if op == 0x1009:  # GetObject: whole file, small ones only
            if obj["size"] > 64 * 1024 * 1024:
                return self.respond(0x2002, tid)
            self.send_data(tid, cam.object_bytes(obj, 0, obj["size"]))
            return self.respond(OK, tid)
        if op == 0x9421:  # GetObjectSize: UINT64
            self.send_data(tid, u64(obj["size"]))
            return self.respond(OK, tid)
        if op in (0x101B, 0x9431):  # GetPartialObject(Ex)
            if op == 0x101B:
                offset = params[1] if len(params) > 1 else 0
                count = params[2] if len(params) > 2 else 0
            else:
                offset = (params[1] if len(params) > 1 else 0) | (params[2] if len(params) > 2 else 0) << 32
                count = (params[3] if len(params) > 3 else 0) | (params[4] if len(params) > 4 else 0) << 32
            if offset >= obj["size"]:
                return self.respond(0x2006, tid)
            chunk = cam.object_bytes(obj, offset, min(count, 16 * 1024 * 1024))
            self.send_data(tid, chunk)
            return self.respond(OK, tid, [len(chunk) & 0xFFFFFFFF])
        if op == 0x100B:  # DeleteObject
            if cam.recording:
                return self.respond(DEVICE_BUSY, tid)
            if obj["protected"]:
                log(f"[{self.conn}]   {obj['name']} is protected")
                return self.respond(ACCESS_DENIED, tid)
            del cam.objects[handle]
            log(f"[camera] {obj['name']} deleted")
            self.respond(OK, tid)
            cam.push_event(self.conn, 0x4003, [handle])
            return
        if op == 0x9803:  # GetObjectPropValue: handle, property
            if (params[1] if len(params) > 1 else 0) != RATING_PROP:
                return self.respond(0x2006, tid)
            self.send_data(tid, u16(obj["rating"]))
            return self.respond(OK, tid)
        if op == 0x9804:  # SetObjectPropValue: handle, property; data UINT16
            prop = params[1] if len(params) > 1 else 0
            data = self.receive_data()
            if prop != RATING_PROP or len(data) < 2:
                return self.respond(0x2006, tid)
            value = struct.unpack_from("<H", data)[0]
            if value not in RATING_STEPS:
                return self.respond(0x201C, tid)
            obj["rating"] = value
            log(f"[camera] {obj['name']} rated {RATING_STEPS.index(value)} stars")
            return self.respond(OK, tid)
        return self.respond(OP_NOT_SUPPORTED, tid)

    def camera_tool(self, op, params, tid):
        cam = self.cam
        name = CAMERA_TOOL_OPS[op]
        log(f"[{self.conn}]   {name} parameters {['0x%X' % p for p in params]}")
        if op not in cam.operations:
            log(f"[{self.conn}]   not offered: {name}")
            return self.respond(OP_NOT_SUPPORTED, tid)
        if time.time() < cam.busy_until:
            return self.respond(DEVICE_BUSY, tid)
        if op == 0x100F:  # FormatStore: param 1 = storage ID
            storage = params[0] if params else 0
            if storage not in CARDS:
                return self.respond(0x2008, tid)  # Invalid_StorageID
            if cam.recording:
                log(f"[{self.conn}]   refused: recording")
                return self.respond(DEVICE_BUSY, tid)
            capacity, _ = CARDS[storage]
            CARDS[storage] = (capacity, capacity)
            log(f"[camera] card 0x{storage:08X} formatted: {capacity // 10**9} GB free")
            self.respond(OK, tid)
            cam.push_event(self.conn, 0x400C, [storage])  # StorageInfoChanged
            return
        if op == 0x9422:  # MonitorOff (layout unverified): param 1 = 1 off, 0 on
            off = 1 if params and params[0] else 0
            cam.props[MONITOR_OFF] = u8(off)
            log(f"[camera] monitor {'off' if off else 'on'}")
            self.respond(OK, tid)
            cam.push_event(self.conn, 0x4006, [MONITOR_OFF])
            return
        if op == 0x9424:  # StartTracking (layout unverified)
            log("[camera] subject tracking started")
            return self.respond(OK, tid)
        if op == 0x9433:  # PixelMapping (layout unverified): busy for a while, then ready
            if cam.recording:
                return self.respond(DEVICE_BUSY, tid)
            cam.busy_until = time.time() + PIXEL_MAPPING_SECONDS
            log(f"[camera] pixel mapping for {PIXEL_MAPPING_SECONDS} s")
            return self.respond(OK, tid)
        if op == 0x9436:  # ResetMenu (layout unverified): settings back to their initial values
            if cam.recording:
                return self.respond(DEVICE_BUSY, tid)
            changed = [c for c, v in INITIAL_PROPS.items() if c not in READ_ONLY and cam.props.get(c) != v]
            for code in changed:
                cam.props[code] = INITIAL_PROPS[code]
            for code, text in TEXT_PROPS.items():
                cam.props[code] = ptp_string(text)
            log(f"[camera] menus reset: {len(changed)} settings changed back")
            self.respond(OK, tid)
            for code in changed:
                cam.push_event(self.conn, 0x4006, [code])
            return
        if op == 0x9463:  # FlickerReductionShutter (layout unverified): param 1 = value
            if not params:
                return self.respond(0x2006, tid)  # Parameter_Not_Supported
            cam.props[FLICKER_SHUTTER] = u32(params[0])
            self.respond(OK, tid)
            cam.push_event(self.conn, 0x4006, [FLICKER_SHUTTER])
            return
        if op == 0x9464:  # PowerZoom (layout unverified): param 1 = 1 wide, 2 tele; param 2 = speed
            if cam.props[LV_ZOOM] != INITIAL_PROPS[LV_ZOOM]:
                log(f"[{self.conn}]   refused: the camera's own zoom is magnifying")
                return self.respond(INVALID_STATUS, tid)
            direction = params[0] if params else 0
            speed = params[1] if len(params) > 1 else 1
            if direction not in (1, 2) or speed not in (1, 2, 3):
                return self.respond(0x2006, tid)
            position = struct.unpack("<H", cam.props[ZOOM_POSITION])[0]
            moved = {1: 5, 2: 20, 3: 60}[speed]
            position = max(0, min(ZOOM_TRAVEL, position + (moved if direction == 2 else -moved)))
            cam.props[ZOOM_POSITION] = u16(position)
            log(f"[camera] zoom {'tele' if direction == 2 else 'wide'} at speed {speed} -> {position}/{ZOOM_TRAVEL}")
            self.respond(OK, tid)
            cam.push_event(self.conn, 0x4006, [ZOOM_POSITION])
            return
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
    parser.add_argument("--port", type=int, default=PORT, help="port to listen on (tests use a free one)")
    parser.add_argument("--describe-all", action="store_true",
                        help="describe every property, as a real body does; by default only those with a "
                             "value list are described (what batch 1 was checked against)")
    parser.add_argument("--paired", action="store_true", help="start already paired with any initiator")
    parser.add_argument("--firmware", default="V1.00 (simulated)",
                        help="firmware text in DeviceInfo; without \"(simulated)\" the app treats it as a real body")
    parser.add_argument("--no-camera-tools", action="store_true",
                        help="don't list format, monitor off, tracking, pixel mapping, reset, flicker or power zoom")
    parser.add_argument("--event-delivery", choices=["socket", "poll", "both"], default="socket",
                        help="where events go: the event socket (default), the GetEventEx queue, or both")
    parser.add_argument("--confirm-after", type=float, default=5.0,
                        help="seconds before the simulated operator confirms pairing on the body")
    parser.add_argument("--pin", default="4821", help="pairing code the body shows")
    parser.add_argument("--no-clips", action="store_true",
                        help="don't make the card's two clips with ffmpeg (tests: byte patterns instead)")
    parser.add_argument("--photo", action="store_true", help="start in photo mode (the photo/video selector)")
    parser.add_argument("--pairing-drops-link", action="store_true",
                        help="end the confirming connection when OK is pressed, as some bodies do")
    parser.add_argument("--frames", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "frames"),
                        help="directory of JPEG frames to stream")
    parser.add_argument("--latency", type=float, default=0,
                        help="milliseconds each answer waits, to stand in for a slower link such as USB-C "
                             "through macOS (default 0)")
    parser.add_argument("--orientation", type=int, choices=range(4), default=0,
                        help="how the body is held: 0 landscape, 1 vertical grip up, 2 vertical grip down, 3 upside down")
    parser.add_argument("--focus-mode", choices=["af-s", "af-c", "af-f", "mf"], default="af-f",
                        help="the body's movie focus mode (focus drives from the app need AF-S or AF-C)")
    args = parser.parse_args()

    camera = Camera(load_frames(args.frames), args.paired, args.confirm_after, args.pin)
    media = os.path.join(os.path.dirname(os.path.abspath(__file__)), "media")
    camera.build_cards(make_clips(args.frames, media) if not args.no_clips else None)
    camera.orientation = args.orientation
    camera.describe_all = args.describe_all
    camera.pairing_drops_link = args.pairing_drops_link
    camera.event_delivery = args.event_delivery
    camera.firmware = args.firmware
    camera.latency = args.latency / 1000
    if args.no_camera_tools:
        camera.operations = [op for op in SUPPORTED_OPS if op not in CAMERA_TOOL_OPS]
    camera.props[MOVIE_FOCUS_MODE] = u8({"af-s": 0, "af-c": 1, "af-f": 2, "mf": 4}[args.focus_mode])
    if args.photo:
        camera.props[LV_SELECTOR] = u8(0)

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

    def card_full(signum, frame):
        """kill -HUP <pid>: the body stops recording on its own and says why."""
        if not camera.recording:
            log("[camera] not recording; nothing to interrupt")
            return
        camera.recording = False
        log("[camera] recording interrupted by the body (code 0x0A)")
        if camera.active is not None:
            camera.push_event(camera.active, 0xC105, [0x0A])

    trouble = {"on": False, "card": None}

    def warnings(signum, frame):
        """kill -WINCH <pid>: battery down to one bar and card 1 full (StoreFull). Again to undo."""
        first = sorted(CARDS)[0]
        trouble["on"] = not trouble["on"]
        if trouble["on"]:
            trouble["card"] = CARDS[first]
            CARDS[first] = (CARDS[first][0], 0)
            camera.props[BATTERY] = u8(15)
            log("[camera] battery at one bar, card 1 full")
        else:
            CARDS[first] = trouble["card"]
            camera.props[BATTERY] = u8(80)
            log("[camera] battery and card 1 back to normal")
        if camera.active is not None:
            camera.push_event(camera.active, 0x4006, [BATTERY])
            if trouble["on"]:
                camera.push_event(camera.active, 0x400A, [first])

    signal.signal(signal.SIGWINCH, warnings)
    signal.signal(signal.SIGHUP, card_full)
    signal.signal(signal.SIGUSR1, turn_iso_dial)
    signal.signal(signal.SIGUSR2, turn_body)
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind((args.host, args.port))
    server.listen(8)
    log(f"simulated Nikon ZR listening on {args.host}:{args.port} "
        f"({'paired' if args.paired else 'unpaired'}, {len(camera.frames)} frames)")
    try:
        while True:
            sock, addr = server.accept()
            accept(camera, sock, addr)
    except KeyboardInterrupt:
        log("stopped")


if __name__ == "__main__":
    sys.exit(main())
