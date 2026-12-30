# Rallye du Col

Spéciale de montagne de 7,6 km pour Mac Apple Silicon, macOS 15 ou plus récent.

Lancer : double-clic sur `Rallye du Col.app`. Recompiler : `./build.sh` (Xcode n'est pas nécessaire).

| Touche | Action |
|---|---|
| Flèches ou ZQSD | Accélérer, freiner, tourner |
| Espace | Frein à main |
| C | Changer de caméra |
| R | Remise en piste (+5 s) |
| Entrée | Départ, ou reprise après une pause |
| Retour arrière | Recommencer |
| Échap | Pause, puis menu |
| Tab | Panneau des 12 effets |
| 1 à 0, ° et + | Couper ou remettre chaque effet |
| G | Changer d'étalonnage |
| V | Vues de contrôle (normales, rugosité, occlusion…) |
| A (panneau ouvert) | Résolution de rendu |
| M | Couper le son |
| F | Plein écran |

Une manette compatible macOS est aussi prise en charge.

## Jouer à plusieurs

Quatre joueurs au plus. Un joueur héberge la course sur son Mac, les autres s'y connectent directement : aucun serveur extérieur.

1. Hôte : **J** sur l'écran titre, puis **Créer une partie**. Si macOS parle de connexions entrantes, cliquez sur **Autoriser**.
2. Donnez le code à vos amis.
3. Amis sur le même réseau : **J**, le code, puis la partie dans la liste.
4. Amis ailleurs : l'hôte clique sur **Ouvrir à Internet** et leur donne l'adresse affichée. Si la box refuse, ouvrez le port UDP 47624 à la main.
5. L'hôte lance la course avec **Entrée**.

| Dossier | Contenu |
|---|---|
| `Sources/` | Jeu, physique, son, interface (Swift) |
| `Shaders/` | Rendu (Metal), compilé au lancement |

Autotest de l'application : `"./Rallye du Col.app/Contents/MacOS/Rallye" --selftest`
