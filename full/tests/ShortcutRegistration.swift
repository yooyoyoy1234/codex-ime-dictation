// Build with RightHandShortcut.swift and SystemHotKeys.swift. Run from a logged-in
// Mac test session. Two processes briefly register Control-Command-Shift-F11/F12.
import AppKit
import Carbon

@main enum ShortcutRegistrationTest {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let first = RelayBindings(original: 11, speech: 0, screen: 0, external: 0, mainKeys: [0:103])
        let second = RelayBindings(original: 11, speech: 0, screen: 0, external: 0, mainKeys: [0:111])
        let registry = SystemHotKeys()
        defer { registry.stop() }
        if CommandLine.arguments.last == "--occupy" {
            precondition(registry.replace(with: second).isEmpty)
            FileHandle.standardOutput.write(Data([1]))
            _ = FileHandle.standardInput.readData(ofLength: 1)
            return
        }
        let peer = Process()
        let input = Pipe(), output = Pipe()
        peer.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        peer.arguments = ["--occupy"]
        peer.standardInput = input
        peer.standardOutput = output
        try peer.run()
        precondition(output.fileHandleForReading.readData(ofLength: 1) == Data([1]))
        precondition(registry.replace(with: first).isEmpty)
        precondition(registry.replace(with: second) == [0])
        let other = SystemHotKeys()
        precondition(other.replace(with: first) == [0], "Old binding was lost")
        input.fileHandleForWriting.closeFile()
        peer.waitUntilExit()
        precondition(peer.terminationStatus == 0)
        precondition(registry.replace(with: second).isEmpty)
        precondition(other.replace(with: first).isEmpty)
        other.stop()
        print("PASS competing process, atomic rollback, retry after release")
    }
}
