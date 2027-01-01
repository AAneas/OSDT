# Oui, Seigneur des Ténèbres — Freeplay

Première version du jeu web : Freeplay sans tours imposés, avec pioche, pose et défausse libres. Le mode local fonctionne sans compte Supabase ; le mode en ligne nécessite un projet Supabase.

## Démarrer en local

```sh
npm install
npm run dev
```

Le bouton « Jouer en local sur cet appareil » lance une salle persistée dans le navigateur. À la création, les sets rouge et vert (121 cartes d'excuse chacun) sont sélectionnés par défaut. Chaque set apporte 25 cartes Action communes et 12 cartes Action propres au set ; les 12 cartes spéciales vertes sont exclues par défaut et peuvent être ajoutées avec la case dédiée.

## Activer le jeu en ligne

1. Créer un projet Supabase et activer **Anonymous Sign-Ins** dans les paramètres Auth.
2. Appliquer les migrations `supabase/migrations/20270101000000_freeplay.sql`, `supabase/migrations/20270102000000_overlord_and_common_cards.sql` puis `supabase/migrations/20270103000000_overlord_transfer_and_stare_progression.sql` avec la CLI Supabase ou l’éditeur SQL.
3. Copier `.env.example` vers `.env.local` et y renseigner `VITE_SUPABASE_URL` et `VITE_SUPABASE_PUBLISHABLE_KEY` avec une clé `sb_publishable_`.
4. Redémarrer le serveur de développement ou reconstruire l’application.

Dans une salle en ligne, son créateur est le Seigneur des Ténèbres et peut transmettre ce rôle en cliquant sur le joueur voulu dans « La salle ». Les nouvelles salles reçoivent un code d’accès de 6 caractères ; les codes existants restent utilisables. Les cartes « Regard qui tue » sont illimitées : le Seigneur peut attribuer le niveau suivant à chaque gobelin (Nv1, puis Nv2, puis Nv3). Il peut aussi cliquer les cartes jouées pour les supprimer ou les rendre à leur propriétaire, et empiler le plateau ; la pile est consultable par tous. La boîte à suggestion est accessible depuis le menu et la partie ; les messages sont enregistrés dans `freeplay_suggestions`, sans lecture publique. Les autres joueurs reçoivent les cartes Action et Excuse ; lors d’un transfert, les cartes de l’ancien Seigneur sont redistribuées depuis les paquets. Le mode local démarre comme gobelin pour conserver une main jouable sans autres participants. Les mains en ligne restent privées ; les fonctions RPC contrôlent les rôles, la progression des regards, leur cible et les mouvements de cartes. N’ajoutez jamais une clé `sb_secret_` ou `service_role` dans les variables `VITE_*` : le build les refuse.

La session anonyme Supabase et la salle en cours sont conservées dans le stockage propre à l’onglet. Ouvrir le site dans un nouvel onglet crée donc un autre compte de test, tandis qu’un rechargement du même onglet conserve sa session et sa salle.

## Vérifications

```sh
npm run lint
npm run build
```

## GitHub Pages

Le dépôt cible est `AAneas/OSDT` et la base Vite est configurée pour `https://aaneas.github.io/OSDT/`. Le workflow `.github/workflows/deploy.yml` construit puis publie le site sur GitHub Pages à chaque push sur `main`. Dans les paramètres GitHub Pages, sélectionner **GitHub Actions** comme source de déploiement.

Ajouter `VITE_SUPABASE_URL` et `VITE_SUPABASE_PUBLISHABLE_KEY` comme secrets du dépôt pour activer le mode en ligne sur le site. Utiliser uniquement une clé `sb_publishable_`, jamais `sb_secret_`.

## Catalogue et illustrations

Les catalogues sont dans `src/data/baseCards.ts` (excuses), `src/data/actionCards.ts` et `src/data/commonActionCards.ts` (actions), et `src/data/stareCards.ts` (regards). Les quantités suivent le document `repartition` du dossier Drive `common` : les 25 cartes Action communes sont ajoutées une fois par set sélectionné. Les 12 cartes vertes « Hors de question ! » et « J’étais le dernier dans la queue » sont optionnelles. Les cartes Action rouges fournies ne comportent que le geste et la catégorie, sans texte de règle. `src/data/cards.ts` conserve les anciennes cartes de démonstration uniquement pour restaurer les parties déjà sauvegardées. Les identifiants des cartes doivent rester stables, car ils sont utilisés dans l'état des parties en ligne.

Les cartes affichent uniquement leur illustration, sans cadre beige ni recadrage sur la main et le plateau ; les pixels transparents des PNG sont conservés. Cliquer sur une carte du plateau la fixe dans le panneau de précision. Celui-ci recadre l’illustration pour montrer le dessin, peut être agrandi en plein écran et reste accessible quand le panneau de la salle est replié vers le haut. La taille du texte se règle dans le panneau. Les regards reçus apparaissent sur l’avatar et dans la barre supérieure. Les images (illustrations, cartes Regard et dos de pioche) sont chargées depuis Google Drive ; les fichiers doivent rester accessibles sans connexion Google. Les URL d'images ne sont pas stockées dans Supabase : seules les listes d'identifiants de cartes y sont enregistrées.
