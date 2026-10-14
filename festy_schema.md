# Festy — Backend Schema Outline

As of Sep 30, 2026. Exported from the Festy schema doc in claude.ai; that doc is the source of truth.

> **Sync this change to the claude.ai schema doc.** Updated 5 Oct 2026: festival venue data now ships as bundles, `meta.eventId` is validated, and a crew picks its festival when it is created (see "Festival data" below).
>
> **Sync this change too.** Updated 14 Oct 2026 (mesh plan phase 2): new nodes `groups/$gid/meshKey`, `groups/$gid/meshConfig`, `config/mesh`, `meshNodes/`, `relayedIntents/`, `feed/`; `relayed/` is now specified and enforced; `intents` gains `checkedIn`/`cleared` and an optional `at`. The master copy in claude.ai still needs the same edit.

## Overview

Festy v1 runs on one Firebase Realtime Database, with everything a crew shares stored under its `groupId`, so each phone subscribes to one crew and sees every friend move live.

Realtime Database fits better than Firestore here. Location writes arrive every few seconds per person, it is priced on storage and bandwidth rather than per write, and `onDisconnect` gives presence for free. Find My and AirTag locations are not readable by third-party apps, so every position in this schema comes from Festy's own Core Location fixes.

| Phase | What it adds | Map |
| --- | --- | --- |
| 1 · Friend finder (now) | Accounts, crews, join codes, live location, presence | MapKit default |
| 2 · Plan together | Pins, meetup spots, who's going, crew and personal schedules | MapKit default |
| 3 · Festival map | Stages, zones, set times, "near Main Stage" labels | Custom overlay |
| 4 · No-signal mode | LoRa mesh positions and status events (MeshKit), relayed to the cloud by any phone with service; Nearby Interaction pointing | Any |

**Phase 1 starts local.** The app talks to a `LocationStore` protocol, and the first implementation is a `MockLocationStore` that keeps these models in memory and simulates a few friends moving. Firebase comes in as a second implementation of the same protocol, tested first against the Firebase Local Emulator Suite, once two real phones need to see each other.

Conventions: coordinates are WGS84 degrees; timestamps are milliseconds since epoch, set with the server timestamp where possible; path variables use rules-file notation (`$gid`, `$uid`).

## Data tree at a glance

```
/
├── users/$uid                          public profile               phase 1
├── userGroups/$uid/$gid = true         crews I belong to            phase 1
├── joinCodes/$code                     code → groupId               phase 1
├── groups/$gid/meta                    crew meta                    phase 1
├── groups/$gid/members/$uid            crew members                 phase 1
├── groups/$gid/meshKey                 festymesh:// invite string   phase 4
├── groups/$gid/meshConfig              crew mesh settings           phase 4
├── config/mesh                         global mesh defaults         phase 4
├── live/$gid/$uid                      latest fix and presence      phase 1
├── relayed/$gid/$uid                   friend-relayed node fixes    phase 4
├── meshNodes/$gid/$uid                 node number per member       phase 4
├── pins/$gid/$pinId                    custom pins, meetups         phase 2
├── intents/$gid/$ref/$uid              going / maybe / here / ...   phase 2
├── relayedIntents/$gid/$ref/$uid       friend-relayed intents       phase 4
├── feed/$gid/$uid_$at                  relayed premade messages     phase 4
├── groupPlan/$gid/$itemId              shared crew schedule         phase 2
├── memberPlans/$gid/$uid/$itemId       each person's plans          phase 2
├── finds/$gid/$targetUid               Nearby Interaction requests  phase 4
└── events/$eid                         festival advert (bundle info) phase 3 (venues are in bundles)
    ├── meta                            dates, bounds, map
    ├── pois/$poiId                     stages, water, food
    ├── sets/$setId                     lineup set times
    └── zones/$zoneId                   area polygons
```

An account reaches its crew through a join code or its own index; everything the crew shares sits under that `groupId`. Pins and intents point at venue POIs (`poi:` refs), and plans point at lineup sets (`setId`).

## Users and presence

Each account has a small public profile plus a private index of its crews; presence lives on the location entry rather than its own tree.

`users/$uid` — readable by any signed-in user, writable only by its owner.

| Field | Type | Notes |
| --- | --- | --- |
| displayName | string | 1–40 characters |
| avatarColor | string | Hex; tints the friend's map marker |
| photoURL | string, optional | Firebase Storage URL |
| createdAt | number | Server timestamp |

`userGroups/$uid/$gid` = `true` — the crews this user belongs to. Only the user reads it, and it is written in the same update that joins or leaves a crew.

Presence is not a separate node. `online` and `lastSeen` sit on each `live/$gid/$uid` entry, because Realtime Database rules cannot check "shares a crew with me" against a separate presence tree. `$uid` is the Firebase Auth uid; the sign-in method is an open question below.

## Groups and join codes

A crew is created by one owner and joined with a 6-character code; the rules let you add yourself only when your write names a live code for that crew.

`groups/$gid/meta`

| Field | Type | Notes |
| --- | --- | --- |
| name | string | e.g. "Saturday crew" |
| createdBy | string | Owner's uid |
| createdAt | number | Server timestamp |
| joinCode | string | Current code |
| eventId | string, optional | Links the crew to a festival bundle; letters, digits, `_`, `-`, 1 to 40 characters |
| expiresAt | number | Festival end; cleanup deletes crew data after this |

`groups/$gid/members/$uid`

| Field | Type | Notes |
| --- | --- | --- |
| role | "owner" or "member" | |
| joinedAt | number | Server timestamp |
| joinedWith | string, optional | The code used to join; checked by the rules |

`joinCodes/$code`

| Field | Type | Notes |
| --- | --- | --- |
| groupId | string | |
| expiresAt | number | Matches the crew's `expiresAt` unless rotated sooner |

Join flow:

1. Read `joinCodes/$code` by its exact key; codes cannot be listed.
2. One multi-path update writes `groups/$gid/members/$uid` (with `joinedWith`) and `userGroups/$uid/$gid`.
3. Subscribe to `groups/$gid` and `live/$gid`, plus the phase 2 nodes later.

Codes use 32 characters (A–Z and 2–9, minus the look-alikes O and I), so 6 characters give about 1.07 billion combinations. The owner can rotate the code, which deletes the old `joinCodes` entry.

## Live location

Each member overwrites only their latest fix at `live/$gid/$uid`; no history is kept, which keeps cost and privacy exposure low.

| Field | Type | Notes |
| --- | --- | --- |
| lat, lng | number, optional | WGS84 degrees; removed while sharing is paused |
| acc | number, optional | Horizontal accuracy in metres; drawn as the uncertainty circle |
| heading | number, optional | Course in degrees; omitted when the device reports it invalid |
| speed | number, optional | Metres per second |
| fixTs | number, optional | When the phone took the fix (device clock) |
| ts | number | Server timestamp of the write |
| battery | number, optional | 0–1, so friends know why someone went quiet |
| zoneId | string, optional | Phase 3: the stage or zone the fix falls in |
| sharing | "live" or "paused" | Paused means no coordinates are written |
| online | boolean | Set to false by `onDisconnect` |
| lastSeen | number | Set by `onDisconnect` to the server timestamp |

Starting values to tune on real devices:

- Location manager: best accuracy with a 5 m distance filter.
- Writes: at most one every 5 s while moving, plus a 60 s heartbeat while still, so "last seen" stays fresh.
- Skip a fix that is much less accurate than the one already written, unless that one is going stale.
- Marker states by age (now − `fixTs`): under 2 min is live, 2–10 min is faded with "last seen", over 10 min is grey at the last point.

The gap between `fixTs` and `ts` shows how long a fix sat in the offline queue. Updating with the app in a pocket needs the location background mode; the permission choice is an open question below.

## Pins, meetups and who's going

Crews drop their own pins, turn any pin or stage into a meetup, and mark whether they're going, so the map shows who is headed where.

`pins/$gid/$pinId`

| Field | Type | Notes |
| --- | --- | --- |
| kind | "custom" or "meetup" | |
| title | string | |
| note | string, optional | |
| lat, lng | number | Copied from the anchor when there is one |
| icon | string, optional | SF Symbol name |
| anchorRef | string, optional | What it hangs off: `pin:<pinId>` or `poi:<eventId>:<poiId>` |
| meetAt | number, optional | Meetups only |
| createdBy | string | uid |
| createdAt | number | Server timestamp |
| expiresAt | number, optional | Hidden after this |

`intents/$gid/$ref/$uid` — `$ref` is any pin or venue spot in the same `pin:` or `poi:` form, which avoids the characters Firebase keys forbid (`.` `#` `$` `[` `]` `/`).

| Field | Type | Notes |
| --- | --- | --- |
| status | "going", "maybe", "here", "checkedIn" or "cleared" | "here" is set automatically on arrival; "checkedIn" counts as attending; "cleared" is a tombstone that outranks an older relayed status and never reaches the UI |
| etaAt | number, optional | When they expect to arrive |
| at | number, optional | When the status happened (device clock); rules accept `now - 72 h < at <= now + 10 min`. The app reads `eventTime = at ?? updatedAt`, so a queued offline write loses to a newer relayed one |
| updatedAt | number | Server timestamp |

Arrival: when a member's fix lands within about 25 m of a target they marked "going", the app flips their intent to "here" (starting value). "Let everyone know where I'm going" is just a pin or a tapped stage plus a "going" intent; it needs no node of its own.

## Schedules

Crew plans and personal plans share one item shape, and both are visible to the whole crew so friends know where each other will be; anything private stays on the device.

- `groupPlan/$gid/$itemId` — the shared crew schedule; any member can edit.
- `memberPlans/$gid/$uid/$itemId` — one person's plans; only they edit, the crew reads.

| Field | Type | Notes |
| --- | --- | --- |
| title | string | |
| startAt | number | |
| endAt | number, optional | |
| targetRef | string, optional | Where: a `pin:` or `poi:` ref, so the item shows on the map |
| setId | string, optional | A lineup set of the festival named in `targetRef` (`^[A-Za-z0-9_-]{1,40}$`); set ids are unique only inside one festival, so a set is identified by the festival id in `targetRef` plus `setId` |
| createdBy | string | uid |
| updatedAt | number | Server timestamp |

The app merges both lists into one crew timeline.

**Adding a set from the lineup** writes a normal personal plan: `title` is the artist, `startAt`/`endAt` are copied from the set, `targetRef` is the stage (`poi:$eventId:$poiId`) and `setId` is the set. When the set still resolves in the active festival, the app draws the set's live times, so a corrected bundle fixes everyone's schedule without rewriting plans; otherwise it falls back to the plan's own copy. Adding a set does **not** create a "going" intent on the stage: an intent for a set days away would go stale, and removing the set would not undo it.

## Festival data (phase 3)

**Venue data ships as festival bundles, not as database nodes.** A bundle is a folder (`festival.json`, one map image, icon PNGs) that is copied into the app, or later downloaded; see section 4 of `plan.md` for the format. It holds the map image and how it is placed on the ground, the kinds of place (stages, water, toilets, medical, food, entrances), every venue with its position and icon, and optionally the set times (`sets`: `id`, `artist`, `poiId`, `startAt`, `endAt`, plus optional `genre` up to 40 characters, `blurb` up to 280 and `image`, a path inside the bundle such as `artists/<id>.jpg`; the artist name is also the plan title, so it is capped at 80 characters). Adding a festival is a data drop, not a code change, and the app validates every bundle in `swift test`.

The database keeps only what the crew shares about those venues:

| Node | What it holds for festivals |
| --- | --- |
| `groups/$gid/meta/eventId` | The id of the festival bundle the crew uses (letters, digits, `_` and `-`, 1 to 40 characters). Optional: a crew can have no festival, or pick one privately on its own phone. |
| `intents/$gid/poi:$eventId:$poiId/$uid` | A member's going / maybe / here at a venue. Same shape as for a crew pin. |
| `pins/$gid/$pinId/anchorRef` | A meetup anchored to a venue (`poi:$eventId:$poiId`) or to another pin. |
| `groupPlan`, `memberPlans` `targetRef` | A plan at a venue, same ref format. |
| `pins/$gid/$pinId/icon` | Either an SF Symbol name or `fest:$kindId` to wear a festival kind's icon (40 characters at most, so kind ids are limited to 35). |

A crew made for a festival expires two days after the festival ends. Venue positions, zones, and sets live in the bundle, never in the database.

`events/$eid/meta` is kept for later remote delivery: it will only advertise `{name, startsAt, endsAt, timeZone, bundleVersion, bundleURL}` so a phone can fetch a newer bundle without an app update. The nodes `events/$eid/pois`, `zones` and `sets` from the earlier draft are no longer planned. They remain admin-written only.

## Offline and no-signal mode (phase 4)

Offline writes already work through the SDK's local cache; true no-signal mode adds a LoRa mesh relay and precise pointing. The relay design is built per `docs/mesh-integration-plan.md` (approved 2026-10-14). The nodes below are enforced by the rules as described; every rule also requires a phone-verified account (`auth.token.phone_number != null`).

- **Queued writes.** With disk persistence on, the Firebase SDK queues writes while offline and sends them on reconnect. Each write overwrites `live/$gid/$uid`, so only the newest fix survives, and `fixTs` keeps its true age (the heartbeat refreshes `lastSeen`, not `fixTs`).
- **Relay over the LoRa mesh (was Multipeer Connectivity).** Each member's Meshtastic node broadcasts its GPS position on the crew's encrypted channel (MeshKit, `~/lora_project`, spec `spec/PROTOCOL.md`); phones hear every node within radio range through their own node. Any phone with signal uploads the fixes it hears to `relayed/$gid/$uid`. Readers show whichever of `live` or `relayed` has the newer `fixTs` (merge rules in the plan). Hop limit is the mesh's (3), not a schema field.
- **Nearby Interaction.** The "point me to my friend" view exchanges discovery tokens through `finds/$gid/$targetUid` (requester and target only; see the rules file). It needs UWB-equipped iPhones on both ends.

`groups/$gid/meshKey` — a single string, the crew's `festymesh://` invite (channel id, key and crew name). Members read it; only the crew owner (`meta.createdBy`) writes it, and only to create it when absent or to delete it (rotation is delete then create; no overwrite). Validated: string, at most 200 characters, matching `^festymesh://join?v=1&id=[0-9a-f]{8}&k=[A-Za-z0-9_-]{43}&n=[^&#]{1,96}$`. The Keychain copy on each phone is canonical; a QR of the same string (Mesh sheet, Show QR / Scan QR) is the offline fallback.

`groups/$gid/meshConfig` — per-crew mesh settings, read by members, written only by the crew owner (Mesh sheet, Mesh settings; every premade line checked is written without `premade`). `config/mesh` holds the global default with the same shape; any phone-verified account reads it and no client can write it (it is set from the console or the Admin SDK, which bypasses rules). Hardcoded fallback when neither exists: enabled, chat `quick`, relay on, all premade codes.

| Field | Type | Notes |
| --- | --- | --- |
| enabled | boolean | Required |
| chat | "off", "quick" or "full" | Required; `full` (free text) is defined but its UI is deferred |
| relay | boolean | Required; whether members upload what they hear |
| premade/$code | `true` | Optional map of enabled premade message codes; keys are 1 to 5 digits |
| updatedAt | number | Required, server timestamp |

`meshNodes/$gid/$uid` — which Meshtastic node belongs to which member, so a relayer can attribute a heard fix. Members read; each member writes or deletes only their own entry (the leave-crew multi-path update also removes it).

| Field | Type | Notes |
| --- | --- | --- |
| nodeNum | number | Integer 1 to 4294967295 (the node's 32-bit id) |
| updatedAt | number | Server timestamp |

`relayed/$gid/$uid` — the newest fix heard over the mesh for member `$uid`. Members read. Any member writes it for **another** member (`auth.uid != $uid`, and `$uid` must be a member); your own position comes only from `live/`. Writes by others must carry data (they cannot delete); only the subject `$uid` may delete their own entry (done when leaving the crew), so delete-and-recreate cannot bypass the forward-only `fixTs`. Relay attribution is honest-insider only (any member could forge a fix; accepted, see the plan).

| Field | Type | Notes |
| --- | --- | --- |
| lat, lng | number | WGS84 degrees, same ranges as `live` |
| acc | number, optional | Metres, ≥ 0 |
| fixTs | number | The node's fix time; rules accept `now - 24 h < fixTs <= now + 120 s`, and it must be strictly greater than the stored `fixTs`, so two relayers racing cannot replace a newer fix with an older one (`PERMISSION_DENIED` for the loser) |
| src | "node" | Only value |
| relayedBy | string | Must equal the writer's uid |
| ts | number | Server timestamp |

`relayedIntents/$gid/$ref/$uid` — a status event heard over the mesh for member `$uid` on a pin or venue ref (`$ref` has the same `pin:`/`poi:` format as `intents`). Same read and write rules as `relayed` (only the subject deletes). The app merges it with `intents` by `at`.

| Field | Type | Notes |
| --- | --- | --- |
| status | "going", "maybe", "here", "checkedIn" or "cleared" | `cleared` is a tombstone |
| at | number | When it happened on the owner's clock; `now - 24 h < at <= now + 10 min`, and never less than the stored `at` (equal is fine) |
| etaAt | number, optional | |
| relayedBy | string | Must equal the writer's uid |
| ts | number | Server timestamp |

`feed/$gid/$key` — premade messages heard over the mesh. `$key` is `<uid>_<at>` (`^[A-Za-z0-9]{1,128}_[0-9]{1,16}$`, and it must begin with the entry's `uid` plus `_`), so the same message uploaded by two relayers lands once. Members read; any member creates an entry, and nothing can be edited or deleted by clients (create-only).

| Field | Type | Notes |
| --- | --- | --- |
| uid | string | The member who sent the message; must be a member of `$gid` |
| code | number | Premade message code, integer 1 to 65535 |
| ref | string, optional | A `pin:` or `poi:` ref the message is about |
| at | number | When it was sent (sender's clock); `now - 24 h < at <= now + 10 min` |
| relayedBy | string | Must equal the writer's uid |
| ts | number | Server timestamp |

## Security rules

Everything under a crew is readable only by that crew's members, and each member writes only their own entries; the table is the policy and the snippet shows the core pattern.

| Path | Read | Write |
| --- | --- | --- |
| `users/$uid` | Any signed-in user | That user |
| `userGroups/$uid` | That user | That user |
| `joinCodes/$code` | Any signed-in user, by exact code | Crew owner |
| `groups/$gid/meta` | Members | Owner |
| `groups/$gid/members/$uid` | Members | Self to join or leave; owner to remove |
| `groups/$gid/meshKey` | Members | Owner, create-once or delete |
| `groups/$gid/meshConfig` | Members | Owner |
| `config/mesh` | Any signed-in user | Nobody (console / Admin SDK) |
| `live/$gid/$uid` | Members | That member |
| `relayed/$gid/$uid` | Members | Any other member, for a member (writes only, no deletes); `relayedBy` = self, `fixTs` strictly newer; the subject may delete their own |
| `meshNodes/$gid/$uid` | Members | That member (incl. delete) |
| `pins/$gid/$pinId` | Members | Any member creates; creator or owner edits |
| `intents/$gid/$ref/$uid` | Members | That member |
| `relayedIntents/$gid/$ref/$uid` | Members | Any other member, for a member (writes only, no deletes); `relayedBy` = self, `at` never decreases; the subject may delete their own |
| `feed/$gid/$key` | Members | Any member, create-only; `uid` is a member, key starts with `uid_` |
| `groupPlan/$gid/$itemId` | Members | Any member |
| `memberPlans/$gid/$uid/$itemId` | Members | That member |
| `finds/$gid/$targetUid` | Requester and target | Requester creates/ends, target answers, either removes |
| `events/**` | Any signed-in user | Admin only |

The membership check, shown on `live`:

```json
{
  "rules": {
    "live": {
      "$gid": {
        ".read": "auth != null && root.child('groups/' + $gid + '/members/' + auth.uid).exists()",
        "$uid": {
          ".write": "auth != null && auth.uid === $uid && root.child('groups/' + $gid + '/members/' + auth.uid).exists()",
          "lat": { ".validate": "newData.isNumber() && newData.val() >= -90 && newData.val() <= 90" },
          "lng": { ".validate": "newData.isNumber() && newData.val() >= -180 && newData.val() <= 180" },
          "ts": { ".validate": "newData.val() === now" },
          "sharing": { ".validate": "newData.val() === 'live' || newData.val() === 'paused'" }
        }
      }
    }
  }
}
```

The members rule, in words:

- You may delete your own membership (leave the crew).
- You may create your own membership as owner only when the crew does not exist yet.
- You may create your own membership as member only when `joinedWith` names an unexpired `joinCodes` entry for this crew.
- An owner may add or remove anyone.

This is a sketch: test every rule in the Firebase Emulator Suite before shipping, starting with crew creation and joining.

## Swift models

These Codable structs mirror the nodes one to one; path keys (`$uid`, `$gid`, `$pinId`) are not stored as fields, so attach them when you read a snapshot.

```swift
import Foundation
import CoreLocation

// users/$uid
struct UserProfile: Codable {
    var displayName: String
    var avatarColor: String      // hex, tints the map marker
    var photoURL: String?
    var createdAt: Int64         // ms since epoch, server timestamp
}

// groups/$gid/meta
struct GroupMeta: Codable {
    var name: String
    var createdBy: String
    var createdAt: Int64
    var joinCode: String
    var eventId: String?
    var expiresAt: Int64
}

enum MemberRole: String, Codable { case owner, member }

// groups/$gid/members/$uid
struct Membership: Codable {
    var role: MemberRole
    var joinedAt: Int64
    var joinedWith: String?      // join code used; checked by the rules
}

// joinCodes/$code
struct JoinCode: Codable {
    var groupId: String
    var expiresAt: Int64
}

enum SharingState: String, Codable { case live, paused }

// live/$gid/$uid
struct LiveLocation: Codable {
    var lat: Double?
    var lng: Double?
    var acc: Double?             // metres
    var heading: Double?         // degrees
    var speed: Double?           // m/s
    var fixTs: Int64?            // device time of the fix
    var ts: Int64?               // server time of the write
    var battery: Double?         // 0...1
    var zoneId: String?          // phase 3
    var sharing: SharingState
    var online: Bool
    var lastSeen: Int64?

    var coordinate: CLLocationCoordinate2D? {
        guard let lat, let lng else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }
}

enum PinKind: String, Codable { case custom, meetup }

// pins/$gid/$pinId
struct Pin: Codable {
    var kind: PinKind
    var title: String
    var note: String?
    var lat: Double
    var lng: Double
    var icon: String?            // SF Symbol name
    var anchorRef: String?       // "pin:<id>" or "poi:<eventId>:<poiId>"
    var meetAt: Int64?           // meetups only
    var createdBy: String
    var createdAt: Int64
    var expiresAt: Int64?
}

enum IntentStatus: String, Codable { case going, maybe, here, checkedIn, cleared }

// intents/$gid/$ref/$uid
struct Intent: Codable {
    var status: IntentStatus
    var etaAt: Int64?
    var at: Int64?               // when it happened (device clock); eventTime = at ?? updatedAt
    var updatedAt: Int64
}

// groupPlan/$gid/$itemId and memberPlans/$gid/$uid/$itemId
struct PlanItem: Codable {
    var title: String
    var startAt: Int64
    var endAt: Int64?
    var targetRef: String?       // "pin:" or "poi:" ref
    var setId: String?           // phase 3
    var createdBy: String
    var updatedAt: Int64
}
```

Writes that need the server clock (`createdAt`, `ts`, `lastSeen`) send `ServerValue.timestamp()` in place of the number. Phase 3 and 4 models come when those phases start.

The storage boundary the rest of the app depends on, implemented first by `MockLocationStore` and later by a Firebase store:

```swift
protocol LocationStore {
    /// Writes my latest fix to live/$gid/$uid.
    func publish(_ location: LiveLocation, groupId: String) async throws
    /// Streams every crew member's latest fix, keyed by uid.
    func crewLocations(groupId: String) -> AsyncStream<[String: LiveLocation]>
}
```

## Open questions

- [ ] Background location: ask for Always, or When In Use plus the location background mode? It shapes onboarding copy and the App Review notes.
- [ ] Sign-in: Sign in with Apple, phone number, or both?
- [ ] Joining: keep it in the security rules, or move it to a Cloud Function that can rate-limit code guesses and cap crew size?
- [ ] Crew size: cap at 20 members?
- [ ] History: none (current plan), or a short trail of recent fixes per person?
- [ ] Cleanup: a scheduled Cloud Function deletes crew data after `expiresAt`; how long after the festival ends?
- [ ] Find My: the project description says the map pairs with Find My, but that data is closed to third-party apps, so that line needs rewording.
- [x] Relay trust: accept any member's relayed fixes (decided 2026-10-14; mesh positions are authenticated by the crew channel key, any insider can forge, documented in the mesh spec section 12).
- [x] Multipeer dropped for the LoRa mesh (2026-10-14; the node broadcasts without the phone, so background limits no longer gate relay). Nearby Interaction pointing is built (`finds/`); an over-mesh find request waits on the token size: the Phase 9 spike archived 297 bytes on the simulator (device UNVERIFIED, `docs/mesh-acceptance.md` E), over the 212-byte envelope, so it needs another design.
