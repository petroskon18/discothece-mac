import AppKit
import AuthenticationServices
import CoreAudio
import DiscotheceCore
import Foundation
import Observation

/// App-wide state for Milestone 1: Discogs account, FFmpeg, audio input.
@MainActor
@Observable
final class AppModel {
    enum AccountState: Equatable {
        case signedOut
        case checking
        case signedIn(username: String)
        case failed(String)
    }

    enum ToolsState: Equatable {
        case checking
        case found(FFmpegTools)
        case missing
    }

    // MARK: Discogs

    private(set) var account: AccountState = .signedOut
    private(set) var username: String
    let limiter = RateLimiter()
    @ObservationIgnored private let tokens = TokenStore()
    /// This build's Discogs app registration; nil means only a personal token can be used.
    let appKeys = DiscogsAppKeys.fromBundle()
    /// How the current account signed in (for the account form's wording).
    private(set) var signedInWithOAuth = UserDefaults.standard.bool(forKey: SettingsKey.discogsSignedInWithOAuth)

    /// Remembers how the owner signed in, so the wording is right before the Keychain is read.
    private func setSignedInWithOAuth(_ value: Bool) {
        signedInWithOAuth = value
        UserDefaults.standard.set(value, forKey: SettingsKey.discogsSignedInWithOAuth)
    }
    @ObservationIgnored private var webSession: ASWebAuthenticationSession?
    @ObservationIgnored private let webAnchor = WebAuthAnchor()

    // MARK: FFmpeg

    private(set) var tools: ToolsState = .checking

    // MARK: Audio input

    private(set) var devices: [AudioInputDevice] = []
    var selectedDeviceUID: String? {
        didSet {
            defaults.set(selectedDeviceUID, forKey: SettingsKey.inputDeviceUID)
            restartMonitorIfRunning()
        }
    }
    var firstChannel: Int {
        didSet {
            defaults.set(firstChannel, forKey: SettingsKey.inputFirstChannel)
            restartMonitorIfRunning()
        }
    }
    private(set) var micPermission: InputMonitor.Permission = InputMonitor.permission
    let monitor = InputMonitor()

    // MARK: Library

    let library = LibraryModel()

    // MARK: Recording

    /// The open recording session, if any.
    private(set) var recording: RecordingModel?
    /// Bumped to ask the window to show the Recording screen.
    private(set) var showRecordingRequest = 0

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var deviceObserver: DeviceListObserver?

    init() {
        SettingsDefault.register()
        username = defaults.string(forKey: SettingsKey.discogsUsername) ?? ""
        selectedDeviceUID = defaults.string(forKey: SettingsKey.inputDeviceUID)
        firstChannel = defaults.integer(forKey: SettingsKey.inputFirstChannel)
        if !username.isEmpty, tokens.hasToken(for: username) {
            account = .signedIn(username: username)
        }
        refreshDevices()
        let name = username
        Task {
            await library.loadCache(username: name)
            // Only touch the Keychain at launch when a Discogs write is actually waiting.
            await refreshPendingWriteBacks()
            if !pendingWriteBacks.isEmpty { await processWriteBacks() }
        }
        deviceObserver = AudioDeviceCatalog.observeDeviceList { [weak self] in
            MainActor.assumeIsolated { self?.refreshDevices() }
        }
    }

    var isSetUp: Bool {
        if case .signedIn = account, case .found = tools, selectedDevice != nil, library.digitizedFieldId != nil { return true }
        return false
    }

    // MARK: Discogs actions

    /// Personal access token: checked with `GET /oauth/identity`; only a token Discogs accepts is saved.
    func signIn(username enteredName: String, token: String) async {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            account = .failed(String(localized: "Paste your personal access token first."))
            return
        }
        await finishSignIn(.personalToken(token), expecting: enteredName)
    }

    /// "Sign in with Discogs": the owner approves the app on discogs.com in a secure web sheet;
    /// the app never sees their password.
    func signInWithDiscogs() async {
        guard let keys = appKeys else {
            account = .failed(String(localized: "This build has no Discogs app key. Use a personal token instead."))
            return
        }
        account = .checking
        let flow = DiscogsOAuthFlow(keys: keys, limiter: limiter)
        do {
            let request = try await flow.requestToken()
            let callback = try await approveInBrowser(flow.authorizeURL(request))
            switch OAuth1.parseCallback(callback) {
            case let .approved(token, verifier):
                // Only accept the answer to the request we started (no sign-in from a stray link).
                guard token == request.token else {
                    account = .failed(String(localized: "Discogs answered for a different sign-in. Try again."))
                    return
                }
                let auth = try await flow.accessToken(request, verifier: verifier)
                await finishSignIn(auth, expecting: "")
            case .denied:
                account = .failed(String(localized: "Sign-in was cancelled on Discogs."))
            case .invalid:
                account = .failed(String(localized: "Discogs sent back an answer the app couldn't read. Try again."))
            }
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            account = username.isEmpty || !tokens.hasToken(for: username) ? .signedOut : .signedIn(username: username)
        } catch {
            account = .failed(error.localizedDescription)
        }
    }

    private func approveInBrowser(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: DiscogsOAuthFlow.callbackScheme) { callback, error in
                if let callback {
                    continuation.resume(returning: callback)
                } else {
                    continuation.resume(throwing: error ?? ASWebAuthenticationSessionError(.canceledLogin))
                }
            }
            session.presentationContextProvider = webAnchor
            // Share the browser's cookies, so someone already signed in to discogs.com just approves.
            session.prefersEphemeralWebBrowserSession = false
            webSession = session
            if !session.start() {
                continuation.resume(throwing: ASWebAuthenticationSessionError(.presentationContextInvalid))
            }
        }
    }

    /// Checks the sign-in with `GET /oauth/identity`, then saves it and loads the library.
    private func finishSignIn(_ auth: DiscogsAuth, expecting enteredName: String) async {
        let entered = enteredName.trimmingCharacters(in: .whitespacesAndNewlines)
        account = .checking
        let client = DiscogsClient(auth: auth, keys: appKeys, limiter: limiter)
        do {
            let me = try await client.identity()
            if !entered.isEmpty, entered.caseInsensitiveCompare(me.username) != .orderedSame {
                account = .failed(String(localized: "This token belongs to “\(me.username)”, not “\(entered)”."))
                return
            }
            try tokens.save(auth, for: me.username)
            if !username.isEmpty, username.caseInsensitiveCompare(me.username) != .orderedSame {
                tokens.delete(for: username)
            }
            let changedUser = username.caseInsensitiveCompare(me.username) != .orderedSame
            username = me.username
            setSignedInWithOAuth(auth.isOAuth)
            defaults.set(me.username, forKey: SettingsKey.discogsUsername)
            account = .signedIn(username: me.username)
            if changedUser { library.clear() }
            await library.loadCache(username: me.username)
            if library.snapshot == nil {
                await library.refresh(client: client, username: me.username)
            }
            await processWriteBacks()
        } catch {
            account = .failed(error.localizedDescription)
        }
    }

    /// Re-checks the saved sign-in (e.g. after access was revoked on discogs.com).
    func recheckAccount() async {
        do {
            guard !username.isEmpty, let auth = try tokens.auth(for: username) else {
                account = .signedOut
                return
            }
            await finishSignIn(auth, expecting: username)
        } catch {
            account = .failed(error.localizedDescription)
        }
    }

    func signOut() {
        if !username.isEmpty { tokens.delete(for: username) }
        setSignedInWithOAuth(false)
        account = .signedOut
    }

    // MARK: Recording actions

    /// Opens the record's saved session, or plans a new one from its tracklist.
    func startRecording(_ entry: LibraryEntry) async {
        if let current = recording, current.session.instanceId == entry.id {
            showRecordingRequest += 1
            return
        }
        guard recording?.isBusy != true else { return }
        if let saved = SessionStore().load(instanceId: entry.id) {
            openSession(saved)
            return
        }
        var release = await library.store.cachedRelease(id: entry.releaseId)
        if release == nil, let client = try? discogsClient() {
            release = try? await library.store.release(id: entry.releaseId, client: client)
        }
        openSession(RecordingSession.plan(entry: entry, release: release))
    }

    func openSession(_ session: RecordingSession) {
        guard recording?.isBusy != true else { return }
        let model = RecordingModel(session: session)
        model.onExported = { [weak self] session, record in self?.didExport(session, record) }
        recording = model
        showRecordingRequest += 1
    }

    // MARK: After export (Milestone 6)

    let writeBack = WriteBackQueue()
    /// Mirror of the queue for the UI.
    private(set) var pendingWriteBacks: [WriteBackJob] = []
    /// Copies whose date Discogs confirmed in this run, by instance id.
    private(set) var writtenBack: [Int: String] = [:]
    /// Something the owner should know about a write-back that was given up.
    var writeBackNotice: String?
    private(set) var musicImports: [Int: MusicImport] = [:]
    @ObservationIgnored private var writeBackTimer: Timer?

    enum MusicImport: Equatable {
        case adding
        case added(String)
        case copiedToAutoAdd
        case failed(String)
    }

    /// Bumped when the History list should reload.
    private(set) var historyVersion = 0

    enum DiscogsStatus: Equatable {
        case written(String)
        case waiting(WriteBackJob)
        case unknown
    }

    func discogsStatus(instanceId: Int) -> DiscogsStatus {
        if let job = pendingWriteBacks.first(where: { $0.instanceId == instanceId }) { return .waiting(job) }
        if let value = writtenBack[instanceId] { return .written(value) }
        if let entry = library.entry(instanceId: instanceId), let value = entry.digitized,
           !library.locallyDigitized.contains(instanceId) { return .written(value) }
        return .unknown
    }

    /// "Regenerate iPod copy from master", per copy.
    private(set) var regenerating: [Int: ExportProgress] = [:]
    private(set) var regenerateResults: [Int: String] = [:]

    func regenerateIPodCopy(_ session: RecordingSession) {
        guard regenerating[session.instanceId] == nil, case let .found(tools) = self.tools,
              let master = session.exports?.last?.master else { return }
        let id = session.instanceId
        regenerating[id] = ExportProgress(step: .measuring, fraction: 0)
        regenerateResults[id] = nil
        let options = RecordingModel.exportOptions()
        Task {
            do {
                let copy = try await Exporter(tools: tools).regenerateIPodCopy(master: master, options: options) { p in
                    Task { @MainActor in
                        if self.regenerating[id] != nil { self.regenerating[id] = p }
                    }
                }
                regenerateResults[id] = String(localized: "New iPod copy made from the master: \(copy.chapters) chapters, gain \(String(format: "%+.1f", copy.gainDB)) dB.")
                if defaults.bool(forKey: SettingsKey.addToAppleMusic) { addToAppleMusic(copy.ipod, instanceId: id) }
            } catch {
                regenerateResults[id] = error.localizedDescription
            }
            regenerating[id] = nil
        }
    }

    func didExport(_ session: RecordingSession, _ record: ExportRecord) {
        historyVersion += 1
        let job = WriteBackJob(instanceId: session.instanceId, releaseId: session.releaseId, title: session.title,
                               value: digitizedDate(record.exportedAt), username: username.isEmpty ? nil : username)
        Task {
            try? await writeBack.enqueue(job)
            await processWriteBacks()
        }
        if defaults.bool(forKey: SettingsKey.addToAppleMusic) {
            addToAppleMusic(record.ipod, instanceId: session.instanceId)
        }
    }

    /// Sends due write-backs. Never blocks anything: failures wait in the queue.
    func processWriteBacks(force: Bool = false) async {
        if force { try? await writeBack.retryNow() }
        defer { scheduleWriteBackTimer() }
        await refreshPendingWriteBacks()
        guard !pendingWriteBacks.isEmpty, case .signedIn = account,
              let client = try? discogsClient() else { return }
        // The field may have been added on discogs.com since the last sync: look again first.
        if library.digitizedFieldId == nil { await library.recheckDigitizedField(client: client) }
        let outcomes = await writeBack.process(client: client, username: username, fieldId: library.digitizedFieldId)
        // A stale field id (the field was deleted or recreated on Discogs): look it up again, so the
        // next attempt uses the new one, or the setup screen says it's missing.
        if outcomes.contains(where: { if case .fieldNotFound = $0 { true } else { false } }) {
            await library.recheckDigitizedField(client: client)
        }
        for outcome in outcomes {
            switch outcome {
            case let .written(job):
                writtenBack[job.instanceId] = job.value
                await library.markDigitized(instanceId: job.instanceId, value: job.value)
            case let .dropped(_, reason):
                writeBackNotice = reason
            case .deferred, .fieldNotFound:
                break
            }
        }
        await refreshPendingWriteBacks()
    }

    /// Only the signed-in account's jobs: another account's wait, untouched, until it signs in again.
    func refreshPendingWriteBacks() async {
        pendingWriteBacks = await writeBack.pending(for: username)
        library.setLocallyDigitized(Set(pendingWriteBacks.map(\.instanceId)))
    }

    private func scheduleWriteBackTimer() {
        writeBackTimer?.invalidate()
        guard let next = pendingWriteBacks.map(\.nextAttempt).min() else { return }
        let delay = max(30, next.timeIntervalSinceNow + 1)
        writeBackTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.processWriteBacks() }
            }
        }
    }

    /// Adds the iPod copy to Apple Music by AppleScript; falls back to the auto-add folder.
    func addToAppleMusic(_ file: URL, instanceId: Int) {
        musicImports[instanceId] = .adding
        var error: NSDictionary?
        let script = NSAppleScript(source: AppleMusic.addScript(for: file))
        let result = script?.executeAndReturnError(&error)
        if error == nil {
            musicImports[instanceId] = .added(result?.stringValue ?? file.deletingPathExtension().lastPathComponent)
            return
        }
        let number = (error?[NSAppleScript.errorNumber] as? Int) ?? 0
        do {
            _ = try AppleMusic.copyToAutoAddFolder(file)
            musicImports[instanceId] = .copiedToAutoAdd
        } catch {
            let reason = number == -1743 ? AppleMusicError.notAllowed.errorDescription
                : (error as? LocalizedError)?.errorDescription
            musicImports[instanceId] = .failed(reason ?? error.localizedDescription)
        }
    }

    func closeSession() {
        guard recording?.isBusy != true else { return }
        recording = nil
        stopListening()
    }

    func deleteSession() {
        guard let recording, !recording.isBusy else { return }
        try? recording.deleteSession()
        self.recording = nil
        stopListening()
    }

    /// Starts recording the current side from the chosen input.
    func recordSide() async {
        guard let recording, let device = selectedDevice else { return }
        if micPermission == .undetermined { await requestMicAccess() }
        guard micPermission == .granted else { return }
        stopListening()
        await recording.record(device: device, firstChannel: firstChannel)
        if recording.phase != .recording { await startListening() }
    }

    /// Re-syncs the whole collection with Discogs.
    func refreshLibrary() async {
        do {
            guard let client = try discogsClient() else { return }
            await library.refresh(client: client, username: username)
            await processWriteBacks()
        } catch {
            account = .failed(error.localizedDescription)
        }
    }

    func recheckDigitizedField() async {
        do {
            guard let client = try discogsClient() else { return }
            await library.recheckDigitizedField(client: client)
        } catch {
            account = .failed(error.localizedDescription)
        }
    }

    /// A client using the saved token. Throws if the Keychain won't hand the token over.
    func discogsClient() throws -> DiscogsClient? {
        guard !username.isEmpty, let auth = try tokens.auth(for: username) else { return nil }
        setSignedInWithOAuth(auth.isOAuth)
        return DiscogsClient(auth: auth, keys: appKeys, limiter: limiter)
    }

    // MARK: FFmpeg actions

    func checkTools() async {
        tools = .checking
        if let found = await FFmpegLocator.locate() {
            tools = .found(found)
        } else {
            tools = .missing
        }
    }

    // MARK: Audio actions

    var selectedDevice: AudioInputDevice? {
        guard let uid = selectedDeviceUID else { return nil }
        return devices.first { $0.uid == uid }
    }

    func refreshDevices() {
        devices = AudioDeviceCatalog.inputDevices()
        // First run: preselect the first device that isn't a built-in microphone.
        if selectedDeviceUID == nil, let pick = devices.first(where: { !Self.looksLikeMicrophone($0) }) ?? devices.first {
            selectedDeviceUID = pick.uid
        }
        if let device = selectedDevice, !device.channelPairs.contains(firstChannel) {
            firstChannel = 0
        }
        if monitor.isRunning, selectedDevice == nil {
            monitor.stop()
        }
    }

    func requestMicAccess() async {
        _ = await InputMonitor.requestPermission()
        micPermission = InputMonitor.permission
    }

    func startListening() async {
        if micPermission == .undetermined { await requestMicAccess() }
        guard micPermission == .granted, let device = selectedDevice else { return }
        monitor.start(deviceID: device.id, firstChannel: firstChannel)
    }

    func stopListening() {
        monitor.stop()
    }

    private func restartMonitorIfRunning() {
        guard monitor.isRunning else { return }
        if let device = selectedDevice {
            monitor.start(deviceID: device.id, firstChannel: firstChannel)
        } else {
            monitor.stop()
        }
    }

    static func looksLikeMicrophone(_ device: AudioInputDevice) -> Bool {
        device.name.localizedCaseInsensitiveContains("microphone")
    }

    func openMicrophonePrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Gives the Discogs sign-in sheet a window to attach to.
final class WebAuthAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible } ?? ASPresentationAnchor()
        }
    }
}
