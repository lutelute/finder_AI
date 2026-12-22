import AppKit
import FinderAICore
@testable import FinderAIApp
import Foundation
import Testing

@MainActor
private final class StubSession: ManagedTerminalSession {
    let id = UUID()
    let key: TerminalSessionKey
    let directoryURL: URL
    let kind: TerminalSessionKind
    let contentView = NSView()
    var isRunning = true
    let persistence: TerminalSessionPersistence?
    var onChange: (() -> Void)?

    init(folder: URL, kind: TerminalSessionKind, persistence: TerminalSessionPersistence?) {
        directoryURL = folder
        self.kind = kind
        self.persistence = persistence
        key = TerminalSessionKey(directoryURL: folder, kind: kind)
    }

    func terminate() { isRunning = false }
    func transcriptData() -> Data? { nil }
}

@MainActor
private struct StubBuilder: TerminalSessionBuilding {
    func makeSession(
        directoryURL: URL, kind: TerminalSessionKind, executableURL: URL?,
        persistence: TerminalSessionPersistence?, resumesConversation: ConversationResume?, role: String?
    ) throws -> any ManagedTerminalSession {
        StubSession(folder: directoryURL, kind: kind, persistence: persistence)
    }
}

private struct StubLocator: CommandLocating {
    func locate(command: String) -> URL? { URL(fileURLWithPath: "/usr/bin/true") }
}

private struct StubTmux: TmuxControlling {
    let sessions: [TmuxSessionInfo]
    func sessionSnapshot(tmuxExecutableURL: URL) async -> TmuxSessionSnapshot {
        TmuxSessionSnapshot(sessions: sessions, isAuthoritative: true)
    }
    func killSession(named name: String, tmuxExecutableURL: URL) async {}
}

@MainActor
@Suite("Live state for AI")
struct LiveStatePublisherTests {
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test("windows are tied to the tmux sessions of their folder, attached or left over")
    func builder() async throws {
        let suite = "live-state-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = WorkspacePreferences(defaults: defaults)
        preferences.persistentSessions = true
        let work = URL(fileURLWithPath: "/work/a", isDirectory: true)
        let other = URL(fileURLWithPath: "/work/b", isDirectory: true)
        let leftover = TmuxSessionInfo(
            name: "finderai-codex-0123456789ab", workingDirectoryPath: "/work/b", isAttached: false
        )
        let manager = TerminalSessionManager(
            builder: StubBuilder(), commandLocator: StubLocator(), preferences: preferences,
            tmuxController: StubTmux(sessions: [leftover])
        )
        await waitUntil { !manager.persistentSessions.isEmpty }
        let claude = try manager.create(kind: .claude, directoryURL: work)
        manager.renameSession(claude, to: "査読")

        let files = (0..<60).map { work.appendingPathComponent("\($0).txt") }
        let state = LiveStateBuilder.state(
            windows: [
                .init(number: 1, folder: work, isFrontmost: true, selection: files, shownSession: claude),
                .init(number: 4, folder: other)
            ],
            sessionManager: manager, appVersion: "1.46.0", allowsSessionControl: true
        )
        let name = TmuxSessionNaming.sessionName(for: claude.key)
        #expect(state.windows[0].linkedSessionIDs == [name])
        #expect(state.windows[0].selection.count == FinderAILiveState.selectionLimit)
        #expect(state.windows[0].selectionCount == 60)
        #expect(state.windows[1].folderSessionIDs == [leftover.name])
        #expect(state.session(id: name)?.name == "査読")
        #expect(state.session(id: name)?.tmuxSession == name)
        #expect(state.session(id: leftover.name)?.isAttached == false)
    }

    @Test("the file follows changes, disappears when turned off, and stays gone after quitting")
    func publishing() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-state-\(UUID().uuidString)/state.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var version: String? = "1"
        let publisher = LiveStatePublisher(fileURL: file, delay: .milliseconds(1)) {
            version.map {
                FinderAILiveState(
                    processID: 1, appVersion: $0, allowsSessionControl: false, windows: [], sessions: []
                )
            }
        }
        func written() -> String? { FinderAILiveStateStore.read(from: file)?.appVersion }
        publisher.setNeedsUpdate()
        await waitUntil { written() == "1" }
        #expect(written() == "1")
        version = "2"
        publisher.setNeedsUpdate()
        await waitUntil { written() == "2" }
        #expect(written() == "2")
        version = nil
        publisher.setNeedsUpdate()
        await waitUntil { written() == nil }
        #expect(written() == nil)

        version = "3"
        publisher.setNeedsUpdate()
        await waitUntil { written() == "3" }
        publisher.stop()
        publisher.setNeedsUpdate()
        try await Task.sleep(for: .milliseconds(50))
        #expect(written() == nil)
    }

    @Test("sharing windows is on by default; letting an AI into sessions is not")
    func defaults() throws {
        let suite = "live-state-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = WorkspacePreferences(defaults: defaults)
        #expect(preferences.publishesLiveState)
        #expect(!preferences.allowsSessionControl)
        preferences.publishesLiveState = false
        #expect(!preferences.publishesLiveState)
    }

    @Test("the registration command quotes a bundle path with spaces")
    func registration() {
        let bundle = URL(fileURLWithPath: "/Applications/My Apps/FinderAI.app", isDirectory: true)
        #expect(
            SettingsWindowController.registrationCommand(for: .claude, bundleURL: bundle)
                == "claude mcp add --scope user finderai -- '/Applications/My Apps/FinderAI.app/Contents/MacOS/finderai-mcp'"
        )
    }
}
