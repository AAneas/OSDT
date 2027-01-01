# Oui, Seigneur des Ténèbres — Freeplay

Première version du jeu web : Freeplay sans tours imposés, avec pioche, pose et défausse libres. Le mode local fonctionne sans compte Supabase ; le mode en ligne nécessite un projet Supabase.

## Démarrer en local

```sh
npm install
npm run dev
```

Le bouton « Jouer en local sur cet appareil » lance une salle persistée dans le navigateur. Les cartes de cette première version sont des exemples de développement ; elles ne sont pas le catalogue officiel issu du Drive.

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

Le jeu sépare le catalogue de cartes (actuellement exemples locaux dans `src/data/cards.ts`) et l’état de partie. Remplacer les exemples par un catalogue vérifié à partir des ressources partagées avant de publier. Les images doivent être exposées par des URL directement accessibles aux joueurs ; seuls ces URL doivent être stockées dans la base, jamais les octets d’image.
