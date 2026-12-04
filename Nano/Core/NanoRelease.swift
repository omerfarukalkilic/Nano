import AppKit
import Foundation
import Security
import ServiceManagement

/// The running build, for the About card, bug reports, and update checks.
enum NanoAppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    /// "macOS 26.1 (25B78)".
    static var macOSVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let number = "\(version.majorVersion).\(version.minorVersion)"
            + (version.patchVersion > 0 ? ".\(version.patchVersion)" : "")
        var size = 0
        sysctlbyname("kern.osversion", nil, &size, nil, 0)
        var buffer = [UInt8](repeating: 0, count: max(size, 1))
        sysctlbyname("kern.osversion", &buffer, &size, nil, 0)
        let build = String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        return build.isEmpty ? "macOS \(number)" : "macOS \(number) (\(build))"
    }
}

enum NanoLinks {
    /// This fork: its releases are the updates, and its issues the bug
    /// reports. An update from the original would replace the fork's
    /// features with the original's.
    static let repository = "omerfarukalkilic/Nano"
    /// Where Nano comes from: stars go to the original.
    static let upstreamRepository = "valenxi0/Nano"

    /// One-time tips to Nano's original author. Optional; nothing in Nano is
    /// unlocked by them.
    static let tip = URL(string: "https://ko-fi.com/valenxi")!
    static let sourceCode = URL(string: "https://github.com/\(upstreamRepository)")!
    static let otherProjects = URL(string: "https://github.com/valenxi0?tab=repositories")!
    /// The fork's releases, which the update checker also reads. The
    /// original's changelog would list the original's versions.
    static let changelog = URL(string: "https://github.com/\(repository)/releases")!

    /// What the update checker reads: the newest published release, skipping
    /// drafts and prereleases. See `NanoUpdateChecker.Feed`.
    static let updateFeed = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!

    /// The bug form, with the version fields already filled in. Issue forms
    /// take a field's value from a query item named after its `id`.
    static var reportBug: URL {
        newIssue(template: "bug_report.yml", fields: [
            "version": "\(NanoAppInfo.version) (\(NanoAppInfo.build))",
            "macos-version": NanoAppInfo.macOSVersion,
        ])
    }

    static var requestFeature: URL {
        newIssue(template: "feature_request.yml", fields: [:])
    }

    private static func newIssue(template: String, fields: [String: String]) -> URL {
        var components = URLComponents(string: "https://github.com/\(repository)/issues/new")!
        components.queryItems = [URLQueryItem(name: "template", value: template)]
            + fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return components.url!
    }
}

/// Opening Nano at login. The system's login-item record is the only source
/// of truth, so nothing is mirrored into Nano's own settings.
@MainActor
final class NanoLoginItem: ObservableObject {
    @Published private(set) var status: SMAppService.Status = SMAppService.mainApp.status
    @Published private(set) var errorMessage: String?

    var isEnabled: Bool { status == .enabled }

    /// Registered, but the user switched Nano off under Login Items.
    var needsApproval: Bool { status == .requiresApproval }

    func refresh() {
        status = SMAppService.mainApp.status
    }

    func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        refresh()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

struct NanoUpdate: Equatable, Codable, Sendable {
    let version: String
    let downloadURL: URL
    let pageURL: URL
    let notes: String?
    /// The DMG's size in bytes, from the release asset.
    var downloadSize: Int64? = nil

    /// The first line of the release notes that says something: headings and
    /// list markers are skipped, so "## What's new\n- Faster tray" gives
    /// "Faster tray".
    var summary: String? {
        notes?.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") }
            .map { String($0.drop { "-*• ".contains($0) }) }
    }

    /// One heading of the release notes and its bullets, shortened.
    struct ChangelogSection: Equatable, Sendable {
        let heading: String
        let items: [String]

        /// "### New" reads as "New features" on the update card.
        var title: String {
            switch heading.lowercased() {
            case "new": "New features"
            case "changed": "Changes and fixes"
            case "fixed", "fixes", "bug fixes": "Bug fixes"
            default: heading
            }
        }
    }

    /// The changelog's short version, section by section: each bullet's bold
    /// title, else its first sentence. Reads the layout RELEASE_PROCESS.md
    /// asks for and stops at the "Install" heading.
    var changelog: [ChangelogSection] {
        guard let notes else { return [] }
        var sections: [ChangelogSection] = []
        var heading: String?
        var items: [String] = []
        func close() {
            if let heading, !items.isEmpty { sections.append(ChangelogSection(heading: heading, items: items)) }
            items = []
        }
        for raw in notes.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                close()
                let title = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                if title.lowercased().hasPrefix("install") { break }
                heading = title
                continue
            }
            guard heading != nil, line.hasPrefix("- ") || line.hasPrefix("* ") else { continue }
            let item = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            let text: Substring
            if item.hasPrefix("**"), let end = item.dropFirst(2).range(of: "**") {
                text = item[item.index(item.startIndex, offsetBy: 2)..<end.lowerBound]
            } else if let stop = item.range(of: ". ") {
                text = item[..<stop.lowerBound]
            } else {
                text = item[...]
            }
            let plain = (try? AttributedString(
                markdown: String(text),
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            )).map { String($0.characters) } ?? String(text)
            var highlight = plain.trimmingCharacters(in: .whitespaces)
            while highlight.hasSuffix(".") { highlight.removeLast() }
            if !highlight.isEmpty { items.append(highlight) }
        }
        close()
        return sections
    }

    static let preview = NanoUpdate(
        version: "1.0.1",
        downloadURL: URL(string: "https://github.com/valenxi0/Nano/releases/download/v1.0.1/Nano-1.0.1.dmg")!,
        pageURL: URL(string: "https://github.com/valenxi0/Nano/releases/tag/v1.0.1")!,
        notes: """
        Nano 1.0.1 makes the tray faster and the Mixer quieter.

        ### New
        - **Faster tray.** Files appear the moment you drop them.
        - **A quieter Mixer.** Per-app volume remembers where you left it.
        - **Search Quill history.** Find any transcript from the last day.

        ### Changed
        - The island opens straight out of the notch. It no longer fades in.
        - `Esc` closes every card.
        - Long questions show in full on their card.

        ### Install

        Download `Nano-1.0.1.dmg`, open it, and drag Nano into Applications.
        """,
        downloadSize: 12_400_000
    )
}

@MainActor
final class NanoUpdateChecker: ObservableObject {
    enum Status: Equatable {
        case idle
        case checking
        case current(checkedAt: Date)
        case noReleases(checkedAt: Date)
        case available(NanoUpdate)
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    /// True from the click on Update until Nano quits for the swap.
    @Published private(set) var isInstalling = false
    /// Why the last in-place update didn't happen; the browser download
    /// was offered instead.
    @Published private(set) var installError: String?

    private let settings: NanoSettings
    private let defaults: UserDefaults
    private let session: URLSession
    private var timer: Timer?
    private var task: Task<Void, Never>?

    /// Automatic checks run at most this often.
    static let interval: TimeInterval = 24 * 60 * 60
    private static let lastCheckedKey = "updates.lastCheckedAt"
    private static let pendingKey = "updates.pending"

    /// A found update is kept, so the menu item, banner, and sidebar dot come
    /// back after a restart. It goes once this version is the one running.
    init(settings: NanoSettings, defaults: UserDefaults = .standard, session: URLSession = .shared) {
        self.settings = settings
        self.defaults = defaults
        self.session = session
        if let data = defaults.data(forKey: Self.pendingKey),
           let update = try? JSONDecoder().decode(NanoUpdate.self, from: data),
           Self.isVersion(update.version, newerThan: NanoAppInfo.version) {
            status = .available(update)
        } else {
            defaults.removeObject(forKey: Self.pendingKey)
        }
    }

    private func remember(_ update: NanoUpdate?) {
        if let update, let data = try? JSONEncoder().encode(update) {
            defaults.set(data, forKey: Self.pendingKey)
        } else {
            defaults.removeObject(forKey: Self.pendingKey)
        }
    }

    var available: NanoUpdate? {
        if case let .available(update) = status { return update }
        return nil
    }

    var lastCheckedAt: Date? {
        defaults.object(forKey: Self.lastCheckedKey) as? Date
    }

    /// Checks now if the last automatic check is a day old, then re-evaluates
    /// every few hours for Macs that stay awake for days.
    func start() {
        if let result = NanoSelfUpdate.takeLastResult(), result != "ok" {
            installError = String(localized: "The last update didn't install (\(result)). Download it instead.")
        }
        checkIfDue()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 6 * 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
        timer.tolerance = 30 * 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func checkIfDue() {
        guard settings.checksForUpdates else { return }
        if let lastCheckedAt, Date().timeIntervalSince(lastCheckedAt) < Self.interval { return }
        checkNow()
    }

    func checkNow() {
        guard status != .checking else { return }
        status = .checking
        task = Task { [weak self] in
            guard let self else { return }
            let result = await Self.fetchLatest(from: NanoLinks.updateFeed, session: session)
            // Only an answer counts as a check. After a failure the time stays
            // as it was, so the next tick tries again.
            switch result {
            case let .success(update?):
                defaults.set(Date(), forKey: Self.lastCheckedKey)
                let newer = Self.isVersion(update.version, newerThan: NanoAppInfo.version)
                remember(newer ? update : nil)
                status = newer ? .available(update) : .current(checkedAt: Date())
            case .success(nil):
                defaults.set(Date(), forKey: Self.lastCheckedKey)
                remember(nil)
                status = .noReleases(checkedAt: Date())
            case let .failure(message):
                status = .failed(message)
            }
        }
    }

    /// A zipped release replaces this app in place when it can; a disk
    /// image, or an app Nano can't replace, opens in the browser.
    var installsInPlace: Bool {
        guard let update = available, installError == nil else { return false }
        return update.downloadURL.pathExtension.lowercased() == "zip" && NanoSelfUpdate.canReplace()
    }

    func download() {
        guard let update = available, Self.isSecure(update.downloadURL) else { return }
        guard installsInPlace else {
            NSWorkspace.shared.open(update.downloadURL)
            return
        }
        guard !isInstalling else { return }
        isInstalling = true
        installError = nil
        let session = session
        Task { [weak self] in
            do {
                try await NanoSelfUpdate.prepare(update, session: session)
                NSApp.terminate(nil)
            } catch {
                guard let self else { return }
                isInstalling = false
                installError = error.localizedDescription
                NSWorkspace.shared.open(update.downloadURL)
            }
        }
    }

    func openChangelog() {
        NSWorkspace.shared.open(NanoLinks.changelog)
    }

    /// The feed is only trusted to send the browser to an https address.
    nonisolated static func isSecure(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https"
    }

    /// Compares dotted numbers, ignoring a leading "v": 0.10.0 is newer than 0.9.2.
    /// A prerelease comes before its release, so 1.0.0-beta.1 is not newer
    /// than 1.0.0. Build metadata after "+" is ignored.
    nonisolated static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        func parts(_ version: String) -> (numbers: [Int], prerelease: [String]) {
            let trimmed = String(version.trimmingCharacters(in: .whitespaces).drop { $0 == "v" || $0 == "V" })
            let withoutBuild = trimmed.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
                .first.map(String.init) ?? ""
            let pieces = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                .map(String.init)
            let numbers = (pieces.first ?? "").split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
            let prerelease = pieces.count > 1 ? pieces[1].split(separator: ".").map(String.init) : []
            return (numbers, prerelease)
        }
        let lhs = parts(candidate)
        let rhs = parts(current)
        for index in 0..<max(lhs.numbers.count, rhs.numbers.count) {
            let left = index < lhs.numbers.count ? lhs.numbers[index] : 0
            let right = index < rhs.numbers.count ? rhs.numbers[index] : 0
            if left != right { return left > right }
        }
        // Same numbers. A release beats a prerelease of itself.
        if lhs.prerelease.isEmpty || rhs.prerelease.isEmpty {
            return lhs.prerelease.isEmpty && !rhs.prerelease.isEmpty
        }
        for index in 0..<max(lhs.prerelease.count, rhs.prerelease.count) {
            guard index < lhs.prerelease.count else { return false }
            guard index < rhs.prerelease.count else { return true }
            let left = lhs.prerelease[index]
            let right = rhs.prerelease[index]
            if left == right { continue }
            switch (Int(left), Int(right)) {
            case let (leftNumber?, rightNumber?): return leftNumber > rightNumber
            case (_?, nil): return false
            case (nil, _?): return true
            case (nil, nil): return left > right
            }
        }
        return false
    }

    struct Feed: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: URL
            let size: Int64?

            enum CodingKeys: String, CodingKey {
                case name, size
                case browserDownloadURL = "browser_download_url"
            }
        }

        let tagName: String
        let htmlURL: URL
        let body: String?
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case body
            case assets
        }

        /// A disk image, else a zipped app: the fork ships zips.
        var dmg: Asset? {
            assets.first { $0.name.lowercased().hasSuffix(".dmg") }
                ?? assets.first { $0.name.lowercased().hasSuffix(".zip") }
        }
    }

    private enum FetchResult: Sendable {
        case success(NanoUpdate?)
        case failure(String)
    }

    /// A 404 means no release is published yet (or the repository is private).
    private nonisolated static func fetchLatest(from url: URL, session: URLSession) async -> FetchResult {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Nano/\(NanoAppInfo.version)", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        do {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 { return .success(nil) }
            guard code == 200 else { return .failure(String(localized: "The update server answered \(code)")) }
            let feed = try JSONDecoder().decode(Feed.self, from: data)
            let download = feed.dmg?.browserDownloadURL ?? feed.htmlURL
            guard isSecure(download), isSecure(feed.htmlURL) else {
                return .failure(String(localized: "The update information couldn't be read"))
            }
            let notes = feed.body?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .success(NanoUpdate(
                version: feed.tagName.drop { $0 == "v" || $0 == "V" }.description,
                downloadURL: download,
                pageURL: feed.htmlURL,
                notes: notes?.isEmpty == false ? notes : nil,
                downloadSize: feed.dmg?.size
            ))
        } catch is DecodingError {
            return .failure(String(localized: "The update information couldn't be read"))
        } catch {
            return .failure(String(localized: "Couldn't reach GitHub"))
        }
    }
}

/// Installs a zipped release over the running app: download it, check that
/// the app inside is signed the way this one is, and swap it in once Nano
/// quits. Anything it can't vouch for is left to the browser download.
enum NanoSelfUpdate {
    enum Failure: LocalizedError, Equatable {
        case download(String)
        case unpack
        case signature
        case mismatch(String)
        case install(String)

        var errorDescription: String? {
            switch self {
            case let .download(reason): String(localized: "The download failed: \(reason)")
            case .unpack: String(localized: "The download isn't a zipped Nano app")
            case .signature: String(localized: "The downloaded app isn't signed like this one")
            case let .mismatch(reason): reason
            case let .install(reason): String(localized: "The update couldn't be installed: \(reason)")
            }
        }
    }

    /// A release asset this size is not Nano.
    static let maximumDownloadSize = 500 * 1024 * 1024

    /// What the swap script writes for the next launch to read.
    static var resultFile: URL {
        cachesFolder.appendingPathComponent("update-result")
    }

    /// The installed app the swap replaced, kept until the next update.
    static var backupFolder: URL {
        cachesFolder.appendingPathComponent("previous", isDirectory: true)
    }

    private static var cachesFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nano", isDirectory: true)
    }

    /// Nano can replace itself only from a folder it may write to, outside
    /// App Translocation, and when it is signed by a team: an ad-hoc build
    /// has no identity a download could prove it shares.
    static func canReplace(_ app: URL = Bundle.main.bundleURL) -> Bool {
        guard app.pathExtension == "app",
              !app.path.contains("/AppTranslocation/"),
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
        else { return false }
        return ownRequirement() != nil
    }

    /// The running app's designated requirement, when it is signed by a team.
    static func ownRequirement() -> SecRequirement? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any],
              info[kSecCodeInfoTeamIdentifier as String] is String
        else { return nil }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    /// Downloads, unpacks and checks the update, then starts the swap. The
    /// caller quits Nano right after; the swap waits for that.
    static func prepare(
        _ update: NanoUpdate,
        session: URLSession = .shared,
        installedApp: URL = Bundle.main.bundleURL
    ) async throws {
        guard let requirement = ownRequirement() else { throw Failure.signature }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("nano-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let zip = try await download(update.downloadURL, into: folder, session: session)
        let app = try unpack(zip, into: folder.appendingPathComponent("app", isDirectory: true))
        try verify(app, requirement: requirement,
                   bundleID: Bundle.main.bundleIdentifier ?? "", version: update.version)
        try startSwap(newApp: app, installedApp: installedApp, waitingFor: getpid(), in: folder)
    }

    static func download(_ url: URL, into folder: URL, session: URLSession) async throws -> URL {
        guard NanoUpdateChecker.isSecure(url) else { throw Failure.download("not https") }
        let downloaded: URL
        let response: URLResponse
        do {
            (downloaded, response) = try await session.download(from: url)
        } catch {
            throw Failure.download(error.localizedDescription)
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Failure.download("HTTP \(code)") }
        let size = (try? FileManager.default.attributesOfItem(atPath: downloaded.path)[.size] as? Int) ?? 0
        guard size > 0, size <= maximumDownloadSize else { throw Failure.download("unexpected size") }
        let zip = folder.appendingPathComponent("update.zip")
        try FileManager.default.moveItem(at: downloaded, to: zip)
        return zip
    }

    /// The zip must hold exactly one app at its top level.
    static func unpack(_ zip: URL, into folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, folder.path]
        ditto.standardOutput = FileHandle.nullDevice
        ditto.standardError = FileHandle.nullDevice
        do {
            try ditto.run()
            ditto.waitUntilExit()
        } catch {
            throw Failure.unpack
        }
        guard ditto.terminationStatus == 0 else { throw Failure.unpack }
        let items = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let apps = items.filter { $0.hasSuffix(".app") }
        guard apps.count == 1, items.allSatisfy({ $0 == apps[0] || $0 == "__MACOSX" }) else { throw Failure.unpack }
        return folder.appendingPathComponent(apps[0], isDirectory: true)
    }

    /// The new app must satisfy this app's designated requirement (same
    /// identifier, same signing team), be valid down to its nested code, and
    /// be the version the feed announced.
    static func verify(_ app: URL, requirement: SecRequirement, bundleID: String, version: String) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw Failure.signature
        }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw Failure.signature
        }
        let info = Bundle(url: app)?.infoDictionary ?? [:]
        guard info["CFBundleIdentifier"] as? String == bundleID else {
            throw Failure.mismatch(String(localized: "The downloaded app isn't Nano"))
        }
        let found = info["CFBundleShortVersionString"] as? String ?? ""
        guard found == version.trimmingCharacters(in: CharacterSet(charactersIn: "vV")) else {
            throw Failure.mismatch(String(localized: "The download is Nano \(found), not \(version)"))
        }
    }

    /// Runs the swap script detached, so it outlives Nano.
    static func startSwap(newApp: URL, installedApp: URL, waitingFor pid: Int32, in folder: URL, reopen: Bool = true) throws {
        let script = folder.appendingPathComponent("swap.sh")
        do {
            try swapScript.write(to: script, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(at: resultFile)
            try FileManager.default.createDirectory(at: cachesFolder, withIntermediateDirectories: true)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [script.path, String(pid), newApp.path, installedApp.path,
                                 backupFolder.path, resultFile.path, reopen ? "1" : "0"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        } catch {
            throw Failure.install(error.localizedDescription)
        }
    }

    /// Waits for Nano to quit, moves the installed app aside, moves the new
    /// one in, and reopens Nano. If the new app can't go in, the old one goes
    /// back. Gives up without touching anything if Nano doesn't quit.
    static let swapScript = #"""
    #!/bin/sh
    pid=$1 new=$2 dest=$3 backup=$4 result=$5 reopen=$6
    waited=0
    while kill -0 "$pid" 2>/dev/null; do
        sleep 0.2
        waited=$((waited + 1))
        if [ "$waited" -ge 150 ]; then printf '%s\n' 'failed: Nano did not quit' > "$result"; exit 1; fi
    done
    rm -rf "$backup" && mkdir -p "$backup"
    old="$backup/$(basename "$dest")"
    if ! mv "$dest" "$old"; then
        printf '%s\n' 'failed: could not move the installed app' > "$result"
    elif ! mv "$new" "$dest"; then
        mv "$old" "$dest"
        printf '%s\n' 'failed: could not move the new app in' > "$result"
    else
        xattr -dr com.apple.quarantine "$dest" 2>/dev/null
        printf '%s\n' ok > "$result"
    fi
    if [ "$reopen" = 1 ]; then open "$dest"; fi
    """#

    /// What the last swap reported, read once on the next launch.
    static func takeLastResult() -> String? {
        guard let text = try? String(contentsOf: resultFile, encoding: .utf8) else { return nil }
        try? FileManager.default.removeItem(at: resultFile)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
