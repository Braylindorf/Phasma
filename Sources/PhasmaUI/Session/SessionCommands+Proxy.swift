// OWNER: Authoring workstream (B2). File ▸ Proxy: lighter stand-in files for editing heavy footage. Create
// Proxy makes a half-size ProRes Proxy movie inside the project package (Media's encoder, at utility
// priority, one at a time, with progress in the status area and cancellable); Attach Proxy… uses a file
// the person made (Media checks it has a picture of the original's length); Use Proxies is one checked
// toggle for the whole session (exports always read the originals); Detach Proxy forgets it (the file
// stays on disk). Attaching and detaching are undoable steps. A proxy whose file has gone falls back to
// the original, and the status bar says so.
import Foundation
import PhasmaCore
import PhasmaMedia

extension EditorSession {
    /// The selected movie footage in the Project panel.
    var selectedMovies: [MediaAsset] { selectedAssets.filter { $0.kind == .video && $0.hasVideo } }

    public var createProxyProblem: String? {
        let movies = selectedMovies
        guard !movies.isEmpty else { return "Select movie footage in the Project panel first." }
        guard fileURL != nil else { return "Save the project first: proxies are kept inside it." }
        if movies.allSatisfy({ extras.proxyJobs[$0.id] != nil }) { return "The proxy is already being made." }
        return nil
    }

    public var attachProxyProblem: String? {
        selectedMovies.count == 1 ? nil : "Select one movie in the Project panel first."
    }

    public var detachProxyProblem: String? {
        selectedAssets.contains { $0.proxyURL != nil } ? nil : "The selected footage has no proxy."
    }

    /// File ▸ Proxy ▸ Use Proxies.
    public var usesProxies: Bool { services.media.useProxies }

    /// True when `asset` has a proxy whose file isn't there (editing then reads the original).
    public func isProxyMissing(_ asset: MediaAsset) -> Bool {
        guard let url = asset.proxyURL else { return false }
        return !FileManager.default.fileExists(atPath: url.path)
    }

    /// Makes a proxy for each selected movie that hasn't one being made. Each finished proxy is
    /// attached as its own undoable step ("Create Proxy"). `completion` runs after the last one.
    public func createProxies(scale: ProxyScale = .half, completion: (@MainActor () -> Void)? = nil) {
        if let problem = createProxyProblem { statusMessage = problem; completion?(); return }
        guard let projectURL = fileURL else { completion?(); return }
        let movies = selectedMovies.filter { extras.proxyJobs[$0.id] == nil }
        let batch = Countdown(movies.count, then: completion)
        for movie in movies {
            let job = SessionJob(title: "Making a proxy for \(movie.name)")
            extras.beginJob(job)
            extras.proxyJobs[movie.id] = job.id
            let jobID = job.id, media = services.media
            let context = WorkContext(progress: { [weak self] value in
                Task { @MainActor in self?.extras.updateJob(jobID, progress: value) }
            })
            extras.proxyTasks[movie.id] = Task { @MainActor [weak self] in
                let outcome: Result<MediaAsset, Error>
                do { outcome = .success(try await media.makeProxy(for: movie, in: projectURL, scale: scale, context: context)) }
                catch { outcome = .failure(error) }
                guard let self else { return }
                self.extras.endJob(jobID)
                self.extras.proxyJobs[movie.id] = nil
                self.extras.proxyTasks[movie.id] = nil
                switch outcome {
                case .success(let made):
                    if let url = made.proxyURL, self.project.asset(movie.id) != nil {
                        self.edit("Create Proxy") { project in
                            if let i = project.assets.firstIndex(where: { $0.id == movie.id }) { project.assets[i].proxyURL = url }
                        }
                        self.statusMessage = self.usesProxies ? "Made a proxy for “\(movie.name)”."
                            : "Made a proxy for “\(movie.name)”. Turn on File ▸ Proxy ▸ Use Proxies to edit with it."
                        self.refreshProxyUse()
                    }
                case .failure(let error) where error is CancellationError:
                    self.statusMessage = "Stopped making the proxy for “\(movie.name)”."
                case .failure(let error):
                    self.statusMessage = "The proxy for “\(movie.name)” couldn't be made: " + Self.sentenceTail(error)
                }
                batch.tick()
            }
        }
    }

    /// Stops making the proxy of `assetID`.
    public func cancelProxy(for assetID: UUID) { extras.proxyTasks[assetID]?.cancel() }

    /// File ▸ Proxy ▸ Attach Proxy…: uses the movie at `url` for editing the selected footage (or `assetID`).
    @discardableResult
    public func attachProxy(_ url: URL, to assetID: UUID? = nil) async -> Bool {
        guard let id = assetID ?? selectedMovies.first?.id, let asset = project.asset(id) else {
            statusMessage = attachProxyProblem ?? CommandReason.noItem
            return false
        }
        do {
            let attached = try await services.media.attachProxy(at: url, to: asset)
            guard let proxyURL = attached.proxyURL, edit("Attach Proxy", { project in
                if let i = project.assets.firstIndex(where: { $0.id == id }) { project.assets[i].proxyURL = proxyURL }
            }) else { return false }
            statusMessage = usesProxies ? "“\(asset.name)” uses “\(url.lastPathComponent)” as its proxy."
                : "“\(url.lastPathComponent)” is attached. Turn on File ▸ Proxy ▸ Use Proxies to edit with it."
            refreshProxyUse()
            return true
        } catch {
            statusMessage = "“\(url.lastPathComponent)” can't be the proxy for “\(asset.name)”: " + Self.sentenceTail(error)
            return false
        }
    }

    /// File ▸ Proxy ▸ Detach Proxy: the selected footage goes back to its original for editing.
    public func detachProxies() {
        let chosen = selectedAssets.filter { $0.proxyURL != nil }
        guard !chosen.isEmpty else { statusMessage = detachProxyProblem; return }
        let detached = chosen.map { services.media.detachProxy(from: $0) }
        edit(chosen.count == 1 ? "Detach Proxy" : "Detach Proxies") { project in
            for asset in detached { if let i = project.assets.firstIndex(where: { $0.id == asset.id }) { project.assets[i].proxyURL = nil } }
        }
        refreshProxyUse()
    }

    /// File ▸ Proxy ▸ Use Proxies: edit with the attached proxies (or stop). Exports never use them.
    public func setUsesProxies(_ on: Bool) {
        services.media.useProxies = on
        extras.usesProxies = on
        refreshProxyUse()
        if on {
            let missing = project.assets.filter(isProxyMissing)
            let attached = project.assets.filter { $0.proxyURL != nil }
            statusMessage = missing.first.map { "The proxy for “\($0.name)” is missing, so its original is shown." + (missing.count > 1 ? " \(missing.count - 1) more are missing too." : "") }
                ?? (attached.isEmpty ? "Using proxies. No footage has one yet: select a movie and choose File ▸ Proxy ▸ Create Proxy." : "Using proxies for \(attached.count) \(attached.count == 1 ? "movie" : "movies").")
        } else {
            statusMessage = "Showing the original footage."
        }
    }

    /// The preview reads frames again under the current proxy setting.
    func refreshProxyUse() {
        preview.setProject(project, compositionID: activeCompositionID)
    }

    /// A thrown error as the end of a sentence ("the folder … doesn't exist.").
    static func sentenceTail(_ error: Error) -> String {
        var text = (error as? PhasmaError)?.description ?? error.localizedDescription
        if let first = text.first { text = first.lowercased() + text.dropFirst() }
        if !text.hasSuffix(".") { text += "." }
        return text
    }
}

/// Runs its action once `count` ticks have arrived.
@MainActor
final class Countdown {
    private var count: Int
    private let action: (@MainActor () -> Void)?
    init(_ count: Int, then action: (@MainActor () -> Void)?) {
        self.count = count
        self.action = action
    }
    func tick() {
        count -= 1
        if count == 0 { action?() }
    }
}
