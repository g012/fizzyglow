# fizzyglow

Un éditeur de pixel art pour [fizzy](https://fizzyed.it/) où chaque pixel n'est pas un carré mais
un **splat** : une forme vectorielle qui émet de la lumière, comme le phosphore d'un écran CRT.

- **Format à palette** (`.glow`, JSON lisible) : chaque cellule = un index de couleur + un index de splat.
- **Splats** : une forme (disque, losange, étoile, cœur, ou la vôtre), une taille, un étirement,
  une rotation, un profil de lumière (cœur, décroissance, trou), une part additive (`glow`) et une
  part opaque (`body`).
- **Formes vectorielles** : des polygones éditables. Toute forme se transforme en toute autre.
- **Animation par frames, comme un GIF, mais interpolée** : chaque frame a une durée de maintien,
  une durée de transition et une **courbe de vitesse** (linéaire par défaut, préréglages, ou bézier
  libre). Entre deux frames, la couleur, la taille, la rotation, l'intensité *et la forme* de
  chaque cellule sont interpolées.
- **Animations de palette** : des cycles de couleurs (avant, arrière, ping-pong, lissés ou non).
- **Un moteur de rendu indépendant** (`src/glow/`, Zig pur, sans dépendance) et une **bibliothèque C**
  pour lire et jouer les `.glow` dans un jeu.

## Construire

Il faut Zig 0.17.

```sh
zig build                     # compile le plugin et l'installe dans ~/.config/fizzy/plugins/fizzyglow/
zig build -Doptimize=ReleaseFast   # même mode d'optimisation que le fizzy distribué (voir ci-dessous)
zig build test                # tests du cœur
zig build tool                # zig-out/bin/glowtool : rendu en ligne de commande
zig build samples             # régénère samples/*.glow
zig build backdrops           # régénère samples/backdrops/*.glow
zig build lib                 # zig-out/lib/libglow.a + include/glow.h, pour un jeu
zig build wasm                # zig-out/web/ : glow.wasm + glow.js, le player pour une page web
```

Relancer fizzy après `zig build`. Deux points du contrat de fizzy à connaître :

- fizzy refuse un plugin compilé dans un autre mode d'optimisation que lui : pour un fizzy
  téléchargé, compiler en `-Doptimize=ReleaseFast`.
- Le plugin est épinglé sur le SDK `0.2.32` (`build.zig.zon`). Un fizzy plus ancien ou plus récent
  peut refuser de le charger ; il suffit de ré-épingler le SDK correspondant
  (`zig fetch --save=fizzy <url du fizzy-sdk-vX.Y.Z.tar.gz>`).
- `FIZZY_PROFILE=<dossier> zig build` installe dans `<dossier>/plugins/` au lieu du vrai dossier,
  pour essayer sans toucher à l'installation (lancer fizzy avec `--profile <dossier>`).

Version web : `zig build -Dtarget=wasm32-freestanding -Doptimize=ReleaseSmall` produit
`zig-out/fizzyglow.wasm`. Pour l'essayer sans installer fizzy : dans un checkout de fizzy au tag
`sdk-v0.2.32`, `zig build web -Doptimize=ReleaseSmall`, copier le wasm dans
`zig-out/web/plugins/fizzyglow/fizzyglow.wasm`, servir `zig-out/web` et ouvrir
`/?plugin=fizzyglow&open=/samples.zip` (un zip des exemples, qui devient le dossier ouvert).
L'import d'image et l'export PNG passent par les dialogues de fichiers natifs et n'existent pas
dans la version web.

## L'éditeur

Ouvrir un `.glow` (ou *New File* → Fizzyglow). Trois zones :

**Le canevas.** Clic gauche : outil courant. Clic droit : gomme. Alt+clic : pipette. Molette : zoom.
Bouton du milieu (ou Maj+glisser) : déplacer la vue. Touches : `B` crayon, `E` gomme, `G`
remplissage, `I` pipette, `Espace` lecture, `,` `.` frame précédente / suivante. Undo et Redo
sont ceux de fizzy.

**L'inspecteur**, à droite :

- *Outils* — le crayon écrit la couleur, le splat, ou les deux (cases « colour » / « splat ») :
  décocher « colour » permet de repeindre le *style* de pixels existants sans changer leur couleur.
- *Palette* — l'index 0 est la cellule vide. Sélectionner une couleur l'édite.
- *Palette cycles* — une plage d'index dont les couleurs tournent. En ping-pong, le premier index
  de la plage balaie la plage aller-retour : une pulsation, si la plage est un dégradé.
- *Splats* — la liste des styles de pixel, et les réglages de celui qui est sélectionné.
- *Shape* — l'éditeur vectoriel de la forme du splat sélectionné : glisser un point, cliquer sur
  le contour pour en ajouter un, clic droit pour en retirer un.
- *Document* — taille, marge, fond, exposition, bloom, scanlines, import d'image, export PNG.

**La timeline**, en bas : les frames, puis pour la frame sélectionnée son maintien (`hold`), la
durée de sa transition vers la suivante, et la courbe de cette transition. Glisser une poignée de
la courbe la transforme en bézier libre ; la valeur peut dépasser 0–1 (rebond, élan). Le curseur
de droite se promène dans l'animation, états intermédiaires compris.

### Animer un pixel

Le principe est toujours le même : **deux frames, la même cellule, deux splats différents.**
Dupliquer la frame, puis dans la copie repeindre la cellule avec un autre splat (plus gros, plus
lumineux, d'une autre forme). Le rendu interpole tout seul. Une cellule vide d'un côté et pleine
de l'autre apparaît ou disparaît en fondu.

### Importer un sprite existant

*Document → Import image…* prend un PNG/JPG/GIF/BMP, annule un éventuel agrandissement entier
(un sprite 16×16 enregistré en 8×), construit la palette à partir des couleurs de l'image, et
garde les splats du document. C'est le moyen de voir n'importe quel sprite connu dans ce rendu.

## Les exemples (`samples/`)

Des sprites originaux, écrits depuis `tools/samples.zig` (qui sert aussi d'exemple d'API) :

| Fichier | Ce qu'il montre |
|---|---|
| `shade.glow` | Un personnage presque noir sur fond presque noir ; son œil est un losange vertical qui respire, flamboie et cligne — quatre frames de la même cellule, plus un cycle ping-pong sur sa couleur. |
| `alien.glow` | Des points de phosphore, des scanlines, deux frames dont les tentacules se fondent au lieu de sauter. |
| `heart.glow` | Un battement : mêmes cellules, un splat calme puis un splat gonflé en forme de cœur. |
| `torch.glow` | Une seule frame qui brûle : la flamme est un dégradé de palette qu'un cycle fait monter. |
| `bot.glow` | Du pixel art dur ordinaire, avec de la lumière seulement là où il y en a : une visière, une antenne. |
| `morphs.glow` | Chaque forme de base qui se transforme en une autre. |
| `mage.glow` | Un sprite façon 16 bits vu sur un tube : seize couleurs, des ombres tramées, et un point de phosphore plus large que sa cellule qui fond la trame en dégradés. Il respire, cligne des yeux, et son cristal enfle. |
| `crt-compare.glow` | Le même mage deux fois, mêmes cellules et mêmes couleurs : en pixels durs à gauche, en points de phosphore à droite. |
| `dusk.glow` | Un crépuscule sur un lac en dix-huit couleurs : ciel tramé en 4×4, reflets en stries, scintillement par cycle de palette. |

### Le rendu « tube cathodique »

Les trois derniers exemples partagent un splat, `crt dot` : un disque de rayon 1,55 cellule, aplati
à 0,54 (`stretch`), opaque (`body` 1) avec un peu de lumière (`glow` 0,16). Plus large que sa
cellule, il recouvre ses voisins de gauche et de droite, et là où deux points se recouvrent leurs
couleurs se moyennent : un damier de deux bleus devient un troisième bleu, une bande tramée devient
un dégradé. Aplati, il laisse entre les rangées un creux sombre, les lignes de balayage. C'est ce
sur quoi comptait le pixel art des consoles 16 bits, dessiné avec peu de couleurs pour un écran qui
les mélangeait. `tools/samples.zig` contient aussi les deux trames (2×2 pour les volumes d'un
sprite, 4×4 pour un ciel).

`samples/previews/` contient une planche de huit instants de chaque exemple, et une capture de
l'éditeur (`editor.png`).

### Les décors (`samples/backdrops/`)

Trois fonds de 160×100 cellules, à la manière des décors d'un jeu d'aventure point-and-click, écrits
depuis `tools/backdrops.zig`. Chacun existe en `.glow` et en PNG 1920×1200 (12 pixels par cellule).

| Fichier | La scène |
|---|---|
| `neon-street` | Une rue après la pluie, vue de face : trois façades, des enseignes, un métro aérien, la chaussée qui reflète tout. |
| `clockmaker` | L'atelier d'un horloger où rien n'est d'aplomb : horloge penchée, papier peint, engrenages, potions. |
| `lantern-harbour` | Un port au moment où les lampes s'allument : phare, maisons, quai, voilier, ponton. |

Ce n'est pas du pixel art passé dans un filtre. Une cellule n'y est pas un carré : c'est un splat
de la forme que demande sa matière, souvent plus grand que sa cellule, et là où deux splats se
recouvrent leurs couleurs se mélangent.

- **Un splat par brique.** Un mur est un treillis : chaque brique est un seul splat, large de deux
  cellules, décalé d'un rang à l'autre ; les autres cellules sont vides ou tiennent le joint. Même
  principe pour les dalles (4×3), les pierres du quai (4×2), les pavés hexagonaux, les planches
  et les tuiles en écailles (une forme dessinée pour ça).
- **Des formes tournées.** Le feuillage est une forme de feuille tournée de huit façons, l'herbe
  une forme de brin penchée de cinq.
- **Des formes comme objets.** Chaque engrenage de l'atelier est un seul splat (une forme dentée,
  évidée au centre) ; les lettres des enseignes sont les formes de base (anneau, triangle, croix,
  losange) ; le faisceau du phare est un seul coin de lumière long de seize cellules.
- **De la lumière seule.** Halos, reflets en étoile, pluie, rayon de lune : des splats sans
  matière (`body` 0), qui s'ajoutent à ce qu'ils recouvrent.
- **Des cycles de palette**, comme à l'époque : le panneau publicitaire, un néon qui lâche, le
  balancier, la potion, le scintillement de l'eau, le phare.

Une règle du format compte ici : deux splats opaques qui se recouvrent se *mélangent*, l'ordre ne
joue pas. Une grande forme qui doit garder sa couleur (un engrenage sur le papier peint) a donc
besoin qu'on vide les cellules sous elle (`Painter.hole` dans l'outil) ou, plus simplement, d'un
`weight` élevé : c'est ce que font les grandes scènes ci-dessous.

#### Les grandes scènes, 256 cellules de côté

Six autres, à la taille maximale d'un document (PNG 2048×2048, 8 pixels par cellule), chacune
dans son fichier sous `tools/scenes/` et écrite par `zig build scene-<nom>` (ou toutes par
`zig build backdrops`) :

| Fichier | La scène |
|---|---|
| `valley` | Une vallée au couchant : deux chaînes, une chute d'eau, un village, un moulin, un pont en dos d'âne, et l'arbre qui encadre le tout. |
| `skybridge` | Une passerelle entre des tours, la nuit, sous la pluie : le canyon en perspective, ses enseignes, son trafic. |
| `greenhouse` | La serre d'une botaniste, en fin d'après-midi : la verrière, son ombre sur le damier, des plantes de toutes les formes. |
| `beuvray-chaume` | Le Mont Beuvray, à l'aube, depuis la Chaume : les Alpes et le Mont Blanc en découpe, les collines de l'Autunois dans la mer de brouillard, le bocage, la chapelle, la croix, la table d'orientation. |
| `beuvray-couvent` | Le couvent des Cordeliers du Beuvray comme s'il était encore debout, vers 1450, une fin d'après-midi d'octobre : l'église et sa flèche, le cloître, le potager, la porterie. Une évocation : aucune image n'en reste. |
| `beuvray-queules` | Un chemin creux de la hêtraie, le matin : les queules, ces vieux hêtres jadis plessés en haie, un reste du rempart, un chevreuil dans la trouée. |

Ce qu'elles ajoutent au peintre :

- **Des traits qui pèsent.** `Kit.init(&p, true)` donne du poids aux traits, aux vitres et aux
  néons : ils traversent une surface sans s'y fondre.
- **Du relief.** `Mat.bevel` éclaircit le bord d'une forme tourné vers `Painter.sun` et fonce le
  bord opposé ; chaque caisse, chaque toit, chaque rocher y gagne un volume.
- **De l'ombre et de la lumière posées après coup.** `gainBlob`, `gainPoly`, `gainShape` puis
  `finish` : une ombre portée ou une nappe de lumière reprend la couleur de chaque cellule un peu
  plus bas ou plus haut sur sa propre rampe.
- **Des surfaces calculées cellule par cellule** (`dab`, `cell`) : les faces d'une montagne lues
  dans la pente de sa crête, les strates d'une falaise, une façade en perspective.
- **Des voiles.** Une cellule sur deux ou trois prise pour un splat doux d'une autre couleur :
  ses voisins s'y mélangent, et c'est de la brume ou de la fumée.

Le début de `tools/backdrops.zig` est un petit peintre réutilisable : rampes de couleurs, matières
(`Mat` : rampe + splats + treillis), tons en dégradé, lumières, polygones, reflets.

```sh
zig build tool
zig-out/bin/glowtool sheet samples/shade.glow shade.png --steps 8   # planche de 8 instants
zig-out/bin/glowtool render samples/torch.glow torch.png --time 250 --scale 24
```

## Dans un jeu

Le cœur (`src/glow/`) ne dépend que de la bibliothèque standard de Zig.

**En Zig** — dépendre du module `glow` :

```zig
const glow = @import("glow");

var doc = try glow.load(gpa, bytes);           // le fichier .glow
var renderer = glow.Renderer.init(gpa);
const scale = doc.cell;                         // pixels par cellule
const dims = glow.size(&doc, scale);            // marge de glow comprise
const pixels = try gpa.alloc(u8, dims.w * dims.h * 4);

// chaque image (ou seulement quand quelque chose bouge) :
try renderer.render(&doc, glow.State.at(&doc, time_ms), scale, .premultiplied, pixels);
```

`State.at` suit la timeline du fichier. Pour piloter soi-même une transition — passer de la frame
« repos » à la frame « touché » quand le jeu le décide, à la vitesse qu'il veut :

```zig
const eased = doc.frames.items[idle].ease.eval(progress);   // ou votre propre courbe
try renderer.render(&doc, .{ .a = idle, .b = hit, .t = eased, .palette_ms = time_ms }, scale, .premultiplied, pixels);
```

**En C / C++ / tout moteur avec une FFI** — `zig build lib`, puis `include/glow.h` :

```c
glow_sprite *s = glow_load(bytes, len);
uint32_t scale = glow_default_scale(s), w = glow_width(s, scale), h = glow_height(s, scale);
glow_render(s, time_ms, scale, GLOW_PREMULTIPLIED, pixels, (size_t)w * h * 4);
```

**Dans une page web** — `zig build wasm` remplit `zig-out/web/` : `glow.wasm` (le cœur, 128 Ko,
aucune importation), `glow.js` (le player) et une page de démonstration.

```js
import { loadEngine, Sprite } from "./glow.js";

const engine = await loadEngine("./glow.wasm");
const sprite = new Sprite(engine, bytesDuFichier);          // { maxSide: 256, renderer: "auto" }
canvas.width = sprite.width;
canvas.height = sprite.height;
const context = canvas.getContext("2d");
requestAnimationFrame(function frame(now) {
  sprite.draw(context, now);
  if (sprite.animated) requestAnimationFrame(frame);
});
```

`Sprite` dessine **sur le GPU s'il y en a un, sinon sur le CPU** :

- *GPU* (WebGL2) : le cœur donne la liste des splats à dessiner à l'instant voulu, et des shaders
  les dessinent — un quad par splat, accumulé dans deux couches flottantes (`body`, lumière), puis
  une passe de résolution. Quelques centièmes de milliseconde par image. Un seul contexte WebGL
  sert tous les sprites de la page ; chacun est copié sur son canvas 2D.
- *CPU* : le cœur dessine lui-même l'image, en WebAssembly (1 à 3 ms pour un 16×16 à 256 px).

Le choix est fait à chaque image : pas de WebGL2, un WebGL émulé en logiciel, un contexte perdu ou
un dessin qui échoue, et le sprite passe au CPU sans que la page ait rien à faire.
`renderer: "cpu"` ou `"gpu"` impose l'un des deux ; `sprite.renderer` dit lequel a servi.

Les deux rendus doivent être indiscernables. Ce qu'*est* une image n'a qu'une définition, dans le
cœur (`render.zig`, `instances`) ; seule la transformation d'un splat en pixels existe deux fois,
dans `render.zig` et dans les shaders de `web/glow.js`. La page de démonstration les met côte à
côte sur les exemples, avec leur différence et leur coût :

```sh
zig build wasm && python3 -m http.server -d zig-out/web 8766   # puis http://127.0.0.1:8766/
```

Le module WebAssembly est compilé avec les vérifications de sécurité : un fichier malformé
provoque au pire une exception JavaScript à rattraper. C'est ce couple `glow.wasm` + `glow.js`
qui joue les sprites dans les tuiles de walledin.

Les mêmes données sont disponibles pour un moteur natif qui voudrait son propre rendu GPU :
`glow_instances`, `glow_shape_radii` et `glow_finish` dans `glow.h`, les shaders de `web/glow.js`
servant de référence.

Le mode `premultiplied` est celui d'un jeu : la partie `body` couvre, la partie `glow` s'ajoute.
Dessiner la texture avec le mélange prémultiplié (`ONE, ONE_MINUS_SRC_ALPHA`). Le rendu est un
tampon logiciel : pour un sprite sans animation, le rendre une fois et garder la texture ; pour
un sprite animé, le re-rendre aux instants voulus (quelques dixièmes de milliseconde pour un
16×16).

## Le format `.glow`

Un objet JSON. Les clés inconnues sont ignorées et les clés absentes prennent leur valeur par
défaut.

```jsonc
{
  "fizzyglow": 1,                 // version du format
  "width": 16, "height": 16,      // en cellules
  "cell": 16,                     // pixels par cellule conseillés
  "margin": 2,                    // cellules vides autour, pour que le glow ne soit pas coupé
  "background": "#1b1e2e",
  "exposure": 1,                  // gain de toute la lumière additive
  "bloom": 0.6,                   // débordement vers le blanc au-delà de la pleine intensité
  "scanlines": 0,                 // 0..1
  "loop": "loop",                 // "loop" | "pingpong" | "once"

  "palette": ["#00000000", "#f4f4f0", "..."],   // l'index 0 est la cellule vide

  "cycles": [                     // animations de palette
    { "from": 14, "to": 17, "ms": 260, "mode": "pingpong", "smooth": true }
  ],

  "shapes": [                     // contours vectoriels, y vers le bas, rayon nominal 1
    { "name": "disc", "kind": "disc" },
    { "name": "diamond", "kind": "poly", "points": [[0,-1],[1,0],[0,1],[-1,0]] },
    { "name": "heart", "kind": "poly", "smooth": 0.25, "points": [["..."]] }
  ],

  "splats": [                     // les styles de pixel
    { "name": "eye idle", "shape": 2,
      "size": 0.62,               // rayon du contour, en cellules (0.5 + carré = un pixel dur)
      "stretch": 2.3,             // hauteur / largeur
      "rotation": 0,              // degrés, sens horaire
      "core": 0.05,               // 0..1 : part du rayon à pleine intensité
      "power": 1.7,               // exposant de la décroissance (1 cône, 2+ halo doux)
      "hole": 0,                  // 0..1 : creuse le centre (anneaux)
      "glow": 1.5,                // lumière additive
      "body": 0,                  // couverture opaque, 0..1
      "weight": 1,                // ce que pèse sa couleur là où des splats opaques se recouvrent
      "dx": 0, "dy": 0 }          // décalage du centre, en cellules
  ],

  "frames": [
    { "hold": 500,                // ms pendant lesquelles la frame reste telle quelle
      "ms": 520,                  // durée de la transition vers la frame suivante
      "ease": "in",               // "linear" | "step" | "in" | "out" | "inout" | [x1, y1, x2, y2]
      "color": ["00000c0c…", "…"],   // une chaîne par ligne, deux chiffres hexa par cellule
      "splat": ["00000303…", "…"] }
  ]
}
```

**Formes.** Un contour doit être *étoilé* autour de l'origine : tout rayon partant du centre le
coupe une seule fois. Le moteur le réduit à 128 rayons `r(θ)` ; c'est ce qui permet de transformer
n'importe quelle forme en n'importe quelle autre (on interpole les deux tables) sans faire
correspondre des sommets.

**Temps.** La frame `i` est montrée `hold` ms, puis fond vers la suivante en `ms` ms, la courbe
`ease` donnant l'avancement. `"step"` saute à la fin, comme un GIF. Un tableau de quatre nombres
est une bézier cubique à la CSS ; `y` peut sortir de 0–1. En `loop`, la dernière frame revient
vers la première ; en `pingpong`, le temps repart en arrière ; en `once`, la dernière reste.

**Entre deux frames**, pour chaque cellule : la couleur est interpolée (en lumière linéaire),
tous les nombres du splat aussi, et le contour par ses rayons. Vide ↔ pleine : fondu.

**Cycles.** `forward` : les couleurs avancent vers les index hauts ; `reverse` : vers les bas ;
`pingpong` : le premier index parcourt la plage aller-retour. `ms` est le temps d'un pas ;
`smooth` mélange entre deux pas.

**Rendu.** Deux couches accumulées puis résolues, donc indépendantes de l'ordre des cellules :
le `body` (moyenne pondérée des couleurs, avec une couverture) et la lumière (purement additive),
le tout en lumière linéaire, converti en sRGB à la fin.

Aucun splat n'en cache un autre : là où deux splats opaques se recouvrent, leurs couleurs se
moyennent, chacune comptant pour sa couverture fois son `weight`. À poids égal c'est moitié-moitié
(le fondu d'une trame en dégradé) ; un splat à `weight` 10 garde les dix onzièmes de sa couleur sur
un voisin à 1 : un trait, une vitre, une grande forme posée sur une surface restent nets. Le poids
dit à qui est la couleur, jamais combien c'est couvert : la couverture (et l'alpha de sortie) est
la même quel que soit le poids. Absent, il vaut 1.

## Organisation

```
plugin.zig            enregistrement auprès de fizzy, vtable du document
src/editor/           l'éditeur (état, interface DVUI)
src/glow/             le cœur : modèle, format, rendu, import, PNG, API C — sans fizzy
web/                  le player web : glow.js (GPU avec repli CPU) et sa page de démonstration
tools/                glowtool (CLI) et le générateur d'exemples
include/glow.h        l'API C
samples/              les exemples
samples/backdrops/    les décors, en .glow et en PNG
tools/scenes/         les grandes scènes, une par fichier
```
