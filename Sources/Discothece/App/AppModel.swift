import AppKit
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
        Task { await library.loadCache(username: name) }
        deviceObserver = AudioDeviceCatalog.observeDeviceList { [weak self] in
            MainActor.assumeIsolated { self?.refreshDevices() }
        }
    }

    var isSetUp: Bool {
        if case .signedIn = account, case .found = tools, selectedDevice != nil, library.digitizedFieldId != nil { return true }
        return false
    }

    // MARK: Discogs actions

    /// Checks the token with `GET /oauth/identity`; only a token Discogs accepts is saved.
    func signIn(username enteredName: String, token: String) async {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let entered = enteredName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            account = .failed(String(localized: "Paste your personal access token first."))
            return
        }
        account = .checking
        let client = DiscogsClient(token: token, limiter: limiter)
        do {
            let me = try await client.identity()
            if !entered.isEmpty, entered.caseInsensitiveCompare(me.username) != .orderedSame {
                account = .failed(String(localized: "This token belongs to “\(me.username)”, not “\(entered)”."))
                return
            }
            try tokens.save(token, for: me.username)
            if !username.isEmpty, username.caseInsensitiveCompare(me.username) != .orderedSame {
                tokens.delete(for: username)
            }
            let changedUser = username.caseInsensitiveCompare(me.username) != .orderedSame
            username = me.username
            defaults.set(me.username, forKey: SettingsKey.discogsUsername)
            account = .signedIn(username: me.username)
            if changedUser { library.clear() }
            await library.loadCache(username: me.username)
            if library.snapshot == nil {
                await library.refresh(client: client, username: me.username)
            }
        } catch {
            account = .failed(error.localizedDescription)
        }
    }

    /// Re-checks the saved token (e.g. after it was revoked on discogs.com).
    func recheckAccount() async {
        do {
            guard !username.isEmpty, let token = try tokens.token(for: username) else {
                account = .signedOut
                return
            }
            await signIn(username: username, token: token)
        } catch {
            account = .failed(error.localizedDescription)
        }
    }

    func signOut() {
        if !username.isEmpty { tokens.delete(for: username) }
        account = .signedOut
    }

    /// Re-syncs the whole collection with Discogs.
    func refreshLibrary() async {
        do {
            guard let client = try discogsClient() else { return }
            await library.refresh(client: client, username: username)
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
        guard !username.isEmpty, let token = try tokens.token(for: username) else { return nil }
        return DiscogsClient(token: token, limiter: limiter)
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
