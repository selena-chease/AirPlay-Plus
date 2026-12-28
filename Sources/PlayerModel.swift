import AppKit
import AVFoundation
import Combine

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

    @Published private(set) var phase: Phase = .empty
    @Published private(set) var playlist: [URL] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isAirPlaying = false
    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var audioOptions: [TrackOption] = []
    @Published private(set) var subtitleOptions: [TrackOption] = []
    @Published private(set) var selectedAudio: Int?
    @Published private(set) var selectedSubtitle: Int?
    /// The Mac can play the original, so conversion may be skipped.
    @Published private(set) var canPlayOriginal = false
    /// Playing a file that a receiver may refuse.
    @Published private(set) var airPlayMayFail = false
    /// How far an instant stream has been converted. Nil once the whole video can be played.
    @Published private(set) var convertedTime: Double?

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

    var current: URL? { playlist.indices.contains(index) ? playlist[index] : nil }
    /// The file AVPlayer has open, which may be a prepared copy.
    var playingFile: URL? { (player.currentItem?.asset as? AVURLAsset)?.url }
    var title: String { current?.deletingPathExtension().lastPathComponent ?? "AirPlayPlus" }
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
            self?.isPlaying = status != .paused
            self?.updateSleepAssertion()
        }.store(in: &subscriptions)
        player.publisher(for: \.isExternalPlaybackActive).receive(on: DispatchQueue.main).sink { [weak self] active in
            self?.isAirPlaying = active
            self?.updateSleepAssertion()
        }.store(in: &subscriptions)
        _ = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] now in
            MainActor.assumeIsolated {
                guard let self, !self.isScrubbing, !self.isSeeking, now.isNumeric else { return }
                self.time = now.seconds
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
        if time > 3 || !hasPrevious { seek(to: 0) } else { load(index - 1) }
    }

    func retry() { load(index) }

    func close() {
        loadTask?.cancel()
        unloadItem()
        playlist = []
        index = 0
        phase = .empty
    }

    func playOriginal() {
        guard let current, canPlayOriginal else { return }
        loadTask?.cancel()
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
            guard FileManager.default.isReadableFile(atPath: source.path) else {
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
                guard let self, self.current == source, self.convertedTime != nil else { return }
                self.phase = .failed(message: error.localizedDescription, needsFFmpeg: false)
            }
        }
        guard !Task.isCancelled else { return stream.stop() }
        self.stream = stream
        await start(stream.url, airPlayReady: true, streamLength: stream.duration ?? 0)
    }

    private func unloadItem() {
        itemSubscriptions.removeAll()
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
    private func start(_ url: URL, airPlayReady: Bool, streamLength: Double? = nil) async {
        let asset = AVURLAsset(url: url)
        var length = streamLength ?? 0
        if streamLength == nil { length = (try? await asset.load(.duration))?.seconds ?? 0 }
        let audible = try? await asset.loadMediaSelectionGroup(for: .audible)
        let legible = try? await asset.loadMediaSelectionGroup(for: .legible)
        guard !Task.isCancelled else { return }

        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        duration = length.isFinite ? length : 0
        airPlayMayFail = !airPlayReady
        audibleGroup = audible ?? nil
        legibleGroup = legible ?? nil
        audioOptions = Self.options(audibleGroup)
        subtitleOptions = Self.options(legibleGroup)
        if streamLength != nil { followConversion(of: item) }

        item.publisher(for: \.status).receive(on: DispatchQueue.main).sink { [weak self, weak item] status in
            guard let self, let item else { return }
            if status == .failed {
                self.phase = .failed(message: item.error?.localizedDescription ?? "This video couldn’t be played.", needsFFmpeg: false)
            } else if status == .readyToPlay {
                self.refreshSelection()
            }
        }.store(in: &itemSubscriptions)
        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.reachedEnd() }.store(in: &itemSubscriptions)
        NotificationCenter.default.publisher(for: AVPlayerItem.mediaSelectionDidChangeNotification, object: item)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refreshSelection() }.store(in: &itemSubscriptions)

        player.replaceCurrentItem(with: item)
        player.defaultRate = speed
        phase = .ready
        if defaults.bool(forKey: Pref.autoplay) { player.play() }
        if let current { NSDocumentController.shared.noteNewRecentDocumentURL(current) }
    }

    private func followConversion(of item: AVPlayerItem) {
        convertedTime = 0
        Timer.publish(every: 0.5, on: .main, in: .common).autoconnect().sink { [weak self, weak item] _ in
            guard let self, let item, self.convertedTime != nil,
                  let end = item.seekableTimeRanges.last?.timeRangeValue.end.seconds, end.isFinite else { return }
            self.convertedTime = end
            // Sources that don't declare a length grow as they are converted.
            if end > self.duration { self.duration = end }
        }.store(in: &itemSubscriptions)
        // The stream gets a length of its own when the last piece has been written.
        item.publisher(for: \.duration).receive(on: DispatchQueue.main).sink { [weak self] length in
            guard let self, length.isNumeric, length.seconds > 0 else { return }
            self.duration = length.seconds
            self.convertedTime = nil
        }.store(in: &itemSubscriptions)
    }

    private func reachedEnd() {
        time = duration
        if loops {
            replay()
        } else if hasNext {
            next()
        }
    }

    // MARK: Transport

    func togglePlay() {
        guard phase == .ready else { return }
        if player.rate != 0 { return player.pause() }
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
        guard phase == .ready, let item = player.currentItem else { return }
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
        selectedSubtitle = selected(legibleGroup)
    }

    private static func options(_ group: AVMediaSelectionGroup?) -> [TrackOption] {
        guard let group else { return [] }
        let names = group.options.map(\.displayName)
        return names.enumerated().map { index, name in
            let repeated = names.filter { $0 == name }.count > 1
            return TrackOption(id: index, title: repeated ? "\(name) (\(index + 1))" : name)
        }
    }

    // MARK: Sleep

    /// The display may sleep while a TV is playing, but the Mac has to keep streaming.
    private func updateSleepAssertion() {
        let needed = isAirPlaying && isPlaying
        if needed, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Streaming video over AirPlay")
        } else if !needed, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }
}
