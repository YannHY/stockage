import Foundation
import StockageCore

/// Results go to stdout, everything else to stderr.
/// Exit codes: 0 success, 1 failure, 64 wrong usage (EX_USAGE).
@main
struct StockageCommand {
    static func main() async {
        DiskScanner.disableDatalessMaterialization()
        do {
            let arguments = try Arguments.parse(Array(CommandLine.arguments.dropFirst()))
            switch arguments.command {
            case .help: print(Arguments.help)
            case .mcp: MCPServer().serve()
            default:
                let report = try await Analyzer().run(arguments.command, limit: arguments.limit)
                print(arguments.json ? try json(report, pretty: true) : report.text)
            }
        } catch let error as UsageError {
            fail("\(error.message)\nAide : stockage --help", code: EX_USAGE)
        } catch {
            fail(error.localizedDescription, code: 1)
        }
    }

    private static func fail(_ message: String, code: Int32) -> Never {
        FileHandle.standardError.write(Data("stockage : \(message)\n".utf8))
        exit(code)
    }

    static func json(_ report: any Report, pretty: Bool) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { encoder.outputFormatting.insert(.prettyPrinted) }
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(report), as: UTF8.self)
    }
}
