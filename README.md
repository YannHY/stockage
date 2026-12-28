# Stockage

App macOS (SwiftUI) pour comprendre et libérer l'espace disque.

- **Vue d'ensemble** : capacité réelle (utilisé / purgeable / libre) et répartition par grandes familles (apps, documents, développement, iCloud en local, système…).
- **Explorer** : n'importe quel dossier ou disque s'ouvre instantanément ; les tailles arrivent au fur et à mesure (reprises de l'analyse quand elle les connaît). Treemap d'un niveau et liste aux couleurs assorties, précédent/suivant, fil d'Ariane, corbeille (⌘O pour choisir un dossier).
- **Gros fichiers** : tous les fichiers au-delà d'un seuil, filtrables par type, avec suppression.
- **Nettoyage** : caches des apps, des navigateurs et des apps Electron, caches des apps du Mac App Store, journaux et rapports de diagnostic, pièces jointes de Mail de plus de 30 jours, DerivedData, symboles d'appareils, simulateurs, caches npm/pip/SwiftPM/modules Clang…, `brew cleanup --prune=30`, anciennes versions de Claude Code, dépendances et caches de build des projets (y compris les worktrees des agents), archives Xcode, Docker (cache de build de plus de 7 jours et images sans étiquette), installeurs et firmwares, téléchargements inachevés ou anciens, sauvegardes iPhone, instantanés Time Machine, corbeille. Chaque catégorie est marquée « Sans risque » ou « À vérifier » ; seules les premières sont présélectionnées, et jamais les caches d'une app ouverte.

Rien n'est supprimé sans confirmation, et par défaut tout passe par la corbeille.

## Construire

```sh
./scripts/build-app.sh            # → build/Stockage.app
./scripts/build-app.sh --install  # copie aussi dans /Applications
swift test
```

Le script signe avec le premier certificat « Apple Development » trouvé (ou `SIGN_IDENTITY=…`), pour que l'accès complet au disque reste accordé d'une compilation à l'autre. Sans certificat, la signature est ad hoc et l'accès est à redonner après chaque build.

## Ligne de commande

L'app contient un outil `stockage`, prévu pour les scripts et les agents. Il est **en lecture seule** : le code de suppression n'est pas dans le binaire. Pour l'avoir dans le terminal (`~/.local/bin` doit être dans le `PATH`) :

```sh
ln -s /Applications/Stockage.app/Contents/Helpers/stockage ~/.local/bin/stockage
```

```sh
stockage status                                 # espace utilisé, purgeable, libre
stockage scan ~/Library --depth 2               # tailles des sous-dossiers
stockage large ~ --min 1G --type video          # gros fichiers
stockage cleanup list --risk safe               # ce que l'app propose de nettoyer
```

- `--json` : tailles en octets, dates ISO 8601, valeurs inconnues absentes. Les listes sont coupées à `--limit` (20) et le reste est toujours compté (`omittedCount`, `omittedSize`).
- L'accès complet au disque est celui du terminal ou de l'app qui lance la commande, pas celui de Stockage. Sans lui, la sortie signale ce qui n'est pas compté.
- Codes de sortie : 0 réussite, 1 échec, 64 commande mal formée.

### Serveur MCP

`stockage mcp` propose les mêmes commandes aux agents, en lecture seule aussi : `status`, `scan`, `large` et `cleanup_list`. Pour Claude Code :

```sh
claude mcp add --scope user stockage -- /Applications/Stockage.app/Contents/Helpers/stockage mcp
```

Pour Claude Desktop, dans `claude_desktop_config.json` :

```json
{ "mcpServers": { "stockage": { "command": "/Applications/Stockage.app/Contents/Helpers/stockage", "args": ["mcp"] } } }
```

- Les analyses sont gardées 15 minutes : après `scan ~`, un sous-dossier ou les gros fichiers répondent aussitôt. `refresh: true` force une nouvelle analyse, `analyzedAt` donne la date de celle utilisée.
- Une analyse de plus de 40 secondes rend la main avec « Analyse en cours » et continue ; le même appel donne ensuite le résultat. Beaucoup de clients abandonnent au bout d'une minute.
- Protocole écrit à la main, sans dépendance : version 2026-07-28 (`server/discover`), et versions précédentes (`initialize`).

## Notes techniques

- `StockageCore` (analyse, catalogue de nettoyage) est partagé par l'app et l'outil. Tout ce qui supprime ou modifie reste dans la cible de l'app.

- Parcours avec `fts(3)` : ne suit pas les liens, reste sur un seul volume, compte les blocs réellement alloués, et ne compte qu'une fois chaque lien physique.
- L'app interdit la matérialisation des fichiers iCloud non téléchargés (`setiopolicy_np`) : sans cela, l'analyse de `~/Library/Mobile Documents` peut se bloquer pendant le téléchargement.
- Sans l'accès complet au disque, `~/Library/Containers` et `Group Containers` sont ignorés, pour éviter une rafale de demandes d'autorisation.
