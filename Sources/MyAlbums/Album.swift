import AppKit
import Combine
import ServiceManagement

final class Album: NSObject, ObservableObject {
    enum Connection: Equatable {
        case connecting, online, offline, password, missing, denied, notConfigured
    }

    @Published private(set) var connection = Connection.connecting
    @Published private(set) var scanning = false
    @Published private(set) var albumURL: URL?
    @Published private(set) var photos: [Photo] = []
    private(set) var catalog: PhotoCatalog
    @Published private(set) var indexRevision = 0
    @Published private(set) var indexPlan = IndexPlan.choose(idle: 0)
    @Published private(set) var indexPaused = false
    @Published private(set) var lastScanAt: Date?
    @Published private(set) var lastIndexAt: Date?
    @Published var showingIndexCenter = false
    private var indexScheduler: IndexScheduler?
    var indexReading: IndexReading { indexScheduler?.reading ?? IndexReading() }
    private let indexer: PhotoIndexer?
    // One coordinator owns SQLite, face grouping and memory generation.
    // The scheduler runs up to four image analyses concurrently.
    private let indexQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "local.myalbums.index"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    private var indexGeneration = 0
    private var pendingRebuild = Set<String>()
    private var memoryWork: BlockOperation?
    @Published private(set) var preparingMemories = false
    private var retryIndexAt: TimeInterval = 0
    @Published private(set) var library: Library
    @Published private(set) var framePhotos: [Photo] = []
    @Published private(set) var folders: [String] = []
    private(set) var shelfCounts: [Shelf: Int] = [:]
    @Published private(set) var startingPreview = false
    var count: Int { photos.count }
    private let defaults: UserDefaults
    private var previewIDs: Set<String>?
    private var previewStory: StoryPlayback?
    private(set) var story: StoryPlayback?
    private var previewDeadline: TimeInterval = 0
    @Published private var sequence = FrameSequence()
    var ready: FramePage? { sequence.ready }
    @Published var rules: PlaybackRules {
        didSet {
            guard rules != oldValue else { return }
            rules.save(to: defaults)
            updatePlayback(force: rules.protectViewing != oldValue.protectViewing)
        }
    }
    @Published private(set) var playbackStatus: PlaybackStatus
    @Published var options: FrameOptions {
        didSet {
            options.save(to: defaults)
            if options.smartLayout != oldValue.smartLayout { reconcile() }
        }
    }
    @Published private(set) var noReadablePhotos = false
    @Published private(set) var loginStatus = SMAppService.mainApp.status
    @Published var notice: String?
    @Published var automatic: Bool {
        didSet {
            policy.enabled = automatic
            defaults.set(automatic, forKey: "automatic")
            updatePlayback(force: true)
        }
    }
    static let speeds = [5, 10, 15, 30, 60]
    @Published var seconds: Int {
        didSet { defaults.set(seconds, forKey: "seconds") }
    }

    private let scanner = DispatchQueue(label: "local.myalbums.catalog", qos: .utility)
    private let loader = DispatchQueue(label: "local.myalbums.images", qos: .userInitiated)
    private let frame = Presentation()
    private var policy = IdlePolicy()
    private var gate = PlaybackGate()
    private var playing: PlaybackMode?
    private(set) var manual: ManualPlayback?
    private var infoDay: PhotoDay?
    private var activity: ViewingActivity = .none
    private var lastViewingCheck: TimeInterval = -.infinity
    private let detectViewing: () -> ViewingActivity
    private let localNow: () -> Date
    private var loading = false
    private var displayed = Set<Photo>()
    private var nextChange: TimeInterval = 0
    private var advanceTimer: Timer?
    private var nextScan: TimeInterval = 0
    private var nextRetry: TimeInterval = 0
    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let connect: () throws -> URL
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func report(_ message: @autoclosure () -> String) {
        if CommandLine.arguments.contains("--diagnostics") {
            FileHandle.standardError.write(Data("\(Date()) \(message())\n".utf8))
        }
    }

    init(defaults: UserDefaults = .standard, connect: @escaping () throws -> URL = Share.connect,
         localNow: @escaping () -> Date = Date.init,
         detectViewing: @escaping () -> ViewingActivity = ViewingDetector.current,
         indexer: PhotoIndexer? = nil) {
        self.indexer = indexer
        self.defaults = defaults
        let stored = Library.load(from: defaults)
        self.library = stored
        self.catalog = PhotoCatalog(today: PhotoDay(localNow()), changes: stored.people)
        self.options = FrameOptions.load(from: defaults)
        self.localNow = localNow
        self.detectViewing = detectViewing
        let rules = PlaybackRules.load(from: defaults)
        self.rules = rules
        var initial = PlaybackGate()
        self.playbackStatus = initial.evaluate(rules, minute: DailyHours.localMinute(at: localNow()),
                                               uptime: 0, activity: .none)
        self.automatic = defaults.object(forKey: "automatic") as? Bool ?? true
        let interval = defaults.integer(forKey: "seconds")
        self.seconds = Album.speeds.contains(interval) ? interval : 15
        self.connect = connect
        super.init()
        policy.enabled = automatic
        frame.onCommand = { [weak self] command in self?.handle(command) }
        frame.onDismiss = { [weak self] in
            guard let self else { return }
            self.advanceTimer?.invalidate()
            self.advanceTimer = nil
            self.playing = nil
            self.updateIndexPlan()
            self.manual = nil
            self.infoDay = nil
            self.displayed.removeAll()
            self.policy.waitingForInput = true
            self.report("Slideshow dismissed")
            if self.story != nil { self.sequence = FrameSequence() }
            if self.previewIDs != nil { self.cancelPreview() }
            else if self.story != nil { self.reconcile() }
            else { self.prepare() }
        }
    }

    deinit { indexScheduler?.cancel() }

    func start() {
        report("Start login=\(loginStatus.rawValue) automatic=\(automatic) delay=\(IdlePolicy.delay) interval=\(seconds)")
        watchSystem()
        updatePlayback(force: true)
        report("Playback rules schedule=\(rules.scheduled ? rules.hours.summary : "all-day") viewing=\(rules.protectViewing) allFullScreen=\(rules.protectAllFullScreen) night=\(rules.nightMode) hours=\(rules.nightHours.start)-\(rules.nightHours.end) brightness=\(playbackStatus.brightness) hold=\(playbackStatus.hold?.rawValue ?? "none")")
        refresh()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.12
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        cancelIndexing()
        timer?.invalidate()
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        frame.dismiss(restoreFocus: false)
    }

    func setPanel(_ open: Bool) {
        policy.panelOpen = open
        if open {
            updatePlayback(force: true)
            loginStatus = SMAppService.mainApp.status
            if uptime >= nextScan || connection != .online || count == 0 { refresh() }
        }
    }

    func setLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled && service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            } else if enabled && service.status != .enabled {
                try service.register()
            } else if !enabled && service.status != .notRegistered {
                try service.unregister()
            }
        } catch { notice = "无法更改登录项，请在系统设置中检查。" }
        loginStatus = service.status
    }

    func refresh(retryFailed: Bool = false) {
        guard !scanning else { return }
        scanning = true
        if retryFailed { sequence.retryFailures() }
        scanner.async { [weak self] in
            guard let self else { return }
            let result = Result { () throws -> (URL, [Photo]) in
                let folder = try self.connect()
                return (folder, try Photo.scan(folder))
            }
            DispatchQueue.main.async { self.finishScan(result, retryFailed: retryFailed) }
        }
    }

    private func finishScan(_ result: Result<(URL, [Photo]), Error>, retryFailed: Bool) {
        scanning = false
        switch result {
        case .success(let (url, photos)):
            lastScanAt = localNow()
            let reconnected = connection != .online
            connection = .online
            albumURL = url
            nextScan = uptime + (photos.count > 5000 ? 300 : 60)
            let changed = Set(self.photos) != Set(photos)
            if changed {
                self.photos = photos
                folders = Set(photos.compactMap(\.folderName)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            }
            if reconnected || uptime >= nextRetry {
                sequence.retryFailures()
                nextRetry = uptime + 300
            }
            if reconnected || changed || (!catalog.working && (catalog.failed > 0 || catalog.memoryOnly)
                && (retryFailed || uptime >= retryIndexAt)) {
                startIndexing()
            }
            reconcile()
        case .failure(let error):
            cancelIndexing()
            albumURL = nil
            switch error as? ShareError {
            case .notConfigured: connection = .notConfigured
            case .needsPassword, .keychain, .connection(EACCES), .connection(EAUTH):
                connection = .password
            case .notDirectory: connection = .missing
            default:
                let problem = error as NSError
                if problem.domain == NSCocoaErrorDomain && problem.code == NSFileReadNoPermissionError {
                    connection = .denied
                } else if problem.domain == NSCocoaErrorDomain && problem.code == NSFileReadNoSuchFileError {
                    connection = .missing
                } else {
                    connection = .offline
                }
            }
            nextScan = uptime + (connection == .password ? 300 : 60)
        }
        report("Scan \(connection) count=\(count) idle=\(Activity.idle) locked=\(Activity.locked)")
    }

    func setIndexPaused(_ paused: Bool) {
        indexPaused = paused
        updateIndexPlan()
    }

    func updateIndexPlan(idle: TimeInterval = Activity.idle) {
        let system = ProcessInfo.processInfo
        let watching = activity == .video || activity == .fullScreen ||
            (activity == .otherFullScreen && rules.protectAllFullScreen)
        let available = !policy.sleeping && !policy.sessionInactive && !policy.screenLocked && !policy.systemSaverRunning
        let plan = IndexPlan.choose(idle: idle, playback: playing != nil || startingPreview,
                                    viewing: watching, available: available, paused: indexPaused,
                                    thermal: system.thermalState, lowPower: system.isLowPowerModeEnabled)
        guard indexPlan != plan else { return }
        indexPlan = plan
        indexScheduler?.update(plan)
    }

    private func cancelIndexing() {
        indexGeneration &+= 1
        memoryWork?.cancel()
        memoryWork = nil
        preparingMemories = false
        indexQueue.cancelAllOperations()
        indexScheduler?.cancel()
        indexScheduler = nil
        catalog.pause()
    }

    func startIndexing(rebuild: Bool = false) {
        guard let indexer, connection == .online else { return }
        cancelIndexing()
        let generation = indexGeneration
        let snapshot = photos
        if rebuild {
            pendingRebuild = Set(snapshot.map(\.id))
        } else if !pendingRebuild.isEmpty {
            pendingRebuild.formIntersection(snapshot.map(\.id))
        }
        let outstanding = pendingRebuild
        let changes = library.people
        let recognition = library.recognizesPeople
        updateIndexPlan()
        let scheduler = IndexScheduler(plan: indexPlan)
        indexScheduler = scheduler
        catalog.begin(snapshot, today: PhotoDay(localNow()), rebuild: rebuild)
        indexRevision &+= 1
        if library.source?.usesIndex == true { reconcile() }
        let work = BlockOperation()
        work.addExecutionBlock { [weak self, weak work] in
            indexer.run(snapshot.sorted { $0.id < $1.id }, rebuild: rebuild, people: changes, recognizePeople: recognition,
                        scheduler: scheduler, reanalyze: outstanding, cancelled: { work?.isCancelled != false }) { delta in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.indexGeneration == generation, self.connection == .online else { return }
                    self.catalog.apply(delta)
                    if !self.pendingRebuild.isEmpty && !delta.memoryOnly {
                        self.pendingRebuild.subtract(delta.entries.lazy.filter { !$0.info.needsRetry }.map(\.photo.id))
                    }
                    self.indexRevision &+= 1
                    if self.library.source?.usesIndex == true { self.reconcile() }
                    if delta.finished {
                        self.lastIndexAt = self.localNow()
                        self.refreshMemories()
                        self.retryIndexAt = self.uptime + 300
                        self.report("Index completed=\(delta.completed) reused=\(delta.reused) failed=\(delta.failed)")
                    }
                }
            }
        }
        indexQueue.addOperation(work)
    }

    var stories: [PhotoMemory] { catalog.memories.visible(library.memories) }

    // Build once per completed scan, off the main thread. Edits supersede
    // in-flight work and cannot publish an old person's photos or a hidden cover.
    private func refreshMemories() {
        memoryWork?.cancel()
        guard !catalog.working, connection == .online, indexer != nil else { return }
        preparingMemories = true
        let snapshot = catalog, library = library
        let work = BlockOperation()
        memoryWork = work
        work.addExecutionBlock { [weak self, weak work] in
            let book = MemoryBook.generate(snapshot, library: library) { work?.isCancelled != false }
            DispatchQueue.main.async { [weak self, weak work] in
                guard let self, let work, self.memoryWork === work, !work.isCancelled else { return }
                self.catalog.memories = book
                self.memoryWork = nil
                self.preparingMemories = false
                self.indexRevision &+= 1
                if self.library.source?.usesMemories == true { self.reconcile() }
            }
        }
        indexQueue.addOperation(work)
    }

    func edit(_ change: (inout Library) -> Void) {
        var next = library
        change(&next)
        guard next != library else { return }
        do { try next.save(to: defaults) }
        catch { notice = "相册更改未能保存，请重试。"; return }
        let changedPeople = library.personChanges != next.personChanges
        let changedVisibility = library.hidden != next.hidden
        let reselect = changedPeople || changedVisibility || library.favorites != next.favorites
        if changedPeople {
            catalog.updatePeople(next.people)
            indexRevision &+= 1
        }
        if changedPeople || changedVisibility { catalog.memories = MemoryBook() }
        library = next
        if reselect { refreshMemories() }
        reconcile(newSelection: true)
    }

    func chooseSource(_ shelf: Shelf) {
        guard shelf.isSource else { return }
        edit { $0.source = shelf }
    }

    @MainActor func setRecognition(_ enabled: Bool) {
        guard enabled != library.recognizesPeople, connection == .online else { return }
        edit { $0.setRecognition(enabled) }
        guard library.recognizesPeople == enabled else { return }
        cancelIndexing()
        pendingRebuild.removeAll()
        catalog = PhotoCatalog(today: PhotoDay(localNow()), changes: library.people)
        LibraryImages.shared.clear()
        startIndexing()
    }

    func title(_ shelf: Shelf) -> String {
        if case .memory(let key) = shelf,
           let item = catalog.memories.stories.first(where: { $0.id == key }) {
            return item.name(library.memories)
        }
        if case .person(let id) = shelf,
           let person = catalog.people.groups[library.people.resolve(id)] {
            return person.title(in: library.people)
        }
        return library.title(shelf)
    }

    var sourceName: String { library.source.map(title) ?? "未选择相册" }

    // A one-off show never changes what will play next time the Mac idles.
    func preview(_ selection: [Photo], storyTitle: String? = nil) {
        let requested = Set(selection.map(\.id)).subtracting(library.hidden)
        guard !requested.isEmpty, !frame.visible, connection == .online else { return }
        previewStory = storyTitle.map { title in
            StoryPlayback(title: title, photos: selection.filter { requested.contains($0.id) }, catalog: catalog)
        }
        if storyTitle != nil { sequence = FrameSequence() }
        previewIDs = requested
        previewDeadline = uptime + 30
        startingPreview = true
        updateIndexPlan()
        reconcile(newSelection: true)
    }

    func cancelPreview() {
        previewIDs = nil
        previewStory = nil
        startingPreview = false
        updateIndexPlan()
        reconcile(newSelection: true)
    }

    private func reconcile(newSelection: Bool = false) {
        let normal = library.photos(in: .frame, from: photos, catalog: catalog)
        if normal != framePhotos { framePhotos = normal }
        let keys = Set(photos.map(\.id))
        var counts: [Shelf: Int] = [.all: photos.count, .frame: normal.count,
                                     .favorites: library.favorites.intersection(keys).count,
                                     .hidden: library.hidden.intersection(keys).count]
        for photo in photos {
            if let folder = photo.folderName { counts[.folder(folder), default: 0] += 1 }
        }
        for group in library.albums { counts[.album(group.id)] = group.members.intersection(keys).count }
        shelfCounts = counts
        let queue: [Photo]
        if let previewIDs {
            story = previewStory
            if let story {
                let current = Set(photos)
                queue = story.photos.filter { current.contains($0) && !library.hidden.contains($0.id) }
            } else {
                queue = photos.filter { previewIDs.contains($0.id) && !library.hidden.contains($0.id) }
            }
        } else {
            queue = normal
            if let source = library.source, source.isStory, !normal.isEmpty {
                story = StoryPlayback(title: title(source), photos: normal, catalog: catalog)
            } else { story = nil }
        }
        let screen = NSScreen.screens.first?.frame.size ?? .zero
        sequence.update(queue, pairPortraits: options.canPair(on: screen), newSelection: newSelection, sequential: story != nil)
        if !displayed.isSubset(of: sequence.photos) { frame.dismiss(); return }
        manual?.filterHistory(allowing: sequence.photos)
        updateControls()
        noReadablePhotos = !queue.isEmpty && sequence.playableCount == 0
        if startingPreview && sequence.playableCount == 0 {
            notice = "选中的照片暂时无法播放。"
            cancelPreview()
            return
        }
        prepare()
        startPreviewIfReady()
    }

    private func startPreviewIfReady() {
        guard startingPreview, ready != nil else { return }
        guard policy.canPresent, connection == .online, !Activity.locked, uptime <= previewDeadline else {
            cancelPreview()
            return
        }
        startingPreview = false
        play()
        if !frame.visible { cancelPreview() }
    }

    private var imagePixels: Int {
        let screen = NSScreen.screens.first
        let side = screen.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor } ?? 3840
        return max(1280, min(6144, Int(side)))
    }

    // Decode one file at a time. The planner may keep one unmatched portrait
    // while the next landscape is being displayed.
    private func prepare() {
        guard connection == .online, !loading, ready == nil,
              let candidate = sequence.request(visible: displayed) else { return }
        loading = true
        let pixels = imagePixels
        loader.async { [weak self] in
            let slide = Slide.load(candidate, longEdge: pixels)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.loading = false
                self.sequence.finish(candidate, slide: slide)
                self.noReadablePhotos = !self.sequence.photos.isEmpty && self.sequence.playableCount == 0
                if slide == nil { self.updateControls() }
                if self.ready != nil {
                    self.startPreviewIfReady()
                    self.finishPendingTurn()
                } else if self.startingPreview && self.sequence.playableCount == 0 {
                    self.notice = "选中的照片暂时无法播放。"
                    self.cancelPreview()
                } else {
                    self.prepare()
                    if !self.loading { self.finishPendingTurn() }
                }
            }
        }
    }

    /// Read the local clock on every tick, including single-image shows. Poll
    /// other apps less often while the user is active, and recheck at launch.
    func updatePlayback(force: Bool = false, idle: TimeInterval = Activity.idle) {
        let now = uptime
        let interval: TimeInterval = playing == .automatic || idle >= IdlePolicy.delay - 5 || policy.panelOpen ? 2 : 12
        if !rules.protectViewing || (!automatic && !catalog.working) {
            activity = .none
        } else if force || now - lastViewingCheck >= interval {
            lastViewingCheck = now
            activity = detectViewing()
        }
        let minute = DailyHours.localMinute(at: localNow())
        updateIndexPlan(idle: idle)
        let status = gate.evaluate(rules, minute: minute, uptime: now, activity: automatic ? activity : .none)
        if playbackStatus != status {
            playbackStatus = status
            report("Playback hold=\(status.hold?.rawValue ?? "none") brightness=\(status.brightness)")
        }
        guard let playing else { return }
        if playing == .automatic && (!automatic || !status.allows(playing)) {
            frame.dismiss(restoreFocus: false)
            // Closing because a schedule changed isn't a user dismissal. The
            // next eligible period can start without a synthetic input event.
            policy.waitingForInput = false
        } else {
            frame.updateBrightness(status.brightness)
        }
    }

    func tick(idle: TimeInterval = Activity.idle) {
        let today = PhotoDay(localNow())
        if catalog.today != today {
            catalog.changeDay(to: today)
            refreshMemories()
            indexRevision &+= 1
            if library.source == .anniversary { reconcile() }
        }
        if startingPreview && (uptime > previewDeadline || !policy.canPresent || connection != .online) {
            cancelPreview()
        }
        guard !policy.sleeping, !policy.sessionInactive, !policy.screenLocked else { return }
        if uptime >= nextScan { refresh() }
        updatePlayback(idle: idle)
        if playing != nil {
            if manual?.showingInfo == true && infoDay != PhotoDay(localNow()) { updateControls() }
            if uptime >= nextChange { advance() }
        } else if !startingPreview && policy.shouldPlay(idle: idle, hasPhotos: ready != nil && connection == .online),
                  playbackStatus.allows(.automatic) {
            present(.automatic)
        }
    }

    func play() {
        guard !frame.visible, connection == .online else { return }
        present(.manual)
    }

    private func advance() {
        guard let playing, frame.visible else { return }
        if let manual {
            guard !manual.paused, manual.pending == nil else { return }
            turn(.next, timed: true)
        } else if ready != nil { present(playing) }
    }

    private func present(_ mode: PlaybackMode) {
        let advancing = frame.visible
        updatePlayback(force: mode == .automatic && !advancing)
        guard !advancing || frame.visible, mode == .manual || automatic,
              playbackStatus.allows(mode), let page = ready, policy.canPresent, !Activity.locked else { return }
        if mode == .manual { manual = ManualPlayback(page) }
        show(page, mode: mode)
        guard frame.visible else { manual = nil; return }
        // Un-favoriting a photo must not end a manual Favorites slideshow.
        // Reconcile the normal source on exit.
        if mode == .manual, previewIDs == nil {
            previewIDs = Set(sequence.photos.map(\.id))
            previewStory = story
        }
        sequence.didPresent()
        prepare()
    }

    private func show(_ page: FramePage, mode: PlaybackMode, navigating: Bool = false) {
        let interval = TimeInterval(seconds)
        let caption = story?.caption(for: page.primary, order: sequence.storyPhotos ?? [])
        frame.show(page, options: options, duration: interval, brightness: playbackStatus.brightness,
                   manual: controls(), navigating: navigating, caption: caption)
        guard frame.visible else { return }
        playing = mode
        updateIndexPlan()
        report("Presented frame idle=\(Activity.idle) previous=\(!displayed.isEmpty) images=\(page.slides.count) mode=\(mode) brightness=\(playbackStatus.brightness) motion=\(options.motion && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) clock=\(options.clock)")
        displayed = page.photos
        manual?.remaining = interval
        scheduleChange(in: interval)
    }

    private func scheduleChange(in interval: TimeInterval) {
        advanceTimer?.invalidate()
        advanceTimer = nil
        nextChange = .infinity
        guard manual?.paused != true else { return }
        nextChange = uptime + interval
        // Align the change with the animation instead of rounding it up to
        // the next one-second idle poll. tick() still covers slow SMB reads.
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            self?.advance()
        }
        timer.tolerance = 0.025
        RunLoop.main.add(timer, forMode: .common)
        advanceTimer = timer
    }

    private func controls() -> ManualControls? {
        guard let manual else { return nil }
        let day = PhotoDay(localNow())
        infoDay = day
        var controls = manual.controls(library: library, total: sequence.playableCount, today: day)
        if let photos = sequence.storyPhotos, let index = photos.firstIndex(of: manual.focused.photo) {
            controls.atBeginning = index == 0
            controls.atEnd = index == photos.count - 1
            controls.position = "\(index + 1) / \(photos.count)"
        }
        return controls
    }

    private func updateControls() {
        if let state = controls() { frame.updateControls(state) }
    }

    private func handle(_ command: ManualCommand) {
        guard let manual, frame.visible else { return }
        switch command {
        case .exit: frame.dismiss(); return
        case .previous: turn(.previous); return
        case .next: turn(.next); return
        case .pause:
            if !manual.paused {
                // A slow NAS read from the timer must not change the picture
                // after the user has paused it. Explicit turns are still allowed.
                if manual.timedTurn { manual.pending = nil }
                manual.remaining = max(0.1, nextChange - uptime)
            }
            manual.paused.toggle()
            scheduleChange(in: manual.remaining)
        case .select(let index): manual.select(index)
        case .switchSide: manual.select(1 - manual.selected)
        case .info: manual.showingInfo.toggle()
        case .favorite:
            let key = manual.focused.photo.id
            let adding = !library.favorites.contains(key)
            edit {
                if adding { $0.favorites.insert(key) }
                else { $0.favorites.remove(key) }
            }
            let side = manual.paired ? (manual.selected == 0 ? "左图" : "右图") : ""
            let message = side + (adding ? "已加入个人收藏" : "已取消收藏")
            frame.notify(library.favorites.contains(key) == adding ? message : "收藏未能保存，请重试")
        }
        updateControls()
    }

    private func turn(_ direction: ManualPlayback.Direction, timed: Bool = false) {
        guard let manual, manual.pending == nil else { return }
        if let order = sequence.storyPhotos {
            if direction == .next && order.last == manual.focused.photo { frame.dismiss(); return }
            if direction == .previous && manual.target(.previous) == nil { return }
        }
        guard sequence.playableCount > displayed.count else { return }
        manual.timedTurn = timed
        manual.pending = direction
        finishPendingTurn()
    }

    private func finishPendingTurn() {
        guard let manual, let direction = manual.pending, !manual.readingHistory else { return }
        if direction == .next, sequence.storyPhotos?.last == manual.focused.photo {
            frame.dismiss()
            return
        }
        if let target = manual.target(direction) {
            if let cached = manual.lastPage, cached.slides.map(\.photo) == target {
                finishTurn(cached, direction: direction, fromDeck: false)
                return
            }
            guard connection == .online else { cancelTurn("NAS 暂时不可用"); return }
            manual.readingHistory = true
            updateControls()
            let pixels = imagePixels
            loader.async { [weak self, weak manual] in
                let slides = target.compactMap { Slide.load($0, longEdge: pixels) }
                DispatchQueue.main.async { [weak self, weak manual] in
                    guard let self, let manual, self.manual === manual else { return }
                    manual.readingHistory = false
                    guard manual.pending == direction else { self.finishPendingTurn(); return }
                    guard manual.target(direction) == target, target.allSatisfy(self.sequence.photos.contains),
                          slides.count == target.count, let first = slides.first else {
                        if manual.target(direction) == target { manual.forgetTarget(direction) }
                        self.cancelTurn("这屏照片暂时无法读取")
                        return
                    }
                    self.finishTurn(FramePage(first, slides.dropFirst().first), direction: direction, fromDeck: false)
                }
            }
        } else if let page = ready, page.photos != displayed {
            finishTurn(page, direction: direction, fromDeck: true)
        } else {
            // A trip through history can bring us back to the already
            // preloaded page. Skip that duplicate without discarding history.
            if ready != nil { sequence.didPresent() }
            prepare()
            if loading { updateControls() }
            else { cancelTurn(connection == .online ? "没有其他可播放的照片" : "NAS 暂时不可用") }
        }
    }

    private func cancelTurn(_ message: String) {
        manual?.pending = nil
        updateControls()
        scheduleChange(in: TimeInterval(seconds))
        frame.notify(message)
    }

    private func finishTurn(_ page: FramePage, direction: ManualPlayback.Direction, fromDeck: Bool) {
        guard let manual, frame.visible, policy.canPresent, !Activity.locked else { frame.dismiss(); return }
        manual.move(direction, to: page)
        if fromDeck { sequence.didPresent() }
        show(page, mode: .manual, navigating: !manual.timedTurn)
        prepare()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         _ work: @escaping (Album) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            if let self { work(self); self.updateIndexPlan() }
        }
        observers.append((center, token))
    }

    private func watchSystem() {
        let ws = NSWorkspace.shared.notificationCenter
        let screen = DistributedNotificationCenter.default()
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            observe(ws, name) { $0.policy.sleeping = true; $0.frame.dismiss(restoreFocus: false) }
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            observe(ws, name) { $0.policy.sleeping = false; $0.policy.waitingForInput = true; $0.refresh() }
        }
        observe(ws, NSWorkspace.sessionDidResignActiveNotification) {
            $0.policy.sessionInactive = true; $0.frame.dismiss(restoreFocus: false)
        }
        observe(ws, NSWorkspace.sessionDidBecomeActiveNotification) {
            $0.policy.sessionInactive = false; $0.policy.waitingForInput = true; $0.refresh()
        }
        observe(screen, .init("com.apple.screenIsLocked")) {
            $0.policy.screenLocked = true; $0.frame.dismiss(restoreFocus: false)
        }
        observe(screen, .init("com.apple.screenIsUnlocked")) {
            $0.policy.screenLocked = false; $0.policy.waitingForInput = true
        }
        observe(screen, .init("com.apple.screensaver.didstart")) {
            $0.policy.systemSaverRunning = true; $0.frame.dismiss(restoreFocus: false)
        }
        observe(screen, .init("com.apple.screensaver.didstop")) {
            $0.policy.systemSaverRunning = false; $0.policy.waitingForInput = true
        }
        observe(.default, NSApplication.didResignActiveNotification) { $0.frame.dismiss(restoreFocus: false) }
        observe(.default, NSApplication.didChangeScreenParametersNotification) {
            $0.frame.dismiss()
            $0.reconcile()
        }
    }
}
