import Foundation
import Observation
import CoreLocation
import MeshKit
import FestyCore

/// Drives the app: sign-in, which crew I'm in, the crew's live locations, and my own fix.
@MainActor
@Observable
final class CrewModel {
    enum NavTarget: Equatable { case friend(String), place(PlaceRef) }

    /// A crew pin or a festival venue, resolved to what the screens need.
    struct PlaceInfo {
        let ref: PlaceRef
        let title: String
        let coordinate: CLLocationCoordinate2D
        let kindName: String?              // venues: "Stages", "Water", ...
        let venue: ResolvedPOI?
        let pin: Pin?
    }

    /// What the guidance card shows: where the target is relative to me.
    struct NavState {
        let name: String
        let coordinate: CLLocationCoordinate2D?
        let distance: Double?
        let bearing: Double?
        var accuracy: Double? = nil                  // GPS error of the distance: both phones' errors combined
        var friendUid: String? = nil
        var friendIsOpen: Bool = false               // their Festy is open on screen, so precise finding can reach them
        var theirFixAgeMs: Int64? = nil              // how old their position is (now − fixTs)
        var theirSource: FixSource = .cloud          // the guidance card says "via mesh" when it is not their own phone
        var theirFreshnessAgeMs: Int64? = nil        // age for arrival: a still cloud phone's heartbeat counts (see Navigation.freshnessAgeMs)
        var arrived: Bool { Navigation.arrived(distance: distance, theirFixAgeMs: theirFreshnessAgeMs) }
        var nearOldFix: Bool { Navigation.nearOldFix(distance: distance, theirFixAgeMs: theirFreshnessAgeMs) }
        /// Whether the arrow is worth trusting at this range.
        var directionReliable: Bool {
            guard let distance else { return false }
            return Navigation.isDirectionReliable(distance: distance, accuracy: accuracy)
        }
    }

    enum Phase: Equatable { case loading, needsSignIn, needsCrew, inCrew(CrewInfo) }

    private(set) var phase: Phase = .loading
    var locations: [String: LiveLocation] = [:]        // set by the merge in CrewModel+Mesh
    private(set) var profiles: [String: UserProfile] = [:]
    private(set) var myUid: String = MockLocationStore.meUid
    private(set) var status: String?
    private(set) var locationDenied = false
    private(set) var pins: [String: Pin] = [:]
    var intents: [String: [String: Intent]] = [:]                   // ref -> uid -> intent; set by the merge in CrewModel+Mesh
    private(set) var movingPinId: String?
    private(set) var myLocation: CLLocation?
    private(set) var myHeading: Double?                 // degrees clockwise from true north; nil without a compass
    private(set) var navTarget: NavTarget?
    private(set) var isForeground = true
    let finder = PreciseFinder()
    let festivals = FestivalStore()
    private(set) var groupPlan: [String: PlanItem] = [:]
    private(set) var memberPlans: [String: [String: PlanItem]] = [:] // uid -> item id -> plan
    private(set) var codeSent = false
    private var verificationID: String?
    var sharing: SharingState = .live
    /// LoRa mesh (App/Mesh/, docs/mesh-integration-plan.md). `locations` is the merge of the three snapshots below;
    /// the runtime exists only while the crew's resolved `MeshConfig` has `enabled == true`.
    var mesh: MeshRuntime?
    var meshKeys: MeshKeyService?
    /// The crew's mesh plumbing is up (`startMesh` ran), runtime or not: the owner keeps the Mesh button while the
    /// config has the mesh off, to turn it back on.
    var meshAvailable = false
    var meshConfig: MeshConfig = .fallback
    @ObservationIgnored var meshRoster = MeshRoster()
    @ObservationIgnored var meshStorage: MeshStorage?
    @ObservationIgnored var meshCrewConfig: MeshConfig?
    @ObservationIgnored var meshGlobalConfig: MeshConfig?
    @ObservationIgnored var meshTasks: [Task<Void, Never>] = []
    @ObservationIgnored var cloudLocations: [String: LiveLocation] = [:]
    @ObservationIgnored var relayedFixes: [String: RelayedFix] = [:]
    /// `groups/$gid/members`: relayed and mesh positions (and relayed statuses) for anyone else are dropped. Nil until
    /// the first value (or for a store that can't list members): nothing is filtered.
    @ObservationIgnored var crewMemberUids: Set<String>?
    /// The store's view of the backend link; a relay is only planned while it holds.
    @ObservationIgnored var cloudConnected = true
    @ObservationIgnored var meshRelay: MeshRelay?
    @ObservationIgnored var myLocationDirector: MyLocationDirector?
    /// Events (Phase 8): the cloud's `intents` snapshot, the relayed copies and what this phone heard merge into
    /// `intents`; the cloud feed and the local feed into `feedItems`.
    @ObservationIgnored var cloudIntents: [String: [String: Intent]] = [:]
    @ObservationIgnored var relayedIntents: [String: [String: RelayedIntent]] = [:]
    var cloudFeed: [String: FeedEntry] = [:]
    var meshOverlay = EventOverlay()
    @ObservationIgnored var meshEvents: MeshEvents?
    /// The newest feed entry seen on this phone, per crew (UserDefaults); the badge counts what is newer.
    var lastSeenFeedAt: Int64 = 0
    var lastMessageSentMs: Int64?
    #if DEBUG
    @ObservationIgnored var mockMeshWorld: MockMeshWorld?
    #endif

    /// Shown on my marker for friends; remembered across launches.
    var displayName: String = UserDefaults.standard.string(forKey: "displayName") ?? "" {
        didSet { UserDefaults.standard.set(displayName, forKey: "displayName") }
    }

    /// Built on first use, after launch: Firebase Auth must be created once UIKit has installed the app delegate,
    /// or phone sign-in can't attach to it.
    @ObservationIgnored lazy var store: LocationStore = makeStore()
    @ObservationIgnored private let makeStore: () -> LocationStore
    private let locationManager = LocationManager()
    /// The selector's phone source wants the phone's GPS (true with no selector: the phone always feeds then).
    @ObservationIgnored private var phoneGPSWanted = true
    /// Core Location is started only after sign-in; mode changes before that wait for it.
    @ObservationIgnored private var locationStarted = false
    private var started = false
    private var crewTask: Task<Void, Never>?
    private var membersTask: Task<Void, Never>?
    private var pinsTask: Task<Void, Never>?
    private var intentsTask: Task<Void, Never>?
    private var planTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var addingSets: Set<String> = []
    private var profileTasks: [String: Task<Void, Never>] = [:]
    private var heartbeat: Task<Void, Never>?
    private var lastPublishMs: Int64 = 0
    @ObservationIgnored private var lastFix: CLLocation?

    init(makeStore: @escaping () -> LocationStore) {
        self.makeStore = makeStore
        NotificationCenter.default.addObserver(forName: .festyWriteFailed, object: nil, queue: .main) { [weak self] note in
            let reason = (note.object as? Error)?.localizedDescription ?? "unknown error"
            Task { @MainActor in self?.status = "Couldn't save that: " + reason }
        }
    }

    var groupId: String? {
        if case .inCrew(let crew) = phase { crew.groupId } else { nil }
    }

    struct Member: Identifiable {
        let id: String
        let profile: UserProfile?
        let location: LiveLocation
        var isMe: Bool
    }

    /// Everyone in the crew with a live entry, me first, then by name.
    var members: [Member] {
        locations.map { Member(id: $0.key, profile: profiles[$0.key], location: $0.value, isMe: $0.key == myUid) }
            .sorted { ($0.isMe ? 0 : 1, $0.profile?.displayName ?? "") < ($1.isMe ? 0 : 1, $1.profile?.displayName ?? "") }
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        Task {
            if let uid = store.restoreSession() {
                await didSignIn(uid)
            } else {
                phase = .needsSignIn
            }
        }
    }

    /// Sends the verification text. Accepts "650 555 0101", "(650) 555-0101" or "+16505550101".
    func sendCode(phone: String) async {
        await run { [self] in
            verificationID = try await store.sendPhoneCode(to: Self.e164(phone))
            codeSent = true
        }
    }

    func verify(code: String) async {
        guard let id = verificationID else { return }
        await run { [self] in
            let uid = try await store.verifyPhoneCode(code.trimmingCharacters(in: .whitespaces), verificationID: id)
            codeSent = false
            verificationID = nil
            await didSignIn(uid)
        }
    }

    func resetPhoneEntry() {
        codeSent = false
        verificationID = nil
        status = nil
    }

    func signOut() async {
        await run { [self] in
            try await store.signOut(groupId: groupId)
            stopCrewTasks()
            heartbeat?.cancel()
            lastFix = nil
            phase = .needsSignIn
        }
    }

    private func didSignIn(_ uid: String) async {
        myUid = uid
        // Location starts only after sign-in so the first fix is never lost to an unauthenticated write.
        locationManager.onFix = { [weak self] fix in
            // A low-accuracy fix that only keeps the session alive while the node feeds is never my location.
            guard let self, self.locationManager.mode.publishesFixes else { return }
            self.publish(fix)
            self.myLocationDirector?.phoneFix(fix)
        }
        locationManager.onHeading = { [weak self] heading in self?.myHeading = heading }
        locationManager.setHeadingEnabled(true)
        locationManager.onAuthorizationChange = { [weak self] status in
            let denied = status == .denied || status == .restricted
            self?.locationDenied = denied
            self?.myLocationDirector?.phoneDenied = denied
        }
        locationManager.start()
        locationStarted = true
        applyPhoneGPSMode()                                  // the node may already feed (the selector said so before sign-in)
        startHeartbeat()
        if let crew = await store.myCrew(uid: uid) {
            enter(crew)
        } else if ProcessInfo.processInfo.arguments.contains("-mockCrew"), store is MockLocationStore,
                  let crew = try? await store.createCrew(name: "Demo crew", uid: uid, expiresAt: Self.nowMs() + FestyConfig.crewTTLms,
                                                         eventId: Self.mockFestivalArgument) {
            // Makes the map reachable with no taps, so the simulator can be driven and screenshotted headlessly.
            enter(crew)
            Task { await seedMockSchedule(groupId: crew.groupId) }
        } else {
            phase = .needsCrew
        }
    }

    /// `-mockFestival <id>` (DEBUG only) gives the `-mockCrew` crew a festival, so a bundle that isn't the demo can be screenshotted.
    private static var mockFestivalArgument: String? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-mockFestival"), args.indices.contains(i + 1) { return args[i + 1] }
        #endif
        return nil
    }

    /// US numbers may be typed without the country code.
    static func e164(_ raw: String) -> String {
        let digits = raw.filter(\.isNumber)
        if raw.trimmingCharacters(in: .whitespaces).hasPrefix("+") { return "+" + digits }
        return digits.count == 10 ? "+1" + digits : "+" + digits
    }

    /// Creates a crew, optionally for a festival. A festival crew lasts until two days after the festival ends.
    func createCrew(name: String, festival: FestivalSummary? = nil) async {
        await run { [self] in
            var expires = festival.map { $0.endsAt + Self.festivalGraceMs } ?? Self.nowMs() + FestyConfig.crewTTLms
            #if DEBUG
            // A past festival picked through the DEBUG toggle would otherwise make a crew whose join code is already expired.
            if expires <= Self.nowMs() { expires = Self.nowMs() + FestyConfig.crewTTLms }
            #endif
            let crew = try await store.createCrew(name: name, uid: myUid, expiresAt: expires, eventId: festival?.id)
            // "No festival" is a choice too: without it the mock store would fall back to the demo festival.
            if festival == nil { Self.setFestivalOverride(Self.noFestival, for: crew.groupId) }
            enter(crew)
        }
    }

    private static let festivalGraceMs: Int64 = 2 * 24 * 3600 * 1000

    func joinCrew(code: String) async {
        await run { [self] in enter(try await store.joinCrew(code: code, uid: myUid)) }
    }

    func leaveCrew() async {
        guard let gid = groupId else { return }
        await run { [self] in
            try await store.leaveCrew(groupId: gid, uid: myUid)
            stopCrewTasks()
            phase = .needsCrew
        }
    }

    // MARK: Internals

    /// Firebase often hides the real cause of a failure inside an "internal error"; dig it out so it can be read on screen.
    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        var parts = [error.localizedDescription]
        if let name = ns.userInfo["FIRAuthErrorUserInfoNameKey"] as? String { parts.append(name) }
        if let under = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            parts.append("\(under.domain) \(under.code): \(under.localizedDescription)")
            if let data = under.userInfo["data"] { parts.append("\(data)") }
            if let resp = under.userInfo["FIRAuthErrorUserInfoDeserializedResponseKey"] { parts.append("\(resp)") }
        }
        parts.append("(\(ns.domain) \(ns.code))")
        return parts.joined(separator: "\n")
    }

    private func run(_ work: () async throws -> Void) async {
        status = nil
        do { try await work() } catch { status = Self.describe(error); NSLog("[Festy] error: %@", Self.describe(error)) }
    }

    private func stopCrewTasks() {
        finder.detach()
        crewTask?.cancel(); pinsTask?.cancel(); intentsTask?.cancel()
        membersTask?.cancel(); membersTask = nil; crewMemberUids = nil
        planTasks.forEach { $0.cancel() }; planTasks = []
        // The mesh first: it drops every source of `locations`, so no merge after this can re-create profile listeners.
        stopMesh()
        profileTasks.values.forEach { $0.cancel() }
        profileTasks = [:]
        locations = [:]; pins = [:]; intents = [:]; cloudIntents = [:]; groupPlan = [:]; memberPlans = [:]; navTarget = nil
        festivals.deactivate()
    }

    private func enter(_ crew: CrewInfo) {
        if let mock = store as? MockLocationStore { startMockSimulation(mock, groupId: crew.groupId) }
        phase = .inCrew(crew)
        Task { await festivals.activate(eventId: festivalId(for: crew)) }
        Task { await saveMyProfile() }
        Task { [store, sharing, isForeground] in try? await store.announcePresence(groupId: crew.groupId, sharing: sharing, foreground: isForeground) }
        finder.attach(store: store, groupId: crew.groupId, myUid: myUid)
        crewTask?.cancel()
        crewTask = Task { [store] in
            for await snapshot in store.crewLocations(groupId: crew.groupId) {
                guard !Task.isCancelled else { break }   // a snapshot already resumed when stopCrewTasks ran must not rebuild the old crew's listeners
                self.cloudLocations = snapshot
                self.remergeLocations()
            }
        }
        membersTask?.cancel()
        crewMemberUids = nil
        membersTask = Task { [store] in
            for await uids in store.crewMembers(groupId: crew.groupId) {
                guard !Task.isCancelled else { break }
                // I am a member while I can read the list, so an empty one is not an answer: filter nothing.
                self.crewMemberUids = uids.isEmpty ? nil : uids
                self.remergeLocations()
                self.remergeIntents()
            }
        }
        startMesh(crew)
        pinsTask?.cancel()
        pinsTask = Task { [store] in
            for await snapshot in store.pins(groupId: crew.groupId) {
                self.reconcileMovedPins(old: self.pins, new: snapshot)
                self.pins = snapshot
                if case .place(.pin(let id)) = self.navTarget, snapshot[id] == nil {   // the pin was deleted
                    self.navTarget = nil
                    self.navigationChanged()   // the selector's navigating input and the GPS rate follow
                }
            }
        }
        intentsTask?.cancel()
        intentsTask = Task { [store] in
            for await snapshot in store.intents(groupId: crew.groupId) {
                self.cloudIntents = snapshot
                self.remergeIntents()
            }
        }
        planTasks.forEach { $0.cancel() }
        planTasks = [
            Task { [store] in for await snapshot in store.groupPlan(groupId: crew.groupId) { self.groupPlan = snapshot } },
            Task { [store] in for await snapshot in store.memberPlans(groupId: crew.groupId) { self.memberPlans = snapshot } },
        ]
        republishLastFix()
        #if DEBUG
        if let uid = Self.mockNavigateArgument { navigate(to: .friend(uid)) }
        #endif
    }

    /// `-mockNavigate <uid>` (DEBUG only, e.g. `friend-ava`) starts guidance to a friend at once, so the guidance card can be
    /// screenshotted headlessly (the simulator has no tap tool).
    private static var mockNavigateArgument: String? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-mockNavigate"), args.indices.contains(i + 1) { return args[i + 1] }
        #endif
        return nil
    }

    // MARK: Festival choice

    static let noFestival = "none"
    private static func overrideKey(_ groupId: String) -> String { "festivalOverride.\(groupId)" }

    static func festivalOverride(for groupId: String) -> String? { UserDefaults.standard.string(forKey: overrideKey(groupId)) }

    static func setFestivalOverride(_ value: String?, for groupId: String) {
        UserDefaults.standard.set(value, forKey: overrideKey(groupId))
    }

    /// The festival a crew uses: the one it was created for, else my own choice on this phone (for crews made before festivals
    /// existed), else the demo festival on the mock store, else none.
    func festivalId(for crew: CrewInfo) -> String? {
        if let id = crew.meta.eventId { return id }
        if let choice = Self.festivalOverride(for: crew.groupId) { return choice == Self.noFestival ? nil : choice }
        return store is MockLocationStore ? "demo-fest" : nil
    }

    /// Picks the festival map for a crew that was created without one (or nil for none).
    func chooseFestival(_ id: String?) async {
        guard case .inCrew(let crew) = phase, crew.meta.eventId == nil else { return }
        Self.setFestivalOverride(id ?? Self.noFestival, for: crew.groupId)
        await festivals.activate(eventId: id)
    }

    /// True when the crew itself named its festival, so my own choice doesn't apply.
    var festivalSetByCrew: Bool {
        if case .inCrew(let crew) = phase { crew.meta.eventId != nil } else { false }
    }

    private func saveMyProfile() async {
        let name = displayName.trimmingCharacters(in: .whitespaces)
        let profile = UserProfile(displayName: name.isEmpty ? "Friend" : name, avatarColor: Self.color(for: myUid), createdAt: 0)
        profiles[myUid] = profile
        mesh?.announceIdentity = (uid: myUid, displayName: MeshMemberName.forAnnounce(profile.displayName))
        try? await store.saveProfile(profile, uid: myUid)
    }

    /// Keeps each crew member's profile live, so renames show up without relaunching.
    func watchProfiles(_ uids: Dictionary<String, LiveLocation>.Keys) {
        for uid in uids where profileTasks[uid] == nil && uid != myUid {
            profileTasks[uid] = Task { [store] in
                for await profile in store.profiles(uid: uid) { self.profiles[uid] = profile }
            }
        }
    }

    /// Stable marker colour derived from the uid.
    static func color(for uid: String) -> String {
        let palette = ["#FF6B6B", "#4ECDC4", "#FFD93D", "#5B8DEF", "#B084F5", "#FF9F45"]
        let sum = uid.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }   // stable across launches, unlike hashValue
        return palette[sum % palette.count]
    }

    // MARK: Navigation

    func navigate(to target: NavTarget) {
        navTarget = target
        navigationChanged()
    }

    func stopNavigation() {
        navTarget = nil
        navigationChanged()
    }

    /// Tells the friend (through my live entry) that I'm coming, so their phone speeds up too, and speeds mine up.
    private func navigationChanged() {
        updateRate()
        republishLastFix()
        myLocationDirector?.navigatingInForeground = navigatingInForeground
    }

    /// The arrow and the finder want the phone's fast GPS: the node never stands in for it while they are on screen.
    var navigatingInForeground: Bool { navTarget != nil && isForeground }

    /// While someone is navigating to me, or I to someone, updates every second or two beat saving battery.
    private var highRate: Bool { navTarget != nil || locations.values.contains { $0.navTo == myUid } }

    func updateRate() { locationManager.setHighRate(highRate) }

    private var navTargetUid: String? {
        if case .friend(let uid) = navTarget { uid } else { nil }
    }

    /// Heading updates cost battery, so they run only while the app is on screen. Friends also learn whether Festy is open,
    /// which decides if precise finding can reach me.
    func setForeground(_ active: Bool) {
        isForeground = active
        DiagnosticsLog.write("app foreground=\(active) thermal=\(ProcessInfo.processInfo.thermalState.rawValue)")
        locationManager.setHeadingEnabled(active)
        applyPhoneGPSMode()
        myLocationDirector?.navigatingInForeground = navigatingInForeground
        guard let gid = groupId else { return }
        Task { [store] in try? await store.setForeground(groupId: gid, foreground: active) }
    }

    var navigation: NavState? { navTarget.flatMap(navState(for:)) }

    /// Straight-line guidance from my GPS position to a friend, a pin or a venue.
    func navState(for target: NavTarget) -> NavState? {
        let name: String
        let coordinate: CLLocationCoordinate2D?
        switch target {
        case .friend(let uid):
            name = profiles[uid]?.displayName ?? "…"
            coordinate = locations[uid]?.coordinate                 // nil while they are paused or offline
        case .place(let ref):
            guard let place = place(ref) else { return nil }
            name = place.title
            coordinate = place.coordinate
        }
        var friendUid: String?, friendOpen = false, theirAccuracy: Double?, theirAge: Int64?, theirFresh: Int64?, theirSource = FixSource.cloud
        if case .friend(let uid) = target {
            friendUid = uid
            let entry = locations[uid]
            friendOpen = (entry?.online ?? false) && (entry?.foreground ?? false)
            theirAccuracy = entry?.acc
            let now = Self.nowMs()
            theirAge = entry?.fixTs.map { now - $0 }
            theirFresh = entry.flatMap { Navigation.freshnessAgeMs(for: $0, nowMs: now) }
            theirSource = entry?.source ?? .cloud
        }
        guard let me = myLocation?.coordinate, let coordinate else {
            return NavState(name: name, coordinate: coordinate, distance: nil, bearing: nil,
                            friendUid: friendUid, friendIsOpen: friendOpen, theirFixAgeMs: theirAge, theirSource: theirSource,
                            theirFreshnessAgeMs: theirFresh)
        }
        let mine = myLocation.map { $0.horizontalAccuracy >= 0 ? $0.horizontalAccuracy : nil } ?? nil
        return NavState(name: name, coordinate: coordinate, distance: Navigation.distance(from: me, to: coordinate),
                        bearing: Navigation.bearing(from: me, to: coordinate),
                        accuracy: Navigation.combinedAccuracy(mine: mine, theirs: theirAccuracy),
                        friendUid: friendUid, friendIsOpen: friendOpen, theirFixAgeMs: theirAge, theirSource: theirSource,
                        theirFreshnessAgeMs: theirFresh)
    }

    // MARK: Schedule

    var timeline: [TimelineEntry] { PlanTimeline.merge(crew: groupPlan, members: memberPlans) }

    /// Crew plans can be edited by anyone in the crew; a personal plan only by its owner.
    func canEdit(_ entry: TimelineEntry) -> Bool {
        if case .member(let uid) = entry.owner { return uid == myUid }
        return true
    }

    func ownerLabel(_ entry: TimelineEntry) -> String {
        switch entry.owner {
        case .crew: "Crew"
        case .member(let uid): uid == myUid ? "You" : (profiles[uid]?.displayName ?? "…")
        }
    }

    func savePlan(title: String, start: Date, end: Date?, place: PlaceRef?, mine: Bool, editing: TimelineEntry?) async {
        guard let gid = groupId else { return }
        await run { [self] in
            // A plan added from the lineup keeps its set id when it is edited, or it would stop being a set.
            let item = PlanItem(title: title, startAt: Self.ms(start), endAt: end.map(Self.ms),
                                targetRef: place?.string, setId: editing?.item.setId, createdBy: editing?.item.createdBy ?? myUid)
            _ = try await store.savePlan(item, id: editing?.itemId, mine: editing.map { $0.owner != .crew } ?? mine, groupId: gid)
            // Planning to be somewhere yourself means you're going there (a lineup set is left out: that would go stale).
            if mine, editing?.item.setId == nil, let place, myStatus(for: place) == nil {
                applyStatusChange(StatusChange(ref: place.string, status: .going, at: Self.nowMs()))
            }
        }
    }

    // MARK: Lineup

    /// `-mockCrew` only: gives the simulated friends schedules from the festival's lineup (and Milo a plain plan, plus one shared crew
    /// plan), so the crew view has people to show. The same sets every launch, spread so some overlap each other and mine.
    private func seedMockSchedule(groupId: String) async {
        guard let mock = store as? MockLocationStore else { return }
        for _ in 0..<60 where festivals.active == nil { try? await Task.sleep(for: .milliseconds(100)) }
        guard let festival = festivals.active?.festival, !festival.manifest.sets.isEmpty else { return }
        for (k, friend) in MockLocationStore.defaultFriends.enumerated() {
            var plans: [String: PlanItem] = [:]
            for day in festival.lineupDays() {
                for (i, set) in festival.sets(on: day).enumerated() where (i + k) % 4 == 0 {
                    plans["seed-\(set.id)"] = festival.planItem(for: set, createdBy: friend.uid)
                }
            }
            if k == 1, let first = festival.lineupDays().first {
                plans["seed-dinner"] = PlanItem(title: "Dinner at the van", startAt: first.start + 11 * 3_600_000,
                                                endAt: first.start + 12 * 3_600_000, createdBy: friend.uid)
            }
            mock.seedMemberPlans(groupId: groupId, member: friend.uid, plans)
        }
        let meet = festival.manifest.startsAt + 30 * 60_000
        mock.seedCrewPlans(groupId: groupId, ["seed-meet": PlanItem(title: "Meet at the entrance", startAt: meet, endAt: meet + 30 * 60_000,
                                                                  createdBy: MockLocationStore.defaultFriends[0].uid)])
    }

    /// Times on the schedule screens: the active festival's own zone, else the phone's.
    var clock: FestivalClock { FestivalClock(timeZone: festivals.active?.festival.calendar.timeZone ?? .current) }

    @ObservationIgnored private static let launchMs = Int64(Date().timeIntervalSince1970 * 1000)

    /// "Now" for the schedule screens. DEBUG: `-mockNow yyyy-MM-ddTHH:mm` (in the festival's zone) pins it to that moment, still ticking,
    /// because the demo festival is in the future.
    var nowMs: Int64 {
        let real = Self.ms(Date())
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-mockNow"), args.indices.contains(i + 1) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
            formatter.timeZone = clock.timeZone
            if let date = formatter.date(from: args[i + 1]) { return Self.ms(date) + (real - Self.launchMs) }
        }
        #endif
        return real
    }

    /// My own schedule entry for a lineup set, if I added it.
    func mySetEntry(for set: FestivalSet) -> TimelineEntry? {
        guard let festival = festivals.active?.festival else { return nil }
        return PlanTimeline.merge(crew: [:], members: [myUid: memberPlans[myUid] ?? [:]]).first { festival.set(forPlan: $0.item)?.id == set.id }
    }

    func isOnMySchedule(_ set: FestivalSet) -> Bool { mySetEntry(for: set) != nil }

    /// The other crew members who have a lineup set on their schedule, by uid.
    func crewHaving(_ set: FestivalSet) -> [String] {
        guard let festival = festivals.active?.festival else { return [] }
        return memberPlans.compactMap { uid, plans in
            uid != myUid && plans.values.contains { festival.set(forPlan: $0)?.id == set.id } ? uid : nil
        }
        .sorted { (profiles[$0]?.displayName ?? "", $0) < (profiles[$1]?.displayName ?? "", $1) }
    }

    func addSet(_ set: FestivalSet) async {
        guard let gid = groupId, let festival = festivals.active?.festival, !isOnMySchedule(set), addingSets.insert(set.id).inserted else { return }
        defer { addingSets.remove(set.id) }
        await run { [self] in _ = try await store.savePlan(festival.planItem(for: set, createdBy: myUid), id: nil, mine: true, groupId: gid) }
    }

    func removeSet(_ set: FestivalSet) async {
        if let entry = mySetEntry(for: set) { await deletePlan(entry) }
    }

    /// Adds the set, or takes it off my schedule when it is already there.
    func toggleSet(_ set: FestivalSet) async {
        if isOnMySchedule(set) { await removeSet(set) } else { await addSet(set) }
    }

    func deletePlan(_ entry: TimelineEntry) async {
        guard let gid = groupId, canEdit(entry) else { return }
        await run { [self] in try await store.deletePlan(id: entry.itemId, mine: entry.owner != .crew, groupId: gid) }
    }

    private static func ms(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

    // MARK: Pins and meetups

    /// Where I last was, for dropping a pin "here".
    var myCoordinate: CLLocationCoordinate2D? { lastFix?.coordinate }

    /// Drops a pin. With an `anchor` (a meetup at a venue) the pin sits where the anchor is and remembers it.
    func dropPin(kind: PinKind, title: String, note: String, icon: String, at coordinate: CLLocationCoordinate2D, meetAt: Date?,
                 anchor: PlaceRef? = nil) async {
        guard let gid = groupId else { return }
        await run { [self] in
            let spot = anchor.flatMap { place($0)?.coordinate } ?? coordinate
            let pin = Pin(kind: kind, title: title, note: note.isEmpty ? nil : note, lat: spot.latitude,
                          lng: spot.longitude, icon: icon, anchorRef: anchor?.string,
                          meetAt: meetAt.map { Int64($0.timeIntervalSince1970 * 1000) }, createdBy: myUid)
            let id = try await store.createPin(pin, groupId: gid)
            // The person who drops a pin is going to it, which is what "who's going" is for.
            applyStatusChange(StatusChange(ref: Pin.ref(id), status: .going, at: Self.nowMs()))
        }
    }

    func canEdit(_ pin: Pin) -> Bool { canDelete(pin) }

    /// Saves edits to a pin; `coordinate` moves it, nil leaves it where it is.
    func updatePin(id: String, kind: PinKind, title: String, note: String, icon: String, meetAt: Date?,
                   coordinate: CLLocationCoordinate2D?) async {
        guard let gid = groupId, var pin = pins[id] else { return }
        pin.kind = kind; pin.title = title; pin.note = note.isEmpty ? nil : note; pin.icon = icon
        pin.meetAt = kind == .meetup ? meetAt.map(Self.ms) : nil
        if let coordinate { pin.lat = coordinate.latitude; pin.lng = coordinate.longitude }
        await run { [self] in try await store.updatePin(pin, pinId: id, groupId: gid) }
    }

    func beginMove(_ pinId: String) { movingPinId = pinId }
    func cancelMove() { movingPinId = nil }

    func finishMove(at coordinate: CLLocationCoordinate2D) async {
        guard let id = movingPinId, let gid = groupId, var pin = pins[id] else { movingPinId = nil; return }
        movingPinId = nil
        pin.lat = coordinate.latitude; pin.lng = coordinate.longitude
        await run { [self] in try await store.updatePin(pin, pinId: id, groupId: gid) }
    }

    func deletePin(id: String) async {
        guard let gid = groupId else { return }
        await run { [self] in try await store.deletePin(groupId: gid, pinId: id) }
    }

    /// A crew pin or a venue of the active festival; nil when it is gone (a deleted pin, another festival's venue).
    func place(_ ref: PlaceRef) -> PlaceInfo? {
        switch ref {
        case .pin(let id):
            guard let pin = pins[id] else { return nil }
            return PlaceInfo(ref: ref, title: pin.title, coordinate: pin.coordinate, kindName: nil, venue: nil, pin: pin)
        case .poi:
            guard let venue = festivals.active?.festival.poi(for: ref) else { return nil }
            return PlaceInfo(ref: ref, title: venue.poi.name, coordinate: venue.coordinate, kindName: venue.kind.name, venue: venue, pin: nil)
        }
    }

    func myStatus(for place: PlaceRef) -> IntentStatus? { intents[place.string]?[myUid]?.status }

    /// A `cleared` entry is a tombstone kept for reconciliation; to the screens it is no status at all.
    static func visibleIntents(_ snapshot: [String: [String: Intent]]) -> [String: [String: Intent]] {
        IntentMerge.visible(snapshot)
    }

    /// Going, maybe, here, checked in, or nil to clear: one fan-out to the cloud, the overlay and the mesh.
    func setMyStatus(_ status: IntentStatus?, for place: PlaceRef) async {
        applyStatusChange(StatusChange(ref: place.string, status: status, at: Self.nowMs()))
    }

    /// "Check in" on a meetup pin: one tap, no distance check (the host may well be inside a tent the GPS can't place).
    func checkIn(at place: PlaceRef) {
        applyStatusChange(StatusChange(ref: place.string, status: .checkedIn, at: Self.nowMs()))
    }

    /// Everyone with a status on this place, checked in/here first.
    func people(for place: PlaceRef) -> [(uid: String, name: String, status: IntentStatus)] {
        let order: [IntentStatus: Int] = [.checkedIn: 0, .here: 1, .going: 2, .maybe: 3, .cleared: 4]
        let last = order.count                                 // a status this build doesn't know sorts last rather than crashing
        return (intents[place.string] ?? [:])
            .map { (uid: $0.key, name: profiles[$0.key]?.displayName ?? "…", status: $0.value.status) }
            .sorted { (order[$0.status] ?? last, $0.name) < (order[$1.status] ?? last, $1.name) }
    }

    func canDelete(_ pin: Pin) -> Bool {
        if pin.createdBy == myUid { return true }
        if case .inCrew(let crew) = phase { return isOwner(of: crew) }
        return false
    }

    /// If a pin I was "here" at is moved away from me, I'm no longer here.
    private func reconcileMovedPins(old: [String: Pin], new: [String: Pin]) {
        guard groupId != nil else { return }
        for (id, pin) in new {
            guard let before = old[id], myStatus(for: .pin(id)) == .here,
                  Navigation.distance(from: before.coordinate, to: pin.coordinate) > 5 else { continue }
            let stillThere = myLocation.map { Navigation.distance(from: $0.coordinate, to: pin.coordinate) <= Arrival.radiusMeters } ?? false
            if !stillThere { applyStatusChange(StatusChange(ref: Pin.ref(id), status: .going, at: Self.nowMs())) }
        }
    }

    /// Flips "going" to "here" when a fix lands at the spot.
    private func checkArrival(_ fix: CLLocation) {
        guard groupId != nil else { return }
        let mine = intents.compactMapValues { $0[myUid] }
        var targets = pins.map { ArrivalTarget(ref: Pin.ref($0.key), coordinate: $0.value.coordinate, radius: Arrival.radiusMeters) }
        // Only venues I said I'm going to are checked, not every point of interest on every fix.
        if let festival = festivals.active?.festival {
            for (ref, intent) in mine where intent.status == .going {
                guard let place = PlaceRef(ref), let venue = festival.poi(for: place) else { continue }
                targets.append(ArrivalTarget(ref: ref, coordinate: venue.coordinate, radius: festival.arrivalRadius(for: venue)))
            }
        }
        let arrived = Arrival.arrivedRefs(fix: fix.coordinate, accuracy: fix.horizontalAccuracy >= 0 ? fix.horizontalAccuracy : nil,
                                          targets: targets, myIntents: mine)
        let now = Self.nowMs()
        for ref in arrived { applyStatusChange(StatusChange(ref: ref, status: .here, at: now)) }
    }

    // MARK: Publishing

    func setSharing(_ state: SharingState) {
        sharing = state
        if state == .live { republishLastFix() }
        if state == .paused {
            send(LiveLocation(sharing: .paused, online: true, lastSeen: Self.nowMs()))   // no coordinates while paused
        }
        announceSharing(state)
    }

    /// 60 s heartbeat while still, so "last seen" stays fresh (iOS sends no updates when stationary).
    private func startHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.republishLastFix()
            }
        }
    }

    private func republishLastFix() {
        guard sharing == .live, let fix = lastFix else { return }
        publish(fix, asHeartbeat: true)
    }

    /// Throttle: at most one write every 5 s while moving (schema starting value), every second while navigating.
    /// A heartbeat keeps the fix's true time: `lastSeen` carries freshness, and a restamped `fixTs` would beat a newer
    /// mesh fix under newest-fix-wins.
    private func publish(_ fix: CLLocation, asHeartbeat: Bool = false) {
        if !asHeartbeat { lastFix = fix; myLocation = fix }
        checkArrival(fix)
        guard sharing == .live, groupId != nil else { return }
        let t = Self.nowMs()
        guard asHeartbeat || t - lastPublishMs >= (highRate ? 1_000 : 5_000) else { return }
        lastPublishMs = t
        send(liveLocation(from: fix).heartbeat(nowMs: t))
    }

    /// My `live/` entry for a fix, before the presence stamp (`LiveLocation.heartbeat`). `foreground` and `navTo`
    /// follow the app, not the fix, so a heartbeat refreshes them too.
    private func liveLocation(from fix: CLLocation) -> LiveLocation {
        LiveLocation(lat: fix.coordinate.latitude, lng: fix.coordinate.longitude,
                     acc: fix.horizontalAccuracy >= 0 ? fix.horizontalAccuracy : nil,
                     heading: fix.course >= 0 ? fix.course : nil,
                     speed: fix.speed >= 0 ? fix.speed : nil,
                     fixTs: Int64(fix.timestamp.timeIntervalSince1970 * 1000),
                     sharing: .live, foreground: isForeground, navTo: navTargetUid)
    }

    /// My node's GPS as my location (MeshKit's selector lets the node feed): the same write as a phone fix, with the
    /// node's coordinates, its checked fix time and its "±" (MeshKit's coarse accuracy, else the estimate), so
    /// `myLocation`, `checkArrival` and the heartbeat (which then republishes the node's position, not the phone's last)
    /// all see it as a fix of mine.
    func publishNodeFix(_ fix: LocationFix) {
        let ms = fix.fixTimeMs > 0 ? fix.fixTimeMs : Self.nowMs()
        let location = CLLocation(coordinate: CLLocationCoordinate2D(latitude: fix.lat, longitude: fix.lng),
                                  altitude: fix.altitudeM ?? 0,
                                  horizontalAccuracy: MeshAccuracy.forNodeFix(accuracyM: fix.accuracyM, precisionBits: fix.precisionBits),
                                  verticalAccuracy: -1,
                                  timestamp: Date(timeIntervalSince1970: Double(ms) / 1000))
        lastPublishMs = 0                                    // a node fix is rare enough to skip the moving throttle
        publish(location)
    }

    /// The location selector's phone source: the phone's GPS feeds my location only while `on`.
    func setPhoneGPS(_ on: Bool) {
        phoneGPSWanted = on
        applyPhoneGPSMode()
    }

    /// Core Location follows `PhoneGPSMode`: off while the node feeds on screen, kept alive at low accuracy while it
    /// feeds in the background (a later switch back to the phone may then come from the background), full otherwise.
    /// The background half is UNVERIFIED on hardware (check B). Nothing runs before sign-in.
    private func applyPhoneGPSMode() {
        guard locationStarted else { return }
        locationManager.setMode(PhoneGPSMode.decide(phoneWanted: phoneGPSWanted, foreground: isForeground))
    }

    private func send(_ loc: LiveLocation) {
        guard let gid = groupId else { return }
        Task { [store] in
            do { try await store.publish(loc, groupId: gid) }
            catch {
                NSLog("[Festy] publish failed: %@", Self.describe(error))
                self.status = "Couldn't share your location: " + error.localizedDescription
            }
        }
    }

    static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}
