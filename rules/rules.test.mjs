import { test, before, after, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { initializeTestEnvironment, assertSucceeds, assertFails } from '@firebase/rules-unit-testing';
import { ref, set, update, get, remove, serverTimestamp } from 'firebase/database';

const GID = 'crew1';
const CODE = 'M7NMTK';
const hour = 3600_000;
let env;

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-festy',
    database: { rules: readFileSync(new URL('../database.rules.json', import.meta.url), 'utf8'), host: '127.0.0.1', port: 9000 },
  });
});
after(() => env.cleanup());

// Seed: alice owns crew1 with a live code; bob and carol are signed in but not members.
beforeEach(async () => {
  await env.clearDatabase();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.database();
    const exp = Date.now() + 24 * hour;
    await update(ref(db), {
      [`groups/${GID}/meta`]: { name: 'Sat', createdBy: 'alice', createdAt: Date.now(), joinCode: CODE, expiresAt: exp },
      [`groups/${GID}/members/alice`]: { role: 'owner', joinedAt: Date.now() },
      [`joinCodes/${CODE}`]: { groupId: GID, expiresAt: exp },
      'joinCodes/OLDOLD': { groupId: GID, expiresAt: Date.now() - hour },
      'joinCodes/OTHER2': { groupId: 'crew2', expiresAt: Date.now() + hour },
      'groups/crew2/meta': { name: 'X', createdBy: 'zed', createdAt: 1, joinCode: 'OTHER2', expiresAt: Date.now() + hour },
      'groups/crew2/members/zed': { role: 'owner', joinedAt: 1 },
      'users/alice': { displayName: 'Alice', avatarColor: '#FF6B6B', createdAt: 1 },
    });
  });
});

// Every real account signs in with a phone number, so its token carries the phone_number claim.
const as = (uid) => env.authenticatedContext(uid, { phone_number: '+16505550100' }).database();
const anonymousAccount = () => env.authenticatedContext('anon1').database();       // signed in, but no phone number
const anon = () => env.unauthenticatedContext().database();
const join = (uid, code, role = 'member') => update(ref(as(uid)), {
  [`groups/${GID}/members/${uid}`]: { role, joinedAt: serverTimestamp(), joinedWith: code },
  [`userGroups/${uid}/${GID}`]: true,
});
const fix = (extra = {}) => ({ lat: 37.77, lng: -122.48, acc: 5, sharing: 'live', online: true, ts: serverTimestamp(), ...extra });

test('unauthenticated users can read and write nothing', async () => {
  await assertFails(get(ref(anon(), `groups/${GID}/meta`)));
  await assertFails(get(ref(anon(), 'users/alice')));
  await assertFails(get(ref(anon(), `joinCodes/${CODE}`)));
  await assertFails(set(ref(anon(), 'users/x'), { displayName: 'x', avatarColor: '#000000', createdAt: 1 }));
});

test('signed-in accounts without a verified phone number can read and write nothing', async () => {
  const db = anonymousAccount();
  await assertFails(get(ref(db, 'users/alice')));
  await assertFails(get(ref(db, `joinCodes/${CODE}`)));
  await assertFails(set(ref(db, 'users/anon1'), { displayName: 'x', avatarColor: '#000000', createdAt: 1 }));
  await assertFails(update(ref(db), {
    'groups/new9/meta': { name: 'N', createdBy: 'anon1', createdAt: serverTimestamp(), joinCode: 'ABCDEF', expiresAt: Date.now() + hour },
    'groups/new9/members/anon1': { role: 'owner', joinedAt: serverTimestamp() },
  }));
  await assertFails(update(ref(db), {
    [`groups/${GID}/members/anon1`]: { role: 'member', joinedAt: serverTimestamp(), joinedWith: CODE },
  }));
});

test('a new crew can be created in one multi-path update', async () => {
  const exp = Date.now() + 24 * hour;
  await assertSucceeds(update(ref(as('dave')), {
    'groups/new1/meta': { name: 'Mine', createdBy: 'dave', createdAt: serverTimestamp(), joinCode: 'ABCDEF', expiresAt: exp },
    'groups/new1/members/dave': { role: 'owner', joinedAt: serverTimestamp() },
    'joinCodes/ABCDEF': { groupId: 'new1', expiresAt: exp },
    'userGroups/dave/new1': true,
  }));
});

test('a crew can be linked to a festival, but only by a safe id', async () => {
  const exp = Date.now() + 24 * hour;
  const crew = (gid, code, eventId) => ({
    [`groups/${gid}/meta`]: { name: 'Fest', createdBy: 'dave', createdAt: serverTimestamp(), joinCode: code, expiresAt: exp, ...(eventId === undefined ? {} : { eventId }) },
    [`groups/${gid}/members/dave`]: { role: 'owner', joinedAt: serverTimestamp() },
    [`joinCodes/${code}`]: { groupId: gid, expiresAt: exp },
    [`userGroups/dave/${gid}`]: true,
  });
  await assertSucceeds(update(ref(as('dave')), crew('fest1', 'ABCDEF', 'demo-fest')));
  await assertFails(update(ref(as('dave')), crew('fest2', 'ABCDEG', 'bad.id')));
  await assertFails(update(ref(as('dave')), crew('fest3', 'ABCDEH', 'a/b')));
  await assertFails(update(ref(as('dave')), crew('fest4', 'ABCDEJ', 'x'.repeat(41))));
  await assertFails(update(ref(as('dave')), crew('fest5', 'ABCDEK', '')));
  await assertSucceeds(update(ref(as('dave')), crew('fest6', 'ABCDEL')));        // no festival is still fine
});

test('members can mark a festival venue going, by its poi: ref', async () => {
  await assertSucceeds(join('bob', CODE));
  await assertSucceeds(set(ref(as('bob'), `intents/${GID}/poi:demo-fest:main-stage/bob`), { status: 'going', updatedAt: serverTimestamp() }));
  await assertFails(set(ref(as('carol'), `intents/${GID}/poi:demo-fest:main-stage/carol`), { status: 'going', updatedAt: serverTimestamp() })); // not a member
  await assertFails(set(ref(as('bob'), `intents/${GID}/poi:demo-fest/bob`), { status: 'going', updatedAt: serverTimestamp() }));                 // a venue ref needs both ids
});

test('nobody can create a crew that names someone else as owner, or take ownership of an existing crew', async () => {
  const exp = Date.now() + hour;
  await assertFails(update(ref(as('dave')), {
    'groups/new2/meta': { name: 'Fake', createdBy: 'alice', createdAt: serverTimestamp(), joinCode: 'ABCDEG', expiresAt: exp },
    'groups/new2/members/dave': { role: 'owner', joinedAt: serverTimestamp() },
  }));
  await assertFails(set(ref(as('bob'), `groups/${GID}/members/bob`), { role: 'owner', joinedAt: serverTimestamp() }));
});

test('joining: valid code works; expired, wrong-crew, missing and owner-role joins fail', async () => {
  await assertSucceeds(join('bob', CODE));
  await assertFails(join('carol', 'OLDOLD'));
  await assertFails(join('carol', 'OTHER2'));
  await assertFails(set(ref(as('carol'), `groups/${GID}/members/carol`), { role: 'member', joinedAt: serverTimestamp() }));
  await assertFails(join('carol', CODE, 'owner'));
});

test('non-members cannot read crew data; members can', async () => {
  await assertFails(get(ref(as('bob'), `groups/${GID}/meta`)));
  await assertFails(get(ref(as('bob'), `live/${GID}`)));
  await assertFails(get(ref(as('bob'), `groups/${GID}/members`)));
  await join('bob', CODE);
  await assertSucceeds(get(ref(as('bob'), `groups/${GID}/meta`)));
  await assertSucceeds(get(ref(as('bob'), `groups/${GID}/members`)));
  await assertSucceeds(get(ref(as('bob'), `live/${GID}`)));
});

test('join codes are readable by exact key only, and only the crew owner writes them', async () => {
  await assertSucceeds(get(ref(as('bob'), `joinCodes/${CODE}`)));
  await assertFails(get(ref(as('bob'), 'joinCodes')));
  await assertFails(set(ref(as('bob'), 'joinCodes/ZZZZZZ'), { groupId: GID, expiresAt: Date.now() + hour }));
  await assertSucceeds(remove(ref(as('alice'), `joinCodes/${CODE}`)));          // owner rotates the code
  await assertFails(set(ref(as('alice'), 'joinCodes/BADCOD'), { groupId: GID, expiresAt: Date.now() + hour })); // O and look-alikes are not in the alphabet
});

test('a member cannot promote themselves, edit crew meta, or remove others; the owner can manage', async () => {
  await join('bob', CODE);
  await assertFails(update(ref(as('bob'), `groups/${GID}/members/bob`), { role: 'owner' }));
  await assertFails(set(ref(as('bob'), `groups/${GID}/meta/name`), 'Hijacked'));
  await assertFails(remove(ref(as('bob'), `groups/${GID}/members/alice`)));
  await assertSucceeds(set(ref(as('alice'), `groups/${GID}/meta/name`), 'Renamed'));
  await assertSucceeds(remove(ref(as('alice'), `groups/${GID}/members/bob`)));
});

test('leaving removes membership, index entry and live fix in one update', async () => {
  await join('bob', CODE);
  await assertSucceeds(set(ref(as('bob'), `live/${GID}/bob`), fix()));
  await assertSucceeds(update(ref(as('bob')), {
    [`groups/${GID}/members/bob`]: null,
    [`userGroups/bob/${GID}`]: null,
    [`live/${GID}/bob`]: null,
  }));
  await assertFails(get(ref(as('bob'), `live/${GID}`)));
});

test('live location: members write only their own entry, with valid values', async () => {
  await join('bob', CODE);
  await assertSucceeds(set(ref(as('bob'), `live/${GID}/bob`), fix()));
  await assertSucceeds(set(ref(as('bob'), `live/${GID}/bob`), { sharing: 'paused', online: true, ts: serverTimestamp() })); // paused: no coordinates
  await assertFails(set(ref(as('bob'), `live/${GID}/alice`), fix()));
  await assertFails(set(ref(as('carol'), `live/${GID}/carol`), fix()));                 // not a member
  await assertFails(set(ref(as('bob'), `live/${GID}/bob`), fix({ lat: 91 })));
  await assertFails(set(ref(as('bob'), `live/${GID}/bob`), fix({ lng: -181 })));
  await assertFails(set(ref(as('bob'), `live/${GID}/bob`), fix({ sharing: 'hidden' })));
  await assertFails(set(ref(as('bob'), `live/${GID}/bob`), fix({ ts: 12345 })));        // ts must be the server clock
  await assertFails(set(ref(as('bob'), `live/${GID}/bob`), fix({ extra: 1 })));
});

test('onDisconnect-style partial update keeps an existing entry valid', async () => {
  await join('bob', CODE);
  await set(ref(as('bob'), `live/${GID}/bob`), fix());
  await assertSucceeds(update(ref(as('bob'), `live/${GID}/bob`), { online: false, lastSeen: serverTimestamp() }));
});

test('presence announcement works for a brand-new entry and keeps earlier coordinates', async () => {
  await join('bob', CODE);
  const announce = () => update(ref(as('bob'), `live/${GID}/bob`), { sharing: 'live', online: true, ts: serverTimestamp(), lastSeen: serverTimestamp() });
  await assertSucceeds(announce());                                   // no fix yet
  await assertSucceeds(set(ref(as('bob'), `live/${GID}/bob`), fix()));
  await assertSucceeds(announce());                                   // later: coordinates stay
  const snap = await get(ref(as('alice'), `live/${GID}/bob`));
  assert.equal(snap.val().lat, 37.77);
});

test('profiles: readable by any signed-in user, writable only by the owner, validated, not listable', async () => {
  await assertSucceeds(get(ref(as('bob'), 'users/alice')));
  await assertFails(get(ref(as('bob'), 'users')));
  await assertFails(set(ref(as('bob'), 'users/alice'), { displayName: 'Mallory', avatarColor: '#000000', createdAt: 1 }));
  await assertSucceeds(set(ref(as('bob'), 'users/bob'), { displayName: 'Bob', avatarColor: '#5B8DEF', createdAt: serverTimestamp() }));
  await assertFails(set(ref(as('bob'), 'users/bob'), { displayName: '', avatarColor: '#5B8DEF', createdAt: 1 }));
  await assertFails(set(ref(as('bob'), 'users/bob'), { displayName: 'Bob', avatarColor: 'blue', createdAt: 1 }));
});

test('userGroups is private to its owner', async () => {
  await assertSucceeds(set(ref(as('bob'), `userGroups/bob/${GID}`), true));
  await assertFails(get(ref(as('alice'), 'userGroups/bob')));
  await assertFails(set(ref(as('alice'), `userGroups/bob/${GID}`), true));
});

test('events are read-only for signed-in users', async () => {
  await assertSucceeds(get(ref(as('bob'), 'events/fest1/meta')));
  await assertFails(set(ref(as('bob'), 'events/fest1/meta'), { name: 'x' }));
});

const pin = (extra = {}) => ({ kind: 'custom', title: 'Water', lat: 37.77, lng: -122.48, createdBy: 'bob', createdAt: serverTimestamp(), ...extra });

test('pins: members drop pins as themselves; non-members and forged authors are refused', async () => {
  await join('bob', CODE);
  await assertSucceeds(set(ref(as('bob'), `pins/${GID}/p1`), pin()));
  await assertSucceeds(set(ref(as('bob'), `pins/${GID}/p2`), pin({ kind: 'meetup', title: 'Main Stage', meetAt: Date.now() + hour, icon: 'music.mic', note: 'By the barrier', anchorRef: 'pin:p1' })));
  await assertFails(set(ref(as('carol'), `pins/${GID}/p3`), pin({ createdBy: 'carol' })));          // not a member
  await assertFails(set(ref(as('bob'), `pins/${GID}/p4`), pin({ createdBy: 'alice' })));            // forged author
  await assertFails(get(ref(as('carol'), `pins/${GID}`)));
  await assertSucceeds(get(ref(as('bob'), `pins/${GID}`)));
});

test('pins: values are validated', async () => {
  await join('bob', CODE);
  await assertFails(set(ref(as('bob'), `pins/${GID}/p1`), pin({ kind: 'party' })));
  await assertFails(set(ref(as('bob'), `pins/${GID}/p1`), pin({ title: '' })));
  await assertFails(set(ref(as('bob'), `pins/${GID}/p1`), pin({ title: 'x'.repeat(61) })));
  await assertFails(set(ref(as('bob'), `pins/${GID}/p1`), pin({ lat: 120 })));
  await assertFails(set(ref(as('bob'), `pins/${GID}/p1`), pin({ anchorRef: 'https://evil' })));
  await assertFails(set(ref(as('bob'), `pins/${GID}/p1`), pin({ createdAt: 5 })));                  // createdAt is the server clock
  await assertFails(set(ref(as('bob'), `pins/${GID}/p1`), pin({ extra: 'x' })));
});

test('pins: only the creator or the crew owner edits or deletes', async () => {
  await join('bob', CODE);
  await join('carol', CODE);
  await assertSucceeds(set(ref(as('bob'), `pins/${GID}/p1`), pin()));
  await assertFails(set(ref(as('carol'), `pins/${GID}/p1/title`), 'Hijacked'));
  await assertFails(remove(ref(as('carol'), `pins/${GID}/p1`)));
  await assertSucceeds(set(ref(as('bob'), `pins/${GID}/p1/title`), 'Water refill'));              // creator edits
  await assertFails(set(ref(as('bob'), `pins/${GID}/p1/createdBy`), 'alice'));                     // but cannot reassign it
  await assertSucceeds(set(ref(as('alice'), `pins/${GID}/p1/note`), 'Closed at 9'));              // owner edits
  await assertSucceeds(remove(ref(as('alice'), `pins/${GID}/p1`)));                                // owner deletes
  await assertSucceeds(set(ref(as('carol'), `pins/${GID}/p9`), pin({ createdBy: 'carol' })));
  await assertSucceeds(remove(ref(as('carol'), `pins/${GID}/p9`)));                                // creator deletes
});

test('intents: members set only their own going/maybe/here, and non-members cannot see them', async () => {
  await join('bob', CODE);
  const intent = (extra = {}) => ({ status: 'going', updatedAt: serverTimestamp(), ...extra });
  await assertSucceeds(set(ref(as('bob'), `intents/${GID}/pin:p1/bob`), intent()));
  await assertSucceeds(set(ref(as('bob'), `intents/${GID}/pin:p1/bob`), intent({ status: 'here' })));
  await assertSucceeds(set(ref(as('bob'), `intents/${GID}/poi:fest1:stage1/bob`), intent({ status: 'maybe', etaAt: Date.now() + hour })));
  await assertSucceeds(remove(ref(as('bob'), `intents/${GID}/pin:p1/bob`)));
  await assertFails(set(ref(as('bob'), `intents/${GID}/pin:p1/alice`), intent()));                 // someone else's
  await assertFails(set(ref(as('carol'), `intents/${GID}/pin:p1/carol`), intent()));              // not a member
  await assertFails(set(ref(as('bob'), `intents/${GID}/pin:p1/bob`), intent({ status: 'coming' })));
  await assertFails(set(ref(as('bob'), `intents/${GID}/pin:p1/bob`), intent({ updatedAt: 5 })));
  await assertFails(set(ref(as('bob'), `intents/${GID}/not a ref/bob`), intent()));
  await assertFails(get(ref(as('carol'), `intents/${GID}`)));
  await assertSucceeds(get(ref(as('alice'), `intents/${GID}`)));
});

const plan = (extra = {}) => ({ title: 'Dinner', startAt: Date.now() + hour, createdBy: 'bob', updatedAt: serverTimestamp(), ...extra });

test('crew plan: any member adds and edits, authors cannot be forged or changed, outsiders are shut out', async () => {
  await join('bob', CODE);
  await join('carol', CODE);
  await assertSucceeds(set(ref(as('bob'), `groupPlan/${GID}/i1`), plan()));
  await assertSucceeds(set(ref(as('bob'), `groupPlan/${GID}/i2`), plan({ title: 'Meet at the gate', endAt: Date.now() + 2 * hour, targetRef: 'pin:abc' })));
  await assertSucceeds(update(ref(as('carol'), `groupPlan/${GID}/i1`), { title: 'Dinner at 8', updatedAt: serverTimestamp() })); // any member edits
  await assertSucceeds(remove(ref(as('carol'), `groupPlan/${GID}/i2`)));                                                             // and removes
  await assertFails(set(ref(as('bob'), `groupPlan/${GID}/i3`), plan({ createdBy: 'alice' })));                                      // forged author
  await assertFails(update(ref(as('carol'), `groupPlan/${GID}/i1`), { createdBy: 'carol', updatedAt: serverTimestamp() }));          // author is fixed
  await assertFails(set(ref(as('dave'), `groupPlan/${GID}/i4`), plan({ createdBy: 'dave' })));                                      // not a member
  await assertFails(get(ref(as('dave'), `groupPlan/${GID}`)));
  await assertSucceeds(get(ref(as('carol'), `groupPlan/${GID}`)));
});

test('plans: values are validated', async () => {
  await join('bob', CODE);
  for (const bad of [{ title: '' }, { title: 'x'.repeat(81) }, { startAt: 'soon' }, { endAt: 1 }, { targetRef: 'https://evil' }, { updatedAt: 5 }, { extra: 1 },
                     { setId: 'has space' }, { setId: 'dots.are.out' }, { setId: 'x'.repeat(41) }, { setId: '' }, { setId: 7 }]) {
    await assertFails(set(ref(as('bob'), `groupPlan/${GID}/i1`), plan(bad)));
    await assertFails(set(ref(as('bob'), `memberPlans/${GID}/bob/i1`), plan(bad)));
  }
});

test('plans: a lineup set id is accepted on both nodes', async () => {
  await join('bob', CODE);
  const setPlan = plan({ title: 'Velvet Foxes', targetRef: 'poi:demo-fest:main-stage', setId: 'main-270806-2000-velvet-foxes' });
  await assertSucceeds(set(ref(as('bob'), `groupPlan/${GID}/s1`), setPlan));
  await assertSucceeds(set(ref(as('bob'), `memberPlans/${GID}/bob/s1`), setPlan));
  await assertSucceeds(set(ref(as('bob'), `memberPlans/${GID}/bob/s2`), plan({ setId: 'x'.repeat(40) })));
});

test('member plans: the crew reads everyone\'s, but only the owner writes their own', async () => {
  await join('bob', CODE);
  await join('carol', CODE);
  await assertSucceeds(set(ref(as('bob'), `memberPlans/${GID}/bob/m1`), plan({ targetRef: 'poi:fest1:stage1' })));
  await assertSucceeds(set(ref(as('bob'), `memberPlans/${GID}/bob/m1/title`), 'Dinner (moved)'));
  await assertFails(set(ref(as('bob'), `memberPlans/${GID}/bob/m3`), plan({ createdBy: 'alice' })));    // an own plan is authored by its owner
  await assertFails(set(ref(as('carol'), `memberPlans/${GID}/bob/m2`), plan()));                   // writing into bob's plans
  await assertFails(set(ref(as('carol'), `memberPlans/${GID}/bob/m1/title`), 'Hijacked'));
  await assertFails(remove(ref(as('carol'), `memberPlans/${GID}/bob/m1`)));
  await assertSucceeds(get(ref(as('carol'), `memberPlans/${GID}`)));                              // the crew can see them
  await assertFails(get(ref(as('dave'), `memberPlans/${GID}`)));
  await assertFails(set(ref(as('dave'), `memberPlans/${GID}/dave/m1`), plan({ createdBy: 'dave' }))); // non-member
  await assertSucceeds(remove(ref(as('bob'), `memberPlans/${GID}/bob/m1`)));
});

test('pins: a multi-field edit (including clearing optional fields) is allowed for the creator and the owner only', async () => {
  await join('bob', CODE);
  await join('carol', CODE);
  await assertSucceeds(set(ref(as('bob'), `pins/${GID}/p1`), pin({ note: 'old', icon: 'drop.fill' })));
  const edit = { kind: 'meetup', title: 'Water refill', lat: 37.5, lng: -122.4, note: null, icon: null, meetAt: Date.now() + hour };
  await assertFails(update(ref(as('carol'), `pins/${GID}/p1`), edit));                       // another member
  await assertFails(update(ref(as('bob'), `pins/${GID}/p1`), { ...edit, lat: 120 }));        // invalid value
  await assertFails(update(ref(as('bob'), `pins/${GID}/p1`), { ...edit, createdAt: 1 }));    // creation time is fixed
  await assertSucceeds(update(ref(as('bob'), `pins/${GID}/p1`), edit));                       // the creator
  let snap = await get(ref(as('carol'), `pins/${GID}/p1`));
  assert.equal(snap.val().title, 'Water refill');
  assert.equal(snap.val().note, undefined);
  assert.equal(snap.val().createdBy, 'bob');
  await assertSucceeds(update(ref(as('alice'), `pins/${GID}/p1`), { title: 'Closed', lat: 37.6, lng: -122.3 })); // the crew owner
});

test('live entries: foreground and navTo are validated booleans/strings', async () => {
  await join('bob', CODE);
  await assertSucceeds(set(ref(as('bob'), `live/${GID}/bob`), fix({ foreground: true, navTo: 'alice' })));
  await assertSucceeds(update(ref(as('bob'), `live/${GID}/bob`), { foreground: false }));
  await assertFails(set(ref(as('bob'), `live/${GID}/bob`), fix({ foreground: 'yes' })));
  await assertFails(set(ref(as('bob'), `live/${GID}/bob`), fix({ navTo: 5 })));
  await assertFails(set(ref(as('bob'), `live/${GID}/bob`), fix({ navTo: 'x'.repeat(129) })));
});

const find = (extra = {}) => ({ from: 'bob', status: 'requested', fromToken: 'dG9rZW4=', updatedAt: serverTimestamp(), ...extra });
const findRef = (uid, target) => ref(as(uid), `finds/${GID}/${target}`);

test('finds: a member asks another member; strangers, self-requests and forged senders are refused', async () => {
  await join('bob', CODE);
  await join('carol', CODE);
  await assertSucceeds(set(findRef('bob', 'carol'), find()));
  await assertFails(set(findRef('bob', 'bob'), find()));                                   // asking to find yourself
  await assertFails(set(findRef('bob', 'dave'), find()));                                  // dave is not in the crew
  await assertFails(set(findRef('dave', 'carol'), find({ from: 'dave' })));                // dave is not in the crew
  await assertFails(set(findRef('bob', 'alice'), find({ from: 'carol' })));                // forged sender
  await assertFails(set(findRef('bob', 'alice'), find({ status: 'accepted' })));           // cannot pre-accept
  await assertFails(set(findRef('bob', 'alice'), find({ updatedAt: 5 })));                 // timestamps are the server's
  await assertFails(set(findRef('bob', 'alice'), find({ fromToken: 'x'.repeat(4001) })));
});

test('finds: only the two people involved can read it', async () => {
  await join('bob', CODE);
  await join('carol', CODE);
  await join('dave', CODE);
  await assertSucceeds(set(findRef('bob', 'carol'), find()));
  await assertSucceeds(get(findRef('carol', 'carol')));                                    // the target
  await assertSucceeds(get(findRef('bob', 'carol')));                                      // the requester
  await assertFails(get(findRef('dave', 'carol')));                                        // another crew member
  await assertFails(get(ref(as('bob'), `finds/${GID}`)));                                  // no listing
});

test('finds: the target answers, the requester ends, tokens cannot be tampered with', async () => {
  await join('bob', CODE);
  await join('carol', CODE);
  await assertSucceeds(set(findRef('bob', 'carol'), find()));
  await assertFails(update(findRef('bob', 'carol'), { status: 'accepted', updatedAt: serverTimestamp() }));      // requester cannot accept for them
  await assertFails(update(findRef('carol', 'carol'), { status: 'accepted', fromToken: 'forged', updatedAt: serverTimestamp() })); // nor can the target change the requester's token
  await assertSucceeds(update(findRef('carol', 'carol'), { status: 'accepted', toToken: 'dGFyZ2V0', updatedAt: serverTimestamp() }));
  await assertFails(update(findRef('carol', 'carol'), { status: 'requested', updatedAt: serverTimestamp() }));   // answers are one-way
  await assertSucceeds(update(findRef('bob', 'carol'), { status: 'ended', updatedAt: serverTimestamp() }));      // requester ends
  await assertSucceeds(remove(findRef('bob', 'carol')));                                                         // and cleans up
});

test('finds: a declined request can be removed by either side, and a second one cannot hijack an existing request', async () => {
  await join('bob', CODE);
  await join('carol', CODE);
  await join('dave', CODE);
  await assertSucceeds(set(findRef('bob', 'carol'), find()));
  await assertFails(set(findRef('dave', 'carol'), find({ from: 'dave' })));                // carol already has one open
  await assertSucceeds(update(findRef('carol', 'carol'), { status: 'declined', updatedAt: serverTimestamp() }));
  await assertSucceeds(remove(findRef('carol', 'carol')));                                  // the target can clear it
  await assertSucceeds(set(findRef('dave', 'carol'), find({ from: 'dave' })));              // now someone else can ask
  await assertFails(remove(findRef('bob', 'carol')));                                       // bob is no longer the requester
});

// Mesh integration (docs/mesh-integration-plan.md): invite key, settings, node map, relayed fixes/intents, premade feed.
const INVITE = `festymesh://join?v=1&id=0a1b2c3d&k=${'A'.repeat(43)}&n=Sat%20crew`;

test('meshKey: the owner creates it once and may delete it; members read, nobody else', async () => {
  await join('bob', CODE);
  await assertSucceeds(set(ref(as('alice'), `groups/${GID}/meshKey`), INVITE));
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshKey`), INVITE.replace('0a1b2c3d', '1a1b2c3d')));   // create-once
  await assertSucceeds(get(ref(as('bob'), `groups/${GID}/meshKey`)));
  await assertFails(get(ref(as('carol'), `groups/${GID}/meshKey`)));                                              // not a member
  await assertSucceeds(remove(ref(as('alice'), `groups/${GID}/meshKey`)));                                        // reset
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshKey`), INVITE.replace('0a1b2c3d', '0A1B2C3D')));      // id is lowercase hex
  await assertFails(set(ref(as('bob'), `groups/${GID}/meshKey`), INVITE));                                        // members cannot
  await assertFails(set(ref(anonymousAccount(), `groups/${GID}/meshKey`), INVITE));
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshKey`), INVITE.replace('festymesh://', 'https://')));
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshKey`), INVITE.replace('A'.repeat(43), 'A'.repeat(44))));
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshKey`), INVITE.replace('Sat%20crew', 'x'.repeat(97))));
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshKey`), INVITE + '&n=' + 'x'.repeat(200)));              // > 200 chars
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshKey`), 42));
  await assertSucceeds(set(ref(as('alice'), `groups/${GID}/meshKey`), INVITE));                                   // after a delete, a new key
});

const meshConfig = (extra = {}) => ({ enabled: true, chat: 'quick', relay: true, premade: { 1: true, 12345: true }, updatedAt: serverTimestamp(), ...extra });

test('meshConfig: the owner writes a validated shape; members read, outsiders cannot', async () => {
  await join('bob', CODE);
  await assertSucceeds(set(ref(as('alice'), `groups/${GID}/meshConfig`), meshConfig()));
  await assertFails(set(ref(as('bob'), `groups/${GID}/meshConfig`), meshConfig()));
  await assertSucceeds(get(ref(as('bob'), `groups/${GID}/meshConfig`)));
  await assertFails(get(ref(as('carol'), `groups/${GID}/meshConfig`)));
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshConfig`), meshConfig({ chat: 'loud' })));
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshConfig`), meshConfig({ premade: { hello: true } })));
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshConfig`), meshConfig({ premade: { 123456: true } })));
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshConfig`), meshConfig({ premade: { 7: false } })));
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshConfig`), meshConfig({ enabled: 'yes' })));
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshConfig`), meshConfig({ extra: 1 })));
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshConfig`), meshConfig({ updatedAt: 5 })));
  await assertFails(set(ref(as('alice'), `groups/${GID}/meshConfig`), { enabled: true, chat: 'off', updatedAt: serverTimestamp() })); // relay missing
});

test('config/mesh: any phone-verified account reads it; nobody writes it, not even a crew owner', async () => {
  await env.withSecurityRulesDisabled((ctx) => set(ref(ctx.database(), 'config/mesh'), { enabled: true, chat: 'quick', relay: true, updatedAt: Date.now() }));
  await assertSucceeds(get(ref(as('bob'), 'config/mesh')));
  await assertFails(get(ref(anon(), 'config/mesh')));
  await assertFails(get(ref(anonymousAccount(), 'config/mesh')));
  await assertFails(set(ref(as('alice'), 'config/mesh'), meshConfig()));
  await assertFails(set(ref(as('alice'), 'config/mesh/chat'), 'off'));
});

const node = (extra = {}) => ({ nodeNum: 305419896, updatedAt: serverTimestamp(), ...extra });

test('meshNodes: a member registers only their own node, with a valid node number', async () => {
  await join('bob', CODE);
  await assertSucceeds(set(ref(as('bob'), `meshNodes/${GID}/bob`), node()));
  await assertSucceeds(set(ref(as('bob'), `meshNodes/${GID}/bob`), node({ nodeNum: 4294967295 })));
  await assertSucceeds(get(ref(as('alice'), `meshNodes/${GID}`)));
  await assertFails(get(ref(as('carol'), `meshNodes/${GID}`)));
  await assertFails(set(ref(as('bob'), `meshNodes/${GID}/alice`), node()));
  await assertFails(set(ref(as('carol'), `meshNodes/${GID}/carol`), node()));                 // not a member
  for (const nodeNum of [0, 4294967296, 1.5, 'x']) await assertFails(set(ref(as('bob'), `meshNodes/${GID}/bob`), node({ nodeNum })));
  await assertFails(set(ref(as('bob'), `meshNodes/${GID}/bob`), node({ updatedAt: 5 })));
  await assertFails(set(ref(as('bob'), `meshNodes/${GID}/bob`), node({ extra: 1 })));
  await assertSucceeds(remove(ref(as('bob'), `meshNodes/${GID}/bob`)));
});

test('leaving also removes the node registration in the same update', async () => {
  await join('bob', CODE);
  await set(ref(as('bob'), `live/${GID}/bob`), fix());
  await set(ref(as('bob'), `meshNodes/${GID}/bob`), node());
  await assertSucceeds(update(ref(as('bob')), {
    [`groups/${GID}/members/bob`]: null,
    [`userGroups/bob/${GID}`]: null,
    [`live/${GID}/bob`]: null,
    [`meshNodes/${GID}/bob`]: null,
  }));
  const snap = await get(ref(as('alice'), `meshNodes/${GID}/bob`));
  assert.equal(snap.exists(), false);
});

const relayed = (extra = {}) => ({ lat: 37.77, lng: -122.48, acc: 12, fixTs: Date.now() - 30_000, src: 'node', relayedBy: 'bob', ts: serverTimestamp(), ...extra });

test('relayed: a member uploads a fix heard for another member; never their own, a stranger\'s, or under a false name', async () => {
  await join('bob', CODE);
  await assertSucceeds(set(ref(as('bob'), `relayed/${GID}/alice`), relayed()));
  await assertFails(set(ref(as('bob'), `relayed/${GID}/bob`), relayed()));                              // self-relay
  await assertFails(set(ref(as('bob'), `relayed/${GID}/dave`), relayed()));                             // dave is not a member
  await assertFails(set(ref(as('carol'), `relayed/${GID}/alice`), relayed({ relayedBy: 'carol' })));    // carol is not a member
  await assertFails(set(ref(as('bob'), `relayed/${GID}/alice`), relayed({ relayedBy: 'alice', fixTs: Date.now() })));
  await assertFails(set(ref(as('bob'), `relayed/${GID}/alice`), relayed({ ts: 12345, fixTs: Date.now() })));
  await assertFails(set(ref(as('bob'), `relayed/${GID}/alice`), relayed({ src: 'phone', fixTs: Date.now() })));
  await assertFails(set(ref(as('bob'), `relayed/${GID}/alice`), relayed({ extra: 1, fixTs: Date.now() })));
  await assertFails(set(ref(as('bob'), `relayed/${GID}/alice`), relayed({ lat: 91, fixTs: Date.now() })));
  await assertFails(set(ref(as('bob'), `relayed/${GID}/alice`), relayed({ lng: -181, fixTs: Date.now() })));
  await assertFails(set(ref(as('bob'), `relayed/${GID}/alice`), relayed({ acc: -1, fixTs: Date.now() })));
  await assertSucceeds(get(ref(as('alice'), `relayed/${GID}`)));
  await assertFails(get(ref(as('carol'), `relayed/${GID}`)));
});

test('relayed: fixTs must be fresh, not from the future, and newer than what is stored', async () => {
  await join('bob', CODE);
  await join('carol', CODE);
  const t = Date.now() - 60_000;
  await assertSucceeds(set(ref(as('bob'), `relayed/${GID}/alice`), relayed({ fixTs: t })));
  await assertFails(set(ref(as('bob'), `relayed/${GID}/alice`), relayed({ fixTs: t })));                  // equal
  await assertFails(set(ref(as('carol'), `relayed/${GID}/alice`), relayed({ fixTs: t - 1000, relayedBy: 'carol' }))); // older, lost the race
  await assertSucceeds(set(ref(as('carol'), `relayed/${GID}/alice`), relayed({ fixTs: t + 1000, relayedBy: 'carol' })));
  await assertFails(set(ref(as('bob'), `relayed/${GID}/alice`), relayed({ fixTs: Date.now() + 200_000 })));  // > now + 120 s
  await assertSucceeds(set(ref(as('bob'), `relayed/${GID}/alice`), relayed({ fixTs: Date.now() + 60_000 }))); // small clock skew is fine
  await assertFails(set(ref(as('bob'), `relayed/${GID}/alice`), relayed({ fixTs: Date.now() - 25 * hour }))); // older than 24 h
  await assertFails(set(ref(as('bob'), `relayed/${GID}/alice`), relayed({ fixTs: 'now' })));
});

test('relayed: only the subject deletes their own copy; a relayer cannot delete and recreate to dodge the forward-only fixTs', async () => {
  await join('bob', CODE);
  await join('carol', CODE);
  const t = Date.now() - 30_000;
  await set(ref(as('bob'), `relayed/${GID}/alice`), relayed({ fixTs: t }));
  await set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent({ at: t }));
  await assertFails(remove(ref(as('bob'), `relayed/${GID}/alice`)));                                           // not even the relayer who wrote it
  await assertFails(remove(ref(as('carol'), `relayed/${GID}/alice`)));
  await assertFails(remove(ref(as('carol'), `relayedIntents/${GID}/pin:p1/alice`)));
  await assertFails(set(ref(as('carol'), `relayed/${GID}/alice`), relayed({ fixTs: t - 1000, relayedBy: 'carol' })));         // still forward-only
  await assertFails(set(ref(as('carol'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent({ at: t - 1, relayedBy: 'carol' })));
  await assertSucceeds(remove(ref(as('alice'), `relayed/${GID}/alice`)));
  await assertSucceeds(remove(ref(as('alice'), `relayedIntents/${GID}/pin:p1/alice`)));
  await assertFails(set(ref(as('alice'), `relayed/${GID}/alice`), relayed({ relayedBy: 'alice' })));            // deleting is all they may do to it
  await assertSucceeds(set(ref(as('carol'), `relayed/${GID}/alice`), relayed({ fixTs: t - 1000, relayedBy: 'carol' })));      // a fresh start after the subject cleared it
});

test('leaving also removes the relayed copy of me in the same update', async () => {
  await join('bob', CODE);
  await set(ref(as('bob'), `live/${GID}/bob`), fix());
  await set(ref(as('alice'), `relayed/${GID}/bob`), relayed({ relayedBy: 'alice' }));
  await assertSucceeds(update(ref(as('bob')), {
    [`groups/${GID}/members/bob`]: null,
    [`userGroups/bob/${GID}`]: null,
    [`live/${GID}/bob`]: null,
    [`meshNodes/${GID}/bob`]: null,
    [`relayed/${GID}/bob`]: null,
  }));
  const snap = await get(ref(as('alice'), `relayed/${GID}/bob`));
  assert.equal(snap.exists(), false);
});

const relayedIntent = (extra = {}) => ({ status: 'going', at: Date.now() - 30_000, relayedBy: 'bob', ts: serverTimestamp(), ...extra });

test('relayedIntents: same membership rules as relayed, with the intent ref and status checked', async () => {
  await join('bob', CODE);
  await assertSucceeds(set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent()));
  await assertSucceeds(set(ref(as('bob'), `relayedIntents/${GID}/poi:fest1:stage1/alice`), relayedIntent({ status: 'checkedIn', etaAt: Date.now() + hour })));
  await assertFails(set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/bob`), relayedIntent()));                       // self
  await assertFails(set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/dave`), relayedIntent()));                      // not a member
  await assertFails(set(ref(as('carol'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent({ relayedBy: 'carol' }))); // relayer not a member
  await assertFails(set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent({ relayedBy: 'alice' })));   // forged
  await assertFails(set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent({ ts: 5 })));
  await assertFails(set(ref(as('bob'), `relayedIntents/${GID}/not a ref/alice`), relayedIntent()));
  await assertFails(set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent({ status: 'gone' })));
  await assertFails(set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent({ etaAt: 'soon' })));
  await assertFails(set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent({ extra: 1 })));
  await assertFails(set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent({ at: Date.now() + 11 * 60_000 })));
  await assertFails(set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent({ at: Date.now() - 25 * hour })));
  await assertFails(set(ref(as('bob'), `relayedIntents/${GID}/pin:p2/alice`), { status: 'going', relayedBy: 'bob', ts: serverTimestamp() })); // at required
  await assertSucceeds(get(ref(as('alice'), `relayedIntents/${GID}`)));
  await assertFails(get(ref(as('carol'), `relayedIntents/${GID}`)));
});

test('relayedIntents: `at` never goes backwards, equal is fine, and a cleared tombstone is allowed', async () => {
  await join('bob', CODE);
  const t = Date.now() - 60_000;
  await assertSucceeds(set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent({ at: t })));
  await assertSucceeds(set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent({ at: t, status: 'here' })));   // equal
  await assertFails(set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent({ at: t - 1 })));                // older
  await assertSucceeds(set(ref(as('bob'), `relayedIntents/${GID}/pin:p1/alice`), relayedIntent({ at: t + 1000, status: 'cleared' })));
});

const feedKey = (uid, at) => `${uid}_${at}`;
const feedItem = (extra = {}) => ({ uid: 'alice', code: 3, at: Date.now() - 30_000, relayedBy: 'bob', ts: serverTimestamp(), ...extra });

test('feed: members add premade events once each, keyed by the sender and time', async () => {
  await join('bob', CODE);
  const at = Date.now() - 30_000;
  await assertSucceeds(set(ref(as('bob'), `feed/${GID}/${feedKey('alice', at)}`), feedItem({ at })));
  await assertFails(set(ref(as('bob'), `feed/${GID}/${feedKey('alice', at)}`), feedItem({ at, code: 4 })));                 // create-only
  await assertSucceeds(set(ref(as('bob'), `feed/${GID}/${feedKey('alice', at + 1)}`), feedItem({ at: at + 1, ref: 'poi:fest1:stage1' })));
  await assertFails(set(ref(as('bob'), `feed/${GID}/${feedKey('bob', at)}`), feedItem({ at })));                             // key must start with uid_
  await assertFails(set(ref(as('bob'), `feed/${GID}/alice-${at}`), feedItem({ at })));
  await assertFails(set(ref(as('bob'), `feed/${GID}/${feedKey('dave', at)}`), feedItem({ at, uid: 'dave' })));               // dave is not a member
  await assertFails(set(ref(as('bob'), `feed/${GID}/${feedKey('alice', at + 2)}`), feedItem({ at: at + 2, relayedBy: 'alice' })));
  await assertFails(set(ref(as('bob'), `feed/${GID}/${feedKey('alice', at + 2)}`), feedItem({ at: at + 2, ts: 5 })));
  await assertFails(set(ref(as('bob'), `feed/${GID}/${feedKey('alice', at + 2)}`), feedItem({ at: at + 2, code: 0 })));
  await assertFails(set(ref(as('bob'), `feed/${GID}/${feedKey('alice', at + 2)}`), feedItem({ at: at + 2, code: 65536 })));
  await assertFails(set(ref(as('bob'), `feed/${GID}/${feedKey('alice', at + 2)}`), feedItem({ at: at + 2, code: 1.5 })));
  await assertFails(set(ref(as('bob'), `feed/${GID}/${feedKey('alice', at + 2)}`), feedItem({ at: at + 2, ref: 'https://evil' })));
  await assertFails(set(ref(as('bob'), `feed/${GID}/${feedKey('alice', at + 2)}`), feedItem({ at: at + 2, extra: 1 })));
  await assertFails(set(ref(as('bob'), `feed/${GID}/${feedKey('alice', at + 2)}`), feedItem({ at: Date.now() - 25 * hour })));
  await assertFails(set(ref(as('carol'), `feed/${GID}/${feedKey('alice', at + 3)}`), feedItem({ at: at + 3, relayedBy: 'carol' })));  // not a member
  await assertSucceeds(get(ref(as('alice'), `feed/${GID}`)));
  await assertFails(get(ref(as('carol'), `feed/${GID}`)));
});

test('intents: checkedIn and cleared are statuses, and an optional `at` must be recent', async () => {
  await join('bob', CODE);
  const intent = (extra = {}) => ({ status: 'going', updatedAt: serverTimestamp(), ...extra });
  await assertSucceeds(set(ref(as('bob'), `intents/${GID}/pin:p1/bob`), intent({ at: Date.now() - hour })));
  await assertSucceeds(set(ref(as('bob'), `intents/${GID}/pin:p1/bob`), intent({ status: 'checkedIn' })));            // at stays optional
  await assertSucceeds(set(ref(as('bob'), `intents/${GID}/pin:p1/bob`), intent({ status: 'cleared', at: Date.now() })));
  await assertFails(set(ref(as('bob'), `intents/${GID}/pin:p1/bob`), intent({ at: Date.now() - 4 * 24 * hour })));
  await assertFails(set(ref(as('bob'), `intents/${GID}/pin:p1/bob`), intent({ at: Date.now() + 11 * 60_000 })));
  await assertFails(set(ref(as('bob'), `intents/${GID}/pin:p1/bob`), intent({ at: 'soon' })));
});
