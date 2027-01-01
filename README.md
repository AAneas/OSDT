# Oui, Seigneur des Ténèbres — Freeplay

Première version du jeu web : Freeplay sans tours imposés, avec pioche, pose et défausse libres. Le mode local fonctionne sans compte Supabase ; le mode en ligne nécessite un projet Supabase.

## Démarrer en local

```sh
npm install
npm run dev
```

Le bouton « Jouer en local sur cet appareil » lance une salle persistée dans le navigateur. À la création, les sets de base rouge et vert (121 cartes d'excuse chacun) sont sélectionnés par défaut ; le choix s'applique aux parties locales comme aux salles en ligne. Le paquet d'action Freeplay est indépendant de cette sélection.

## Activer le jeu en ligne

1. Créer un projet Supabase et activer **Anonymous Sign-Ins** dans les paramètres Auth.
2. Appliquer la migration `supabase/migrations/20270101000000_freeplay.sql` avec la CLI Supabase ou l’éditeur SQL.
3. Copier `.env.example` vers `.env.local` et y renseigner `VITE_SUPABASE_URL` et `VITE_SUPABASE_PUBLISHABLE_KEY` avec une clé `sb_publishable_`.
4. Redémarrer le serveur de développement ou reconstruire l’application.

Les mains privées ne sont pas incluses dans les tables accessibles aux autres joueurs. Les fonctions RPC valident l’appartenance à la salle et modifient les mains, les pioches et le plateau de manière transactionnelle. N’ajoutez jamais une clé `sb_secret_` ou `service_role` dans les variables `VITE_*` : le build les refuse.

## Vérifications

```sh
npm run lint
npm run build
```

## GitHub Pages

Le dépôt cible est `AAneas/OSDT` et la base Vite est configurée pour `https://aaneas.github.io/OSDT/`. Le workflow `.github/workflows/deploy.yml` construit puis publie le site sur GitHub Pages à chaque push sur `main`. Dans les paramètres GitHub Pages, sélectionner **GitHub Actions** comme source de déploiement.

Ajouter `VITE_SUPABASE_URL` et `VITE_SUPABASE_PUBLISHABLE_KEY` comme secrets du dépôt pour activer le mode en ligne sur le site. Utiliser uniquement une clé `sb_publishable_`, jamais `sb_secret_`.

## Catalogue et illustrations

Le catalogue des cartes d'excuse se trouve dans `src/data/baseCards.ts` : il contient les 121 cartes de chacun des sets rouge et vert, avec leurs descriptions, catégories et identifiants d'illustration Google Drive. `src/data/cards.ts` contient le paquet d'action commun. Les identifiants des cartes doivent rester stables, car ils sont utilisés dans l'état des parties en ligne.

Les illustrations sont chargées depuis Google Drive avec une URL de miniature ; les fichiers doivent rester accessibles aux joueurs sans connexion à un compte Google. Les URL d'images ne sont pas stockées dans Supabase : seules les listes d'identifiants de cartes y sont enregistrées.
