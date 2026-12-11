import Foundation

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let testDir = root.appendingPathComponent("Tests/UserDefaultCache")
let wrapper = root.appendingPathComponent("Sources/EeveeSpotify/Shared/Models/UserDefaultPropertyWrapper.swift")
let runner = testDir.appendingPathComponent("runner.swift")

let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("userdefault-cache-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temporary) }

let binary = temporary.appendingPathComponent("runner")

func run(_ executable: String, _ arguments: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    try! process.run()
    process.waitUntilExit()
    precondition(process.terminationStatus == 0, "Command failed (\(executable) \(arguments.joined(separator: " ")))")
}

run("/usr/bin/xcrun", ["swiftc", "-O", wrapper.path, runner.path, "-o", binary.path])
run(binary.path, [])
