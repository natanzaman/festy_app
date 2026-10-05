# Finding a friend: direction options

Written 2026-10-01 after testing on two real phones (iPhone 16 Pro "Jewsy" and iPhone 13 "Otters (2)"). This is a menu to pick from, not a commitment.

## What we learned from the tests

- **Distance is excellent.** Ultra-wideband (UWB) distance is accurate to centimetres, updates about 45 times a second, and locked on from 30 to 50 m outdoors. Walls and bodies cut it to about 5 m indoors.
- **Direction is the weak part.**
  - iPhone 13 (U1 chip): the radios give a direction in roughly 50 to 78% of readings, with about ±15 to 20° of scatter, and a steady bias of about 10° when held upright.
  - iPhone 16 Pro (U2 chip): the radios give **no** direction (`supportsDirectionMeasurement` is false). Its arrow comes only from camera assistance, which needs about 30 to 95 seconds of movement, a left–right sweep and an up–down tilt before it converges.
  - At 1 to 1.5 m, small differences in how high each phone is held swamp the sideways reading, so close-range arrows are noisy.
- **Arrow maths bug (fixed):** the first version used the wrong axes unless the phone was upright. It now uses the phone's tilt (gravity), so flat, upright and in-between all work.

## Test notes (2026-10-01, two iPhone 16 Pros in an apartment)

- The warmer/colder bar looked accurate.
- The arrow was good beyond about 3 to 4 m, and about 10° off inside 1 to 2 m. That fits the close-range geometry above.
- The camera arrow gets lost from time to time on both phones and needs to be calibrated again. In the logs the camera angle was available between about 19% and 96% of the time depending on the session. Known causes: dark rooms, blank floors or ceilings, the phone lying face-down, fast movement, a covered lens.
- Response: keep the last known direction, faded, turned with the phone by the gyroscope (option 4).

## The options

| # | Option | What it is | Gives direction on the 16 Pro? | Effort | Status |
|---|--------|-----------|--------------------------------|--------|--------|
| 1 | **Camera assistance** | The phone's camera works out direction after calibration. | Yes, slowly | Done | Guided on-screen steps added |
| 2 | **GPS + compass arrow** | Bearing from both GPS positions, turned by the compass. | Yes, from about 20 m out | Done | Shown dimmed as "Approximate, from GPS" |
| 3 | **Warmer / colder meter** | A meter and wording ("Getting warmer") driven by the UWB distance trend. No direction needed. | Not direction, but works from the first second | Small | The bar was built, tested (accurate) and **removed**: the find screen felt crowded. The distance-trend logic was kept and now drives a slow green/red tint plus "Getting closer… / further…" text |
| 4 | **World-locked arrow** | Use the gyroscope to hold the arrow still in the world while you turn, and correct it with each radio reading. | Improves any arrow | Medium | **Built (needs real-phone check).** The held arrow is turned by the gyroscope's yaw, faded by age, and never removed. Heavier smoothing inside 2 m |
| 5 | **Borrowed direction** | The 13 measures the direction to the 16 and knows its own compass heading, so it can work out the compass bearing between the two. It sends that to the 16, which reverses it and subtracts its own heading. | Yes, instantly, only when the other phone has radio direction | Medium | Not started |
| 6 | **Straight-ahead calibration** | A "point at them and tap" step that learns a phone's constant offset (the 13's ~10° upright bias). | Improves the 13 | Small | Not started |
| 7 | **Extended distance measurement** | An iOS 17+ setting for when both phones have the newer chip (iPhone 15 or 16), claimed to reach further. | Distance only | Small | Not verified, untested (our pair is U1 + U2) |
| 8 | **Offline (Multipeer) positions** | Phones swap GPS fixes directly with no signal, so options 2 and 3 work offline. | Feeds option 2 | Large | Prototype planned |
| 9 | **Haptics** | Vibration that speeds up as you get closer. | No | Small | **Declined for now** |

## Notes on each

### 3. Warmer / colder (now a tint and a line of text)
The bar and the Cold–Hot words were removed and deleted. `DistanceTrend` (a least-squares fit over the last 2 seconds, steady below 0.2 m/s) now drives: a slow green wash and "Getting closer…" when closing in, a slow red wash and "Getting further…" when moving away, and nothing when steady. Reduce Motion holds the tint still.

Shows how far away they are as a bar, in words (Cold, Cool, Warm, Hot), plus whether you are getting closer or moving away over the last couple of seconds. It doesn't need the camera and works on every phone.

### 4. World-locked arrow
Today the arrow is recomputed from each reading, so it lags and jumps when you turn, and disappears when a reading has no direction. The phone's gyroscope knows how it has rotated since the last good reading, so the arrow could stay pointing at the friend while you turn. This should be the biggest accuracy gain, and it helps the camera arrow on the 16 Pro too.

### 5. Borrowed direction
- Idea: bearing(13 to 16) = 13's compass heading + the radio azimuth the 13 measures. The 16 then points at bearing + 180° minus its own heading.
- It needs a small message from the 13 to the 16 (the database now, Multipeer later).
- Expected error maybe ±20 to 30° (two compasses plus the radio).
- It only works when the *other* phone has radio direction, so two 16 Pros couldn't use it.

### 6. Straight-ahead calibration
Cheap, but it only helps a phone with a repeatable bias. Do it only if the 10° upright offset on the 13 turns out to annoy people.

### 7. Extended distance measurement
Not tested. It needs two U2 phones, and may give distance only. Don't plan around it until we try it on two iPhone 15 or 16 devices.

## Still to decide

- Whether to dim or hide the arrow under about 1 m, where it is least reliable.
- Whether the extended-range setting (option 7) is worth a try now that we have two newer-chip phones.

## Suggested order

1. Warmer / colder (option 3): robust, cheap, helps everyone.
2. World-locked arrow (option 4): the best accuracy gain for the effort.
3. Re-test outdoors at 3 to 10 m, standing still facing each other, before judging accuracy again. Most tests so far were at about 1 m while moving.
4. Then decide on borrowed direction (5) and calibration (6) based on what's still wrong.
5. Offline mode (8) is its own project, tracked separately.

## Open questions

- How good is the arrow outdoors at 3 to 10 m, held still? (We have not measured this.)
- Is a 10° bias acceptable, or worth calibrating out?
- Do we want the warmer/colder meter on the GPS navigation card too? GPS distance is much noisier than UWB.
