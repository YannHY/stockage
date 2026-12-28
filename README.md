# Stockage

Une app Mac qui montre ce qui occupe votre disque et vous aide à faire de la place.

## Ce que fait l'app

**Vue d'ensemble.** L'espace utilisé et disponible, réparti par grandes familles.

![Vue d'ensemble du disque](docs/captures/vue-ensemble.png)

**Explorer.** Chaque dossier en un coup d'œil : plus le bloc est grand, plus il prend de place.

![Un dossier affiché en blocs proportionnels à leur taille](docs/captures/explorer.png)

**Gros fichiers.** Les fichiers les plus lourds, à filtrer par taille, par type ou par nom.

![Liste des plus gros fichiers](docs/captures/gros-fichiers.png)

**Nettoyage.** Caches, téléchargements oubliés, restes de développement. Chaque catégorie est marquée « Sans risque » ou « À vérifier ».

![Catégories à nettoyer](docs/captures/nettoyage.png)

Rien n'est supprimé sans votre confirmation.

## CLI et MCP

> Disponibles à partir de la prochaine version : la 1.0 ne les contient pas encore.

Un outil `stockage` est inclus dans l'app, pour le terminal et les agents IA. Il ne fait que lire : il ne peut rien supprimer.

Pour l'utiliser dans le terminal (`~/.local/bin` doit être dans le `PATH`) :

```sh
mkdir -p ~/.local/bin
ln -s /Applications/Stockage.app/Contents/Helpers/stockage ~/.local/bin/stockage
```

```sh
stockage status          # espace utilisé et libre
stockage scan ~          # taille des dossiers
stockage large ~         # plus gros fichiers
stockage cleanup list    # ce qui peut être nettoyé
```

Ajoutez `--json` pour une sortie lisible par un script.

Pour le connecter à Claude Code par MCP :

```sh
claude mcp add --scope user stockage -- /Applications/Stockage.app/Contents/Helpers/stockage mcp
```

## Installation

1. Téléchargez le fichier `.dmg` de la [dernière version](https://github.com/YannHY/stockage/releases/latest).
2. Ouvrez-le et glissez Stockage dans Applications.
3. Pour tout mesurer, autorisez Stockage dans Réglages Système > Confidentialité et sécurité > Accès complet au disque.

La version 1.0 demande macOS 26 ou ultérieur. Les suivantes fonctionneront à partir de macOS 15.

Pour compiler l'app vous-même :

```sh
git clone https://github.com/YannHY/stockage.git
cd stockage
./scripts/build-app.sh --install
```
