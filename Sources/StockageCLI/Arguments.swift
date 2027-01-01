import Foundation
import StockageCore

struct UsageError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// The command line, parsed and validated before anything runs.
enum Command: Equatable {
    case help
    case mcp
    case status
    case scan(path: String, depth: Int)
    case large(path: String, minSize: Int64, kind: FileKindFilter, name: String?)
    case cleanupList(category: String?, risk: CleanupRisk?)
}

struct Arguments: Equatable {
    var command: Command
    var json = false
    /// Rows shown per list; what is left out is always counted in the output.
    var limit = 20

    static let kinds: [(String, FileKindFilter)] = [
        ("video", .video), ("installer", .installer), ("archive", .archive), ("media", .media), ("other", .other),
    ]
    static let risks: [(String, CleanupRisk)] = [("safe", .safe), ("review", .review)]

    static func parse(_ raw: [String]) throws -> Arguments {
        if raw.isEmpty || raw == ["help"] || raw.contains("--help") || raw.contains("-h") {
            return Arguments(command: .help)
        }

        var words: [String] = []
        var options: [String: String] = [:]
        var json = false
        var onlyWords = false
        var index = 0
        while index < raw.count {
            let argument = raw[index]
            index += 1
            if onlyWords || !argument.hasPrefix("-") {
                words.append(argument)
            } else if argument == "--" {
                onlyWords = true
            } else if argument == "--json" {
                json = true
            } else {
                // --option value or --option=value
                let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                if parts.count == 2 {
                    options[parts[0]] = parts[1]
                } else {
                    guard index < raw.count, !raw[index].hasPrefix("--") else {
                        throw UsageError(message: "Valeur manquante après \(argument).")
                    }
                    options[argument] = raw[index]
                    index += 1
                }
            }
        }

        func take(_ name: String) -> String? { options.removeValue(forKey: name) }
        func number(_ name: String, default fallback: Int) throws -> Int {
            guard let text = take(name) else { return fallback }
            guard let value = Int(text), value > 0 else {
                throw UsageError(message: "\(name) attend un nombre entier positif, pas « \(text) ».")
            }
            return value
        }
        func choice<T>(_ name: String, _ values: [(String, T)]) throws -> T? {
            guard let text = take(name) else { return nil }
            guard let match = values.first(where: { $0.0 == text }) else {
                throw UsageError(message: "\(name) attend : \(values.map(\.0).joined(separator: ", ")).")
            }
            return match.1
        }

        let limit = try number("--limit", default: 20)
        guard !words.isEmpty else { throw UsageError(message: "Il manque une commande.") }
        let verb = words.removeFirst()
        let command: Command
        switch verb {
        case "mcp":
            command = .mcp
        case "status":
            command = .status
        case "scan":
            command = .scan(path: words.isEmpty ? "~" : words.removeFirst(), depth: try number("--depth", default: 1))
        case "large":
            var minSize: Int64 = 100_000_000
            if let text = take("--min") {
                guard let value = size(text) else {
                    throw UsageError(message: "--min attend une taille comme 500M ou 1G, pas « \(text) ».")
                }
                minSize = value
            }
            // An empty name means no filter: no file name contains an empty text.
            let name = take("--name").flatMap { $0.isEmpty ? nil : $0 }
            command = .large(path: words.isEmpty ? "~" : words.removeFirst(), minSize: minSize,
                             kind: try choice("--type", kinds) ?? .all, name: name)
        case "cleanup":
            guard words.first == "list" else {
                throw UsageError(message: "Seule la commande « cleanup list » existe : le nettoyage se fait dans l'app.")
            }
            words.removeFirst()
            let category = try choice("--category", CleanupCatalog.all.map { ($0.id, $0.id) })
            command = .cleanupList(category: category, risk: try choice("--risk", risks))
        default:
            throw UsageError(message: "Commande inconnue : « \(verb) ».")
        }
        if let extra = words.first { throw UsageError(message: "Argument en trop : « \(extra) ».") }
        if let unknown = options.keys.sorted().first { throw UsageError(message: "Option inconnue pour \(verb) : \(unknown).") }
        return Arguments(command: command, json: json, limit: limit)
    }

    /// "500M", "1.5G", "1Go", "2000000" — decimal units, like the Finder.
    static func size(_ text: String) -> Int64? {
        guard let match = text.wholeMatch(of: #/([0-9]+(?:[.,][0-9]+)?)\s*([kKmMgGtT]?)[bBoO]?/#),
              let value = Double(match.1.replacingOccurrences(of: ",", with: ".")) else { return nil }
        let units = ["": 1.0, "K": 1e3, "M": 1e6, "G": 1e9, "T": 1e12]
        let bytes = value * units[match.2.uppercased(), default: 1]
        return bytes >= 1 && bytes < 1e18 ? Int64(bytes) : nil
    }

    static var help: String {
        """
        stockage — analyse l'espace disque, en lecture seule : cette commande ne supprime rien.

        Utilisation :
          stockage status                       espace utilisé et disponible
          stockage scan [dossier]               tailles des sous-dossiers (par défaut : ~)
              --depth <n>                       niveaux affichés (1)
          stockage large [dossier]              gros fichiers (par défaut : ~)
              --min <taille>                    taille minimale : 500M, 1G… (100M)
              --type <type>                     \(kinds.map(\.0).joined(separator: ", "))
              --name <texte>                    filtre sur le nom
          stockage cleanup list                 éléments que l'app propose de nettoyer
              --risk <niveau>                   safe (sans risque) ou review (à vérifier)
              --category <id>                   une seule catégorie, plus rapide
          stockage mcp                          serveur MCP (stdio) pour les agents

        Pour toutes les commandes, sauf mcp :
          --json                                sortie JSON : tailles en octets, dates ISO 8601
          --limit <n>                           lignes par liste (20) ; le reste est compté
          --help                                cette aide

        Catégories : \(CleanupCatalog.all.map(\.id).joined(separator: ", "))

        Sans l'accès complet au disque, accordé au terminal ou à l'app qui lance la commande,
        les données protégées des apps sont ignorées ; la sortie le signale.

        Pour les agents IA : \(MCPServer.chartAdvice)
        """
    }
}
