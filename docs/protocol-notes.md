# Nikon ZR protocol notes (PTP-IP and USB)

This is the wire-level reference for Viewfinder's own Nikon camera layer. It was extracted from
OpenCine's sources (Apache-2.0) at revision 80247e711f82520f64fb2d35420eba78ca353268, which were
vendored in this repository until milestone 5. OpenCine is reference material only; nothing here
should be read as a reason to call into it.

## How to read this document

- **Citations.** Every fact carries `file:line`. A bare filename such as `PTPIPTransport.swift:103`
  is in `Sources/OpenCineNikon/` of [OpenCine](https://github.com/erik-sutton95/OpenCine) at that
  revision; line numbers refer to it. Paths under `Vendor/OpenCine/` mean OpenCine's own tree at the
  same revision: the vendored copy is gone. Anything else is given with its full
  repo-relative path (`Tools/fake_zr.py`, `Sources/ZRRemote/...`, `Sources/ViewfinderPTP/...`).
- **Evidence tags.** Each fact carries exactly one of two bold tags.
  - The *confirmed* tag means OpenCine's own text ties the fact to a real Nikon body: a dated
    hardware pass, a raw dump, a numbered field report, or wording such as "observed",
    "verified on ZR", "found the hard way" or "HW-measured". The body is named when it is not a ZR.
  - The *verify-on-HW* tag covers everything else. That includes OpenCine's own tuning constants,
    which are marked "OpenCine tuning" because they are choices, not wire requirements.
- **Fake-only facts.** A fact whose only source is `Tools/fake_zr.py` (the project's simulator) is
  tagged verify-on-HW and suffixed `(fake-only)`. The fake is not evidence of camera behaviour.
- **Unknowns.** Contradictions and gaps are called out inline. They are collected again in the
  appendix after section 17.
- **Byte order.** All multi-byte integers are little-endian unless a row says otherwise.

---

## 1. PTP-IP framing

### 1.1 Packet header

Every packet on both sockets starts with an 8-byte header.

| Offset | Field | Encoding | Status | Source |
|---|---|---|---|---|
| 0 | Length | u32 LE. Covers the whole packet including this header, so it is never below 8. | **verify-on-HW** | `PTPIPPacket.swift:43-75` |
| 4 | Packet type | u32 LE (table 1.2) | **verify-on-HW** | `PTPIPPacket.swift:43-75` |

- The reader treats a length below 8 or above 128 MiB as a stream desync and drops the link.
  OpenCine tuning. **verify-on-HW** `PTPIPTransport.swift:683`
- recv reads at most 256 KiB at a time. OpenCine tuning. **verify-on-HW** `PTPIPTransport.swift:726-727`

### 1.2 Packet types

| Type | Name | Notes | Status | Source |
|---|---|---|---|---|
| 0x01 | InitCommandRequest | initiator → camera, command socket | **verify-on-HW** | `PTPIPPacket.swift:3-23` |
| 0x02 | InitCommandAck | camera → initiator | **verify-on-HW** | `PTPIPPacket.swift:3-23` |
| 0x03 | InitEventRequest | initiator → camera, event socket | **verify-on-HW** | `PTPIPPacket.swift:3-23` |
| 0x04 | InitEventAck | camera → initiator | **verify-on-HW** | `PTPIPPacket.swift:3-23` |
| 0x05 | InitFail | camera → initiator, either socket | **verify-on-HW** | `PTPIPPacket.swift:3-23` |
| 0x06 | OperationRequest | | **verify-on-HW** | `PTPIPPacket.swift:3-23` |
| 0x07 | OperationResponse | | **verify-on-HW** | `PTPIPPacket.swift:3-23` |
| 0x08 | Event | event socket | **verify-on-HW** | `PTPIPPacket.swift:3-23` |
| 0x09 | StartData | | **verify-on-HW** | `PTPIPPacket.swift:3-23` |
| 0x0A | Data | | **verify-on-HW** | `PTPIPPacket.swift:3-23` |
| 0x0B | Cancel | Defined, but OpenCine never sends or handles it. | **verify-on-HW** | `PTPIPPacket.swift:3-23` |
| 0x0C | EndData | | **verify-on-HW** | `PTPIPPacket.swift:3-23` |
| 0x0D | ProbeRequest | Header only. A responder that gets no reply treats the initiator as dead. | **verify-on-HW** | `PTPIPPacket.swift:17-19` |
| 0x0E | ProbeResponse | Header only | **verify-on-HW** | `PTPIPPacket.swift:17-19` |

### 1.3 Init payloads

| Packet | Payload layout | Status | Source |
|---|---|---|---|
| InitCommandRequest | initiator GUID (16 bytes), then the friendly name, then protocol version u32 | **verify-on-HW** | `PTPIPHandshake.swift:216-219` |
| InitCommandAck | Connection number u32 at offset 0, then the 16-byte responder GUID. The camera's name (a PTP-IP string) is decoded from offset 20 when the payload is at least 22 bytes. | **verify-on-HW** | `PTPIPHandshake.swift:240-241` |
| InitFail | reason u32 at offset 0: 1 = initiator rejected, 2 = busy, 3 = unspecified | **verify-on-HW** | `PTPIPHandshake.swift:261-276` |
| InitEventRequest | connection number u32 (echo of the Ack) | **verify-on-HW** | `PTPIPHandshake.swift:337-339` |
| InitEventAck | OpenCine checks only the packet type and ignores any payload. | **verify-on-HW** | `PTPIPTransport.swift:150-156` |

The constants OpenCine sends:

- **TCP port** is 15740, used for both sockets. **verify-on-HW** `PTPIPHandshake.swift:4`
- **Protocol version** is 0x00010000. **verify-on-HW** `PTPIPHandshake.swift:7`
- **Friendly-name encoding.** UTF-16LE code units followed by a 0x0000 terminator, with no length
  prefix. This differs from PTP dataset strings (section 8). **verify-on-HW**
  `PTPIPHandshake.swift:179-200`
- **Initiator GUID.** OpenCine sends a fixed 16-byte value: the ASCII text "OpenZCine", a 0x00
  byte, then 11 22 33 44 55 66. **verify-on-HW** `PTPIPHandshake.swift:11-17`
  - The comment says Nikon can reject a GUID it does not recognise or that looks random.
  - It also says a body's pairing record is keyed to these 16 bytes, so a GUID that has been
    paired must be persisted and reused forever. **verify-on-HW** `PTPIPHandshake.swift:19-25`
  - Viewfinder needs its own stable GUID; pairing is lost if the GUID changes.
- **Friendly name** is the fixed string "WTU-iPhone". It must stay stable once paired. Why this
  string was chosen is not recorded. **verify-on-HW** `PTPIPHandshake.swift:27-28`

The fake differs here:

- **Fake InitCommandAck.** It sends connection number, then sixteen 0x5A bytes, then the name, then
  the version. **verify-on-HW** (fake-only) `Tools/fake_zr.py:466-468`
- **Fake InitEventAck** is header only. **verify-on-HW** (fake-only) `Tools/fake_zr.py:624`

### 1.4 Operation, response and data payloads

| Packet | Payload layout | Status | Source |
|---|---|---|---|
| OperationRequest | DataPhase u32, then OpCode u16, then TransactionID u32, then 0–5 params u32 | **verify-on-HW** | `PTPOperation.swift:379-387` |
| OperationResponse | ResponseCode u16, then TransactionID u32, then 0–5 params u32. At least 6 bytes. | **verify-on-HW** | `PTPOperation.swift:392-407` |
| Event | EventCode u16, then TransactionID u32, then params u32 | **verify-on-HW** | `PTPEvent.swift:25-42` |
| StartData | TransactionID u32, then total data length u64 LE | **verify-on-HW** | `PTPOperation.swift:430-432` |
| Data / EndData | TransactionID u32, then a payload chunk. The receiver strips the leading 4-byte TID and concatenates the rest. | **verify-on-HW** | `PTPIPTransaction.swift:23-37` |
| ProbeResponse | OpenCine echoes whatever payload the ProbeRequest carried (normally none). | **verify-on-HW** | `PTPIPTransport.swift:482-499` |

- **Packet cap per transaction.** OpenCine gives up after 512 packets in one transaction. The
  comment says real transactions are at most 4 packets. OpenCine tuning. **verify-on-HW**
  `PTPIPTransport.swift:478-480`
- **Probe answering.** OpenCine answers a ProbeRequest that arrives on the event socket.
  **verify-on-HW** `PTPIPTransport.swift:482-499`
  - It is unknown how often the ZR probes, and whether answering is what prevents drops.
    OpenCine's own tag says so. **verify-on-HW** `PTPIPTransport.swift:491`
  - The fake answers probes on both sockets. **verify-on-HW** (fake-only) `Tools/fake_zr.py:422-423`,
    `Tools/fake_zr.py:629-631`

---

## 2. Connection and session

### 2.1 Handshake order

| Step | Socket | Action | Status | Source |
|---|---|---|---|---|
| 1 | command | Open a TCP connection to camera:15740. | **verify-on-HW** | `PTPIPTransport.swift:103-170` |
| 2 | command | Send InitCommandRequest. | **verify-on-HW** | `PTPIPTransport.swift:103-170` |
| 3 | command | Read one packet. InitFail aborts with its reason; anything other than InitCommandAck is a protocol error. | **verify-on-HW** | `PTPIPTransport.swift:103-170` |
| 4 | event | Open a second TCP connection to the same port and send InitEventRequest with the connection number. | **verify-on-HW** | `PTPIPTransport.swift:103-170` |
| 5 | event | Expect InitEventAck. | **verify-on-HW** | `PTPIPTransport.swift:150-156` |
| 6 | command | OpenSession (section 2.3) | **verify-on-HW** | `NativeCameraSession.swift:1404-1414` |

- Any failure in steps 1–5 closes both sockets. **verify-on-HW** `PTPIPTransport.swift:103-170`
- OpenCine accepts only numeric IPv4 hosts. **verify-on-HW** `PTPIPTransport.swift:770-774`

### 2.2 Socket options and transport timing (OpenCine tuning)

| Setting | Value | Status | Source |
|---|---|---|---|
| TCP_NODELAY | on | **verify-on-HW** | `PTPIPTransport.swift:782-838` |
| SO_KEEPALIVE | idle 10 s, interval 5 s, 4 probes (about 30 s to detect a dead link) | **verify-on-HW** | `PTPIPTransport.swift:782-838` |
| SO_NOSIGPIPE | on | **verify-on-HW** | `PTPIPTransport.swift:782-838` |
| Non-blocking sockets | yes | **verify-on-HW** | `PTPIPTransport.swift:782-838` |
| SO_RCVBUF | 512 KiB | **verify-on-HW** | `PTPIPTransport.swift:782-838` |
| poll() timeout | 10,000 ms per wait | **verify-on-HW** | `PTPIPTransport.swift:591` |
| Cumulative wait cap | 30 s | **verify-on-HW** | `PTPIPTransport.swift:949-950` |

### 2.3 OpenSession and CloseSession

**OpenSession**

- Sent with TransactionID 0, p1 = 1 (session ID) and DataPhase 1. **verify-on-HW**
  `NativeCameraSession.swift:1404-1414`
- Both 0x2001 OK and 0x201E SessionAlreadyOpen count as success. **verify-on-HW**
  `NativeCameraSession.swift:1404-1414`
- The deadline is 15 s on Wi-Fi and 180 s on USB. **verify-on-HW**
  `NativeCameraSession.swift:1404-1409`
- If session establishment fails after OpenSession succeeded, OpenCine sends CloseSession before
  tearing down. **verify-on-HW** `NativeCameraSession.swift:198-201`

**CloseSession (0x1003)**

- Sent on Wi-Fi shutdown before the sockets close, with a 2 s deadline. **verify-on-HW**
  `NativeCameraSession.swift:282`
- **Why it matters.** Without CloseSession, a ZR keeps its single initiator slot until its own
  keep-alive expires, which takes 30 s or more. A reconnect inside that window could wedge the
  body until its battery was pulled. **confirmed** (field reports) `NativeCameraSession.swift:258-285`
- **The fix is unproven.** That sending CloseSession avoids the wedge is OpenCine's remedy, still
  tagged unverified. **verify-on-HW** `NativeCameraSession.swift:258-285`

### 2.4 One initiator at a time

The body serves exactly one initiator.

- **Do not open a second command socket while OpenSession is pending.** OpenCine forbids it for a
  one-initiator body (audit H4). This is a code-audit finding, not a recorded body run.
  **verify-on-HW** `NativeCameraSession.swift:187-193`
- **Cancelling an establishment** must therefore interrupt its sockets, not only drop the task.
  **verify-on-HW** `PTPIPTransport.swift:652-667`
- **Phone-to-phone takeover.** When a second device opens a session, the body drops the first
  device's link. **verify-on-HW** `NikonIntegration.swift:79-93`, `NikonLiveViewPump.swift:35-37`
- **Two phones fighting** to re-take one session wedged the PTP stack. **confirmed**
  `NikonIntegration.swift:79-93`
  - In physical runs C9/C10 a ZR refused every session for about 14 minutes.
  - In hardware pass 4.1 a ZR hung until its battery was pulled.
- **Ask before recovering.** OpenCine asks presence 3 times, 1 s apart, before its first recovery
  attempt. OpenCine tuning. **verify-on-HW** `NikonIntegration.swift:79-93`

### 2.5 Busy and retry policy

- **InitFail reason 2 (busy)** means another initiator holds the camera. OpenCine reports it as
  "held elsewhere". **verify-on-HW** `NikonIntegration.swift:521`
  - Busy is never retried in place, and nothing is retried when the user asked to pair.
    **verify-on-HW** `NativeCameraSession.swift:206-250`
  - The single slower busy retry lives in the app's `Sources/ZRRemote/CameraController.swift`
    (lines 462, 584, 828, 1368), not in OpenCine. Its delay is not documented in OpenCine.
    **verify-on-HW** `NativeCameraSession.swift:206-250`
- **Right after joining the camera's own access point**, the ZR's PTP-IP endpoint can lag, and an
  immediate retry clears it. **verify-on-HW** `NativeCameraSession.swift:206-250`
- **Fake behaviour.** The fake answers InitFail(2) while another connection is active.
  **verify-on-HW** (fake-only) `Tools/fake_zr.py:455-459`

### 2.6 In-flight transactions

- **Transactions are strictly serial.** A FIFO gate lets one transaction run at a time on the
  command socket. **verify-on-HW** `PTPIPTransport.swift:368`, `PTPIPTransport.swift:516-586`
- **Never abandon a transaction mid-flight.** Cancelling one mid-transaction killed the session
  (owner report, 2026-10-29). A started transaction must run to its response.
  **confirmed** `PTPIPTransport.swift:426-437`
- **Deadlines measure idle time**, meaning no bytes received for the deadline period. There is a
  hard ceiling of 4× the deadline in total elapsed time. On a breach the command socket is closed;
  the check runs every 250 ms. OpenCine tuning. **verify-on-HW** `PTPIPTransport.swift:19-22`,
  `PTPIPTransport.swift:375-412`
- **The default command deadline** is 15 s. OpenCine tuning. **verify-on-HW**
  `NativeCameraSession.swift:1681-1685`

### 2.7 Discovery, wake and liveness

**Scanning and probing**

- **Never send Init bytes at a camera that may be pairing.** An InitCommandRequest sent at a body
  in pairing mode knocks it out of pairing ("found the hard way"). **confirmed**
  `PTPIPTransport.swift:198-209`
- **Port scans connect and close only.** A bare TCP connect/close on 15740 sends no PTP bytes.
  That this leaves a pairing body undisturbed is OpenCine's assumption. **verify-on-HW**
  `PTPIPTransport.swift:198-209`
- **Name probe.** It sends Init only, with a default timeout of 1000 ms. An InitFail reply yields
  the placeholder name "PTP-IP Camera". **verify-on-HW** `PTPIPTransport.swift:297-334`
- **Wi-Fi power save.** The ZR answers 1.0–1.2 s late when its Wi-Fi is in power save (hardware
  pass 2026-08-04). **confirmed** `InfrastructureDiscovery.swift:201`
- **Infrastructure discovery timings** (OpenCine tuning). **verify-on-HW**
  - Directed probes: 3 × 2000 ms. `InfrastructureDiscovery.swift:204-207`
  - Blind sweep: 1500 ms per host, 48 hosts at a time. `InfrastructureDiscovery.swift:209-211`
  - Identify: 2000 ms. `InfrastructureDiscovery.swift:213`
  - Two passes. `InfrastructureDiscovery.swift:215`

**Liveness and wake**

- **Liveness dial.** OpenCine dials the camera IP on port 15741 with a 1500 ms budget (HW-measured).
  A refusal counts as "host is up". **confirmed** `PosixNikonDialer.swift:27-31`
  - Port 15741 is OpenCine's own app-presence port, not a camera service. The dial only tests IP
    reachability. **verify-on-HW** `NikonMonitorRelayWire.swift:85-92`
- **Wake is needed after idle.** The first saved-camera connects after 30 minutes idle failed
  (physical run 2026-10-18). **confirmed** `NikonBodyWake.swift:26-33`
- **EHOSTDOWN** lasted about 20 s on fw 1.11 (hardware pass 2026-10-25). **confirmed**
  `NikonBodyWake.swift:26-33`
- **Wake sequence.** Up to 10 dials, 500 ms apart, each with a 2000 ms slot. OpenCine tuning.
  **verify-on-HW** `NikonBodyWake.swift:26-33`
- **Which errors deserve a wake.** EHOSTUNREACH, EHOSTDOWN, ENETUNREACH, ETIMEDOUT and ETIME do;
  ECONNREFUSED does not, because a refusal means the host is up. **verify-on-HW**
  `PTPIPTransport.swift:180-193`

### 2.8 Keep-alive and recovery (OpenCine tuning)

| Behaviour | Value | Status | Source |
|---|---|---|---|
| Idle keep-alive | DeviceReady (0x90C8) every 10 s; 3 consecutive failures start recovery | **verify-on-HW** | `NikonMonitorRuntime.swift:417-453`, `NativeCameraSession.swift:1352-1362` |
| Recovery attempts | 30 s each, 180 s total | **verify-on-HW** | `NikonSessionRecovery.swift:3-10` |
| Reconnect backoff | base 1 s, ×2 each time, max 8 s, jitter 0.3 | **verify-on-HW** | `NikonMonitorRuntime.swift:298-299` |
| Live view never starts | 3 times in a row → recovery | **verify-on-HW** | `NikonMonitorRuntime.swift:360-363` |
| Stall escalation | after 3 stalls | **verify-on-HW** | `NikonMonitorRuntime.swift:374-376` |
| Healthy link | a good frame more than 30 s after start | **verify-on-HW** | `NikonMonitorRuntime.swift:340` |
| Event-socket read timeout | benign; read again | **verify-on-HW** | `NikonMonitorRuntime.swift:476-477` |
| Phase budgets | join Wi-Fi 45 s, discover 40 s, handshake 60 s (USB 120 s), prepare live view 40 s, USB session open 120 s | **verify-on-HW** | `CameraConnectionTimeout.swift:14-36` |

---

## 3. Pairing and app-control

### 3.1 Ops

| Op | Name | Params / data | Status | Source |
|---|---|---|---|---|
| 0x952B | GetPairingInfo | No params. Data-in holds the challenge/PIN. | **verify-on-HW** | `PTPOperation.swift:49-52` |
| 0x935A | ConfirmPairing | p1 = 0x2001 | **verify-on-HW** | `PTPOperation.swift:49-52` |
| 0x9435 | ChangeApplicationMode | p1 = 1 (smart-device control) | **verify-on-HW** | `PTPOperation.swift:49-52` |
| 0x90C2 | ChangeCameraMode | p1 = 0 PC-camera mode, 1 remote mode | **verify-on-HW** | `PTPOperation.swift:53-56` |

OpenCine tags all three pairing ops "ZR-only · verify-on-HW". **verify-on-HW** `PTPOperation.swift:49-52`

### 3.2 Establishment sequence as OpenCine runs it

| # | Step | Condition | Status | Source |
|---|---|---|---|---|
| 1 | GetDeviceInfo probe, 8 s deadline | USB only (section 16) | **verify-on-HW** | `NativeCameraSession.swift:1364-1400` |
| 2 | OpenSession(TID 0, p1 1) | always | **verify-on-HW** | `NativeCameraSession.swift:1404-1414` |
| 3 | GetDeviceInfo probe, used to decide the pairing policy | always | **verify-on-HW** | `NativeCameraSession.swift:1420-1426` |
| 4 | GetPairingInfo poll, then operator approval, then ConfirmPairing(0x2001) | Wi-Fi, pairing requested, pairing supported | **verify-on-HW** | `NativeCameraSession.swift:1575-1618` |
| 5 | ChangeApplicationMode(1) | Gen 2/3. Gen 1 writes ApplicationMode instead (3.4). | **verify-on-HW** | `NativeCameraSession.swift:1620-1640` |
| 6 | ChangeCameraMode(1) | USB, and only if step 5 was not OK | **confirmed** | `NativeCameraSession.swift:1473-1484` (send at line 1479) |
| 7 | Fail with "saved profile required" | Wi-Fi, not pairing, and step 5 was not OK | **verify-on-HW** | `NativeCameraSession.swift:1491` |
| 8 | Full GetDeviceInfo | always | **verify-on-HW** | `NativeCameraSession.swift:1500-1504` |
| 9 | GetVendorCodes(0x0D) | Gen 3 (section 8) | **verify-on-HW** | `NativeCameraSession.swift:1510-1520` |

- **Why step 3 exists.** Sending a pairing op to a Z 5 made the body show a wireless error (#292).
  The policy is gated on the advertised op list. **confirmed** (Z 5) `NativeCameraSession.swift:1420-1424`
- **Diagnostic read.** After establishment OpenCine reads 0xD0A4 through GetDevicePropValueEx and
  logs the u32 result. **verify-on-HW** `NativeCameraSession.swift:1642-1659`
  - This conflicts with the Ex-op rule in section 9; see the appendix.
- **A second, scripted order exists** in the handshake helper: OpenSession, GetPairingInfo,
  ConfirmPairing(0x2001), ChangeApplicationMode(1), GetDevicePropValueEx(0xD0A4), then GetDeviceInfo.
  This order has no DeviceInfo probe before pairing. Which order a real ZR requires is unknown.
  **verify-on-HW** `PTPIPHandshake.swift:342-409`

### 3.3 Challenge and PIN

- **Polling.** GetPairingInfo is polled up to 10 times, 250 ms apart. OpenCine tuning.
  **verify-on-HW** `NativeCameraSession.swift:1575-1618`
- **When to prompt.** The operator is prompted once a poll returns OK with a non-empty payload.
  **verify-on-HW** `PTPIPHandshake.swift:320-327`
- **The PIN encoding is unknown.** OpenCine's parser tries, in order: ASCII, UTF-16 LE and BE,
  length-prefixed digits, length-prefixed BCD, length-prefixed number, a bare number, and bare BCD.
  **verify-on-HW** `PTPIPHandshake.swift:47-176`
- **The fake sends ASCII "4821".** **verify-on-HW** (fake-only) `Tools/fake_zr.py:491-495`,
  `Tools/fake_zr.py:682`
- **A saved profile is accepted** when ChangeApplicationMode(1) returns OK; no new pairing is
  needed. **verify-on-HW** `PTPIPHandshake.swift:303-309`

**Unknown on a real ZR**

- What GetPairingInfo returns on an already-paired body.
- What ChangeApplicationMode returns on an unpaired body.
- What the fake does instead. **verify-on-HW** (fake-only) `Tools/fake_zr.py:491-505`
  - GetPairingInfo on a paired body returns 0xA004.
  - ChangeApplicationMode before confirmation returns 0xA004.
  - ConfirmPairing returns OK, and the "operator" approves after a delay.

### 3.4 Capability gating and generations

- **App mode via op.** ChangeApplicationMode is used when the DeviceInfo op list is unknown or
  contains 0x9435. **verify-on-HW** `ZCameraCapabilityProfile.swift:48-52`
- **Pairing supported.** Pairing is attempted when the op list is unknown or contains 0x952B. This
  has not been checked against a Z 5. **verify-on-HW** `ZCameraCapabilityProfile.swift:54-62`
- **Gen 1 app mode** (Z5/Z6/Z7/Z50). There is no 0x9435; instead write 0xD1F0 ApplicationMode as
  UINT8 1 using SetDevicePropValue 0x1016. Not checked on a Z 5. **verify-on-HW**
  `NativeCameraSession.swift:1620-1640`
- **USB never advertises the pairing ops**, so no pairing happens over USB. **verify-on-HW**
  `NativeCameraSession.swift:1458-1461`, `ZCameraCapabilityProfile.swift:18-20`

### 3.5 ChangeCameraMode on USB

- **On the wire.** The ZR over USB boots in PC-camera mode and refuses app control until
  ChangeCameraMode(1) puts it in remote mode. Wi-Fi smart-device sessions arrive already trusted.
  **verify-on-HW** `PTPOperation.swift:53-56`
- **Hardware result.** The USB fallback carries a dated note: "ZR over USB-C, 2026-07-17 – connects,
  streams, full metadata". The body stays on its "Connected to computer" screen. **confirmed**
  `NativeCameraSession.swift:1473-1484`
  - OpenCine still writes this note inside a verify-on-HW tag. The tag disagrees with the dated
    result; this document follows the dated result.
- **Remote mode locks the body's dials**, so OpenCine avoids it except as the USB fallback.
  **verify-on-HW** `NativeCameraSession.swift:561-564`
  - The stills bootstrap writes remote = false. **verify-on-HW** `NikonPropertyBootstrap.swift:79-83`

---

## 4. Transactions

### 4.1 Data phase

| DataPhase value | Meaning | Status | Source |
|---|---|---|---|
| 1 | No data phase. The comment adds "or a data-in operation accepted by the ZR". | **verify-on-HW** | `PTPOperation.swift:4-14` |
| 2 | Data-out (host to camera) | **verify-on-HW** | `PTPOperation.swift:4-14` |
| 3 | Data-in (camera to host) | **verify-on-HW** | `PTPOperation.swift:4-14` |

- OpenCine sends 3 for every read, 2 for writes, and 1 for no-data ops including OpenSession.
  **verify-on-HW** `PTPOperation.swift:4-14`
- Whether the ZR also accepts 1 for a read is suggested by the comment but never exercised.

### 4.2 Sequences

| Kind | Host sends | Camera sends | Status | Source |
|---|---|---|---|---|
| No data | OperationRequest | OperationResponse | **verify-on-HW** | `PTPIPTransport.swift:438-458` |
| Data-out | OperationRequest, then StartData(TID, u64 total), then one EndData carrying the whole payload | OperationResponse | **verify-on-HW** | `PTPIPTransport.swift:438-458` |
| Data-in | OperationRequest | StartData, then zero or more Data packets, then EndData, then OperationResponse | **verify-on-HW** | `PTPIPTransaction.swift:23-37` |

- **Data-out is never split.** OpenCine never chunks it into Data packets. The ZR's largest
  accepted single EndData is unknown, but all OpenCine writes are small property values.
  **verify-on-HW** `PTPIPTransport.swift:438-458`
- **Fake data-in** is StartData plus a single EndData, with no Data packets.
  **verify-on-HW** (fake-only) `Tools/fake_zr.py:397-399`
- **Media reads** use 4 MiB chunks. OpenCine tuning. **verify-on-HW**
  `PTPObjectTransfer.swift:113-114`

### 4.3 Transaction IDs

- **Counter.** The transport counter starts at 1 and increments on each automatically assigned TID.
  **verify-on-HW** `PTPIPTransport.swift:53`, `PTPIPTransport.swift:415-418`
- **OpenSession uses TID 0** and does not advance the counter. **verify-on-HW**
  `PTPIPTransport.swift:415-418`
- **USB follows the same rule.** **verify-on-HW** `USBCameraTransport.swift:603-614`,
  `Sources/ZRRemote/MacUSBCameraTransport.swift:242`
- **Never send TID 0 inside a USB session that ImageCaptureCore already holds.** It desynced the
  session (#254). **confirmed** `NativeCameraSession.swift:1385-1387`

---

## 5. Operation codes

Data direction: **in** means camera to host, **out** means host to camera, and **–** means no data phase.

### 5.1 Session and device

| Code | Name | Params | Data | Notes | Status | Source |
|---|---|---|---|---|---|---|
| 0x1001 | GetDeviceInfo | – | in | Section 8 | **verify-on-HW** | `PTPOperation.swift:21-102` |
| 0x1002 | OpenSession | p1 = 1 | – | TID 0 | **verify-on-HW** | `NativeCameraSession.swift:1404-1414` |
| 0x1003 | CloseSession | – | – | Wi-Fi only | **verify-on-HW** | `NativeCameraSession.swift:282` |
| 0x90C8 | DeviceReady | – | – | Readiness poll and idle keep-alive | **verify-on-HW** | `PTPOperation.swift:21-102` |
| 0x90C7 | GetEvent | – | in | Defined; OpenCine never calls it | **verify-on-HW** | `PTPOperation.swift:21-102` |
| 0x941C | GetEventEx | p1 = 0 | in | Section 7 | **verify-on-HW** | `NativeCameraSession.swift:297-313` |

### 5.2 Storage and objects

| Code | Name | Params | Data | Notes | Status | Source |
|---|---|---|---|---|---|---|
| 0x1004 | GetStorageIDs | – | in | Returns placeholder IDs on ZR (12) | **confirmed** | `PTPOperation.swift:40-42` |
| 0x9209 | GetVendorStorageIDs | – | in | Preferred on ZR (12) | **verify-on-HW** | `NativeCameraSession.swift:926-932` |
| 0x1005 | GetStorageInfo | p1 storageID | in | Section 12 | **verify-on-HW** | `PTPOperation.swift:439-482` |
| 0x1007 | GetObjectHandles | p1 storage, p2 format (0 = all), p3 association (0) | in | | **verify-on-HW** | `PTPOperation.swift:21-102` |
| 0x1008 | GetObjectInfo | p1 handle | in | | **verify-on-HW** | `PTPOperation.swift:534-597` |
| 0x100A | GetThumb | p1 handle | in | | **verify-on-HW** | `PTPOperation.swift:21-102` |
| 0x100B | DeleteObject | p1 handle | – | Refused for protected objects | **verify-on-HW** | `PTPOperation.swift:34` |
| 0x101B | GetPartialObject | p1 handle, p2 offset, p3 max bytes | in | 32-bit offsets | **verify-on-HW** | `PTPOperation.swift:21-102` |
| 0x9421 | GetObjectSize | p1 handle | in (u64 LE) | | **verify-on-HW** | `PTPOperation.swift:43`, `PTPObjectTransfer.swift:3-6` |
| 0x9431 | GetPartialObjectEx | p1 handle, p2/p3 offset low/high, p4/p5 max low/high | in | 64-bit offsets | **verify-on-HW** | `PTPOperation.swift:46` |
| 0x9803 | GetObjectPropValue | p1 handle, p2 prop | in | Rating is 0xDC8A, UINT16 0/1/25/50/75/100 | **verify-on-HW** | `NativeCameraSession.swift:1304-1350` |
| 0x9804 | SetObjectPropValue | p1 handle, p2 prop | out | | **verify-on-HW** | `NativeCameraSession.swift:1304-1350` |

ZR movie object-format codes and clips of 4 GiB or more are unverified. **verify-on-HW**
`PTPOperation.swift:28`

### 5.3 Pairing and mode

See section 3.1.

### 5.4 Properties and vendor discovery

| Code | Name | Params | Data | Notes | Status | Source |
|---|---|---|---|---|---|---|
| 0x1014 | GetDevicePropDesc | p1 2-byte code | in | Section 9 | **verify-on-HW** | `PTPOperation.swift:21-102` |
| 0x1015 | GetDevicePropValue | p1 2-byte code | in | | **verify-on-HW** | `NativeCameraSession.swift:473-522` |
| 0x1016 | SetDevicePropValue | p1 2-byte code | out | | **verify-on-HW** | `NativeCameraSession.swift:473-522` |
| 0x943A | GetDevicePropDescEx | p1 code (u32) | in | Gen 3 | **verify-on-HW** | `NativeCameraSession.swift:728-739` |
| 0x943B | GetDevicePropValueEx | p1 code (u32) | in | Gen 3 | **verify-on-HW** | `NativeCameraSession.swift:473-522` |
| 0x943C | SetDevicePropValueEx | p1 code (u32) | out | Gen 3 | **verify-on-HW** | `NativeCameraSession.swift:473-522` |
| 0x90CA | GetVendorPropCodes | – | in (u16 list) | Gen 1/2 | **verify-on-HW** | `ZCameraCapabilityProfile.swift:84-85` |
| 0x9439 | GetVendorCodes | p1 = 0x0D | in (u32 list) | Gen 3 | **verify-on-HW** | `ZCameraCapabilityProfile.swift:84-85` |

### 5.5 Capture

| Code | Name | Params | Data | Notes | Status | Source |
|---|---|---|---|---|---|---|
| 0x9207 | InitiateCaptureRecInMedia | p1 capture sort, p2 = 0 | – | 0xFFFFFFFE = autofocus then release; 0xFFFFFFFF = release without AF | **verify-on-HW** | `StillCapture.swift:142-149`, `NativeCameraSession.swift:358-363` |
| 0x100E | InitiateCapture | – | – | Fallback when 0x9207 is not advertised | **verify-on-HW** | `ZCameraCapabilityProfile.swift:41-46` |
| 0x90C0 | InitiateCaptureRecInSdram | – | – | In the Gen 1 fallback list; unused | **verify-on-HW** | `ZCameraCapabilityProfile.swift:94-97` |
| 0x90CB | AfAndCaptureRecInSdram | – | – | In the Gen 1 fallback list; unused | **verify-on-HW** | `ZCameraCapabilityProfile.swift:94-97` |
| 0x920C | TerminateCapture | p1 = 0, p2 = 0 | – | Ends a bulb or long capture | **verify-on-HW** | `NativeCameraSession.swift:386-388` |
| 0x9445 | Open capture start | | | Interval / focus-shift | **verify-on-HW** | `PTPOperation.swift:80` |
| 0x9446 | Open capture stop | | | | **verify-on-HW** | `PTPOperation.swift:82` |
| 0x9447 | Open capture info | | in | | **verify-on-HW** | `PTPOperation.swift:84` |

### 5.6 Live view, recording and focus

| Code | Name | Params | Data | Notes | Status | Source |
|---|---|---|---|---|---|---|
| 0x9201 | StartLiveView | – | – | Section 11 | **verify-on-HW** | `NativeCameraSession.swift:315-333` |
| 0x9202 | EndLiveView | – | – | Best effort | **verify-on-HW** | `NativeCameraSession.swift:315-333` |
| 0x9428 | GetLiveViewImageEx | – | in | Header plus JPEG | **verify-on-HW** | `PTPOperation.swift:21-102` |
| 0x920A | StartMovieRecInCard | – | – | Section 13 | **verify-on-HW** | `NikonCameraSession.swift:162` |
| 0x920B | EndMovieRec | – | – | | **verify-on-HW** | `NikonCameraSession.swift:187` |
| 0x9205 | ChangeAfArea | p1 x, p2 y | – | Coordinates in the header's whole-image space | **verify-on-HW** | `NativeCameraSession.swift:524-559` |
| 0x90C1 | AfDrive | – | – | Completion via DeviceReady | **verify-on-HW** | `NativeCameraSession.swift:588-609` |
| 0x9206 | AfDriveCancel | – | – | Also aborts MF drive | **verify-on-HW** | `NativeCameraSession.swift:619-680` |
| 0x9204 | MfDrive | p1 1 = toward near, 2 = toward infinity; p2 pulses 1–32767 | – | Completion via DeviceReady | **verify-on-HW** | `NativeCameraSession.swift:625-630` |
| 0x9425 | EndTracking | | – | Tagged ZR-only | **verify-on-HW** | `PTPOperation.swift:97` |
| 0x9426 | ChangeAELock | | | Defined; unused | **verify-on-HW** | `PTPOperation.swift:21-102` |
| 0x9203 | (no name) | | | Appears only in the Gen 1 fallback op list | **verify-on-HW** | `ZCameraCapabilityProfile.swift:94-97` |

### 5.7 Generations

The generation is decided from the DeviceInfo op list, with the model name as a fallback.
**verify-on-HW** `ZCameraCapabilityProfile.swift:6-20`, `ZCameraCapabilityProfile.swift:153-161`

| Generation | Bodies | Distinguishing ops | Status | Source |
|---|---|---|---|---|
| Gen 1 | Z5, Z6, Z7, Z50 | 0x90CA; app mode via property 0xD1F0; no Ex ops | **verify-on-HW** | `ZCameraCapabilityProfile.swift:6-20` |
| Gen 2 | Z6II, Z7II, Zfc, Z30 | adds 0x9435; still 0x90CA; no Ex ops | **verify-on-HW** | `ZCameraCapabilityProfile.swift:6-20` |
| Gen 3 | Z8, Z9, Z6III, Zf, Z5II, Z50II, **ZR** | 0x9439, Ex ops 0x943A–0x943C, open capture 0x9445–0x9447 | **verify-on-HW** | `ZCameraCapabilityProfile.swift:6-20` |

- **Advertised by every generation:** 0x9428, 0x941C, 0x90C8, 0x90C2 and 0x9207. **verify-on-HW**
  `ZCameraCapabilityProfile.swift:6-20`
- **Gen 1 fallback list.** When DeviceInfo is unavailable OpenCine assumes: 0x90CA, 0x90C2,
  0x9201, 0x9202, 0x9203, 0x9428, 0x90C7, 0x941C, 0x90C8, 0x100E, 0x9207, 0x90C0, 0x90CB and
  0x920C. **verify-on-HW** `ZCameraCapabilityProfile.swift:94-97`

---

## 6. Response codes

| Code | OpenCine name | Meaning / handling | Status | Source |
|---|---|---|---|---|
| 0x2001 | OK | success | **verify-on-HW** | `PTPOperation.swift:253-285` |
| 0x2019 | DeviceBusy | Transient. Retry after DeviceReady (section 14). | **verify-on-HW** | `PTPOperation.swift:253-285` |
| 0x201E | SessionAlreadyOpen | Success for OpenSession; common on USB | **verify-on-HW** | `PTPOperation.swift:253-285` |
| 0x2013 | "AccessDenied" | Probably mislabelled (see below) | **verify-on-HW** | `PTPOperation.swift:261` |
| 0xA001 | HardwareError | | **verify-on-HW** | `PTPOperation.swift:253-285` |
| 0xA002 | OutOfFocus | AfDrive failed (reported by DeviceReady) | **verify-on-HW** | `NativeCameraSession.swift:588-609` |
| 0xA003 | ChangeCameraModeFailed | | **verify-on-HW** | `PTPOperation.swift:253-285` |
| 0xA004 | InvalidStatus | State refuses the op | **verify-on-HW** | `PTPOperation.swift:253-285` |
| 0xA008 | ShutterSpeedBulb | | **verify-on-HW** | `PTPOperation.swift:253-285` |
| 0xA00A | CameraModeNotAdjustFnumber | | **verify-on-HW** | `PTPOperation.swift:253-285` |
| 0xA00B | NotLiveView | Focus op outside live view | **verify-on-HW** | `PTPOperation.swift:253-285` |
| 0xA00C | MfDriveStepEnd | MF drive reached end of travel | **verify-on-HW** | `NativeCameraSession.swift:619-680` |
| 0xA00E | MfDriveStepInsufficiency | MF step too small to move the lens | **verify-on-HW** | `NativeCameraSession.swift:619-680` |
| 0xA00F | NoFullHDPresent | | **verify-on-HW** | `PTPOperation.swift:253-285` |
| 0xA021 | StoreError | | **verify-on-HW** | `PTPOperation.swift:253-285` |
| 0xA022 | StoreUnformatted | | **verify-on-HW** | `PTPOperation.swift:253-285` |
| 0xA200 | BulbReleaseBusy | Still capture: shutter is open (bulb) | **verify-on-HW** | `StillCapture.swift:253-261` |
| 0xA201 | SilentReleaseBusy | Still capture in progress | **verify-on-HW** | `StillCapture.swift:253-261` |
| 0xA202 | MovieFrameReleaseBusy | Still capture in progress | **verify-on-HW** | `StillCapture.swift:253-261` |
| 0xA204 | ShutterSpeedTime | | **verify-on-HW** | `PTPOperation.swift:253-285` |

Response codes that only the fake emits:

| Code | Name | Status | Source |
|---|---|---|---|
| 0x2005 | OperationNotSupported | **verify-on-HW** (fake-only) | `Tools/fake_zr.py:43`, `Tools/fake_zr.py:617` |
| 0x2008 | InvalidStorageID | **verify-on-HW** (fake-only) | `Tools/fake_zr.py:611` |
| 0x200A | DevicePropNotSupported | **verify-on-HW** (fake-only) | `Tools/fake_zr.py:44`, `Tools/fake_zr.py:515` |
| 0x201C | InvalidDevicePropValue | **verify-on-HW** (fake-only) | `Tools/fake_zr.py:535` |

**The 0x2013 conflict**

- OpenCine names 0x2013 "AccessDenied". Its focus comments say "Access_Denied (AF still
  settling)" is a transient refusal. **verify-on-HW** `PTPOperation.swift:261`,
  `PTPOperation.swift:303-306`
- Nothing in OpenCineNikon compares a response against that name. The refusal-retry logic treats
  any non-OK refusal as transient. **verify-on-HW** `PTPOperation.swift:317-357`
- The fake's other codes (0x2005, 0x2008, 0x200A, 0x201C) follow standard PTP numbering. In that
  numbering, as also written in Viewfinder's own `Sources/ViewfinderPTP/PTPCodes.swift:74-76`,
  0x2013 is StoreNotAvailable and 0x200F is AccessDenied. That makes OpenCine's label the outlier.
  **verify-on-HW** `Tools/fake_zr.py:41-48`
- OpenCine elsewhere describes a GetStorageInfo refusal as "Store_Not_Available" without giving
  its code. **confirmed** `NativeCameraSession.swift:825`
- **Implementer rule.** Match responses by hex value, never by OpenCine's labels. Treat both
  0x200F and 0x2013 as possible "refused in this state" answers until a hardware log settles it.

---

## 7. Events

### 7.1 Event codes

| Code | Name | Params | Meaning | Status | Source |
|---|---|---|---|---|---|
| 0x4002 | ObjectAdded | p1 handle | One per file written; RAW+JPEG gives two | **verify-on-HW** | `PTPEvent.swift:7-21` |
| 0x4006 | DevicePropChanged | p1 property code | Re-read that property | **verify-on-HW** | `PTPEvent.swift:7-21` |
| 0x400A | (store full) | | Named only in a comment; not decoded | **verify-on-HW** | `NativeCameraSession.swift:289` |
| 0x400D | CaptureComplete | | | **verify-on-HW** | `PTPEvent.swift:7-21` |
| 0xC105 | MovieRecordInterrupted | p1 raw error code | Recording is now in standby. The error table is unpublished and must not be guessed. | **verify-on-HW** | `PTPEvent.swift:71-77` |
| 0xC108 | MovieRecordComplete | | Recording is now in standby | **verify-on-HW** | `PTPEvent.swift:89-100` |
| 0xC10A | MovieRecordStarted | | Recording is now active | **verify-on-HW** | `PTPEvent.swift:89-100` |

- **The fake's C105 parameter.** The fake sends 0xC105 with p1 = 0x0A to mean "card full".
  **verify-on-HW** (fake-only) `Tools/fake_zr.py:717-719`

### 7.2 Two delivery channels (contradiction)

OpenCine gives two accounts of how events arrive.

- **Account 1: the GetEventEx queue.** Capture events fired by the body, and 0x4006, arrive only
  through the GetEventEx queue and not on the event socket. The same is true of libgphoto2, and
  every UI mode therefore polls the queue (#268). **verify-on-HW** `PTPEvent.swift:177-187`
- **Account 2: the event socket.** The ZR pushes 0xC10A, 0xC108, 0x4006 and 0x400A on the event
  socket. An event socket nobody reads backs up the camera's send buffer and can stall or drop the
  session. **verify-on-HW** `NativeCameraSession.swift:287-292`
- **The fake** pushes everything on the socket and returns an empty GetEventEx. **verify-on-HW**
  (fake-only) `Tools/fake_zr.py:302-309`, `Tools/fake_zr.py:602-604`

**Implementer rule.** Do both. Read the event socket continuously so it never backs up, and also
poll GetEventEx. Treat events from either channel the same way and de-duplicate them. Which event
arrives on which channel is unknown on the ZR.

### 7.3 GetEventEx (0x941C)

- **Request.** p1 = 0 with a data-in phase. The comment says a read with p1 = 0 also clears the
  queue. **verify-on-HW** `NativeCameraSession.swift:297-313`
- **Response layout.** **verify-on-HW** `PTPEvent.swift:177-214`
  - count u32
  - then `count` entries, each made of:
    - code u16
    - nParams u16
    - nParams × u32
  - There is no TransactionID per entry.
  - OpenCine refuses more than 2048 entries as garbage.
- **Poll cadence** (OpenCine tuning). **verify-on-HW** `LiveViewPollPacing.swift:13-58`
  - Polled every 4 live-view frames, multiplied by a factor set by round-trip time ÷ frame period.
  - The factor is 1 below 0.5, 2 below 1, 3 below 2, and otherwise 5.
- **Property round-robin** (OpenCine tuning). **verify-on-HW** `PTPEvent.swift:112-136`
  - Property refreshes run in batches of 4.
  - The stride is every 8 frames when idle, or every 2 frames when a 0x4006 has flagged properties.
  - A full sweep takes about 20 s.

---

## 8. DeviceInfo, vendor codes and support determination

### 8.1 DeviceInfo dataset (0x1001, data-in)

Fields appear in this order. **verify-on-HW** `PTPDeviceInfo.swift:5-22`

| # | Field | Encoding |
|---|---|---|
| 1 | StandardVersion | u16 |
| 2 | VendorExtensionID | u32 |
| 3 | VendorExtensionVersion | u16 |
| 4 | VendorExtensionDesc | PTP string |
| 5 | FunctionalMode | u16 |
| 6 | OperationsSupported | u16 array |
| 7 | EventsSupported | u16 array |
| 8 | DevicePropertiesSupported | u16 array |
| 9 | CaptureFormats | u16 array |
| 10 | ImageFormats | u16 array |
| 11–14 | Manufacturer, Model, DeviceVersion, SerialNumber | PTP strings |

- **Array encoding.** A u32 element count, then that many u16 values. **verify-on-HW**
  `PTPDeviceInfo.swift:5-22`
- **PTP string encoding.** A u8 character count that includes the NUL terminator, then that many
  UTF-16LE units. A count of 0 means an empty string. **verify-on-HW** `PTPDeviceInfo.swift:140-162`
- **Vendor properties are missing from DeviceInfo.** Nikon vendor properties (0xDxxx and the
  4-byte 0x0001_Dxxx codes) never appear in the DeviceInfo property list. **verify-on-HW**
  `NativeCameraSession.swift:48-55`
- **The fake's DeviceInfo** reports StandardVersion 100 and VendorExtensionID 0x0A.
  **verify-on-HW** (fake-only) `Tools/fake_zr.py:316-318`

### 8.2 Vendor property list

| Op | Generation | Response layout | Status | Source |
|---|---|---|---|---|
| 0x9439 GetVendorCodes, p1 = 0x0D | Gen 3 (ZR) | u32 count, then u32 codes (both 0xDxxx and 0x0001_Dxxx forms) | **verify-on-HW** | `ZCameraCapabilityProfile.swift:193-219` |
| 0x90CA GetVendorPropCodes | Gen 1/2 | u32 count, then u16 codes | **verify-on-HW** | `ZCameraCapabilityProfile.swift:193-219` |

- **Sanity check.** A list with fewer than 8 codes is treated as garbled and discarded.
  OpenCine tuning. **verify-on-HW** `ZCameraCapabilityProfile.swift:193-219`

### 8.3 Deciding whether a property is supported

OpenCine applies these rules in order. **verify-on-HW** `NativeCameraSession.swift:57-70`

1. **Codes below 0xD000** (standard properties) are supported if they appear in the DeviceInfo
   property list.
2. **Codes at 0xD000 or above** are supported if they appear in the vendor list. A match is
   accepted in either width: the full value, or the value masked to its low 16 bits.
3. **An empty list allows everything**, so a failed discovery does not hide controls.

---

## 9. Property access

### 9.1 Which op for which code (observed matrix)

Nikon properties come in two widths:

- **2-byte codes**: standard 0x5xxx properties and vendor 0xDxxx properties.
- **4-byte codes**: of the form 0x0001_Dxxx, Gen 3 only.

OpenCine's rule is that 2-byte codes use the standard ops and 4-byte codes use the Ex ops.
**verify-on-HW** `NativeCameraSession.swift:473-522`. What has actually been seen:

| Op | Code width | Codes | What happened | Status | Source |
|---|---|---|---|---|---|
| SetDevicePropValueEx 0x943C | 2-byte | 0xD0A0 MovScreenSize, 0xD0AF MovFileType | ZR drops the connection ("observed interoperability behavior") | **confirmed** | `NativeCameraSession.swift:506-509`, `PTPOperation.swift:58-60` |
| GetDevicePropValueEx 0x943B | 2-byte | microphone and grid tiles | ZR answers with an unrecognised response. Stated as observed ZR behaviour, undated. | **confirmed** | `NativeCameraSession.swift:474-477` |
| GetDevicePropValueEx 0x943B | 2-byte | 0xD0A4 | OpenCine still sends this as a diagnostic read; the outcome is not recorded | **verify-on-HW** | `NativeCameraSession.swift:1642-1659`, `PTPIPHandshake.swift:388-394` |
| GetDevicePropDescEx 0x943A | 2-byte | 0xD0A0, 0xD1A9, 0xD23A and other picker properties | OpenCine uses this in its normal path; nothing says whether it was checked | **verify-on-HW** | `NativeCameraSession.swift:728-739`, `NativeCameraSession.swift:776-795` |
| GetDevicePropDesc 0x1014 | 2-byte | string enums (e.g. 0x5003 ImageSize), card-slot properties | Used | **verify-on-HW** | `NativeCameraSession.swift:762-773`, `NativeCameraSession.swift:888-909` |
| Get/SetDevicePropValue 0x1015/0x1016 | 2-byte | every code up to 0xFFFF | The rule | **verify-on-HW** | `NativeCameraSession.swift:473-522` |
| Get/SetDevicePropValueEx 0x943B/0x943C | 4-byte | 0x0001_Dxxx | The rule | **verify-on-HW** | `NativeCameraSession.swift:473-522` |

**Implementer rule**

- **Values.** Read and write by width, following the last two rows. Never send a 2-byte code
  through an Ex value op.
- **Descriptors.** Try the op that matches the code width first. Fall back to the other only if
  that fails, and log both results.
- **Scope of the confirmed failures.** They cover Ex value ops only: the two write codes and the
  read tiles listed above. Nobody has tested whether Ex descriptor ops are safe for 2-byte codes.

### 9.2 DevicePropDesc dataset

| Variant | Header | Then | Status | Source |
|---|---|---|---|---|
| Standard (0x1014) | code u16, DataType u16, GetSet u8 (5 bytes) | factory default, current value, form flag u8, form | **verify-on-HW** | `NikonScalarPropertyDescriptor.swift:29-88` |
| Ex (0x943A) | code u32, DataType u16, GetSet u8 (7 bytes) | same as standard | **verify-on-HW** | `NikonScalarPropertyDescriptor.swift:29-88` |

- **GetSet.** 1 means the property is writable. **verify-on-HW** `NikonScalarPropertyDescriptor.swift:29-88`
- **Form flag.** **verify-on-HW** `NikonScalarPropertyDescriptor.swift:29-88`
  - 0: no form.
  - 1: range, given as min, max and step, each in the data type.
  - 2: enumeration, given as a u16 count followed by that many values.
- **Exact length.** The generic parser requires the dataset to end exactly where the form ends.
  **verify-on-HW** `PTPCameraProperties.swift:1607-1627`
- **Padding quirk.** Some Nikon Ex responses append up to 64 trailing bytes. **verify-on-HW**
  `PTPCameraProperties.swift:818-856`
  - The MovScreenSize enum parser tolerates this. It scans for a 0x02 form byte with a count of at
    most 256.
  - It then checks that each decoded mode is plausible: width 640–8192, height 360–5000, 1–240 fps.
  - An exact fit is preferred.
  - Which body and which property produced the padding is not recorded.

### 9.3 Data types seen

| DataType | Meaning | Status | Source |
|---|---|---|---|
| 0x0002 | UINT8 | **verify-on-HW** | `PTPCameraProperties.swift:1607-1627` |
| 0x0004 | UINT16 | **verify-on-HW** | `PTPCameraProperties.swift:1607-1627` |
| 0x0006 | UINT32 | **verify-on-HW** | `PTPCameraProperties.swift:1607-1627` |
| 0x0008 | UINT64 (MovScreenSize) | **verify-on-HW** | `PTPCameraProperties.swift:818-856` |
| 0xFFFF | String | **verify-on-HW** | `PTPCameraProperties.swift:1635` |

Signed properties also exist: INT8 0xD1B1, INT16 0x5010 and INT32 0x0001_D075. Their DataType
codes are not written down in OpenCine's notes.

### 9.4 String values

- **Value format.** A PTP string: u8 count including the NUL terminator, then UTF-16LE units.
  **verify-on-HW** `PTPCameraProperties.swift:1435-1468`
  - Some bodies instead return a short ASCII string with no count prefix. OpenCine decodes both.
    **verify-on-HW** `PTPCameraProperties.swift:1435-1468`
- **String enum descriptor.** **verify-on-HW** `PTPCameraProperties.swift:1633-1652`
  - Skip the default string and the current string.
  - Expect form byte 0x02.
  - Read a u16 count, then that many strings.
- **The fake** answers 0x1014 with a 2-byte code and 0x943A with a 4-byte code. **verify-on-HW**
  (fake-only) `Tools/fake_zr.py:328-332`, `Tools/fake_zr.py:518-522`

---

## 10. Property catalogue

Code and name rows come from the property enum at `PTPOperation.swift:110-250` unless another
line is given. OpenCine says that most value tables are its own decoding, or are absent from
libgphoto2 ("ZR-only"). It tags them unverified. **verify-on-HW** `PTPOperation.swift:108-109`

### 10.1 Live view and recording format

| Code | Name | Type | Encoding / notes | Status | Source |
|---|---|---|---|---|---|
| 0xD1AC | LiveViewImageSize | UINT8 | OpenCine writes 2 before StartLiveView, using 0x1016 | **verify-on-HW** | `NativeCameraSession.swift:427-432` |
| 0xD1BC | LiveViewImageCompression | UINT8 | OpenCine writes 2 before StartLiveView | **verify-on-HW** | `NativeCameraSession.swift:427-432` |
| 0xD1A4 | LiveViewProhibitionCondition | – | Defined; unused | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD1A6 | LiveViewSelector | UINT8 | 0 = photo, 1 = video | **verify-on-HW** | `StillCapture.swift:3-27` |
| 0xD0A4 | MovieRecProhibitionCondition | u32 | Bitfield; meaning of the bits unknown; diagnostics only | **verify-on-HW** | `NativeCameraSession.swift:1642-1659` |
| 0xD0A0 | MovScreenSize | UINT64 | Width in bits 63–48, height in bits 47–32, frame rate in bits 23–16. Other bits are opaque. | **verify-on-HW** | `PTPCameraProperties.swift:810-816` |
| 0xD0AF | MovFileType | UINT32 | Codec in bits 23–16, bit depth in bits 15–8, container in bits 7–0 | **verify-on-HW** | `PTPCameraProperties.swift:858-864` |
| 0xD0BB | MovieLogOutput | UINT8 | See 10.9 | **confirmed** | `NikonMovieTone.swift:28-99` |

**Reading the rate byte**

- The ZR manual lists 23.976p, 29.97p, 59.94p, 119.88p and 239.76p, and no whole 24, 30, 60, 120
  or 240 fps ([Specifications](https://onlinemanual.nikonimglib.com/zr/en/15-08.html),
  [Frame size and rate](https://onlinemanual.nikonimglib.com/zr/en/19-02.html)). Viewfinder
  reads a rate byte of 24 or 23 as 23.976p, 30 or 29 as 29.97p, and so on. How the body stores
  these rates is **verify-on-HW**: the read-only probe will show the listed values.
- Where a body lists both a whole rate and the one below it at one size, the whole one is shown as
  whole ("24p"). Values at one size that would still read alike show their low 32 bits in hex.
- The simulator stores the whole number (24, 30, 60, 120, 240) and mirrors the manual's per-codec
  table. When the codec changes it moves to a listed pair and announces it. Both are assumed
  behaviour (fake-only), `Tools/fake_zr.py`.

**Writing MovScreenSize**

- Write only a raw value the descriptor advertises, exactly as advertised. An invalid combination
  such as 6K at 60 fps makes the body close the connection. **verify-on-HW**
  `PTPCameraProperties.swift:637-639`
- To change one field, keep every other bit of the current raw value. **verify-on-HW**
  `PTPCameraProperties.swift:1925-1927`

**MovFileType values**

- Codec byte. **verify-on-HW** `PTPCameraProperties.swift:1742-1749`
  - 0x00 H.264
  - 0x01 H.265
  - 0x02 N-RAW
  - 0x10 ProRes 422 HQ
  - 0x11 ProRes RAW HQ
  - 0x31 R3D NE
- Container byte. **verify-on-HW** `PTPCameraProperties.swift:1751-1756`
  - 0 MOV
  - 1 MP4
  - 2 NEV
  - 3 R3D
- H.265 is advertised at two bit depths as two separate enum values (#276). **verify-on-HW**
  `PTPCameraProperties.swift:866-876`

### 10.2 ISO, shutter and aperture (movie)

| Code | Name | Type | Encoding / notes | Status | Source |
|---|---|---|---|---|---|
| 0xD0B5 | ISOControlSensitivity | UINT32 | The ISO actually in use; the authoritative readout | **verify-on-HW** | `PTPCameraProperties.swift:2040-2042` |
| 0xD0B4 | ExposureIndexEx | UINT32 | Stills ISO write | **verify-on-HW** | `PTPCameraProperties.swift:2043-2045` |
| 0xD0AD | MovISOAutoControl | UINT8 | 1 = auto, 0 = manual | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD1AA | MovieExposureIndex | UINT32 | Movie ISO; rejected while the codec is R3D NE | **verify-on-HW** | `PTPOperation.swift:127` |
| 0x0001_D09D | MovieBaseISO | UINT8 | 1 = low base, 2 = high base | **verify-on-HW** | `PTPOperation.swift:129` |
| 0x0001_D09E | MovieISOSensitivity | UINT32 | Dual-base (R3D) ISO. On other codecs it often sticks at the native base (e.g. 800); do not show it as the effective ISO. | **verify-on-HW** | `PTPOperation.swift:131`, `PTPCameraProperties.swift:2046-2055` |
| 0x0001_D074 | MovieShutterMode | UINT8 | 1 = speed, 2 = angle | **verify-on-HW** | `PTPOperation.swift:132` |
| 0x0001_D00F | MovieTVLockSetting | UINT8 | Non-zero = locked; write 0 or 1 | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD1A8 | MovieShutterSpeed | UINT32 | numerator in the high 16 bits, denominator in the low 16 | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0x0001_D075 | MovieShutterAngle | INT32 | degrees × 100 | **verify-on-HW** | `PTPOperation.swift:135` |
| 0xD1A9 | MovieFNumber | UINT16 | f-number × 100; 0xFFFF = no aperture (no lens or no contacts) | **verify-on-HW** | `PTPOperation.swift:110-250` |

- **Shutter circuits.** Writing the speed property while the body is in angle mode, or the reverse,
  silently switches the body's shutter mode. Write only the property for the current mode.
  **verify-on-HW** `PTPCameraProperties.swift:431-441`
- **ISO ladders.** Low base runs 200–3200 and high base 1600–25600, with native ISOs 800 and 6400.
  **verify-on-HW** `ISOPickerPolicy.swift:6-22`
- **ISO rules.** **verify-on-HW** `ISOPickerPolicy.swift:6-22`, `PTPCameraProperties.swift:494-510`
  - Under R3D, ISO cannot change while recording, and Auto ISO has no effect.
  - On other codecs, manual ISO is offered only in M mode.
  - When writing a manual ISO, turn Auto off first.

### 10.3 White balance (movie)

| Code | Name | Type | Encoding / notes | Status | Source |
|---|---|---|---|---|---|
| 0xD23A | MovieWhiteBalance | UINT16 | mode table below | **verify-on-HW** | `PTPCameraProperties.swift:1758-1769` |
| 0xD21A | MovieWBColorTemp | UINT16 | Kelvin, 2500–10000 | **verify-on-HW** | `WhiteBalanceKelvinPolicy.swift:4-37` |
| 0x5005 | WhiteBalance (stills) | UINT16 | same mode table | **verify-on-HW** | `PTPCameraProperties.swift:1758-1769` |

**Mode table.** **verify-on-HW** `PTPCameraProperties.swift:1758-1769`

| Value | Mode |
|---|---|
| 0x0002 | Auto |
| 0x0004 | Sunny |
| 0x0005 | Fluorescent |
| 0x0006 | Incandescent |
| 0x0007 | Flash |
| 0x8010 | Cloudy |
| 0x8011 | Shade |
| 0x8012 | Colour temperature |
| 0x8013 | Preset |
| 0x8016 | Natural auto |

**Rules**

- **Setting a Kelvin value takes two writes.** First set the mode to 0x8012, then write the Kelvin
  property. **verify-on-HW** `PTPCameraProperties.swift:456-485`
- **R3D hides auto WB.** Under R3D NE the ZR's own menu hides Auto and Natural auto, so do not offer
  them. OpenCine marks N-RAW and ProRes RAW as unchecked. **verify-on-HW**
  `PTPCameraProperties.swift:1076-1085`

**Fine-tune ("tint") grid.** **verify-on-HW** `PTPCameraProperties.swift:2503-2576`

- **Encoding.** Each tune property is UINT16, valued row × 100 + column × 2.
  - Rows 0–12 run from green to magenta.
  - Columns 0–12 run from blue to amber.
  - The centre is 612, and there are 169 valid points.
- **Step size.** One column is 0.5 on the A–B axis and one row is 0.25 on the G–M axis.
- **Movie tune properties.**
  - 0xD212 Auto
  - 0xD213 Incandescent
  - 0xD215 Fluorescent
  - 0xD216 Sunny
  - 0xD218 Cloudy
  - 0xD219 Shade
  - 0xD21B Colour temperature
  - 0xD23C Natural auto
- **Stills tune properties.** **verify-on-HW** `PTPOperation.swift:227-238`
  - 0xD017 Auto
  - 0xD018 Incandescent
  - 0xD019 Fluorescent
  - 0xD01A Sunny
  - 0xD01B Flash
  - 0xD01C Cloudy
  - 0xD01D Shade
  - 0xD01E Kelvin
  - 0xD150 Colour-temperature tune
  - 0xD15E Natural-auto tune

### 10.4 Body, lens, exposure status

| Code | Name | Type | Encoding / notes | Status | Source |
|---|---|---|---|---|---|
| 0x5001 | BatteryLevel | UINT8 | The ZR reports only 1, 20, 40, 60, 80 and 100. Stated as observed ZR behaviour, undated. | **confirmed** | `PTPOperation.swift:152` |
| 0xD101 | ACPower | UINT8 | Non-zero = on external power | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD102 | WarningStatus | UINT8 | Bitfield (section 15) | **verify-on-HW** | `PTPOperation.swift:168` |
| 0x5011 | DateTime | String | "YYYYMMDDThhmmss" | **verify-on-HW** | `PTPOperation.swift:155-156` |
| 0x500E | ExposureProgramMode | UINT16 | 1 M, 2 P, 3 A, 4 S, 0x8010 Auto, 0x8011–0x8019 scenes, 0x8050–0x8053 U1–U4. Read-only; whether the ZR's movie dial reports through it is unknown. | **verify-on-HW** | `PTPOperation.swift:154`, `PTPCameraProperties.swift:989-1011` |
| 0x5008 | FocalLength | u32 | mm × 100 | **verify-on-HW** | `PTPOperation.swift:153` |
| 0xD0E3 / 0xD0E4 | Lens shortest / longest focal length | u32 | mm × 100 | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD0E5 | Lens widest aperture | u16 | f × 100 | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD0E0 | LensID | – | Defined; unused | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD1B1 | ExposureIndicateStatus | INT8 | Metering offset in 1/6 EV; ±60 = ±10 EV | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD1B3 | ExposureIndicateLightup | UINT8 | 0 = meter lit, 1 = off | **verify-on-HW** | `PTPOperation.swift:110-250` |

### 10.5 Movie autofocus

| Code | Name | Type | Values | Status | Source |
|---|---|---|---|---|---|
| 0xD1FA | MovieFocusMode | UINT8 | 0 AF-S, 1 AF-C, 2 AF-F, 3 MF (set by turning the ring), 4 MF (set from the menu). To select MF, write 4. | **confirmed** | `PTPCameraProperties.swift:1051-1106` |
| 0xD1F8 | MovieFocusMeteringMode (AF area) | UINT16 | 0x8010 Single, 0x8011 Auto, 0x8018 Wide-S, 0x8019 Wide-L, 0x801E Wide-C1, 0x801F Wide-C2, 0x8033 Subject tracking | **verify-on-HW** | `PTPCameraProperties.swift:1108-1125` |
| 0x0001_D006 | Movie subject detection | UINT8 | 0 Off, 1 Auto, 2 People, 3 Animal, 4 Vehicle, 5 Bird, 6 Airplane | **verify-on-HW** | `PTPOperation.swift:172` |
| 0x0001_D005 | Stills subject detection | UINT8 | same values | **verify-on-HW** | `PTPOperation.swift:172` |

- **About the MovieFocusMode values.** OpenCine says they come "from observed ZR behavior", even
  though the movie-AF block carries a general verify-on-HW tag.
- **MF override.** After the ring has overridden focus, the descriptor's enum can shrink to MF
  only. **confirmed** `PTPCameraProperties.swift:1051-1106`

### 10.6 Audio, stabilisation, display

| Code | Name | Type | Values | Status | Source |
|---|---|---|---|---|---|
| 0xD0A2 | MovMicrophone | UINT8 | 0 Auto, 1 High, 2 Medium, 3 Low, 4 Off | **verify-on-HW** | `PTPOperation.swift:178` |
| 0xD0A8 | Microphone level | UINT8 | 0–20 | **verify-on-HW** | `PTPOperation.swift:178` |
| 0xD0AA | Wind-noise filter | UINT8 | off / on | **verify-on-HW** | `PTPOperation.swift:178` |
| 0xD23D | Attenuator | UINT8 | off / on | **verify-on-HW** | `PTPOperation.swift:178` |
| 0x0001_D04D | AudioInputSelection | UINT8 | 1 microphone, 2 line | **verify-on-HW** | `PTPOperation.swift:183` |
| 0x0001_D065 | 32-bit float recording | UINT8 | 0 / 1 | **verify-on-HW** | `PTPOperation.swift:184` |
| 0x0001_D070 | Audio input sensitivity | UINT8 | 0xFF Auto, 1–20. OpenCine notes 0 is refused. | **verify-on-HW** | `PTPOperation.swift:185` |
| 0xD16C | Grid display | UINT8 | off / on | **verify-on-HW** | `PTPOperation.swift:186` |
| 0xD1F9 | MovieVR | UINT8 | 0 Off, 1 On, 2 Sport | **verify-on-HW** | `PTPOperation.swift:178` |
| 0xD314 | Electronic VR | UINT8 | off / on | **verify-on-HW** | `PTPOperation.swift:178` |

### 10.7 Stills

| Code | Name | Type | Values / notes | Status | Source |
|---|---|---|---|---|---|
| 0xD1F0 | ApplicationMode | UINT8 | Gen 1 app-control switch; write 1 | **verify-on-HW** | `NativeCameraSession.swift:1620-1640` |
| 0x5003 | ImageSize | String | | **verify-on-HW** | `PTPCameraProperties.swift:1435-1468` |
| 0x5004 | CompressionSetting | UINT8 | 0–5 JPEG Basic/Normal/Fine (each with a ★ variant), 6 TIFF, 7 RAW, 8–13 RAW+JPEG | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0x5007 | FNumber | UINT16 | f × 100 | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0x500A | FocusMode | UINT16 | Get-only. 1 MF, 0x8010 AF-S, 0x8011 AF-C, 0x8012 AF-A, 0x8013 AF-F | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0x500B | ExposureMeteringMode | UINT16 | 2 Centre, 3 Matrix, 4 Spot, 0x8010 Highlight | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0x500C | FlashMode | UINT16 | 2 Off, 4 Red-eye, 0x8010 Fill, 0x8011 Slow, 0x8012 Rear, 0x8013 Red-eye slow | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0x500D | ExposureTime | – | Defined; not decoded | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0x5010 | ExposureBiasCompensation | INT16 | Thousandths of an EV | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0x5013 | StillCaptureMode | UINT16 | 0x0001 Single, 0x8010 CL, 0x0002 CH, 0x8019 CH+, 0x8011 Self-timer, 0x8100 Quick, 0x810F C15, 0x811E C30, 0x813C C60, 0x8178 C120 | **verify-on-HW** | `StillCapture.swift:41-52` |
| 0xD061 | Stills focus mode | UINT8 | 0 AF-S, 1 AF-C, 4 MF, 5 AF-A | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD05D | Stills AF area | UINT16 | Movie table plus 0x0002 Dynamic-S, 0x8012 3D tracking, 0x8013 Dynamic-M, 0x8014 Dynamic-L, 0x8017 Pinpoint | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD054 | Stills ISO auto | UINT8 | | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD100 | Stills shutter speed | UINT32 | numerator in the high 16 bits, denominator in the low 16. Whole seconds are N<<16 \| 1. 0xFFFFFFFF Bulb, 0xFFFFFFFE X-sync, 0xFFFFFFFD Time. | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD016 | RAW compression | UINT8 | 0 Lossless, 1 Compressed, 2 Uncompressed, 3 High-efficiency ★, 4 High-efficiency | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD0FC | UserMode | UINT8 | 19 P, 20 S, 21 A, 22 M, 23 Auto | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD1F1 | ExposureRemaining | u32 | Shots left; may total all cards | **verify-on-HW** | `NikonCardSlotReadout.swift:83-128` |
| 0xD156 | PrimarySlot | enum | section 12 | **verify-on-HW** | `PTPOperation.swift:220` |
| 0xD1F2 | ActiveSlot | enum | section 12 | **verify-on-HW** | `PTPOperation.swift:222` |
| 0xD030 | Image area | UINT8 | 0 FX, 2 DX, 4 1:1, 5 16:9 | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD200 | Active Picture Control | UINT16 | 1–11 built-in, 101–120, 201–209 custom, 301–309 cloud. Refused in HLG. | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0x0001_D01C | Stills tone mode | UINT8 | 0 SDR, 2 HLG | **verify-on-HW** | `PTPOperation.swift:110-250` |
| 0xD20D | Electronic front curtain | UINT8 | Defined; not polled | **verify-on-HW** | `PTPOperation.swift:110-250` |

- **StillCaptureMode ordering.** The ZR lists StillCaptureMode values in raw-value order, not
  menu order. **verify-on-HW** `StillCapture.swift:95-100`

Codes mentioned only in comments, with nothing decoded: 0xD10E Orientation and 0xD0F6
StillCaptureModeQuick. **verify-on-HW** `PTPOperation.swift:110-250`

### 10.8 Movie tone (one property per codec family)

| Code | Codec family | Type | Values | Status | Source |
|---|---|---|---|---|---|
| 0x0001_D000 | ProRes | UINT8 | 0 SDR, 1 N-Log, 2 HLG | **verify-on-HW** | `NikonMovieTone.swift:28-99` |
| 0x0001_D001 | H.265 | UINT8 | same | **verify-on-HW** | `NikonMovieTone.swift:28-99` |
| 0x0001_D028 | N-RAW | UINT8 | same | **verify-on-HW** | `NikonMovieTone.swift:28-99` |
| 0x0001_D029 | ProRes RAW | UINT8 | same | **verify-on-HW** | `NikonMovieTone.swift:28-99` |

### 10.9 Hardware record: tone on ZR fw 1.11 (2026-10-16)

All facts in this subsection are **confirmed** from `NikonMovieTone.swift:28-99`.

- **The descriptor enums do not change with the current codec.**
  - H.265 offers {0, 1, 2}.
  - ProRes, N-RAW and ProRes RAW offer {0, 1}.
- **MovieLogOutput 0xD0BB** reads 1 for H.265 10-bit, N-RAW, ProRes 422 HQ and ProRes RAW, and 0
  for H.264, H.265 8-bit and R3D.
- **8-bit codecs record SDR.**
- **R3D always records Log3G10**, with no choice.

**Contradiction with the fake.** The fake advertises different enums. **verify-on-HW** (fake-only)
`Tools/fake_zr.py:199-202`

| Codec | Fake values | Hardware values |
|---|---|---|
| ProRes | {0, 1, 2} | {0, 1} |
| N-RAW | {1, 2} | {0, 1} |
| ProRes RAW | {1} | {0, 1} |

---

## 11. Live view

### 11.1 Start, configure, stop

**Starting**

1. Write 0xD1AC = 2 and 0xD1BC = 2. **verify-on-HW** `NativeCameraSession.swift:427-432`
2. Send StartLiveView 0x9201.
3. Poll DeviceReady up to 40 times, 50 ms apart, until OK. **verify-on-HW**
   `NativeCameraSession.swift:315-333`

**Stopping.** EndLiveView 0x9202 is best effort, and its result is ignored. **verify-on-HW**
`NativeCameraSession.swift:315-333`

**Switching modes.** Drain the in-flight frame, then EndLiveView, then configure, then
StartLiveView. **verify-on-HW** `NikonLiveViewPump.swift:120-167`, `NikonLiveViewPump.swift:248-273`

**Fetching frames.** Each frame is GetLiveViewImageEx 0x9428 with a data-in phase. Request frame
N+1 before decoding frame N. **verify-on-HW** `NikonLiveViewPump.swift:171-172`

**Pump timings** (OpenCine tuning)

| Setting | Value | Status | Source |
|---|---|---|---|
| First-frame deadline | 10 s | **verify-on-HW** | `NikonLiveViewPump.swift:107` |
| Steady-state deadline | RTT × 25, clamped to 6–15 s; RTT defaults to 100 ms | **verify-on-HW** | `NikonLiveViewPump.swift:279-282` |
| While the view is covered | stop after 30 s | **verify-on-HW** | `NikonLiveViewPump.swift:120-167` |
| Control-only mode | 40 ms cadence, 6 s deadline | **verify-on-HW** | `NikonLiveViewPump.swift:120-167` |
| Header-only mode | 250 ms cadence | **verify-on-HW** | `NikonLiveViewPump.swift:120-167` |

### 11.2 Object layout

- **Shape.** The data-in payload is a display-info header followed by a baseline JPEG.
- **Header length.** 1024 bytes on Gen 3, confirmed on a ZR. 512 bytes on Gen 1, confirmed on a Z7.
  **confirmed** `PTPLiveViewObject.swift:341-344`
- **Finding the JPEG.** OpenCine looks for the JPEG start marker FF D8 FF in this order.
  **verify-on-HW** `PTPLiveViewObject.swift:347-379`
  1. At offset 1024.
  2. At offset 512.
  3. Anywhere in the first 2 KB.
- **Choosing the header length.** OpenCine uses 512 if bytes 512–513 are FF D8, else 1024.
  **verify-on-HW** `PTPLiveViewObject.swift:389-396`

**JPEG length field at offset 12 (contradiction)**

- **The code.** It reads the length as **u32 little-endian**. **verify-on-HW**
  `PTPLiveViewObject.swift:359-365`
- **The comment.** It says the length is big-endian. **verify-on-HW** `PTPLiveViewObject.swift:507`
- **The fake** writes it little-endian. **verify-on-HW** (fake-only) `Tools/fake_zr.py:349`
- **Why the code proves nothing.** The parsed length is used only when it is non-zero and fits
  inside the buffer; otherwise the JPEG runs to the end of the buffer. A big-endian value read as
  little-endian is almost always too large, so the code falls back silently. The fact that it works
  on hardware therefore says nothing about the byte order.
- **Implementer rule.** Slice the JPEG from the start marker to the end of the buffer, or to the
  last FF D9 end marker. Never depend on offset 12.

### 11.3 Header fields (big-endian)

OpenCine says these offsets were checked against raw ZR dumps. They are **big-endian**, unlike the
little-endian PTP containers around them; read little-endian, the AF boxes land off-screen.
**confirmed** `PTPLiveViewObject.swift:164-167`, `PTPLiveViewObject.swift:415-434`,
`PTPLiveViewObject.swift:505-511`

| Offset | Field | Encoding | Status | Source |
|---|---|---|---|---|
| 16 | Whole-image width (the AF coordinate space), e.g. 6048 | u16 BE | **confirmed** | `PTPLiveViewObject.swift:415-434` |
| 18 | Whole-image height, e.g. 3400 | u16 BE | **confirmed** | `PTPLiveViewObject.swift:415-434` |
| 42 | Focus result: 2 = in focus, 1 = not | u8 | **confirmed** | `PTPLiveViewObject.swift:415-434` |
| 43 | Subject detection active: 1 = yes | u8 | **confirmed** | `PTPLiveViewObject.swift:415-434` |
| 44 | Number of boxes | u8 | **confirmed** | `PTPLiveViewObject.swift:505-511` |
| 45 | Selected box index | u8 | **confirmed** | `PTPLiveViewObject.swift:505-511` |
| 46 | Tracking AF active: non-zero = yes | u8 | **confirmed** | `PTPLiveViewObject.swift:415-434` |
| 48 + 8n | Box n: width, height, centre x, centre y, each a u16 BE. Box 0 is the AF area, box 1 a face, box 2 an eye. At most 96 boxes. | u16 BE × 4 | **confirmed** | `PTPLiveViewObject.swift:505-511` |
| 824–827 | Audio peak left, peak right, current left, current right; 0–14, clamped | u8 × 4 | **verify-on-HW** | `PTPLiveViewObject.swift:102-105` |
| 828 | Record state: 0 = live view only, 1 = recording | u8 | **confirmed** | `PTPLiveViewObject.swift:415-434` |
| 831 | Timecode running: 1 = yes. Not in the dump-confirmed offset table. | u8 | **verify-on-HW** | `PTPLiveViewObject.swift:405-410` |
| 832–835 | Timecode hour, minute, second, frame. Not in the dump-confirmed offset table. | u8 × 4 | **verify-on-HW** | `PTPLiveViewObject.swift:405-410` |
| 839 | Rotation: 0 landscape, 1 rotated CCW (grip up), 2 rotated CW (grip down), 3 upside down | u8 | **verify-on-HW** | `PTPLiveViewObject.swift:40-47` |
| 840 / 844 / 848 | Roll / pitch / yaw. Signed 16.16 fixed point, BE. 0xFFFFFFFF = unreliable. Roll runs 0–360, positive CCW. | s32 BE | **verify-on-HW** | `PTPLiveViewObject.swift:415-434` |

- **Gen 1 headers end at 512**, so everything from offset 824 on is absent. **confirmed**
  `PTPLiveViewObject.swift:384-388`
- **Audio level spacing.** How the 0–14 audio steps map to dB is unknown. **verify-on-HW**
  `PTPLiveViewObject.swift:102-105`
- **Rotation.** Polarity was reasoned out on paper, not checked on a body. **verify-on-HW**
  `PTPLiveViewObject.swift:40-47`
- **The fake** writes the size fields at 16/18 and the boxes at 48 big-endian, and its level
  angles at 840 big-endian. **verify-on-HW** (fake-only) `Tools/fake_zr.py:350-373`

### 11.4 Stalls, cached frames and the camera menu

- **Wedged body.** A wedged body keeps serving the same cached JPEG (#283), so a frame repeated for
  4 s counts as a stall. **confirmed** `LiveViewWatchdog.swift:39-80`
- **Watchdog limits.** Stall after 6 s without a fresh frame, or after 12 bad frames in a row.
  OpenCine tuning. **verify-on-HW** `LiveViewWatchdog.swift:39-80`
- **The camera menu (#297).** **confirmed** `BodyBusyHoldPolicy.swift:3-31`
  - While the body's own menu is open, it serves the last frame.
  - Sending StartLiveView then slams the menu shut in the operator's face.
- **Busy hold.** OpenCine's policy is to hold for up to 180 s while DeviceReady still answers,
  re-pulling every 2 s, and not to restart live view. **verify-on-HW**
  `BodyBusyHoldPolicy.swift:3-31`, `NikonLiveViewPump.swift:204-218`

### 11.5 AF point coordinates

- **Coordinate space.** ChangeAfArea x and y are in the header's whole-image space (offsets
  16/18), not in JPEG pixels. **verify-on-HW** `NativeCameraSession.swift:524-525`,
  `NikonMonitorRelayWire.swift:465-467`
- **OpenCine's own note** says this is "unverified against hardware". **verify-on-HW**
  `NativeCameraSession.swift:524-525`
- **The app today** multiplies a normalised tap point by the header's width and height.
  **verify-on-HW** `Sources/ZRRemote/CameraController.swift:1244-1248`
- **The fake** centres AF at (3024, 1700) in a 6048 × 3400 space. **verify-on-HW** (fake-only)
  `Tools/fake_zr.py:276`, `Tools/fake_zr.py:350`

---

## 12. Storage

### 12.1 Finding the cards

- **Placeholder IDs on a real body.** The ZR's GetStorageIDs 0x1004 returns placeholder per-slot
  IDs even with a card inserted. These use the "no card" form, with the low bit 0. GetStorageInfo
  then rejects them with Store_Not_Available. This was seen on a real body. **confirmed**
  `NativeCameraSession.swift:821-827`, `PTPOperation.swift:40-42`
- **OpenCine's workaround.** **verify-on-HW** `NativeCameraSession.swift:926-932`
  1. Ask GetVendorStorageIDs 0x9209 first, then 0x1004.
  2. Merge the two lists and remove duplicates.
  3. Drop 0 and 0xFFFFFFFF.
  4. Probe each remaining ID with GetStorageInfo and drop those it rejects.
  - IDs with low bit 0 are not filtered up front.
- **Physical slot.** The physical slot is the high 16 bits of a storage ID (0x000S_0001).
  **verify-on-HW** `NikonCardSlotReadout.swift:77-81`

### 12.2 StorageInfo dataset (0x1005)

| Offset | Field | Encoding | Status | Source |
|---|---|---|---|---|
| 0 | StorageType | u16 | **verify-on-HW** | `PTPOperation.swift:439-482` |
| 2 | FilesystemType | u16 | **verify-on-HW** | `PTPOperation.swift:439-482` |
| 4 | AccessCapability | u16 | **verify-on-HW** | `PTPOperation.swift:439-482` |
| 6 | MaxCapacity | u64; all-FF = unknown | **verify-on-HW** | `PTPOperation.swift:439-482` |
| 14 | FreeSpaceInBytes | u64 | **verify-on-HW** | `PTPOperation.swift:439-482` |
| 22 | FreeSpaceInImages | u32; 0xFFFFFFFF = not reported | **verify-on-HW** | `PTPOperation.swift:439-482` |
| 26 | StorageDescription, VolumeLabel | PTP strings | **verify-on-HW** | `PTPOperation.swift:439-482` |

### 12.3 Slot properties

- **How they are read.** PrimarySlot 0xD156 and ActiveSlot 0xD1F2 are read through 0x1014. OpenCine
  tries a 1-byte value width first, then 2. **verify-on-HW** `NikonCardSlotReadout.swift:83-128`
- **Decoding the slot.** For an enum form, the slot is the value's 1-based position in the enum.
  For a range form, it is the value minus the minimum, plus 1. **verify-on-HW**
  `NikonCardSlotReadout.swift:83-128`

### 12.4 Objects

- **ObjectInfo** has a 52-byte fixed prefix, followed by the filename and capture-date PTP strings.
  **verify-on-HW** `PTPOperation.swift:534-597`
- **ZR movie object-format codes** are not known. **verify-on-HW** `PTPOperation.swift:28`
- **Poll cadence** (OpenCine tuning). **verify-on-HW** `PTPCameraProperties.swift:162-173`
  - Storage info: every 15 s while recording.
  - Descriptors: every 60 s.
  - Recording properties: every 2 s.

---

## 13. Recording

- **Start and stop.** StartMovieRecInCard 0x920A and EndMovieRec 0x920B take no parameters and no
  data. **verify-on-HW** `PTPOperation.swift:21-102`
- **Where the truth lives.** The authoritative record state is header byte 828, together with the
  0xC10A, 0xC108 and 0xC105 events. **verify-on-HW** `NikonCameraSession.swift:411-423`,
  `PTPEvent.swift:89-100`
- **After the op is accepted**, OpenCine waits up to 5 s to observe the new state. A start or stop
  the camera already reports is treated as done (idempotent). **verify-on-HW**
  `NikonCameraSession.swift:162`, `NikonCameraSession.swift:187`, `NikonCameraSession.swift:283-288`
- **Disconnecting never stops a recording.** Closing the session sends no EndMovieRec.
  **verify-on-HW** `NikonCameraSession.swift:318`
- **Why a start was refused** is unknown. The bits of 0xD0A4 MovieRecProhibitionCondition are not
  decoded. **verify-on-HW** `NativeCameraSession.swift:1642-1659`
- **Why a recording stopped** is unknown. The 0xC105 parameter table is unpublished.
  **verify-on-HW** `PTPEvent.swift:71-77`
- **Never write the clock while recording.** **verify-on-HW** `CameraClockSync.swift:11`,
  `CameraClockSync.swift:71-83`
- **Still capture during a movie** reports progress through DeviceReady (section 6, rows
  0xA200–0xA202). **verify-on-HW** `StillCapture.swift:253-261`

---

## 14. Focus

### 14.1 Moving the AF point (ChangeAfArea 0x9205)

- **Busy retries.** OpenCine tries up to 4 times. On DeviceBusy it settles DeviceReady, waits
  120 ms, then tries again. **verify-on-HW** `NativeCameraSession.swift:524-559`
- **Why it is busy.** Busy here is usually a drive whose end nobody has read back yet. The body
  answers busy to ChangeAfArea until that result is read (ZT-02, Z6III). **confirmed** (Z6III)
  `PTPOperation.swift:317-330`, `PTPOperation.swift:336-339`

### 14.2 Autofocus drive (AfDrive 0x90C1)

- **Request and completion.** No parameters. Completion is read from DeviceReady: busy while
  driving, OK when done, 0xA002 OutOfFocus on failure. **verify-on-HW**
  `NativeCameraSession.swift:588-609`
- **When it does nothing.** In MF, or while a warning is active, AfDrive returns OK at once without
  driving. **verify-on-HW** `NativeCameraSession.swift:588-609`
- **AF-S needs an explicit AfDrive after ChangeAfArea** (#272). AF-C and AF-F chase the new box on
  their own. **confirmed** `StillCapture.swift:203-230`
- **Photography mode** drives in every AF mode. **verify-on-HW** `StillCapture.swift:203-230`

### 14.3 Manual-focus drive (MfDrive 0x9204)

**Request.** p1 = 1 toward near or 2 toward infinity; p2 = pulses, clamped to 1–32767.
**verify-on-HW** `NativeCameraSession.swift:625-630`

**Completion.** Poll DeviceReady up to 12 times, 0.12 s apart. **verify-on-HW**
`NativeCameraSession.swift:619-680`

| DeviceReady answer | Meaning |
|---|---|
| OK | Done |
| 0x2019 | Still moving; keep polling |
| 0xA00C | Reached end of travel |
| 0xA00E | Step too small to move |
| anything else | Refused |

**When polling runs out.** **confirmed** (field, #272 / ZT-02) `NativeCameraSession.swift:619-680`

- The lens may still be moving.
- From a separate task that cannot be cancelled, send AfDriveCancel 0x9206.
- Then settle DeviceReady, up to 8 polls at 0.12 s while it answers busy.
- Report the drive as refused (busy).

**Two field bugs shaped this.** **confirmed** `NativeCameraSession.swift:619-680`

- A cancel issued from the cancelled task itself never reached the camera.
- Reporting "complete" while the lens still moved left ChangeAfArea busy until a half-press on the
  body.

**Budget** (OpenCine tuning). **verify-on-HW** `PTPOperation.swift:317-357`

- 12 readiness polls at 0.12 s.
- 8 settle polls.
- Refusal retries for 1.2 s, 0.08 s apart.
- Worst case, one drive holds the channel for about 3.6 s.

**Unproven assumptions**

- That reading back the result, rather than the cancel, is what frees the body. **verify-on-HW**
  `PTPOperation.swift:336-339`
- That the camera refuses other commands until the drive result is read. **verify-on-HW**
  `NativeCameraSession.swift:669-671`

**Refusals.** DeviceBusy (a stepping-motor lens still initialising) and the "access denied" refusal
(AF still settling) are both transient, so retry them. See section 6 for the code ambiguity.
**verify-on-HW** `PTPOperation.swift:317-330`

**Eligibility by focus mode.** **verify-on-HW** `PTPOperation.swift:302-314`

- MF: no drive dial (the ring owns focus).
- AF-F: drives are overridden at once, so the dial is blocked.
- AF-S and AF-C: drivable.

**Generic readiness wait.** 20 polls × 50 ms by default. **verify-on-HW**
`NativeCameraSession.swift:712-724`

**The fake.** It answers MfDrive in MF with DeviceBusy. DeviceReady then answers busy once, followed
by OK or 0xA00C. **verify-on-HW** (fake-only) `Tools/fake_zr.py:579-600`

### 14.4 Resetting focus tracking

**verify-on-HW** `PTPLiveViewObject.swift:221-308`

1. If the AF area is 0x8033 Subject tracking, set it to Single.
2. Set subject detection to Off.
3. Wait 3–15 frames for header byte 46 (tracking) to clear.
4. Re-centre the AF point.
5. Restore the user's AF area and detection settings.

EndTracking 0x9425 exists but OpenCine does not rely on it. **verify-on-HW** `PTPOperation.swift:97`

---

## 15. Clock sync, battery, warning bits and thermal

### 15.1 Clock sync

**Policy.** **verify-on-HW** `CameraClockSync.swift:11-25`, `CameraClockSync.swift:69-89`

- The tolerance is 5 s.
- Never sync while recording.
- Never write a value that could not be read back.
- Compare local wall time with local wall time; there is no time-zone conversion.
- Re-encode the timestamp at the moment of writing.
- Ignore any sub-second suffix the body returns.

**Format.** DateTime 0x5011 is a PTP string in the form "YYYYMMDDThhmmss". **verify-on-HW**
`PTPOperation.swift:155-156`

**Timing.** The decision is made at bootstrap. It is applied only once the first live-view header
reports the record state with authority (byte 828). **verify-on-HW**
`NikonPropertyBootstrap.swift:165-171`, `NikonPropertyBootstrap.swift:196-205`

### 15.2 Battery

| Raw 0x5001 | Display | Status | Source |
|---|---|---|---|
| 0 | unknown | **verify-on-HW** | `NikonWatchRelayWire.swift:284-305` |
| 1 | Critical: blinking, and the shutter is disabled | **verify-on-HW** | `NikonWatchRelayWire.swift:284-305` |
| 2–100 | ceil(raw / 20) bars out of 5 | **verify-on-HW** | `NikonWatchRelayWire.swift:284-305` |

- **External power.** 0xD101 ACPower non-zero means the body is on external power.
  **verify-on-HW** `PTPOperation.swift:110-250`

### 15.3 Warning status and thermal

- **Warning bits.** 0xD102 WarningStatus is a bitfield, and the body enumerates its bits at runtime.
  The meaning of each bit is not known. **verify-on-HW** `CameraWarningStatus.swift:5-12`,
  `PTPOperation.swift:168`
- **No overheat bit is known.** OpenCine's overheat mask is a placeholder 0, so any non-zero value
  just shows a generic "CHECK" warning. **verify-on-HW** `CameraWarningStatus.swift:16-45`
- **Thermal step-down.** The camera does not drive it. OpenCine steps down based on the phone's own
  thermal state. **verify-on-HW** `CameraWarningStatus.swift:12-14`
- **While recording**, OpenCine polls only battery, AC power and warnings, to spare the camera's
  radio. **verify-on-HW** `PTPCameraProperties.swift:96-104`

---

## 16. USB specifics

### 16.1 Container

USB uses the PIMA 15740 generic container over the bulk pipes. **verify-on-HW**
`PTPUSBContainer.swift:3-93`

| Offset | Field | Encoding |
|---|---|---|
| 0 | Length | u32, including this 12-byte header |
| 4 | Type | u16: 1 command, 2 data, 3 response, 4 event |
| 6 | Code | u16 op, response or event code |
| 8 | TransactionID | u32 |
| 12 | Payload | params as u32s, or the data |

- **No DataPhase field.** Unlike PTP-IP, ImageCaptureCore infers the direction from whether outgoing
  data is supplied. **verify-on-HW** `USBCameraTransport.swift:474-476`

### 16.2 ImageCaptureCore pass-through (macOS / iOS)

**Response shape**

- **Ambiguous completion blobs.** The two blobs in ICC's completion callback arrive in no reliable
  order, so OpenCine identifies the response by its shape. **verify-on-HW**
  `USBCameraTransport.swift:511-513`, `USBCameraTransport.swift:588-601`
- **Data blob header.** The data blob may be either the bare dataset or a full container. Its
  12-byte header is stripped only when all four header fields agree with the transaction.
  **verify-on-HW** `PTPUSBContainer.swift:165-236`

**Session ownership**

- **ICC opens the PTP session itself**, so the app's OpenSession may return 0x201E, which counts as
  success. **verify-on-HW** `PTPOperation.swift:253-257`
- **Probe first.** Send a GetDeviceInfo probe (8 s) before OpenSession. Sending OpenSession first
  was seen hanging on the cable until a CloseSession (Z 6 on iPad); OpenCine still tags this
  unverified. **verify-on-HW** `NativeCameraSession.swift:1370-1400`
- **Card enumeration blocks commands.** ICC refuses pass-through commands until it has enumerated
  the whole card, which takes minutes on a full card. Verified on a ZR. **confirmed**
  `USBCameraTransport.swift:228-232`
- **Veto thumbnail and metadata fetches.** OpenCine vetoes ICC's per-item thumbnail and metadata
  fetches to shorten enumeration. Not checked on a full CFexpress card. **verify-on-HW**
  `USBCameraTransport.swift:715-719`
- **Keep the session warm.** Open the session as soon as the device is plugged in, and never call
  requestCloseSession. **verify-on-HW** `USBCameraTransport.swift:555-558`
- **Duplicate and stale sessions.** A duplicate requestOpenSession is swallowed, and a stale session
  is recycled rather than adopted. Adopting one left a cable knock dead until force-quit (#254).
  **confirmed** `USBCameraTransport.swift:108-110`, `USBCameraTransport.swift:381-398`
- **Unplug signal.** The device browser's removal callback is the dependable unplug signal.
  **verify-on-HW** `USBCameraTransport.swift:252-258`, `USBCameraTransport.swift:686-689`

**Events.** Events arrive through ICC's PTP-event callback and are buffered for the reader.
**verify-on-HW** `USBCameraTransport.swift:702`

### 16.3 Differences from Wi-Fi

| Area | USB behaviour | Status | Source |
|---|---|---|---|
| CloseSession | Not sent on USB shutdown | **verify-on-HW** | `NativeCameraSession.swift:258-285` |
| Pairing | None | **verify-on-HW** | `NativeCameraSession.swift:1458-1461` |
| Remote mode | ChangeCameraMode(1) fallback (section 3.5) | **confirmed** | `NativeCameraSession.swift:1473-1484` |
| OpenSession deadline | 180 s | **verify-on-HW** | `NativeCameraSession.swift:1404-1409` |
| Session-open phase | 120 s | **verify-on-HW** | `CameraConnectionTimeout.swift:14-36` |

### 16.4 Viewfinder's current Mac USB transport

`Sources/ZRRemote/MacUSBCameraTransport.swift` behaves as follows:

- It matches only USB vendor ID 0x04B0 (Nikon). **verify-on-HW**
  `Sources/ZRRemote/MacUSBCameraTransport.swift:37-38`
- It starts TIDs at 1. **verify-on-HW** `Sources/ZRRemote/MacUSBCameraTransport.swift:242`,
  `Sources/ZRRemote/MacUSBCameraTransport.swift:460-461`
- It waits up to 5 s for a stale session to recycle. **verify-on-HW**
  `Sources/ZRRemote/MacUSBCameraTransport.swift:421-433`
- In every other respect it follows the OpenCine rules above.

---

## 17. Hardware-learned quirks

Each item is something a real body did. The section numbers point to the detail.

- **One initiator, and it is fragile** (2.4).
  - Two phones re-taking a ZR wedged it: sessions were refused for about 14 minutes, and once it
    needed a battery pull. **confirmed** `NikonIntegration.swift:79-93`
- **Reconnecting too fast after a disconnect without CloseSession** could wedge a ZR until a
  battery pull. **confirmed** `NativeCameraSession.swift:258-285`
- **Never abandon a transaction mid-flight.** It killed the session. **confirmed**
  `PTPIPTransport.swift:426-437`
- **Init bytes knock a pairing body out of pairing.** Discovery must not send them. **confirmed**
  `PTPIPTransport.swift:198-209`
- **Wi-Fi power save** adds 1.0–1.2 s to the first answer. **confirmed**
  `InfrastructureDiscovery.swift:201`
- **After 30 minutes idle** the first connects fail. EHOSTDOWN can last 20 s (fw 1.11). Wake with
  repeated dials. **confirmed** `NikonBodyWake.swift:26-33`
- **The liveness dial** needs a 1500 ms budget. **confirmed** `PosixNikonDialer.swift:27-31`
- **A pairing op sent to a Z 5** put a wireless error on its screen. Gate every vendor op on
  DeviceInfo. **confirmed** `NativeCameraSession.swift:1420-1424`
- **Ex-writing MovScreenSize or MovFileType** drops the connection. **confirmed**
  `NativeCameraSession.swift:506-509`
- **Ex-reading some 2-byte properties** fails. **confirmed** `NativeCameraSession.swift:474-477`
- **GetStorageIDs returns placeholder IDs** that GetStorageInfo rejects; use 0x9209. **confirmed**
  `NativeCameraSession.swift:821-827`
- **The live-view header** is 1024 bytes on ZR and 512 on Z7, and is big-endian inside.
  **confirmed** `PTPLiveViewObject.swift:341-344`, `PTPLiveViewObject.swift:505-511`
- **A wedged body replays a cached frame**, so detect repeats, not only silence (#283).
  **confirmed** `LiveViewWatchdog.swift:39-80`
- **While the body's menu is open** frames freeze, and StartLiveView slams the menu shut (#297).
  **confirmed** `BodyBusyHoldPolicy.swift:3-31`
- **An unread focus-drive result** leaves ChangeAfArea busy until a half-press (Z6III, ZT-02).
  **confirmed** `PTPOperation.swift:336-339`
- **AF-S needs AfDrive after moving the point** (#272). **confirmed** `StillCapture.swift:203-230`
- **MovieFocusMode MF is 3 after a ring override and 4 from the menu**; the enum can shrink to MF
  only. **confirmed** `PTPCameraProperties.swift:1051-1106`
- **Tone enums are static per codec**, and MovieLogOutput follows the codec (fw 1.11).
  **confirmed** `NikonMovieTone.swift:28-99`
- **Over USB, ICC blocks pass-through** until the card is fully enumerated (minutes).
  **confirmed** `USBCameraTransport.swift:228-232`
- **The ZR over USB-C needs ChangeCameraMode(1)**. It then streams while showing "Connected to
  computer". **confirmed** `NativeCameraSession.swift:1473-1484`
- **TID 0 or a stale ICC session** after a cable knock left USB dead until force-quit (#254).
  **confirmed** `NativeCameraSession.swift:1385-1387`, `USBCameraTransport.swift:391-398`

---

## Appendix: contradictions and gaps

### Contradictions

1. **JPEG length byte order at header offset 12.**
   - The code reads little-endian; the comment says big-endian; the fake writes little-endian.
   - The code falls back silently either way, so hardware success settles nothing (11.2).
2. **0x2013.** OpenCine calls it AccessDenied. Standard numbering, the fake and Viewfinder's own
   `Sources/ViewfinderPTP/PTPCodes.swift:74-76` all have 0x2013 = StoreNotAvailable and
   0x200F = AccessDenied (6).
3. **Ex ops on 2-byte codes.**
   - OpenCine says Ex value ops on 2-byte codes fail or drop the link.
   - Yet it sends GetDevicePropValueEx(0xD0A4) during establishment.
   - It also describes 2-byte codes with GetDevicePropDescEx in normal use (9.1).
4. **Event channel.** One comment says events arrive only through the GetEventEx queue; another
   says the ZR pushes them on the socket, which must be drained. The fake uses only the socket (7.2).
5. **Establishment order.**
   - The live path probes DeviceInfo before pairing.
   - The scripted helper pairs first and adds a 0xD0A4 Ex read (3.2).
6. **Tone enums.** The fake disagrees with the fw 1.11 hardware record for ProRes, N-RAW and
   ProRes RAW (10.9).
7. **Evidence tags vs dated results.**
   - The USB ChangeCameraMode note is tagged verify-on-HW but records a dated ZR success (3.5).
   - MovieFocusMode values are "observed" but sit inside a verify-on-HW block (10.5).
   - This document follows the evidence.

### Gaps (unknown on a real ZR)

- **Pairing.**
  - The PIN payload encoding.
  - GetPairingInfo and ChangeApplicationMode responses on paired and unpaired bodies.
  - Why the friendly name is "WTU-iPhone".
  - Whether a GUID other than OpenCine's is accepted (3.3, 1.3).
- **PTP-IP transport.**
  - How often the ZR probes.
  - Whether Cancel 0x0B is honoured.
  - The largest single EndData the body accepts.
  - Whether DataPhase 1 works for reads (1.4, 4.1, 4.2).
- **Bit meanings.** Not decoded:
  - 0xD0A4 record-prohibit bits.
  - The 0xC105 interrupt codes.
  - 0xD102 warning bits.
  - The overheat bit.
  - The 0x400A store-full event (7.1, 13, 15.3).
- **Sound.** The dB scale of the sound meters.
- **Rotation polarity.**
- **AF coordinates.** Whether ChangeAfArea coordinates really use the header's whole-image space
  (11.3, 11.5).
- **Movies.** Movie object-format codes and clips of 4 GiB or more (12.4).
- **Op 0x9203** appears in the Gen 1 fallback list with no name (5.6).
- **Busy retry.** The delay lives in app code, not OpenCine (2.5).
- **Placeholder storage IDs** (low bit 0) are not filtered up front, only rejected on probe (12.1).
- **Untested remedies.**
  - That CloseSession cures the reconnect wedge.
  - That a bare TCP connect leaves pairing mode intact.
  - That reading back a drive result is what frees the body (2.3, 2.7, 14.3).
- **Not reviewed.** OpenCine's `Sources/OpenCineNikonAndroid` is outside this document's scope.
