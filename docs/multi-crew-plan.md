# Multiple crews per phone and node: review and plan (draft, 2026-10-14)

Status: DRAFT for Natan's approval. Nothing here is built. Source idea: lora note 41 (`build/handoff/lora-improvement-notes.md`).

## 1. The idea as asked
"A message carries a list of crew keys; a crew holding one of them can read it." Goal: one phone and one node in several crews, and a message that reaches more than one crew.

## 2. Review: why a key list alone does not work
There are two layers of encryption (spec section 1):
1. **The Meshtastic channel (node layer).** Every packet travels on one channel, encrypted with that channel's PSK. A node only decrypts, and only hands to its phone, packets on channels it holds. Today each node holds exactly one channel, its crew's (spec 13.1, layout `crew-only`).
2. **The envelope (phone layer).** Inside the packet, a `FestyEnvelope` sealed with the crew's `envelopeKey`, tagged with a 4-byte `key_id`.

A key list only changes layer 2. A message sent on crew A's channel never reaches crew B's phones, whatever keys it lists, because crew B's nodes cannot decrypt the channel and drop the packet. So:
- **If the sender's node holds both crews' channels,** it must transmit once per channel anyway. Each copy can then be sealed with that crew's own key, as today, so the key list adds nothing.
- **For one transmission to reach two crews,** both crews' nodes need a shared channel, which means a shared key. That is a new joint crew, a "linked crew". The shared key replaces the key list.
- **Size.** Wrapping a content key per crew costs about 48 bytes per crew against the 212-byte cap. A 160-byte text would then fit one crew at most.

Conclusion: keep one key per envelope (no wire change). Do multi-crew with one channel per crew on the node. Add "linked crews" later if one-transmission broadcast to several crews matters.

## 2b. Option C: one transmission for several crews (Natan's idea, made workable)
Natan's key list works if every festy node also holds one shared **carrier channel**, with the same PSK for all festy nodes:
- **How it works.** Envelopes for several crews go once on the carrier channel. The body is sealed with a random per-message key, and that key is wrapped once per target crew (4-byte `key_id` + wrapped key). A phone opens the wrap whose `key_id` it holds; every other phone drops the message.
- **Size.** With a 16-byte message key and AES key wrap, each target crew costs about 28 bytes. Envelope overhead is 24 bytes, cap 212. An event (about 60 bytes) fits up to 4 crews; a text shrinks from 160 to about 100 bytes for 3 crews. So message size, not channel slots, sets the crew limit.
- **Airtime.** One send instead of one per crew. All channels share the same radio slot, so this is a real saving.
- **Privacy.** The carrier PSK ships in every festy app, so treat it as public. Envelope contents stay secret: only crews in the list can open them. Anyone can see that festy envelopes exist, and their sender node, sizes and the listed `key_id`s. Today only crew members see those. Positions must NOT go on the carrier channel, because a native position is protected by the channel PSK alone. They stay on each node's home crew channel.
- **Cost.** A wire-format change (envelope version 2, spec Draft 10): new vectors, Python reference, and the old and new apps cannot read each other's carrier messages. Every festy node near the carrier traffic decrypts and forwards all festy envelopes to its phone, which drops the ones it can't open (more Bluetooth traffic, more phone work).
- **Linked crews (D4, later) become simpler:** a link is just a key both crews hold, and it goes in the same key list.

## 2c. Clarifications (2026-10-15)
- **Slots are local to each node.** A node has slots 0 to 7, and each slot holds one channel (one crew's key). Slot 0 holds that node's home crew, and its other crews sit in slots 1, 2, and so on. Crew Y can be in my slot 2 and in my friend's slot 0. A node's native position goes out on its own slot 0, its home crew.
- **The "second lock" is key wrapping, not a shared password.** For each multi-crew message the phone (1) makes a fresh random 16-byte key, (2) seals the content with it, (3) for each target crew seals a copy of that key with the crew's own key and labels it with the crew's 4-byte id. A receiver finds the label of a crew it is in, unwraps the key, then opens the message. Crews coordinate nothing. Linked crews (D4) would add a shared key, used the same way.
- **Two different limits under option 3.**
  - **Crews I can be in:** 8 slots minus home, the shared festy channel and the SOS leaves 5 others, so 6 crews in total.
  - **Crews one send can reach:** set by size. Each target crew costs about 28 bytes (4 id + 16 wrapped key + 8 check); the cap is 212 bytes with about 24 bytes of overhead. That fits about 5 crews for a position message (body about 40 bytes), 4 for an event (about 60) and 3 for a 100-character text.
  - **Overflow:** a send to more crews than fit is split into two sends automatically. 2-byte crew labels would save 2 bytes per crew, at a small risk of a receiver trying the wrong key. Numbers are estimates until the spec work.
- **Option 3 preferred by Natan (2026-10-15), not yet final.**

## 3. Constraints found in the code and spec
- **Positions go out on one channel only.** The firmware sends the node's own position on the lowest-index channel with non-zero position precision (spec 13.1). In several crews, my node beacons natively to one crew only, my **home crew** (channel 0). Receiving every crew's positions works, because the node decrypts all its channels.
- **Channel slots.** A node has 8 channel slots, and the SOS (section 13.6) temporarily uses slot 1. The spec forbids any enabled channel at 1 to 7 (13.1, 13.5 connect removal), refuses `PRIVATE_APP` off channel 0 (`notCrewChannel`), and refuses direct packets while extra channels exist (`extraChannelEnabled`).
- **MeshKit binds one crew per object.** `CrewCipher` rejects any other `key_id` (`keyIdMismatch`). `Session.requireCrew` holds one crew (decision N22 is open for exactly this). `DeliveryEngine` already takes a `channelIndex`.
- **festy is one crew per user.** `myCrew(uid:)` picks one entry of `userGroups` (which already lists several), and `CrewModel` holds one `groupId`. `MeshKeyService` keeps one Keychain invite tied to one crew by `meshKey.groupId`.
- **Airtime.** Each extra crew multiplies my envelope traffic (events, roster announces, receipts) by the number of crews sent to.

## 4. Recommended design
- **Node layout `multi-crew`** (spec Draft 10, section 13): channel 0 is the home crew (PRIMARY, position precision 32). Channels 1..k (k ≤ 3) are the other crews (SECONDARY, position precision 0, so positions stay on the home crew). The SOS takes the first free slot above them, not always slot 1.
- **Spec rule changes.** The crew match holds per crew (its channel at its index). The connect removal removes only channels that are not one of my crews. `notCrewChannel` becomes "a `PRIVATE_APP` packet must go on the sealing crew's channel". `extraChannelEnabled` (direct packets) stays as is, since festy sends no direct packets. N22 closes: the gate checks the crew that sealed each packet.
- **No envelope wire change.** `key_id` already tells a receiver which key opens it. Vectors are needed only for the node-config diffs of the new layout.
- **MeshKit (tag 0.3.0).** A `CrewKeyring` that opens by `key_id`. A `Session` crew set. A `NodeConfigPlan` for the multi-crew layout, with check-only, apply and readback. One `DeliveryEngine` per crew sharing the session, each with its own store file and channel index, plus an inbound dispatcher by `key_id`. A `RosterAnnouncePolicy` per crew.
- **festy.**
  - **Data.** All my crews come from `userGroups`. Keychain storage is per crew, one invite per key id, with a `gid -> keyId` map that replaces `meshKey.groupId`. Each crew gets its own `MeshKeyService`.
  - **UI.** One active crew on the map at a time, with a crew switcher. Feed badges and notifications come from all crews. The quick-message sheet gets a "send to" crew picker.
  - **Positions.** My own position reaches non-home crews through Firebase while I have service. Offline, only my home crew sees my node; see decision D3.
  - **Mesh.** One runtime holds all crews. Relay, roster and events run per crew. Node setup writes the whole crew set.
- **No new Firebase rules.** Every path is already per `$gid`.

## 5. Phases (one chat each; lora phases follow lora's CLAUDE.md process)
| # | Repo | Goal | Ends with |
|---|---|---|---|
| M1 | lora | Spec Draft 10: layout `multi-crew`, per-crew crew match, connect removal, crew-channel rule, SOS slot, N22. Spec adversary, then vectors (node-config diff, connect and send-gate cases) and the Python reference. | commit |
| M2 | lora | `CrewKeyring`, `Session` crew set, multi-crew `NodeConfigPlan`, an engine per crew with an inbound dispatcher, simulator support for two crews. Exit review. | tag `0.3.0` pushed |
| M3 | festy | Crews data: `myCrews`, per-crew Keychain secrets and key services, crew switcher, active-crew state. No mesh changes yet. | commit |
| M4 | festy | Mesh multi-crew: bump to 0.3.0, one runtime with a crew set, node setup for the set, per-crew relay, roster and events, the send-to picker, a mock with two crews. | commit; hardware check F |
| M5 | both, optional | Linked crews: a shared key minted by one owner and accepted by the other crew's owner, held as one more channel. One transmission then reaches both crews (the original idea). | later |

**Hardware check F** (new row in `docs/mesh-acceptance.md`): three phones and three nodes; phone 1 is in crews X (home) and Y. Expected:
- Phone 1 sees X and Y positions over LoRa.
- X sees phone 1's node position natively. Y sees it via Firebase only.
- A quick message sent to "X and Y" arrives in both crews.
- An SOS still works with two crew channels on the node.

## 6. Decisions
**Decided (Natan, 2026-10-14):**
- **D1 Map: every crew on one map.**
  - Filter by crew (all its members), then sub-filter to individuals in that crew's list.
  - Each crew has a colour.
  - A member's map icon gets a glowing ring in their crew's colour. Someone who shares several of my crews, directly or through a linked crew, shows all those colours: the ring is split evenly into one arc per crew (1 full, 2 halves, 3 thirds; it scales to more).
- **D2 Crews per node:** 3 if each crew needs its own copy of a message. If one message can serve all crews (option C below), the limit is set by message size instead; revisit.
- **D4 Linked crews:** plan later.
- **Risks 1 and 2:** accepted. Before any phone gets the multi-crew build, tell Natan that every crew member needs it first (rollout gate, see 7).

**Open:**
- **D5 One transmission for several crews:** option C, a shared festy carrier channel plus a key list in the envelope (section 2b), or per-crew copies (section 4).
- **D3 decided (Natan): position over LoRa to every crew while I have no service.**
  - **Timestamps.** Every position carries the time of the fix itself, never the time it was received or uploaded. Readers show the newest.
  - **Relay to Firebase.** A crew member with service who hears my LoRa position uploads it for me only when its fix time is newer than what Firebase holds.
  - **Already built for the home crew** (Phases 2, 3 and 7): `live/` keeps the real `fixTs` (the heartbeat no longer restamps it), relays write `relayed/$gid/$uid`, and readers merge `live` and `relayed` by newest `fixTs`.
  - **Races are safe.** The rule `fixTs > data.fixTs` makes the first upload win; later equal or older uploads are refused and the relayer quietly drops them. The rule also refuses a `fixTs` more than 2 minutes in the future or over 24 hours old.
  - **Why a separate slot.** Relayers write a separate `relayed/` entry rather than my own `live/`, because the rules let only me write `live/`. Readers merge the two, so the result is the same as updating my entry.
  - **New work:** a phone-sent position envelope (new body type) for crews other than my home crew, sent every few minutes while the node has a fix. Their relayers upload it the same way.
  - **Timestamps always come from the device where the location came from.** A node fix carries the node's GPS time (satellite time). A phone fix carries the phone's own fix time. Relayers copy the time and never restamp it. A clock correction, if added, is learned while online (Firebase's server time offset) and applied offline to the phone's own clock. It never needs service at send time.
  - **Phone dead (Natan, 2026-10-14):** the node must keep broadcasting its position, with its crew setup, on its own. It does, but stock firmware sends the native broadcast on one channel only, so with the phone dead only the home crew gets it over LoRa. Other crews keep the last relayed or Firebase position. Let the user choose which crew is home. Reaching every crew without the phone would need firmware changes or a channel all those crews share (see D4); note it, don't plan it.
  - **Known gap:** phone clock skew. A wrong phone clock can make a fix look newer or older than it is. The fix (correcting the clock with Firebase's server time offset) is still deferred; reconsider it here.

## 7. Risks
- **Unverified firmware behaviour.** Secondary-channel receive and forward to the phone, and positions staying on channel 0, are firmware behaviour. Both get checked in hardware check F.
- **Airtime.** Doubling events and announces on a busy festival mesh. Mitigation: D2 cap, and announces only to crews that need them.
- **Mixed versions.** A 0.2.0 phone connecting to a multi-crew node sees extra channels and, on a crew node, removes them (the current connect removal). Every crew member needs the 0.3.0 build before multi-crew nodes go out.

## Check closure (2026-12-03)

| Check (file:line) | State | Evidence or reason |
|---|---|---|
| docs/multi-crew-plan.md:48 1-byte tag computation and node passes only held-channel packets; two nodes, same crew, different slots (this line is in a draft section 2d that is uncommitted in the main checkout at closure time) | WAIVED (Natan 2026-12-03, not validated in real life) | tag and two-node slot test not run |
| docs/multi-crew-plan.md:108 (committed line 96, Risks) secondary-channel receive/forward, positions on channel 0, multi-crew hardware check F | WAIVED (Natan 2026-12-03, not validated in real life) | multi-crew check F not run; not the mesh-acceptance F rows |
