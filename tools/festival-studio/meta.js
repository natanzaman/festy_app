// Pure helpers for the Meta tab: id slug and festival-local time <-> ms since epoch.

/** "Demo Fest 2027!" -> "demo-fest-2027". Matches the bundle id charset ^[A-Za-z0-9_-]{1,40}$. */
export function slugify(name) {
  return String(name).toLowerCase().normalize('NFKD').replace(/[\u0300-\u036f]/g, '')
    .replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40).replace(/-+$/g, '');
}

export function isValidTimeZone(tz) {
  try { new Intl.DateTimeFormat('en-US', { timeZone: tz }); return typeof tz === 'string' && tz.length > 0; } catch { return false; }
}

/** The zone's UTC offset in ms at the instant `ms`. */
function offsetAt(ms, tz) {
  const parts = new Intl.DateTimeFormat('en-US', {
    timeZone: tz, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', second: '2-digit',
  }).formatToParts(new Date(ms));
  const v = Object.fromEntries(parts.filter((p) => p.type !== 'literal').map((p) => [p.type, Number(p.value)]));
  return Date.UTC(v.year, v.month - 1, v.day, v.hour, v.minute, v.second) - Math.floor(ms / 1000) * 1000;
}

/** "2027-08-06T11:00" read as wall-clock time in `tz` -> ms since epoch, or null if unparseable. */
export function zonedToMs(local, tz) {
  const m = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})$/.exec(local ?? '');
  if (!m || !isValidTimeZone(tz)) return null;
  const guess = Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5]);
  const first = guess - offsetAt(guess, tz);
  // The offset can differ at the corrected instant (just after a DST change), so settle once more.
  const second = guess - offsetAt(first, tz);
  return second;
}

/** ms since epoch -> "YYYY-MM-DDTHH:mm" wall-clock time in `tz` (the inverse of zonedToMs). */
export function msToZoned(ms, tz) {
  if (!Number.isFinite(ms) || !isValidTimeZone(tz)) return '';
  const wall = new Date(ms + offsetAt(ms, tz)).toISOString();
  return wall.slice(0, 16);
}

/** "37.7694, -122.4862" (comma or space separated) -> { lat, lng }, or null for anything else (addresses aren't geocoded). */
export function parseLatLng(text) {
  const m = /^\s*(-?\d+(?:\.\d+)?)\s*[,\s]\s*(-?\d+(?:\.\d+)?)\s*$/.exec(text ?? '');
  if (!m) return null;
  const lat = Number(m[1]), lng = Number(m[2]);
  return Math.abs(lat) <= 90 && Math.abs(lng) <= 180 ? { lat, lng } : null;
}
