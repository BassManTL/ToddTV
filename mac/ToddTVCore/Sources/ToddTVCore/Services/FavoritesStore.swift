import CryptoKit
import Darwin
import Foundation

/// Port of `Services/FavoritesStore.cs`.
///
/// Favorites are stored as SHA-256 hashes of a channel identity, never as names or addresses,
/// in `favorites.json` (`{"favorites":["<64 hex digits>", ...]}`, the same file shape and the
/// same hashes as the Windows app). Two copies of the app can share the file: every change
/// takes a lock, re-reads the file, applies the one change, and replaces the file atomically.
///
/// Not `Sendable`: the app uses one store from the main actor.
public final class FavoritesStore {
    private let fileURL: URL
    private let lockWaitSeconds: Double
    private var favoriteHashes: Set<String>

    /// `fileURL` is the `favorites.json` to use; `defaultFileURL()` is the real one.
    public convenience init(fileURL: URL) {
        self.init(fileURL: fileURL, lockWaitSeconds: 2)
    }

    init(fileURL: URL, lockWaitSeconds: Double) {
        self.fileURL = fileURL
        self.lockWaitSeconds = lockWaitSeconds
        favoriteHashes = Self.readHashes(from: fileURL)
    }

    /// `~/Library/Application Support/ToddTV/favorites.json`, the Mac home of `%LOCALAPPDATA%\ToddTV\favorites.json`.
    public static func defaultFileURL() -> URL {
        StartupCatalog.defaultApplicationSupportDirectory().appendingPathComponent("favorites.json")
    }

    /// Re-reads the file, for when a playlist loads.
    public func reload() {
        favoriteHashes = Self.readHashes(from: fileURL)
    }

    public func isFavorite(_ channel: Channel) -> Bool {
        contains(hash: Self.favoriteHash(for: channel))
    }

    /// Whether `hash` (as `favoriteHash(for:)` makes it) is saved. A set lookup, no hashing: a list that
    /// asks about every channel on every keystroke keeps each channel's hash instead of asking `isFavorite`.
    public func contains(hash: String) -> Bool {
        favoriteHashes.contains(hash)
    }

    /// Port of `TrySetFavorite`. Returns false, and changes nothing, when the lock could not be
    /// taken within two seconds, the file is there but could not be read, or it could not be written.
    ///
    /// Unlike Windows, a file that can't be read is never replaced: Windows reads it as an empty list and
    /// then saves that list plus the one change over it, losing every other favorite.
    @discardableResult
    public func setFavorite(_ channel: Channel, _ favorite: Bool) -> Bool {
        let hash = Self.favoriteHash(for: channel)
        do {
            let updated: Set<String>? = try withExclusiveLock {
                var latest = try Self.readHashesForUpdate(from: fileURL)
                if favorite { latest.insert(hash) } else { latest.remove(hash) }
                try saveAtomically(latest)
                return latest
            }
            guard let updated else { return false }
            favoriteHashes = updated
            return true
        } catch {
            return false
        }
    }

    // MARK: - Identity and hash

    /// Port of `IdentityFor`. A channel that carries its own identity (Xtream channels, and M3U
    /// channels from a named `.m3u` file) uses it; otherwise the identity is the stream host
    /// (with the port when it is not the default), the name and the group. Name and group are
    /// compatibility-normalized, trimmed and upper-cased so small spelling changes still match.
    public static func identity(for channel: Channel) -> String {
        if let existing = channel.favoriteIdentity, !existing.isBlank { return existing }
        let url = channel.streamURL
        let scheme = (url.scheme ?? "").lowercased()
        var authority = (url.host ?? "").lowercased()
        if let port = url.port, port != PlaylistParser.defaultPort(forScheme: scheme) { authority += ":\(port)" }
        return "m3u|\(authority)|\(normalize(channel.name))|\(normalize(channel.group))"
    }

    private static func normalize(_ value: String) -> String {
        InvariantText.uppercased(value.precomposedStringWithCompatibilityMapping.trimmed)
    }

    /// What `favorites.json` stores for a channel: the hash of its identity. It never changes for a given
    /// channel, so `ChannelCatalog` works it out once.
    public static func favoriteHash(for channel: Channel) -> String {
        hash(identity(for: channel))
    }

    /// SHA-256 of the identity's UTF-8 bytes as upper-case hex, like `Convert.ToHexString`.
    static func hash(_ value: String) -> String {
        let digits = Array("0123456789ABCDEF".utf8)
        var hex: [UInt8] = []
        hex.reserveCapacity(64)
        for byte in SHA256.hash(data: Data(value.utf8)) {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: hex, as: UTF8.self)
    }

    /// Exactly 64 upper-case hex digits.
    private static func isHash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x46) }
    }

    // MARK: - Disk

    /// Port of `ReadFromDisk`, for showing favorites. A missing, unreadable or malformed file is an
    /// empty set, and anything in the array that is not a hash is ignored.
    private static func readHashes(from url: URL) -> Set<String> {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return hashes(in: data)
    }

    /// The read inside a change, whose result is written back over the file. A missing file is an empty
    /// set (the first save), and so is a file that was read but isn't the expected JSON, as in
    /// `ReadFromDisk`. Any other failure to read it throws, so the change is abandoned and the file kept.
    private static func readHashesForUpdate(from url: URL) throws -> Set<String> {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch where isMissingFile(error) {
            return []
        }
        return hashes(in: data)
    }

    private static func isMissingFile(_ error: Error) -> Bool {
        if let cocoa = error as? CocoaError, cocoa.code == .fileReadNoSuchFile { return true }
        let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
        return underlying?.domain == NSPOSIXErrorDomain && underlying?.code == Int(ENOENT)
    }

    private static func hashes(in data: Data) -> Set<String> {
        guard let root = try? JSONValue.parse(SourceText.decode(data)),
              let favorites = root["favorites"]?.arrayValue else { return [] }
        return Set(favorites.compactMap(\.stringValue).filter(isHash))
    }

    /// Port of `SaveAtomically`: a temporary file beside the real one, then one `rename`, so a
    /// reader sees the old file or the new one and never half of either.
    private func saveAtomically(_ hashes: Set<String>) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporaryURL = directory.appendingPathComponent("favorites.\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).tmp")
        defer { try? FileManager.default.removeItem(at: temporaryURL) }

        // Hashes are hex, so nothing here needs JSON escaping. Same compact shape as `JsonSerializer`.
        let items = hashes.sorted().map { "\"\($0)\"" }.joined(separator: ",")
        try Data("{\"favorites\":[\(items)]}".utf8).write(to: temporaryURL)
        if rename(temporaryURL.path, fileURL.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    // MARK: - Lock

    /// The named mutex of the Windows app: an exclusive `flock` on `favorites.lock` beside the
    /// favorites file, polled for up to `lockWaitSeconds`. Returns nil when the wait runs out.
    private func withExclusiveLock<T>(_ body: () throws -> T) throws -> T? {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(directory.appendingPathComponent("favorites.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }

        let deadline = Date().addingTimeInterval(lockWaitSeconds)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if Date() >= deadline { return nil }
            usleep(10_000)
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}

/// .NET culture-free text rules that differ from Swift's defaults.
enum InvariantText {
    /// .NET `ToUpperInvariant`: each character maps to one character. Swift's `uppercased()`
    /// uses full mappings (`ß` becomes `SS`, `ﬁ` becomes `FI`), which would give another favorite
    /// hash than Windows for the same channel name. A character with no single-character
    /// upper-case form (`ß`) stays as it is, and `ı` (dotless i) stays too, as in .NET.
    static func uppercased(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            result.append(upper(scalar))
        }
        return String(result)
    }

    private static func upper(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        if scalar.value < 0x80 {
            return (scalar.value >= 0x61 && scalar.value <= 0x7A) ? Unicode.Scalar(scalar.value - 0x20)! : scalar
        }
        if scalar.value == 0x0131 { return scalar }
        let full = scalar.properties.uppercaseMapping.unicodeScalars
        if full.count == 1, let only = full.first { return only }
        // Greek letters with iota subscript have a full mapping of two letters but a one-letter
        // simple mapping, which is their title-case form.
        let title = scalar.properties.titlecaseMapping.unicodeScalars
        if title.count == 1, let only = title.first { return only }
        return scalar
    }

    /// .NET `string.Equals(a, b, StringComparison.OrdinalIgnoreCase)`.
    static func equalsIgnoringCase(_ left: String, _ right: String) -> Bool {
        uppercased(left) == uppercased(right)
    }
}
