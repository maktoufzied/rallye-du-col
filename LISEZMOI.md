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

| Dossier | Contenu |
|---|---|
| `Sources/` | Jeu, physique, son, interface (Swift) |
| `Shaders/` | Rendu (Metal), compilé au lancement |

Autotest de l'application : `"./Rallye du Col.app/Contents/MacOS/Rallye" --selftest`
