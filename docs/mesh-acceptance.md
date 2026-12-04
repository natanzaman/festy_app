<!-- Phase 9 of docs/mesh-integration-plan.md. Every hardware row is UNVERIFIED until it has been run on real phones and nodes, or WAIVED by Natan (closed without running); write the date, the phones and the result into its Status cell. -->

# Mesh acceptance checks

Hardware: two (C: three) iPhones with festy from the same build, two T1000-E (or other Meshtastic) nodes, one crew in the real Firebase project with `database.rules.json` deployed (`firebase deploy --only database`; deployed 2026-10-14 from `59190e2`). Diagnostics on each phone: `Documents/festy-diagnostics.log` (see `CLAUDE.md`); Console.app shows the `[Festy]` mesh lines in debug builds only, while the on-phone file has them in every build. Never photograph or copy a QR, invite, PIN or key into these notes.

## A: positions over LoRa + the cloud roster

| # | Steps | Expected | Status |
|---|---|---|---|
| A1 | Phone 1 (owner) creates the crew, opens Mesh, pairs node 1 (iOS asks for the BLE PIN), sets it up. | `groups/$gid/meshKey` created once; Keychain holds the same invite; status row "crew channel". | PASS 2026-10-18, Jewsy (iPhone 16 Pro, `d2b972f`), node A: existing crew, pair (iOS bond kept from Meshtastic, no PIN asked), setup Done, status "connected · crew channel · fix 40s ago · Location: phone · Chat: quick". Key in Firebase/Keychain not inspected (secret); inferred from "crew channel". |
| A2 | Phone 2 joins the crew with the join code, opens Mesh, pairs and sets up node 2. | Phone 2 adopts the cloud key (no conflict section); `meshNodes/$gid/<uid>` written for both. | PASS (old build) 2026-10-18, Otters (iPhone 13) on festy `214e9e9` (MeshKit 0.3.0, set up for F8), node B: joined with the code, no conflict section, setup Done, "crew channel"; both maps show each other. `meshNodes/` not inspected. |
| A3 | Phone 2 goes out of mobile data (flight mode + Bluetooth on) and walks 300 m+. | Phone 1 shows phone 2's dot "via mesh" from node 2's GPS, attributed through the cloud roster. | PASS 2026-10-20 (one phone: Otters gone; roles swapped): node B (Otters' node, attributed via `meshNodes/`) left at home on a windowsill, Natan walked ~0.3 mi with Jewsy + node A (14:52-15:20 local). Jewsy's guidance card for Otters read "via mesh · <age>" throughout and the age matched the log (22:09:18Z packet → "66 s", "3 min", "6 min"; 22:17:18Z → "6 s"); distance and bearing followed. Range: B's packets stopped past ~0.2-0.3 mi downhill (gaps 21:59→22:09Z, 22:09→22:17Z), resumed on the way back. The member sheet says "Live, last fix N min ago" without the source (wording note, not a fail). Earlier: PARTIAL 2026-10-18 14:08-14:14 local, Otters + node B walked 300 m in flight mode (BT on), Jewsy + node A at home online: Jewsy's log has node B (5e95) positions over LoRa every ~120 s plus button-press extras (21:08:32 … 21:16:33Z); `meshNodes/` holds both nodes. Natan saw the dot move only at those times and no "via mesh" label: the cadence is the node's 120 s (expected), the label is not confirmed (re-check on the guidance card). One `unknown_routing_result` note for 5e95. |
| A4 | Lock phone 1 for 5 min, then open it. | Mesh fixes kept arriving in the background (feed of positions not stalled at the lock time). | PASS 2026-10-18, Jewsy locked 20:16-20:28Z: node A's fixes logged every 120 s during the lock (20:16:54, 20:18:54, 20:20:54 …), no stall. Friend fixes not covered: node B sent no positions at all (see B note in the F rows). |
| A5 | Phone 1 in flight mode (Bluetooth on), node 1 on; force-quit festy, wait for iOS to relaunch it in the background (or reboot the phone and do not open festy). | Known gap: Bluetooth state restoration first needs the crew from Firebase (`store.myCrew(uid:)`), so with no network the restored link is not adopted until festy is opened with signal. Record what actually happens. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |

## B: relay, offline roster, node as my location

| # | Steps | Expected | Status |
|---|---|---|---|
| B1 | Phone 2 offline with node 2 near phone 1 (online); phone 3 (no node) far away. | Phone 1 uploads phone 2's fixes to `relayed/`; phone 3 sees phone 2's dot move. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |
| B2 | A member whose phone never wrote `meshNodes/` (fresh install, offline) sets up a node. | Their roster announce lands; phone 1 attributes and relays their fixes. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |
| B3 | Build with `mesh.nodeIsPrimaryLocation` on (`-meshNodePrimary` in a DEBUG build), phone in a pocket for 1 h. | My dot and `live/` follow the node's GPS; status row `Location: node`; battery drain noted for phone and node; background receive held. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |

## C: events on air, relay, auto-here latency

| # | Steps | Expected | Status |
|---|---|---|---|
| C1 | Phones 1 and 2 offline, both nodes ready. Phone 2 taps "Going" on a pin, then sends a premade message. | Phone 1 shows the status on the pin and the message in the feed within a minute; receipts retried at most 3 times. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |
| C2 | As C1, with phone 1 online and phone 3 far away. | Phone 3 sees phone 2's status via `relayedIntents/` and the message via `feed/` (one entry, not duplicated). | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |
| C3 | Phone 2 offline walks into a pin's arrival radius with the node's position interval at 120 s. | Phone 1 shows "here" for phone 2; note the delay from arrival to display. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |
| C4 | Owner turns chat off in Mesh settings. | Feed and quick-message buttons disappear on every phone; no events go on air. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |

## D: offline QR join outdoors

| # | Steps | Expected | Status |
|---|---|---|---|
| D1 | Phone 1 (owner): Mesh, Show QR, hold to show. Phone 2 (member, offline, no key yet): Mesh, Scan QR, allow the camera, scan. | Phone 2: "Crew key saved"; its node can be set up and joins the channel; the QR hides on release / after 30 s / when phone 1 leaves the app. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |
| D2 | Phone 2 already has the key and scans again. | "Already joined". | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |
| D3 | Phone 2 has a different key and is offline (cloud key unknown), scans phone 1's QR. | Confirm "Replace this phone's crew key?" first; after Replace the key changes and node setup is offered again. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |
| D4 | Owner scans a member's QR of a different key. | "You own this crew": nothing replaced. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |
| D5 | Camera permission denied in Settings, then Scan QR. | "Camera access is off for Festy…" and no crash; no permission prompt on a phone without a camera. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |

## E: Precise finder over mesh (NI token size)

| # | Steps | Expected | Status |
|---|---|---|---|
| E1 | DEBUG build on a UWB iPhone (11 or later): launch with `-niTokenSpike`, or Mesh, Debug, "Measure NI token size". Read `NI token spike:` in the diagnostics log. | One line with the archived `NIDiscoveryToken` byte count (the token itself is never logged). | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |

Simulator reading (iPhone 16 simulator, 2026-10-14, `-mock -mockCrew -mockMesh -niTokenSpike`): `NI token spike: archived discoveryToken is 297 bytes`. The simulator reports Nearby Interaction as supported and hands out a token, so this is a real archive but not a device's; confirm with E1. At 297 bytes it is over the ~150-byte budget in the plan and over the 212-byte envelope cap, so an over-mesh find request cannot carry the archived token in one envelope; the spec forbids chunking, so it needs another design (decision for the lora `decisions.md`).

## F: MeshKit 0.5.0 (location policy, radio clock, reconnect)

Run on festy main `d2b972f` (MeshKit 0.5.0) and later. Nodes: A, B (SenseCAP T1000-E), R (LILYGO T-Echo Plus), layout crew-only (`~/lora_project/docs/hardware.md`).

| # | Steps | Expected | Status |
|---|---|---|---|
| F1 | Radio clock: a node with no GPS time (indoors, fresh boot) connects to a phone. | festy writes `set_time_only`; the firmware accepts it without a passkey, inside the open edit transaction, and leaves it alone when it already has GPS time. | PARTIAL 2026-10-18, Jewsy + node A: node power-cycled indoors still got a lock (sats 15), so no-GPS-time was not reached; two handshakes with no `radio_clock` wait/failed line; firmware acceptance not observable from the phone (MeshKit has no success note, reported to the lora hub as MK-1). |
| F2 | Own-position stamps: node with a GPS lock, then moved indoors until it loses lock. | Position packets carry the GPS time; after lock is lost the old stamp is kept and the crew marker ages ("last seen") instead of looking live. Record whether stamps are always GPS time (decides whether rule 10 can go). | PARTIAL 2026-10-18, Jewsy + node A with a lock (sats 15-17): own packets `gps=none`, `fix=0..12s`: stamps are the send time (`Position.time`), not GPS time (`Position.timestamp` absent), so rule 10 must stay. Reported to the lora hub (MK-2: `position_flags` TIMESTAMP not set). Lock-loss ageing not run yet. |
| F3 | Own-position cadence: count the node's own position packets in the log over 10 min. | About one every 120 s. | PASS 2026-10-18, Jewsy + node A (sats 15-19, indoors): own position packets at 20:10:53, 20:12:53, … 20:26:55Z, every 120 s ±1 s for 16 min, also while locked; Otters received the same packets over LoRa 0.7-7 s later. |
| F4 | Background reconnect (F40-FR-1), also right after a same-launch pairing: phone locked, node power-cycled or walked out of BLE range and back. | The link comes back without opening festy; no connect timeout on the restored link; note how long it takes. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |
| F5 | Check B (RV2-1): DEBUG build `-meshNodePrimary`, node ready, app in the background, node powered off for 6 min, then back on. | `live/` and `my location source=phone` resume without foregrounding; with the node back, the source returns to node. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |
| F6 | Location policy on the map: one member seen both via mesh and the cloud. | Newer fix wins; "via mesh" label right; accuracy circle matches the node's precision bits (`coarseAccuracyM`); no source flapping; marker reads "last seen" after 15 min; arrow and finder hand over to the phone fix when the node's fix goes stale. | PASS 2026-10-20 (one phone), Jewsy + node A, Otters seen only via node B (Otters' cloud entry is old and offline, so the mesh fix won): label "via mesh · <age>" all through the walk, never flapping to cloud; marker bright when fresh, dimmed at minutes old, grey after B was switched off (22:21Z); at 22:43Z card "via mesh · 21 min ago", at 23:37Z member sheet "Last seen 3:21PM". ±60 ft shown for a prec=32 fix. WAIVED (Natan 2026-12-03): hand-over to the phone fix (needs a second phone, gone since 2026-10-18). Follow-up: green "You're here" on the 21-min-old fix (see Follow-ups). |
| F7 | Fixed-position node (RV-3): set a fixed position once on node R. | Its marker reads "last seen <days>", not live. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |
| F8 | Store swap (0.4.0 `AtomicJSONFile`): a phone paired on the old build is updated to this build. | Still paired, same crew key, no re-pair asked. | PASS 2026-10-18, Otters (iPhone 13), node B: paired and set up on festy `214e9e9` (MeshKit 0.3.0), new build `d2b972f` (0.5.0) installed over it: still paired, "crew channel", no pair/PIN/QR/key prompt; Jewsy and Otters see each other on the map. |
| F9 | Receipts under load: 10 quick messages in a row between two offline phones. | Every message arrives once; receipts within the retry limit. | WAIVED (Natan 2026-12-03, not validated in real life); see Check table |

## Follow-ups from the phone tests (to look into)

- **FIXED 2026-10-21 (T3R-2, lora review):** a mesh/relayed fix over 15 min old (cloud: no fix and no heartbeat for 15 min, the marker rule) now shows a grey pin and "They were here <age>" instead of the green check (`Navigation.arrived`/`nearOldFix`/`freshnessAgeMs`). Not yet seen on a phone. Original note: **"You're here" on an old fix** (2026-10-20, Natan: log as a follow-up): the guidance card showed the green "You're here" for Otters from a mesh fix 21 min old ("via mesh · 21 min ago"). At a festival you would be standing where the friend was, not where they are. Look at gating arrival on fix age (e.g. not past `LastSeen.afterMs`, or reword to "You're where they were seen <time>"). Code: `NavState.arrived` (App/CrewModel.swift), card in App/NavViews.swift.
- **Member sheet hides the source**: under 15 min a mesh fix reads "Live, last fix N min ago" with no "via mesh" (only the guidance card says it). Wording note from A3.

## Simulator checks that are verified

All on the iPhone 16 simulator with `-mock -mockCrew -mockMesh` plus the flags shown; screenshots under `build/`.

| Phase | Flags | What it shows | Screenshots |
|---|---|---|---|
| 4 | (none extra); `-mockNavigate friend-ava` | Ava, Milo, Zoe from the mesh; guidance card "via mesh · just now" | `festy-phase4-mesh.png`, `festy-phase4-mesh-nav.png` |
| 4 | `-mockMeshUnpaired -mockMeshAutoPair` | scan → pair → PIN → check → apply → "Done. The node is set up for your crew" | `festy-phase4-pair-1-scan.png` … `festy-phase4-pair-5-done.png` |
| 4 | `-mock -mockCrew` only | no mesh, no regression | `festy-phase4-regression.png` |
| 7 | (none extra) | Noah from the roster announce, relayed fixes | `festy-mesh-noah-fix.png` |
| 7 | `-meshNodePrimary` | my dot from the node; `my location source=node` in the log | `festy-mesh-nodeprimary-fix.png` |
| 0.5.0 (Task 3 step 0, 2026-10-18, `d2b972f`) | `-meshNodePrimary` | selector switches to the node end to end: `my location source=node` in the log ~10 s after launch (the mock node sends a stamped own position); my dot from the node | `festy-task3-step0-nodeprimary.png` |
| 8b | (none extra); `-mockOpenFeed`; `-mockOpenQuickMessage`; `-mockNavigate friend-zoe` | feed badge, pin status, paused Noah; feed; quick messages; guidance | `festy-phase8b-map-fix.png`, `festy-phase8b-feed.png`, `festy-phase8b-quick.png`, `festy-phase8b-navigate-zoe.png` |
| 9 | `-mockMeshOwner -mockOpenMeshSettings` | owner settings: toggles, chat picker, 12 premade lines checked | `festy-phase9-settings-owner.png` |
| 9 | `-mockOpenMeshSettings` | member: read-only, "Only the crew owner can change this." | `festy-phase9-settings-member.png` |
| 9 | `-mockOpenMeshQR` | scan page: "No camera is available here", DEBUG paste field | `festy-phase9-qr-scan.png` |
| 9 | `-mockOpenMeshQR show` | show page with the code hidden (never revealed headlessly) | `festy-phase9-qr-show.png` |
| 9 | `-mockMeshConflict` (and `-mockMeshOwner`) | key conflict section, both 4-digit key ids, choices (owner: delete-in-console note) | `festy-phase9-conflict.png`, `festy-phase9-conflict-owner.png` |
| 9 | `-mockOpenMeshQR -mockMeshScan other` / `-mockMeshConflict … other` / `… demo` / `-mockMeshOwner -mockMeshConflict … other` | scan outcomes: not this crew's key / crew key saved / already joined / owner keeps | `festy-phase9-scan-not-crew.png`, `festy-phase9-scan-joined.png`, `festy-phase9-scan-already.png`, `festy-phase9-scan-owner.png` |
| 9 | `-niTokenSpike` | map unchanged as a member; diagnostics log has the byte count | `festy-phase9-regression-map.png` |

Not verifiable headlessly (no tap tool): Save in Mesh settings and its echo, the reveal gesture and auto-hide, the replace confirm, "Use the crew's key" / "Keep mine".

## Check table (recorded 2026-12-03)
Every row above, with a state, so the Task 3 handoff can count as complete. PASS rows are as written above. Since 2026-10-18 only one phone (Jewsy, iPhone 16 Pro) is available: Otters (iPhone 13) is gone.

| Row(s) | State | Reason, and what unblocks it |
|---|---|---|
| A1, A3, A4, F3, F6, F8 | PASS | dates and evidence in each row above (F6: the phone hand-over part WAIVED (Natan 2026-12-03, not validated in real life)) |
| A2 on the 0.5.0 build | WAIVED (Natan 2026-12-03, not validated in real life) | needs a second phone; A2 passed only on the old build `214e9e9` |
| B1, B2, C1, C2, C3, C4, D1, D2, D3, D4, D5, F9 | WAIVED (Natan 2026-12-03, not validated in real life) | need a second (C2, B1: third) phone with festy from the same build. Unblocks: Natan with two or three iPhones |
| A5 | WAIVED (Natan 2026-12-03, not validated in real life) | one phone is enough: flight mode, force-quit, wait for a background relaunch. Unblocks: Natan with Jewsy and node A |
| B3 | WAIVED (Natan 2026-12-03, not validated in real life) | one phone is enough: `-meshNodePrimary` DEBUG build in a pocket for 1 h. Unblocks: Natan |
| F4 | WAIVED (Natan 2026-12-03, not validated in real life) | one phone is enough: locked phone, node power-cycled or walked out of range. Unblocks: Natan |
| F5 (hardware check B, RV2-1: iOS keeps low-accuracy GPS in the background) | WAIVED (Natan 2026-12-03, not validated in real life) | one phone is enough; steps in the F5 row. Unblocks: Natan |
| F7 | WAIVED (Natan 2026-12-03, not validated in real life) | needs a node set to a fixed position once (node R). Unblocks: Natan with a third node, or node B reconfigured |
| E1 | WAIVED (Natan 2026-12-03, not validated in real life) | Jewsy has UWB, so one phone is enough (DEBUG `-niTokenSpike`). Unblocks: Natan |
| F1 | WAIVED (Natan 2026-12-03, not validated in real life) (the no-GPS-time case) | the node still got a lock indoors, so `set_time_only` was never needed; success not observable (MK-1). Unblocks: a node with no GPS time, e.g. fresh boot where it cannot see the sky |
| F2 | FAIL (stamp part, finding MK-2); lock-loss ageing WAIVED (Natan 2026-12-03, not validated in real life) | own packets carry the send time, not GPS time (MK-2, `docs` task3 findings); the rule that ages markers must stay. Lock-loss ageing not tried |
| T3R-1 bench (node A flags 811 to 939, replaces the foil test) | WAIVED (Natan 2026-12-03, not validated in real life) | flags set on node A 2026-10-21; bench steps 1 to 6 wait on Natan |
