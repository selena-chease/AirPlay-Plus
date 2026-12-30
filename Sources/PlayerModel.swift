import AppKit
import AVFoundation
import Combine

/// What changes several times a second. Kept apart from the rest of the player's state, so that only the
/// views showing it are redrawn, and not the whole window and the menu bar.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published fileprivate(set) var time: Double = 0
    @Published fileprivate(set) var duration: Double = 0
    /// How far an instant stream has been converted. Nil once the whole video can be played.
    @Published fileprivate(set) var convertedTime: Double?
}

@MainActor
final class PlayerModel: ObservableObject {
    enum Phase: Equatable {
        case empty
        case preparing(copying: Bool?, progress: Double?)
        case ready
        case failed(message: String, needsFFmpeg: Bool)
    }

    struct TrackOption: Identifiable, Equatable {
        let id: Int
        let title: String
    }

    static let shared = PlayerModel()
    static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    let player = AVPlayer()
    let clock = PlaybackClock()
    private(set) var time: Double {
        get { clock.time }
        set { if clock.time != newValue { clock.time = newValue } }
    }
    private(set) var duration: Double {
        get { clock.duration }
        set { if clock.duration != newValue { clock.duration = newValue } }
    }
    private(set) var convertedTime: Double? {
        get { clock.convertedTime }
        set { if clock.convertedTime != newValue { clock.convertedTime = newValue } }
    }

    @Published private(set) var phase: Phase = .empty
    @Published private(set) var playlist: [URL] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isAirPlaying = false
    @Published private(set) var audioOptions: [TrackOption] = []
    @Published private(set) var subtitleOptions: [TrackOption] = []
    @Published private(set) var selectedAudio: Int?
    @Published private(set) var selectedSubtitle: Int?
    /// The Mac can play the original, so conversion may be skipped.
    @Published private(set) var canPlayOriginal = false
    /// Playing a file that a receiver may refuse.
    @Published private(set) var airPlayMayFail = false
    /// Subtitle files are being read and added to the video.
    @Published private(set) var isAddingSubtitles = false
    /// Why the last subtitle files couldn't be added.
    @Published var subtitleError: String?
    /// Where an instant stream will continue once that part has been converted.
    @Published private(set) var resumeTime: Double?
    /// The attempt to get a lost AirPlay connection back: 0 while waiting for the first one. Nil when connected.
    @Published private(set) var reconnectAttempt: Int?
    /// The AirPlay connection was lost and didn't come back.
    @Published private(set) var lostAirPlay = false

    @Published var volume: Float { didSet { player.volume = volume; defaults.set(volume, forKey: Pref.volume) } }
    @Published var isMuted: Bool { didSet { player.isMuted = isMuted; defaults.set(isMuted, forKey: Pref.muted) } }
    @Published var loops: Bool { didSet { defaults.set(loops, forKey: Pref.loop) } }
    @Published var speed: Float = 1 {
        didSet {
            player.defaultRate = speed
            if player.rate != 0 { player.rate = speed }
        }
    }

    private let defaults = UserDefaults.standard
    private var loadTask: Task<Void, Never>?
    private var subscriptions: Set<AnyCancellable> = []
    private var itemSubscriptions: Set<AnyCancellable> = []
    private var audibleGroup: AVMediaSelectionGroup?
    private var legibleGroup: AVMediaSelectionGroup?
    private var isScrubbing = false
    private var isSeeking = false
    private var pendingSeek: Double?
    private var activity: NSObjectProtocol?
    private var stream: InstantStream?
    private var subtitleTask: Task<Void, Never>?
    private var externalSubtitles: [ExternalSubtitle] = []
    /// Holds this video's converted subtitle files and the copy that includes them. Deleted with the video.
    private var subtitleDirectory: URL?
    /// The file that played before subtitle files were added to a copy of it.
    private var fileWithoutExternalSubtitles: URL?
    /// Set once this video is where it should start, so that opening it doesn't overwrite its saved position.
    private var tracksPosition = false
    private var positionKey: String?
    private var lastSavedTime: Double = 0
    /// The next video starts even if videos don't start on their own.
    private var continuesPlaying = false
    private var playsWhenResumed = false
    let reconnector = Reconnector()
    /// How long AirPlay must be off before the connection counts as lost.
    var lossDelay: Double = 1
    private var reopenTask: Task<Void, Never>?
    /// The device list is open, or was until a moment ago, so a change of device is the user's own.
    private var isChoosingDevice = false
    private var choosingTask: Task<Void, Never>?
    private var lossTask: Task<Void, Never>?
    /// AirPlay went off a moment ago, and it isn't clear yet whether the connection is lost.
    private var maybeLost = false
    private var pausedByUser = false
    private var pausedAt: Date?
    private var reconnectedAt: Date?

    var current: URL? { playlist.indices.contains(index) ? playlist[index] : nil }
    /// The file AVPlayer has open, which may be a prepared copy.
    var playingFile: URL? { (player.currentItem?.asset as? AVURLAsset)?.url }
    /// The file to keep on disk: adding more subtitle files starts from it again.
    var fileInUse: URL? { fileWithoutExternalSubtitles ?? playingFile }
    var title: String { current?.deletingPathExtension().lastPathComponent ?? "AirPlay Plus" }
    var hasNext: Bool { index + 1 < playlist.count }
    var hasPrevious: Bool { index > 0 }
    var skipSeconds: Double { Double(max(1, defaults.integer(forKey: Pref.skipSeconds))) }

    init() {
        Pref.register()
        volume = defaults.float(forKey: Pref.volume)
        isMuted = defaults.bool(forKey: Pref.muted)
        loops = defaults.bool(forKey: Pref.loop)
        player.volume = volume
        player.isMuted = isMuted
        player.allowsExternalPlayback = true
        player.actionAtItemEnd = .pause

        player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main).sink { [weak self] status in
            self?.playingChanged(status != .paused)
        }.store(in: &subscriptions)
        player.publisher(for: \.isExternalPlaybackActive).receive(on: DispatchQueue.main).sink { [weak self] active in
            self?.airPlayChanged(active)
        }.store(in: &subscriptions)
        _ = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] now in
            MainActor.assumeIsolated {
                guard let self, !self.isScrubbing, !self.isSeeking, now.isNumeric else { return }
                // A lost connection must not lose the position too.
                guard self.reconnectAttempt == nil else { return }
                self.time = now.seconds
                if abs(self.time - self.lastSavedTime) >= 5 { self.savePosition() }
            }
        }
    }

    // MARK: Opening

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = VideoTypes.contentTypes
        panel.allowsMultipleSelection = true
        panel.message = "Choose one or more videos"
        if panel.runModal() == .OK { open(panel.urls) }
    }

    @discardableResult
    func open(_ urls: [URL]) -> Bool {
        let videos = urls.filter { $0.isFileURL && VideoTypes.isVideo($0) }
        let subtitles = urls.filter { $0.isFileURL && SubtitleTypes.isSubtitle($0) }
        if videos.isEmpty, !subtitles.isEmpty, phase == .ready {
            addSubtitles(subtitles)
            return true
        }
        guard !videos.isEmpty else {
            if let first = urls.first, phase == .empty {
                phase = .failed(message: "“\(first.lastPathComponent)” isn’t a supported video file.", needsFFmpeg: false)
            }
            return false
        }
        playlist = videos
        load(0)
        return true
    }

    func next() { if hasNext { load(index + 1) } }

    func previous() {
        if (phase == .ready && time > 3) || !hasPrevious { seek(to: 0) } else { load(index - 1) }
    }

    func retry() { load(index) }

    func close() {
        loadTask?.cancel()
        continuesPlaying = false
        unloadItem()
        playlist = []
        index = 0
        phase = .empty
    }

    func playOriginal() {
        guard let current, canPlayOriginal else { return }
        loadTask?.cancel()
        // An instant stream that broke would otherwise go on limiting how far the original can be played.
        unloadItem()
        phase = .preparing(copying: nil, progress: nil)
        loadTask = Task { await start(current, airPlayReady: false) }
    }

    private func load(_ newIndex: Int) {
        guard playlist.indices.contains(newIndex) else { return }
        loadTask?.cancel()
        unloadItem()
        index = newIndex
        let source = playlist[newIndex]
        phase = .preparing(copying: nil, progress: nil)
        loadTask = Task {
            // A sleeping or disconnected drive can take seconds to answer.
            let isReadable = await Task.detached { FileManager.default.isReadableFile(atPath: source.path) }.value
            guard !Task.isCancelled else { return }
            guard isReadable else {
                phase = .failed(message: "“\(source.lastPathComponent)” can’t be read. It may have been moved, or its drive disconnected.",
                                needsFFmpeg: false)
                return
            }
            let compatibility = await MediaPreparer.inspect(source)
            guard !Task.isCancelled else { return }
            if compatibility.airPlayReady { return await start(source, airPlayReady: true) }
            canPlayOriginal = compatibility.playableHere
            do {
                let quality = Pref.conversionQuality
                if Pref.conversionMode == .instant, MediaPreparer.prepared(source, quality: quality) == nil {
                    return try await startStream(source, quality: quality)
                }
                let prepared = try await MediaPreparer.convert(source, quality: quality) { copying, progress in
                    Task { @MainActor in
                        guard self.current == source, case .preparing = self.phase else { return }
                        self.phase = .preparing(copying: copying, progress: progress)
                    }
                }
                guard !Task.isCancelled else { return }
                await start(prepared, airPlayReady: true)
                await Task.detached { ConversionCache.shared.trim(to: Pref.cacheLimit, keeping: prepared) }.value
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                var needsFFmpeg = false
                if case FFmpegError.notInstalled = error { needsFFmpeg = true }
                phase = .failed(message: error.localizedDescription, needsFFmpeg: needsFFmpeg)
            }
        }
    }

    /// Plays `source` while it is still being converted.
    private func startStream(_ source: URL, quality: ConversionQuality) async throws {
        let stream = try await InstantStream.start(source, quality: quality) { [weak self] error in
            Task { @MainActor in
                guard let self, self.current == source else { return }
                if case .preparing = self.phase {
                    // The player hasn't opened the stream yet.
                    self.loadTask?.cancel()
                } else if self.convertedTime == nil {
                    return
                }
                self.fail(error.localizedDescription)
            }
        }
        guard !Task.isCancelled else { return stream.stop() }
        self.stream = stream
        await start(stream.url, airPlayReady: true, streamLength: stream.duration ?? 0)
    }

    /// Shows an error in place of the video, which must not play on behind it.
    private func fail(_ message: String) {
        itemSubscriptions.removeAll()
        stopReconnecting()
        player.pause()
        phase = .failed(message: message, needsFFmpeg: false)
    }

    private func unloadItem() {
        savePosition()
        tracksPosition = false; positionKey = nil; lastSavedTime = 0; resumeTime = nil
        stopReconnecting()
        lostAirPlay = false; pausedByUser = false; reconnectedAt = nil
        itemSubscriptions.removeAll()
        subtitleTask?.cancel()
        // The task may still be writing there, so wait for it before deleting.
        if let subtitleDirectory {
            Task.detached { [subtitleTask] in
                await subtitleTask?.value
                try? FileManager.default.removeItem(at: subtitleDirectory)
            }
        }
        subtitleTask = nil; subtitleDirectory = nil
        externalSubtitles = []; fileWithoutExternalSubtitles = nil
        isAddingSubtitles = false; subtitleError = nil
        stream?.stop()
        stream = nil
        convertedTime = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        audioOptions = []; subtitleOptions = []
        selectedAudio = nil; selectedSubtitle = nil
        audibleGroup = nil; legibleGroup = nil
        time = 0; duration = 0
        canPlayOriginal = false; airPlayMayFail = false
        isScrubbing = false; isSeeking = false; pendingSeek = nil
    }

    /// `streamLength` is given for an instant stream, whose own length isn't known until it is complete.
    /// `continuing` replaces the current item without losing the position.
    private func start(_ url: URL, airPlayReady: Bool, streamLength: Double? = nil, continuing: Continuation? = nil) async {
        let asset = AVURLAsset(url: url)
        var length = streamLength ?? 0
        if streamLength == nil { length = (try? await asset.load(.duration))?.seconds ?? 0 }
        let audible = try? await asset.loadMediaSelectionGroup(for: .audible)
        let legible = try? await asset.loadMediaSelectionGroup(for: .legible)
        let subtitles = await Self.subtitleOptions(legible ?? nil, in: asset)
        guard !Task.isCancelled else { return }

        let item = AVPlayerItem(asset: asset)
        let audio = selectedAudio, subtitle = selectedSubtitle
        itemSubscriptions.removeAll()
        item.audioTimePitchAlgorithm = .timeDomain
        duration = length.isFinite ? length : 0
        airPlayMayFail = !airPlayReady
        audibleGroup = audible ?? nil
        legibleGroup = legible ?? nil
        audioOptions = Self.options(audibleGroup)
        subtitleOptions = subtitles
        if streamLength != nil { followConversion(of: item, from: continuing == nil ? 0 : convertedTime ?? length) }
        if let continuing {
            if let audio, let audibleGroup, audibleGroup.options.indices.contains(audio) {
                item.select(audibleGroup.options[audio], in: audibleGroup)
            }
            let shown = continuing == .withNewSubtitles ? subtitles.last?.id : subtitle
            if let legibleGroup, shown.map(legibleGroup.options.indices.contains) ?? true {
                item.select(shown.map { legibleGroup.options[$0] }, in: legibleGroup)
            }
        }

        item.publisher(for: \.status).receive(on: DispatchQueue.main).sink { [weak self, weak item] status in
            guard let self, let item else { return }
            if status == .failed {
                if self.connectionFailed() { return }
                self.fail(item.error?.localizedDescription ?? "This video couldn’t be played.")
            } else if status == .readyToPlay {
                self.refreshSelection()
            }
        }.store(in: &itemSubscriptions)
        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.reachedEnd() }.store(in: &itemSubscriptions)
        NotificationCenter.default.publisher(for: AVPlayerItem.mediaSelectionDidChangeNotification, object: item)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refreshSelection() }.store(in: &itemSubscriptions)

        if continuing != nil { return await resume(with: item, at: pendingSeek ?? time, playing: player.rate != 0) }
        let plays = defaults.bool(forKey: Pref.autoplay) || continuesPlaying
        continuesPlaying = false
        resumeTime = nil
        // Looked up once, because the file may be on a slow or disconnected drive later.
        positionKey = current.flatMap(PlaybackPositions.key)
        var position = defaults.bool(forKey: Pref.rememberPosition) ? positionKey.flatMap { PlaybackPositions.shared[$0] } : nil
        if let saved = position, !PlaybackPositions.isWorthKeeping(saved, of: duration) { position = nil }
        player.defaultRate = speed
        if let current { NSDocumentController.shared.noteNewRecentDocumentURL(current) }
        if let position, streamLength == nil {
            time = position
            phase = .ready
            return await resume(with: item, at: position, playing: plays)
        }
        player.replaceCurrentItem(with: item)
        phase = .ready
        // An instant stream has to be converted that far first.
        if let position {
            resumeTime = position
            playsWhenResumed = plays
            return
        }
        tracksPosition = true
        if plays { player.play() }
    }

    private enum Continuation { case withNewSubtitles, reconnecting }

    /// Remembers where this video is, or forgets it near the beginning and the end.
    func savePosition() {
        guard tracksPosition, let positionKey, defaults.bool(forKey: Pref.rememberPosition) else { return }
        lastSavedTime = time
        PlaybackPositions.shared.save(time, of: duration, for: positionKey)
    }

    /// Goes to the saved position of an instant stream as soon as it can be played.
    private func resumeIfConverted() {
        guard let target = resumeTime, convertedTime.map({ $0 - 2 >= target }) ?? true else { return }
        resumeTime = nil
        tracksPosition = true
        seek(to: target)
        if playsWhenResumed { player.play() }
    }

    /// Plays an instant stream from the beginning instead of waiting for the saved position.
    func startOver() {
        guard resumeTime != nil else { return }
        resumeTime = nil
        tracksPosition = true
        player.play()
    }

    /// Swaps the item and continues at `position`.
    private func resume(with item: AVPlayerItem, at position: Double, playing: Bool) async {
        pendingSeek = nil
        isSeeking = true
        player.pause()
        player.replaceCurrentItem(with: item)
        // Goes on even if this task is cancelled: while the item is in the player, skips rely on this to finish.
        while item.status == .unknown, player.currentItem === item {
            await Task.detached { try? await Task.sleep(for: .milliseconds(20)) }.value
        }
        guard player.currentItem === item, item.status == .readyToPlay else { return }
        // Skips made in the meantime are waiting in `pendingSeek`.
        var target: Double? = position
        while let next = target, player.currentItem === item {
            await player.seek(to: CMTime(seconds: next, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            target = pendingSeek
            pendingSeek = nil
        }
        guard player.currentItem === item else { return }
        isSeeking = false
        if resumeTime == nil { tracksPosition = true }
        refreshSelection()
        if playing { player.play() }
    }

    private func followConversion(of item: AVPlayerItem, from converted: Double) {
        convertedTime = converted
        Timer.publish(every: 0.5, on: .main, in: .common).autoconnect().sink { [weak self, weak item] _ in
            guard let self, let item, self.convertedTime != nil,
                  let end = item.seekableTimeRanges.last?.timeRangeValue.end.seconds, end.isFinite else { return }
            self.convertedTime = end
            self.resumeIfConverted()
            // Sources that don't declare a length grow as they are converted.
            if end > self.duration { self.duration = end }
        }.store(in: &itemSubscriptions)
        // The stream gets a length of its own when the last piece has been written.
        item.publisher(for: \.duration).receive(on: DispatchQueue.main).sink { [weak self] length in
            guard let self, length.isNumeric, length.seconds > 0 else { return }
            self.duration = length.seconds
            self.convertedTime = nil
            self.resumeIfConverted()
        }.store(in: &itemSubscriptions)
    }

    private func reachedEnd() {
        time = duration
        savePosition()
        if loops {
            replay()
        } else if hasNext {
            next()
        } else if defaults.bool(forKey: Pref.continueInFolder), let current, let item = player.currentItem {
            // Listing a folder on a network share can take a while.
            Task {
                guard let following = await Task.detached(operation: { VideoTypes.next(after: current) }).value,
                      player.currentItem === item, player.rate == 0, time >= duration - 0.5, !hasNext else { return }
                playlist.append(following)
                continuesPlaying = true
                next()
            }
        }
    }

    // MARK: AirPlay connection

    private func playingChanged(_ playing: Bool) {
        if isPlaying != playing { isPlaying = playing }
        pausedAt = playing ? nil : Date()
        if playing { pausedByUser = false } else { savePosition() }
        updateSleepAssertion()
    }

    /// Losing the connection can pause the player just before it is reported.
    private var wasJustPlaying: Bool { !pausedByUser && (pausedAt.map { Date().timeIntervalSince($0) < 2 } ?? true) }

    func airPlayChanged(_ active: Bool) {
        let wasActive = isAirPlaying
        isAirPlaying = active
        updateSleepAssertion()
        lossTask?.cancel()
        maybeLost = false
        if active { lostAirPlay = false }
        guard wasActive, !active, reconnectAttempt == nil, phase == .ready, let current, !isChoosingDevice,
              wasJustPlaying, duration <= 0 || time < duration - 1 else { return }
        // Swapping the item turns AirPlay off for a moment as well.
        maybeLost = true
        lossTask = Task {
            try? await Task.sleep(for: .seconds(lossDelay))
            guard !Task.isCancelled else { return }
            maybeLost = false
            guard !isAirPlaying, !isChoosingDevice, phase == .ready, self.current == current else { return }
            reconnect()
        }
    }

    /// Returns whether a failed item is treated as a lost connection.
    private func connectionFailed() -> Bool {
        if reconnectAttempt != nil { return true }
        // The device itself may be unable to play the video, and would fail again.
        guard maybeLost || (isAirPlaying && wasJustPlaying), phase == .ready, !airPlayMayFail,
              reconnectedAt.map({ Date().timeIntervalSince($0) > 30 }) ?? true else { return false }
        reconnect()
        return true
    }

    private func reconnect() {
        lossTask?.cancel()
        maybeLost = false
        let position = time
        // Otherwise the Mac would play on by itself, usually out loud.
        player.pause()
        savePosition()
        reconnectAttempt = 0
        lostAirPlay = false
        updateSleepAssertion()
        reconnector.start(isConnected: { [weak self] in
            guard let self else { return false }
            return self.isAirPlaying && self.player.currentItem?.status == .readyToPlay
        }, attempt: { [weak self] number in
            self?.reconnectAttempt = number
            self?.reopenConnection()
        }, finished: { [weak self] connected in
            guard let self else { return }
            self.reconnectAttempt = nil
            self.updateSleepAssertion()
            if let item = self.player.currentItem, item.status == .failed {
                self.fail(item.error?.localizedDescription ?? "The AirPlay connection was lost.")
                return
            }
            self.time = position
            self.seek(to: position)
            self.lostAirPlay = !connected
            if connected {
                self.reconnectedAt = Date()
                self.player.play()
            }
        })
    }

    /// Asks the player to use the chosen device again, with a fresh item if the old one broke.
    private func reopenConnection() {
        player.allowsExternalPlayback = false
        player.allowsExternalPlayback = true
        guard player.currentItem?.status == .failed, let file = playingFile else { return }
        let length = stream == nil ? nil : duration
        reopenTask?.cancel()
        reopenTask = Task { await start(file, airPlayReady: !airPlayMayFail, streamLength: length, continuing: .reconnecting) }
    }

    private func stopReconnecting() {
        lossTask?.cancel()
        maybeLost = false
        reopenTask?.cancel()
        reconnector.cancel()
        reconnectAttempt = nil
        updateSleepAssertion()
    }

    /// Gives up on the AirPlay device and goes on here.
    func playOnThisMac() {
        guard reconnectAttempt != nil else { return }
        stopReconnecting()
        if player.currentItem?.status == .failed { return retry() }
        seek(to: time)
        player.play()
    }

    /// Called when the list of AirPlay devices opens and closes.
    func choosingDevice(_ choosing: Bool) {
        choosingTask?.cancel()
        if choosing {
            isChoosingDevice = true
        } else {
            // The change arrives a little after the list closes.
            choosingTask = Task {
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { isChoosingDevice = false }
            }
        }
    }

    // MARK: Transport

    func togglePlay() {
        guard phase == .ready else { return }
        if resumeTime != nil { return startOver() }
        if reconnectAttempt != nil { return playOnThisMac() }
        lostAirPlay = false
        if player.rate != 0 {
            pausedByUser = true
            return player.pause()
        }
        if duration > 0, time >= duration - 0.05 { return replay() }
        player.play()
    }

    /// Playing before the seek lands would hit the end of the video again.
    private func replay() {
        guard let item = player.currentItem else { return }
        Task {
            await player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            if player.currentItem === item { player.play() }
        }
    }

    func skip(_ seconds: Double) { seek(to: (pendingSeek ?? time) + seconds) }

    func scrub(to seconds: Double) {
        isScrubbing = true
        seek(to: seconds, tolerance: CMTime(value: 1, timescale: 2))
    }

    func endScrubbing() {
        isScrubbing = false
        seek(to: time)
    }

    /// Only one seek runs at a time; the latest request wins.
    func seek(to seconds: Double, tolerance: CMTime = .zero) {
        guard phase == .ready, reconnectAttempt == nil, let item = player.currentItem else { return }
        if resumeTime != nil {
            // Choosing another position replaces the wait for the saved one.
            resumeTime = nil
            tracksPosition = true
            if playsWhenResumed { player.play() }
        }
        var limit = duration > 0 ? duration : .greatestFiniteMagnitude
        if let convertedTime {
            // Stay a little behind the conversion, but never jump backwards because of it.
            let playing = player.currentTime().seconds
            limit = min(limit, max(convertedTime - 2, playing.isFinite ? playing : 0))
        }
        let target = min(max(seconds, 0), limit)
        time = target
        pendingSeek = target
        guard !isSeeking else { return }
        isSeeking = true
        Task {
            while let next = pendingSeek, player.currentItem === item {
                pendingSeek = nil
                let slack = isScrubbing ? tolerance : .zero
                await player.seek(to: CMTime(seconds: next, preferredTimescale: 600), toleranceBefore: slack, toleranceAfter: slack)
            }
            if player.currentItem === item { isSeeking = false }
        }
    }

    func changeVolume(by delta: Float) {
        volume = min(max(volume + delta, 0), 1)
        if delta > 0 { isMuted = false }
    }

    // MARK: Tracks

    func selectAudio(_ id: Int) {
        guard let group = audibleGroup, group.options.indices.contains(id) else { return }
        player.currentItem?.select(group.options[id], in: group)
        refreshSelection()
    }

    func showSubtitlePanel() {
        guard phase == .ready, !isAddingSubtitles else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = SubtitleTypes.contentTypes
        panel.allowsMultipleSelection = true
        panel.directoryURL = current?.deletingLastPathComponent()
        panel.message = "Choose subtitles for “\(title)”"
        if panel.runModal() == .OK { addSubtitles(panel.urls) }
    }

    /// Adds subtitle files as tracks of the video itself, so an AirPlay receiver shows them too.
    /// The video keeps playing until they are ready.
    func addSubtitles(_ urls: [URL]) {
        guard phase == .ready, reconnectAttempt == nil, !isAddingSubtitles, !urls.isEmpty, let playing = playingFile else { return }
        isAddingSubtitles = true
        subtitleError = nil
        subtitleTask = Task {
            do {
                let directory = try subtitleDirectory ?? ConversionCache.shared.newStreamDirectory()
                subtitleDirectory = directory
                var added: [ExternalSubtitle] = []
                for url in urls { added.append(try await ExternalSubtitle.load(url, into: directory)) }
                try Task.checkCancellation()
                if let stream {
                    added.forEach(stream.add)
                    await start(stream.url, airPlayReady: true, streamLength: duration, continuing: .withNewSubtitles)
                } else {
                    let source = fileWithoutExternalSubtitles ?? playing
                    let copy = try await MediaPreparer.adding(externalSubtitles + added, to: source, title: title, in: directory)
                    try Task.checkCancellation()
                    await start(copy, airPlayReady: !airPlayMayFail, continuing: .withNewSubtitles)
                    try Task.checkCancellation()
                    if fileWithoutExternalSubtitles == nil {
                        fileWithoutExternalSubtitles = source
                    } else {
                        try? FileManager.default.removeItem(at: playing.deletingLastPathComponent())
                    }
                }
                externalSubtitles += added
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                subtitleError = error.localizedDescription
            }
            if !Task.isCancelled { isAddingSubtitles = false }
        }
    }

    func selectSubtitle(_ id: Int?) {
        guard let group = legibleGroup else { return }
        player.currentItem?.select(id.map { group.options[$0] }, in: group)
        refreshSelection()
    }

    private func refreshSelection() {
        guard let selection = player.currentItem?.currentMediaSelection else { return }
        func selected(_ group: AVMediaSelectionGroup?) -> Int? {
            guard let group, let option = selection.selectedMediaOption(in: group) else { return nil }
            return group.options.firstIndex(of: option)
        }
        selectedAudio = selected(audibleGroup)
        // The system may pick a hidden, forced-only option, which looks the same as no subtitles.
        selectedSubtitle = selected(legibleGroup).flatMap { id in subtitleOptions.contains { $0.id == id } ? id : nil }
    }

    private static func options(_ group: AVMediaSelectionGroup?) -> [TrackOption] {
        guard let group else { return [] }
        return numbered(group.options.enumerated().map { TrackOption(id: $0, title: $1.displayName) })
    }

    /// AVFoundation offers every MP4 subtitle track a second time as "forced only", which is usually
    /// empty. Apple asks players not to list those.
    private static func subtitleOptions(_ group: AVMediaSelectionGroup?, in asset: AVAsset) async -> [TrackOption] {
        guard let group else { return [] }
        var options: [TrackOption] = []
        for (index, option) in group.options.enumerated() where !option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) {
            let name = option.displayName
            var title = try? await AVMetadataItem.metadataItems(from: option.commonMetadata, filteredByIdentifier: .commonIdentifierTitle)
                .first?.load(.stringValue)
            if title == nil { title = await trackName(of: option, in: asset) }
            let unknown = option.extendedLanguageTag.map { $0 == "und" } ?? true
            // A stream's untitled tracks are named after their language, which `name` already says.
            if let title, !title.isEmpty, title != option.extendedLanguageTag.flatMap(StreamSubtitles.languageName),
               !name.localizedCaseInsensitiveContains(title) {
                let complete = unknown || title.localizedCaseInsensitiveContains(name)
                options.append(TrackOption(id: index, title: complete ? title : "\(name) – \(title)"))
            } else {
                options.append(TrackOption(id: index, title: name))
            }
        }
        return numbered(options)
    }

    /// The name FFmpeg gives a track in an MP4, which AVFoundation leaves out of the option itself.
    private static func trackName(of option: AVMediaSelectionOption, in asset: AVAsset) async -> String? {
        guard let id = (option.propertyList() as? [String: Any])?["MediaSelectionOptionsPersistentID"] as? Int,
              let track = try? await asset.load(.tracks).first(where: { Int($0.trackID) == id }),
              let metadata = try? await track.load(.metadata),
              let name = metadata.first(where: { $0.identifier?.rawValue == "uiso/name" }),
              let data = try? await name.load(.dataValue) else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters)
    }

    private static func numbered(_ options: [TrackOption]) -> [TrackOption] {
        options.enumerated().map { index, option in
            let repeated = options.filter { $0.title == option.title }.count > 1
            return repeated ? TrackOption(id: option.id, title: "\(option.title) (\(index + 1))") : option
        }
    }

    // MARK: Sleep

    /// The display may sleep while a TV is playing, but the Mac has to keep streaming.
    private func updateSleepAssertion() {
        let needed = (isAirPlaying && isPlaying) || reconnectAttempt != nil
        if needed, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Streaming video over AirPlay")
        } else if !needed, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }
}
