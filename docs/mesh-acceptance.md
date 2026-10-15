<!-- Phase 9 of docs/mesh-integration-plan.md. Every hardware row stays UNVERIFIED until it has been run on real phones and nodes; write the date, the phones and the result into its Status cell. -->

# Mesh acceptance checks

Hardware: two (C: three) iPhones with festy from the same build, two T1000-E (or other Meshtastic) nodes, one crew in the real Firebase project with `database.rules.json` deployed (`firebase deploy --only database`; deployed 2026-10-14 from `59190e2`). Diagnostics on each phone: `Documents/festy-diagnostics.log` (see `CLAUDE.md`). Never photograph or copy a QR, invite, PIN or key into these notes.

## A: positions over LoRa + the cloud roster

| # | Steps | Expected | Status |
|---|---|---|---|
| A1 | Phone 1 (owner) creates the crew, opens Mesh, pairs node 1 (iOS asks for the BLE PIN), sets it up. | `groups/$gid/meshKey` created once; Keychain holds the same invite; status row "crew channel". | UNVERIFIED |
| A2 | Phone 2 joins the crew with the join code, opens Mesh, pairs and sets up node 2. | Phone 2 adopts the cloud key (no conflict section); `meshNodes/$gid/<uid>` written for both. | UNVERIFIED |
| A3 | Phone 2 goes out of mobile data (flight mode + Bluetooth on) and walks 300 m+. | Phone 1 shows phone 2's dot "via mesh" from node 2's GPS, attributed through the cloud roster. | UNVERIFIED |
| A4 | Lock phone 1 for 5 min, then open it. | Mesh fixes kept arriving in the background (feed of positions not stalled at the lock time). | UNVERIFIED |
| A5 | Phone 1 in flight mode (Bluetooth on), node 1 on; force-quit festy, wait for iOS to relaunch it in the background (or reboot the phone and do not open festy). | Known gap: Bluetooth state restoration first needs the crew from Firebase (`store.myCrew(uid:)`), so with no network the restored link is not adopted until festy is opened with signal. Record what actually happens. | UNVERIFIED |

## B: relay, offline roster, node as my location

| # | Steps | Expected | Status |
|---|---|---|---|
| B1 | Phone 2 offline with node 2 near phone 1 (online); phone 3 (no node) far away. | Phone 1 uploads phone 2's fixes to `relayed/`; phone 3 sees phone 2's dot move. | UNVERIFIED |
| B2 | A member whose phone never wrote `meshNodes/` (fresh install, offline) sets up a node. | Their roster announce lands; phone 1 attributes and relays their fixes. | UNVERIFIED |
| B3 | Build with `mesh.nodeIsPrimaryLocation` on (`-meshNodePrimary` in a DEBUG build), phone in a pocket for 1 h. | My dot and `live/` follow the node's GPS; status row `Location: node`; battery drain noted for phone and node; background receive held. | UNVERIFIED |

## C: events on air, relay, auto-here latency

| # | Steps | Expected | Status |
|---|---|---|---|
| C1 | Phones 1 and 2 offline, both nodes ready. Phone 2 taps "Going" on a pin, then sends a premade message. | Phone 1 shows the status on the pin and the message in the feed within a minute; receipts retried at most 3 times. | UNVERIFIED |
| C2 | As C1, with phone 1 online and phone 3 far away. | Phone 3 sees phone 2's status via `relayedIntents/` and the message via `feed/` (one entry, not duplicated). | UNVERIFIED |
| C3 | Phone 2 offline walks into a pin's arrival radius with the node's position interval at 120 s. | Phone 1 shows "here" for phone 2; note the delay from arrival to display. | UNVERIFIED |
| C4 | Owner turns chat off in Mesh settings. | Feed and quick-message buttons disappear on every phone; no events go on air. | UNVERIFIED |

## D: offline QR join outdoors

| # | Steps | Expected | Status |
|---|---|---|---|
| D1 | Phone 1 (owner): Mesh, Show QR, hold to show. Phone 2 (member, offline, no key yet): Mesh, Scan QR, allow the camera, scan. | Phone 2: "Crew key saved"; its node can be set up and joins the channel; the QR hides on release / after 30 s / when phone 1 leaves the app. | UNVERIFIED |
| D2 | Phone 2 already has the key and scans again. | "Already joined". | UNVERIFIED |
| D3 | Phone 2 has a different key and is offline (cloud key unknown), scans phone 1's QR. | Confirm "Replace this phone's crew key?" first; after Replace the key changes and node setup is offered again. | UNVERIFIED |
| D4 | Owner scans a member's QR of a different key. | "You own this crew": nothing replaced. | UNVERIFIED |
| D5 | Camera permission denied in Settings, then Scan QR. | "Camera access is off for Festy…" and no crash; no permission prompt on a phone without a camera. | UNVERIFIED |

## E: Precise finder over mesh (NI token size)

| # | Steps | Expected | Status |
|---|---|---|---|
| E1 | DEBUG build on a UWB iPhone (11 or later): launch with `-niTokenSpike`, or Mesh, Debug, "Measure NI token size". Read `NI token spike:` in the diagnostics log. | One line with the archived `NIDiscoveryToken` byte count (the token itself is never logged). | UNVERIFIED (needs a device) |

Simulator reading (iPhone 16 simulator, 2026-10-14, `-mock -mockCrew -mockMesh -niTokenSpike`): `NI token spike: archived discoveryToken is 297 bytes`. The simulator reports Nearby Interaction as supported and hands out a token, so this is a real archive but not a device's; confirm with E1. At 297 bytes it is over the ~150-byte budget in the plan and over the 212-byte envelope cap, so an over-mesh find request cannot carry the archived token in one envelope; the spec forbids chunking, so it needs another design (decision for the lora `decisions.md`).

## Simulator checks that are verified

All on the iPhone 16 simulator with `-mock -mockCrew -mockMesh` plus the flags shown; screenshots under `build/`.

| Phase | Flags | What it shows | Screenshots |
|---|---|---|---|
| 4 | (none extra); `-mockNavigate friend-ava` | Ava, Milo, Zoe from the mesh; guidance card "via mesh · just now" | `festy-phase4-mesh.png`, `festy-phase4-mesh-nav.png` |
| 4 | `-mockMeshUnpaired -mockMeshAutoPair` | scan → pair → PIN → check → apply → "Done. The node is set up for your crew" | `festy-phase4-pair-1-scan.png` … `festy-phase4-pair-5-done.png` |
| 4 | `-mock -mockCrew` only | no mesh, no regression | `festy-phase4-regression.png` |
| 7 | (none extra) | Noah from the roster announce, relayed fixes | `festy-mesh-noah-fix.png` |
| 7 | `-meshNodePrimary` | my dot from the node; `my location source=node` in the log | `festy-mesh-nodeprimary-fix.png` |
| 8b | (none extra); `-mockOpenFeed`; `-mockOpenQuickMessage`; `-mockNavigate friend-zoe` | feed badge, pin status, paused Noah; feed; quick messages; guidance | `festy-phase8b-map-fix.png`, `festy-phase8b-feed.png`, `festy-phase8b-quick.png`, `festy-phase8b-navigate-zoe.png` |
| 9 | `-mockMeshOwner -mockOpenMeshSettings` | owner settings: toggles, chat picker, 12 premade lines checked | `festy-phase9-settings-owner.png` |
| 9 | `-mockOpenMeshSettings` | member: read-only, "Only the crew owner can change this." | `festy-phase9-settings-member.png` |
| 9 | `-mockOpenMeshQR` | scan page: "No camera is available here", DEBUG paste field | `festy-phase9-qr-scan.png` |
| 9 | `-mockOpenMeshQR show` | show page with the code hidden (never revealed headlessly) | `festy-phase9-qr-show.png` |
| 9 | `-mockMeshConflict` (and `-mockMeshOwner`) | key conflict section, both 4-digit key ids, choices (owner: delete-in-console note) | `festy-phase9-conflict.png`, `festy-phase9-conflict-owner.png` |
| 9 | `-mockOpenMeshQR -mockMeshScan other` / `-mockMeshConflict … other` / `… demo` / `-mockMeshOwner -mockMeshConflict … other` | scan outcomes: not this crew's key / crew key saved / already joined / owner keeps | `festy-phase9-scan-not-crew.png`, `festy-phase9-scan-joined.png`, `festy-phase9-scan-already.png`, `festy-phase9-scan-owner.png` |
| 9 | `-niTokenSpike` | map unchanged as a member; diagnostics log has the byte count | `festy-phase9-regression-map.png` |

Not verifiable headlessly (no tap tool): Save in Mesh settings and its echo, the reveal gesture and auto-hide, the replace confirm, "Use the crew's key" / "Keep mine".
