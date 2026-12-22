import FinderAIBridge
import Foundation

// アプリの中（Contents/MacOS）から起こされたときは、アプリの版を名乗る。
let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
let server = MCPServer(service: .live(), version: version)

while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty, let response = server.respond(to: line) else { continue }
    FileHandle.standardOutput.write(Data((response + "\n").utf8))
}
