# Stockage

Une app Mac qui montre ce qui occupe votre disque et vous aide à faire de la place.

## Ce que fait l'app

**Vue d'ensemble.** L'espace utilisé et disponible, réparti par grandes familles.

![Vue d'ensemble du disque](docs/captures/vue-ensemble.png)

À partir du deuxième jour d'utilisation, elle montre aussi les dossiers qui ont le plus grossi depuis environ un mois. Pour cela, Stockage garde un relevé par jour, pendant 90 jours : la date, les noms et les tailles des dossiers de plus de 50 Mo, jamais les noms de fichiers. Ces relevés restent sur votre Mac. Pour les supprimer, choisissez « Effacer les relevés… » dans le menu Analyse.

**Explorer.** Chaque dossier en un coup d'œil : plus le bloc est grand, plus il prend de place.

![Un dossier affiché en blocs proportionnels à leur taille](docs/captures/explorer.png)

**Gros fichiers.** Les fichiers les plus lourds, à filtrer par taille, par type ou par nom.

![Liste des plus gros fichiers](docs/captures/gros-fichiers.png)

**Nettoyage.** Caches, téléchargements oubliés, restes de développement. Chaque catégorie est marquée « Sans risque » ou « À vérifier ».

![Catégories à nettoyer](docs/captures/nettoyage.png)

Rien n'est supprimé sans votre confirmation.

## Dans le terminal : le CLI

L'app contient une commande, `stockage`. Elle ne fait que lire : elle ne peut rien supprimer.

Pour l'installer (`~/.local/bin` doit être dans le `PATH`) :

```sh
mkdir -p ~/.local/bin
ln -s /Applications/Stockage.app/Contents/Helpers/stockage ~/.local/bin/stockage
```

Les commandes :

```sh
stockage status          # espace utilisé et disponible
stockage scan ~          # taille des dossiers
stockage large ~         # plus gros fichiers
stockage cleanup list    # ce qui peut être nettoyé
```

Des options précisent la recherche :

```sh
stockage scan ~/Library --depth 2            # deux niveaux de sous-dossiers
stockage large ~ --min 1G --type video       # vidéos de plus de 1 Go
stockage cleanup list --risk safe            # seulement ce qui est sans risque
```

Ajoutez `--json` pour une sortie lisible par un script. `stockage --help` présente toutes les options.

Pour tout mesurer, accordez l'accès complet au disque à votre terminal. Sans lui, les données protégées des apps ne sont pas comptées, et la commande le signale.

## Avec un agent IA : le MCP

Le MCP permet à un agent, comme Claude Code, d'interroger Stockage pour répondre à vos questions. Lui non plus ne peut rien supprimer : pour nettoyer, passez par l'app.

Pour le connecter à Claude Code (il n'est pas nécessaire d'installer le CLI) :

```sh
claude mcp add --scope user stockage -- /Applications/Stockage.app/Contents/Helpers/stockage mcp
```

Pour un autre agent, ajoutez un serveur MCP local (stdio) avec la commande `/Applications/Stockage.app/Contents/Helpers/stockage` et l'argument `mcp`.

Posez ensuite vos questions normalement :

- « Combien de place me reste-t-il ? »
- « Qu'est-ce qui prend le plus de place dans ma Bibliothèque ? »
- « Quelles vidéos de plus de 1 Go ai-je sur mon Mac ? »
- « Que puis-je nettoyer sans risque ? »

La première analyse du dossier personnel prend environ une minute. L'agent la réutilise ensuite pendant 15 minutes ; demandez-lui de refaire l'analyse si vous avez fait de la place entre-temps.

Pour tout mesurer, accordez l'accès complet au disque à l'app qui lance l'agent : le terminal pour Claude Code, par exemple. Sans lui, les données protégées des apps ne sont pas comptées, et l'agent en est averti.

## Installation

1. Téléchargez le fichier `.dmg` de la [dernière version](https://github.com/YannHY/stockage/releases/latest).
2. Ouvrez-le et glissez Stockage dans Applications.
3. Pour tout mesurer, autorisez Stockage dans Réglages Système > Confidentialité et sécurité > Accès complet au disque.

Stockage fonctionne à partir de macOS 15, sur Apple silicon et Intel.

Pour savoir si une nouvelle version existe, choisissez « Rechercher les mises à jour… » dans le menu Stockage. Vous pouvez aussi activer une vérification automatique dans les réglages de l'app : elle a lieu au lancement, une fois par jour au plus. Elle est désactivée par défaut.

Stockage demande alors à GitHub le numéro de la dernière version. GitHub voit votre adresse IP, comme lorsque vous visitez son site, mais Stockage n'envoie rien sur vos fichiers ni sur votre Mac. C'est la seule connexion à Internet de l'app, qui ne télécharge et n'installe rien elle-même.

Pour compiler l'app vous-même :

```sh
git clone https://github.com/YannHY/stockage.git
cd stockage
./scripts/build-app.sh --install
```

## Licence

Stockage est un logiciel libre, créé par Yann Houry et diffusé sous licence [GNU GPL version 3](LICENSE) ou toute version ultérieure. Vous pouvez l'utiliser, l'étudier, le modifier et le redistribuer, à condition de diffuser vos versions modifiées sous la même licence, avec leur code source.

Stockage est fourni en l'état, sans aucune garantie. Dans les limites permises par la loi, son auteur décline toute responsabilité en cas de dommage lié à son utilisation, y compris la perte de données. L'app supprime des fichiers : vérifiez ce que vous avez sélectionné avant de confirmer un nettoyage et gardez une sauvegarde à jour. Les conditions complètes figurent aux articles 15 et 16 de la [licence](LICENSE).
