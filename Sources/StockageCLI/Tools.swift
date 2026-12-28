import Foundation
import StockageCore

/// The MCP tools. Each one is a command: its arguments go through the same parser.
struct Tool {
    let name: String
    let title: String
    let description: String
    let words: [String]
    let properties: [String: JSONValue]

    static let all: [Tool] = [
        Tool(name: "status", title: "État du disque",
             description: "Espace total, utilisé et disponible (available, le chiffre du Finder) du disque de démarrage. "
                + "available comprend free, déjà vide, et purgeable, que macOS libère au besoin. Immédiat.",
             words: ["status"], properties: [:]),
        Tool(name: "scan", title: "Tailles des dossiers",
             description: "Taille réelle sur le disque d'un dossier et de ses sous-dossiers, du plus gros au plus petit. "
                + "Tout le dossier personnel prend environ une minute, puis ses sous-dossiers répondent aussitôt.",
             words: ["scan"], properties: ["path": path, "limit": limit, "refresh": refresh, "depth": [
                "type": "integer", "minimum": 1, "default": 1, "description": "Niveaux de sous-dossiers à détailler.",
             ]]),
        Tool(name: "large", title: "Gros fichiers",
             description: "Fichiers les plus lourds d'un dossier, tous niveaux confondus. Réutilise l'analyse de scan.",
             words: ["large"], properties: ["path": path, "limit": limit, "refresh": refresh,
                "min": ["type": "string", "default": "100M", "description": "Taille minimale, par exemple 500M ou 1G."],
                "type": ["type": "string", "enum": names(Arguments.kinds), "description": "Type de fichier ; tous par défaut."],
                "name": ["type": "string", "description": "Texte contenu dans le nom du fichier."],
             ]),
        Tool(name: "cleanup_list", title: "Éléments à nettoyer",
             description: "Éléments que l'app Stockage propose de nettoyer (caches, simulateurs, archives…), par catégorie. "
                + "Ne supprime rien. risk « safe » : recréé au besoin ; « review » : à faire vérifier par l'utilisateur.",
             words: ["cleanup", "list"], properties: ["limit": limit, "refresh": refresh,
                "risk": ["type": "string", "enum": names(Arguments.risks), "description": "Un seul niveau de risque."],
                "category": ["type": "string", "enum": .array(CleanupCatalog.all.map { .string($0.id) }),
                             "description": "Une seule catégorie, plus rapide."],
             ]),
    ]

    private static let path: JSONValue = [
        "type": "string", "default": "~", "description": "Dossier, en chemin absolu ou commençant par ~.",
    ]
    private static let limit: JSONValue = [
        "type": "integer", "minimum": 1, "default": 20, "description": "Lignes par liste ; le reste est compté dans omittedCount.",
    ]
    private static let refresh: JSONValue = [
        "type": "boolean", "default": false,
        "description": "Refaire l'analyse au lieu de réutiliser celle des 15 dernières minutes (voir analyzedAt).",
    ]
    private static func names<T>(_ values: [(String, T)]) -> JSONValue { .array(values.map { .string($0.0) }) }

    var declaration: JSONValue {
        [
            "name": .string(name), "title": .string(title), "description": .string(description),
            "inputSchema": ["type": "object", "properties": .object(properties), "additionalProperties": false],
            "annotations": ["readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
        ]
    }

    func parse(_ arguments: [String: JSONValue]) throws -> (Arguments, refresh: Bool) {
        var options: [String] = []
        var path: [String] = []
        var refresh = false
        for (key, value) in arguments.sorted(by: { $0.key < $1.key }) where value != .null {
            guard let expected = properties[key]?["type"]?.string else {
                throw UsageError(message: "Argument inconnu pour \(name) : \(key).")
            }
            switch (expected, value) {
            case ("boolean", .bool(let flag)): refresh = flag
            case ("integer", .int(let number)): options.append("--\(key)=\(number)")
            case ("string", .string(let text)) where key == "path": path = ["--", text]
            case ("string", .string(let text)): options.append("--\(key)=\(text)")
            default: throw UsageError(message: "\(key) attend une valeur de type \(expected).")
            }
        }
        return (try Arguments.parse(words + options + path), refresh)
    }
}
