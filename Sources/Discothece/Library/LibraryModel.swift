import DiscotheceCore
import Foundation
import Observation

/// The collection mirror the library screens show. Opens from the disk cache; talks to Discogs
/// only on Refresh, on first sign-in, or when a release's tracklist isn't cached yet.
@MainActor
@Observable
final class LibraryModel {
    enum ViewStyle: String { case covers, list }

    private(set) var snapshot: CollectionSnapshot?
    private(set) var entries: [LibraryEntry] = []
    private(set) var shown: [LibraryEntry] = []
    private(set) var syncProgress: SyncProgress?
    private(set) var isSyncing = false
    private(set) var syncError: String?
    private(set) var digitizedField: DigitizedField.Status = .missing
    private(set) var isCheckingField = false

    var query = LibraryQuery() { didSet { if query != oldValue { applyQuery() } } }
    var viewStyle: ViewStyle = .covers

    let store = LibraryStore()
    let images = ImageCache()

    @ObservationIgnored private var fieldName: String {
        UserDefaults.standard.string(forKey: SettingsKey.digitizedFieldName) ?? SettingsDefault.digitizedFieldName
    }

    var counts: (all: Int, notDigitized: Int, digitized: Int) {
        let digitized = entries.filter(\.isDigitized).count
        return (entries.count, entries.count - digitized, digitized)
    }

    var digitizedFieldId: Int? {
        if case let .found(field) = digitizedField { return field.id }
        return nil
    }

    // MARK: Loading

    func loadCache(username: String) async {
        guard !username.isEmpty else { return }
        if let cached = await store.cachedCollection(for: username) {
            apply(cached)
        }
    }

    /// Full re-sync with Discogs: every page of the collection, then the custom fields.
    func refresh(client: DiscogsClient, username: String) async {
        guard !isSyncing else { return }
        isSyncing = true
        syncError = nil
        syncProgress = nil
        defer {
            isSyncing = false
            syncProgress = nil
        }
        do {
            let snapshot = try await store.sync(client: client, username: username) { progress in
                Task { @MainActor in self.syncProgress = progress }
            }
            apply(snapshot)
        } catch {
            syncError = error.localizedDescription
        }
    }

    /// Re-reads only the custom fields (after the owner creates the Digitized field on discogs.com).
    func recheckDigitizedField(client: DiscogsClient) async {
        guard var snapshot else { return }
        isCheckingField = true
        defer { isCheckingField = false }
        do {
            snapshot.fields = try await client.fields(username: snapshot.username)
            try? await store.save(snapshot)
            apply(snapshot)
        } catch {
            syncError = error.localizedDescription
        }
    }

    func fieldNameChanged() {
        if let snapshot { apply(snapshot) }
    }

    func clear() {
        snapshot = nil
        entries = []
        shown = []
        digitizedField = .missing
    }

    func entry(instanceId: Int) -> LibraryEntry? {
        entries.first { $0.id == instanceId }
    }

    /// Copies exported here whose Discogs date isn't written yet; shown as digitized meanwhile.
    private(set) var locallyDigitized: Set<Int> = []

    func setLocallyDigitized(_ ids: Set<Int>) {
        guard ids != locallyDigitized else { return }
        locallyDigitized = ids
        if let snapshot { apply(snapshot) }
    }

    /// Discogs confirmed the date: show it now and keep it in the cache until the next sync.
    func markDigitized(instanceId: Int, value: String) async {
        guard let fieldId = digitizedFieldId, let snapshot else { return }
        let updated = snapshot.settingNote(instanceId: instanceId, fieldId: fieldId, value: value)
        try? await store.save(updated)
        apply(updated)
    }

    private func apply(_ snapshot: CollectionSnapshot) {
        self.snapshot = snapshot
        digitizedField = DigitizedField.status(in: snapshot.fields, name: fieldName)
        let fieldId = digitizedFieldId
        let local = locallyDigitized
        entries = snapshot.items.map { LibraryEntry(item: $0, digitizedFieldId: fieldId, locallyDigitized: local) }
        applyQuery()
    }

    private func applyQuery() {
        shown = query.apply(to: entries)
    }
}
