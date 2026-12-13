import Foundation

@main
struct FileOfferFixture {
    static func main() throws {
        let path = "win/dist/DeskBridgeWin-Setup-1.6.2.exe"
        let source = URL(fileURLWithPath: path)
        let real = FileManager.default.fileExists(atPath: source.path)
        let bytes = real ? try Data(contentsOf: source) : Data(repeating: 167, count: 4786176)
        let name = real ? source.lastPathComponent : "回归测试.bin"
        let offer = try FileOffer(name: name, size: Int64(bytes.count))
        let other = try FileOffer(name: name, size: Int64(bytes.count))
        precondition(offer.ticket != other.ticket && offer.ticket.count == 16)
        let out = URL(fileURLWithPath: CommandLine.arguments[1])
        try (offer.frame + offer.header + bytes).write(to: out)
        try bytes.write(to: out.appendingPathExtension("reference"))
        print("PASS Swift file offer with unique tickets", name, bytes.count, "bytes")
    }
}
