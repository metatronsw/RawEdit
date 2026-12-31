# PLAN-NATIVE: közös Apple-felület és saját Markdown-nézet

2026-12-31. **Az irány elfogadva (9. fejezet), az 1. lépés kész.** Kinek szól: a RawEdit
következő munkameneteinek és a ThinkNodesnak (nekik főleg az 1., a 7. és a 9. fejezet).

A vizsgált állapot (a 2. fejezeté): RawEdit `b9dac62`, ThinkNodes `89a21130`.
Jelek: **[E]** most lefordítva, lefuttatva vagy megmérve; **[K]** a kódból kiolvasva;
**[B]** becslés, a lépés előtt meg kell nézni.

## 1. Röviden

- Az elképzelés megvalósítható, a mag szerkezete alkalmas rá. A `RawEditKit` (14 100 sor)
  egyetlen sora sem függ AppKittől, és iOS-re is lefordul.
- **AppKit és UIKit**: közös lehet a rajz, a vezérlés és a Markdown-nézet tördelése. Külön
  ág kell a bevitelnek (billentyűzet, érintés, kijelölés), a görgetésnek, a vágólapnak, a
  fájlelérésnek és az app keretének.
- **Félkövér és dőlt a rácson**: kész, a terminálban is. A motor aláhúzni is tud, a Markdown nem él vele.
- **Saját Markdown-nézet**: Core Texttel, blokkonként, csak a látható részre. Ehhez saját
  elemző kell (11. fejezet); a cmark és a WebKit megmarad külön választható csomagban.
- **A kulcsdarab egy közös blokkindex** a magban. Erre épül a 256 KB fölötti színezés, a nagy
  fájlok formázott nézete és a címsorok listája is.
- **Következmény a korábbi tervekre**: a WebKites nézet blokkonkénti átalakítása (`TODO.md`;
  ThinkNodes C1) és UIKites átirata (ThinkNodes D1) feleslegessé válik.

## 2. Mi igaz most az állításokból

| Állítás | Ma |
|---|---|
| A mag közös, több felületet szolgál ki | **Igaz.** Terminál és macOS; a ThinkNodes Mac-appja is erre épül. |
| Nagy fájlok biztonságosan, kicsik a memóriában | **Igaz.** 10 MB-ig memória, fölötte darabokban olvas; napló védi a szerkesztést és a mentést. |
| Rács, egyenszélességű betűvel | **Igaz.** |
| Kódszínezés a magban | **Igaz, korláttal**: a Markdown, a JavaScript és a Swift csak 256 KB-ig színes. Próba: 200 KB-os `.md` képernyőjén 517 színes cella, 1 MB-oson 0 **[E]**. |
| Félkövér, dőlt, aláhúzott a magban | **Nem igaz még.** Az 1. lépés óta igaz (4.1). |
| A Markdown színezője már működik, csak a kiemelés hiányzik | **Részben.** A jelek látszottak és halványak voltak, de a félkövér és a dőlt ugyanazt a színt kapta, egymásba ágyazva és két soron át nem működött. Kijavítva (4.1). |
| Csak macOS-es felület van | **Igaz.** iOS-re a nézetcsomagból csak a rajzoló és a paletta fordul, a Markdown-csomag ott üres **[E]**. |
| A nézethez külső C-könyvtár kell | **Igaz**: cmark-gfm, bemásolva, 35 500 sor. A lapot WebKit rajzolja. |
| A RawEdit a ThinkNodes része | **Igaz, másolatként.** Mind a négy csomag fájljai azonosak a mieinkkel **[E]**. A letöltött swift-cmarkot már elhagyta (a mi `CLAUDE.md`-nk ezt még teendőként írja). |
| A WASM megoldott | **A színezőre és a Markdown-motorra igaz.** A szerkesztő magja nem fordul WASM-ra, és nem is cél. |

## 3. AppKit és UIKit: mi közös, mi külön

### 3.1 Vizsgálat

Mind a négy csomag lefordul iOS 16-ra, készülékre és szimulátorra is (Xcode 15.2, Swift 5.9)
**[E]**. Futtatva iOS-en semmi nem volt.

| Darab | Sor | Ma | Javaslat |
|---|---|---|---|
| `GridPainter` (rajz), `EditorPalette` | 255 | közös | marad közös |
| `CoreTextRenderer`, `FrameRenderer` | 142 | AppKit | közös törzs, vékony `NSView` / `UIView` |
| `EditorPanel` (vezérlés) | 417 | AppKit | **kettéválik**: közös `EditorController`, és rendszerenként vékony panel |
| `GridView` (bevitel) | 381 | AppKit | **külön ág**: macOS marad, iOS-re új |
| `MarkdownSplitPanel` | 218 | AppKit | közös logika, külön elrendezés |
| `MarkdownPreview` (WebKit) | 394 | macOS | marad macOS-en, választhatóként |
| a RawEdit app (`Sources/Mac`) | 1551 | AppKit | macOS-é marad; iOS-re külön app |

Az `EditorController`-be kerül: `wake`/`drain`, `tick`, villogás, a frissítés sorrendje, a
`Session` kérdései, a sorvégek átalakítása, a `delegate` és a `companion` értesítése.

### 3.2 Miért nem egyetlen nézet

- **Szövegbevitel**: iOS-en az automatikus javítás, a diktálás, a kijelölőfogantyú és a nagyító
  teljes `UITextInput`-ot kíván. A rendszer ott nagy szövegrészeket is kérhet, ezt óriásfájlnál
  korlátozni kell.
- **Görgetés**: iOS-en a képpontos, lendületes görgetés alapelvárás; a rács ma egész sorokat lép.
- **Fájlok**: az iOS homokozója miatt több feltevésünk nem áll meg (3.4).
- **Elvetve**: Catalyst (a ThinkNodes tapasztalata szerint az eszközláncunkban nincs hozzá
  könyvtár), és a rács SwiftUI-ban rajzolva (kevesebb befolyás a rajzra és a bevitelre).

### 3.3 Ami a magba kerül, és a Macnek is jó

- **Soron belüli eltolás**: az `Editor` a felső sor mellett egy képpontnyi eltolást is kezel, és
  eggyel több sort ad ki. Ebből lesz a sima görgetés mindkét rendszeren; a terminálban az
  eltolás mindig 0.
- **Szerkesztés alatti szöveg** (holt billentyű, kínai, japán bevitel): ma a Macen sem látszik.
  Egy közös állapot az `Editor`-ban mindkét rendszernek megoldja.

### 3.4 iOS-en javítandó a magban

- **Napló helye**: a fájlválasztóból kapott fájl mellé nem írhatunk. A saját mappás tartalék
  megvan, de a napló nevét a teljes útvonalból képezzük **[K]**. Az app mappájának útvonala
  frissítéskor megváltozhat, és akkor a napló nem kerülne elő. Más azonosító kell.
- **Mentés új másolatba** (`.rewrite`, `--safe-save`): az eredeti mellé ír ideiglenes fájlt
  **[K]**, ez iOS-en ott nem megy. A saját mappán át, naplóval védve kell megoldani.
- **iCloud és más szolgáltatók**: `NSFileCoordinator` kell az olvasás és az írás köré.
- **Háttérbe kerülés**: előtte ki kell üríteni a naplót és leállítani a háttérmunkát.
- **`DocumentGroup` nem jó**: egyben olvasná be a fájlt. Saját fájlválasztó kell.

### 3.5 Sebesség

Egy teljes képernyő (100 × 56 cella, kétszeres felbontás) kirajzolása 2,7 ms ezen a Macen,
processzorral **[E]**. A 120 Hz-es kijelző kerete 8,3 ms, tehát **Metal most nem kell**. iPhone-on
nincs mérve; ha ott nem fér bele, a `FrameRenderer` cserélhető.

## 4. Félkövér, dőlt, aláhúzott a rácson

### 4.1 Elkészült (1. lépés, 2026-12-31, nincs commitolva)

- **Motor**: a cella tud félkövért, dőltet és aláhúzottat (`CellStyle`), a `CodeTextStyle` a nyelv
  felől ugyanezt a hármat. A `Cell` mérete nem nőtt. A kiemelés a kijelölésben is látszik.
- **Markdown a szabvány szerint**: `*x*` és `_x_` dőlt, `**x**` és `__x__` félkövér, egymásba
  ágyazva, címsorban, táblázatban és több soron át is. **Aláhúzást nem ad**, az `<u>` sem. A jelek
  láthatók maradnak és nem kapnak kiemelést.
- **A tokenek változatlanok**: a stílusok külön hívásból jönnek (`CodeLanguageKind.textStyles(in:)`),
  ezért a `highlight.json`, a HTML és a WASM-felület ugyanaz. A többsoros `**…**` betűi ezért
  félkövérek, de a színük sima.
- **Mac**: a betű saját félkövér és dőlt változata; ha nincs, dupla, illetve döntött rajz.
  **Terminál**: `ESC[1m`, `ESC[3m`, `ESC[4m`.
- **Összevetve a cmarkkal**: legalább 87 000 véletlen szöveg, a szabvány példái és a tár saját `.md`
  fájljai, eltérés nélkül **[E]**. Kimarad belőle a nyers HTML-t, lábjegyzet-hivatkozást vagy
  `[a][b]`-t tartalmazó szöveg. A teszt a tárban marad.
- **Ára**: 279 KB valódi Markdownon 3,6 ms a színezés 1,6 ms-a mellett (release) **[E]**; minden
  gépeléskor lefut a fájl elejétől a képig. Ezt a blokkindex (5.) szünteti meg.

### 4.2 Ami közelítés maradt

- 256 KB fölött a Markdownnak se színe, se kiemelése nincs (5. fejezet).
- A `[szöveg][név]` mindig linknek számít, akkor is, ha a név sehol nincs megadva; a magában álló
  `[név]` soha. Csak az számít, ha a kiemelés jele a szögletes zárójelen átnyúlik.
- A ritkább írások írásjeleit nem ismeri annak; az európaiakat és a kelet-ázsiaiakat igen.
- Áthúzás a rácson nincs; a cellában van még hely rá.

## 5. Blokkindex: a közös alap

Ma a színezés és a nézet is a fájl elejéről indul, mert egy nyitott kódblokk (` ``` `) bárhonnan
hathat. Megoldás: a háttérben, a sorindexhez hasonlóan, kb. 64 KB-onként feljegyezzük az elemző
állapotát (nyitott kerítés, lista, idézet).

- **Pontos** eredményt ad, nem becslést, ha az index odaért; addig becsül.
- **Memória**: 10 GB-os fájlnál kb. 160 000 bejegyzés, pár MB **[B]**.
- **Szerkesztés után** csak az érintett rész készül újra.
- **Mellékterméke**: a címsorok listája és a `[név]: cím` hivatkozások, felső korláttal.
- **Haszna**: a Markdown bármekkora fájlban színes lehet, a terminálban is, és a nézet bárhol
  megnyitható.

## 6. Saját Markdown-nézet

### 6.1 Hol megy el ma az idő [E]

Ismétlődő mintaszöveg, release build, ez a Mac, a szál processzorideje:

| Szöveg | A mi színezőnk | cmark, csak a fa | cmark, HTML-ig | A cmark fájának memóriája |
|---|---|---|---|---|
| 256 KB | 1,8 ms | 19 ms | 27 ms | kb. 2 MB |
| 1 MB | 8 ms | 84 ms | 146 ms | kb. 21 MB |
| 2 MB | 21 ms | 189 ms | 262 ms | kb. 45 MB |
| 8 MB | 68 ms | 740 ms | 1064 ms | kb. 194 MB |

Korábbi mérés (`CLAUDE.md`, debug build): az első lap WebKittel 1 MB-nál 0,3 s, 2 MB-nál 1,9 s,
8 MB-nál 6 s. A legtöbbet tehát a WebKit elhagyása hozza, utána a cmarké.

Core Texttel **egy képernyőnyi bekezdés tördelése 1 ms, kirajzolása 3 ms [E]**. Ha csak a látható
rész készül el, a fájl mérete nem számít. (1 MB teljes tördelése 270 ms és 25 MB lenne, ezért nem
tördelünk előre mindent.)

### 6.2 Felépítés

| Réteg | Hol | Mit csinál |
|---|---|---|
| Elemző | `RawEditKit`, új cél, csak szabványkönyvtár | blokkok tömör tömbökben, bájthelyekkel; a sorok belseje csak a látható blokkokra |
| Tördelés és rajz | új, közös Apple-réteg (Core Text, `CGContext`) | blokkonként gyorsítótárazott sorok, felső korláttal |
| Nézet | vékony `NSView` / `UIView` | görgetés, kijelölés, linkek, kisegítő lehetőségek |

- **Gépeléskor** csak a megváltozott blokk készül újra.
- **A görgetés helye** blokkhoz és bájthoz kötött, nem a teljes magassághoz; a nem látott részek
  magassága becslés, ezért a görgetősáv nagy fájlnál közelítő.
- **Követés oda-vissza**: a blokk ismeri a bájthelyét, így a lapról is lehet a forrásra ugrani.
- **Tudása**: címsorok, bekezdés, listák, feladatlista, idézet, táblázat, színezett kódblokk, kép,
  link, áthúzás, lábjegyzet. Részletesen a 11. fejezetben.

### 6.3 Amit a WebKit ingyen adott, és meg kell írni

Szövegkijelölés és másolás blokkokon át, VoiceOver, keresés a lapon, széles táblázat oldalra
görgetése, képek betöltése és átméretezése, nyomtatás. Ez a munka nagyobb fele, nem az elemző.

### 6.4 A helyesség őre

A szabvány 672 és a GitHub-bővítések 30 példája, valamint a ThinkNodes mintái már a tárban vannak.
A saját elemző fájából a **teszt** HTML-t ír, és ezt a cmark kimenetével veti össze. Így a natív
nézet és a ThinkNodes webes nézete ugyanazt mutatja. A szándékos eltéréseket listában vezetjük.

### 6.5 Csomagok

- `RawEditMarkdown`: az osztott panel és a natív nézet, WebKit nélkül.
- `RawEditMarkdownWeb` (új termék): a mostani WebKites nézet. **Marad és működik**: összehasonlításhoz,
  és hogy legyen hol megjeleníteni azt, amihez böngésző kell (Mermaid, képletek). Ezeket ma még ez
  sem tudja. A rendszer többi része nem függhet tőle.
- `RawEditMarkdownEngine` (cmark, HTML): változatlan. A ThinkNodes szervere, WASM-modulja és
  SVG-rajzolója is erre épül.
- **Később mérlegelhető**: ha a saját elemző bájtra egyező HTML-t ad, a cmark mindenhol kiváltható.
  Ez külön döntés, a natív nézethez nem kell.

## 7. A ThinkNodes és más programok

### 7.1 Mit lehet beemelni

| Igény | Csomag | Hol fut |
|---|---|---|
| csak kódszínezés | `RawEditHighlight` | bárhol, WASM-ban is |
| nagy fájl olvasása, keresése, darabokban kiadása | `RawEditCore` | macOS, iOS, Linux |
| szerkesztő saját felülettel | `RawEditSession` | macOS, iOS, Linux |
| Markdown HTML-ként | `RawEditMarkdownEngine` | szerver, WASM, Apple |
| kész szerkesztőnézet | `RawEditViews` | macOS; iOS a 8. lépés után |
| kész Markdown-nézet | `RawEditMarkdown` | macOS; iOS a 7. lépés után |

- **Streamelés**: darabokban olvasni ma is lehet (`DocumentSnapshot.read`, `write`). Folyamatosan
  érkező, növekvő szöveghez nincs külön felület; ha ez a cél, külön kell megtervezni.
- **Android, Windows**: csak a mag jöhet szóba, saját felülettel. Most nem vizsgáltam; Windowson
  soha semmi nem futott.

### 7.2 Mi változik a ThinkNodesnak

| Mi | Hatás |
|---|---|
| félkövér, dőlt a rácson | szinkronnal megkapja a Mac-app; a tokenek és a WASM nem változnak |
| `EditorController` | az `EditorPanel` nyilvános neve és hívásai maradnak |
| natív Markdown-nézet | **a befogadó kódja változik**: a `Source.html` és a stíluslap helyett paletta és betűk; a képek függvénye marad |
| WebKites nézet külön termékben | aki megtartja, annak egy `import` és a típusnevek helye változik |
| UIKites szerkesztő | kiválthatja a mostani `UITextView`-s `TextFileEditor.swift`-et |

### 7.3 Kérések a ThinkNodes felé

1. A C1 (blokkonkénti WebKites nézet) és a D1 (WebKites nézet UIKitre) **várjon**; a saját iOS-es
   nézetük addig marad.
2. Elfogadják-e, hogy az appban a formázott nézet stílusa ne CSS-ből, hanem palettából jöjjön? A
   web és a natív app ezután nem képpontra, csak felépítésében egyezik.
3. Mi kell nekik az iOS-es szerkesztőből elsőként (Pencil, külső billentyűzet, diktálás)?
4. Mit értenek streamelés alatt: nagy fájl darabokban, vagy folyamatosan érkező szöveg?
5. A `GithubMarkdownBox.swift` közvetlenül a cmark fáját járja be. Maradhat; ha később a saját
   elemzőre váltana, a fa nyilvános alakját velük egyeztetjük.

## 8. Lépések

Mindegyik önmagában kész állapotot ad; a terminál és a Mac app közben végig működik.

| # | Lépés | Méret | Előfeltétel |
|---|---|---|---|
| 1 | Félkövér, dőlt, aláhúzott: mag, terminál, Mac. **Kész** | S–M | – |
| 2 | `EditorController` leválasztása, a Mac viselkedése változatlan | M | – |
| 3 | Blokkindex; Markdown-színezés bármekkora fájlban | L | 1 |
| 4 | Saját Markdown-elemző, összevetve a cmarkkal | L | 3 |
| 5 | Natív nézet macOS-en, a WebKites mellett, kapcsolóval | L | 2, 4 |
| 6 | Képpontos görgetés és a szerkesztés alatti szöveg (Mac) | M | 2 |
| 7 | Natív Markdown-nézet iOS-en | M | 5 |
| 8 | UIKites szerkesztő, a 3.4 javításaival | L | 2, 6 |
| 9 | Egyszerű bemutató app iPadre és iPhone-ra | S | 7, 8 |
| 10 | A natív nézet lesz az alap, a WebKites választható | S | 5, a 6.3 pótlása |

**Sorrend** (elfogadva): a Markdown-ág (3–5.) megy előre, utána az iOS-es szerkesztő. A 2. lépés az
5. előfeltétele, ezért közben sorra kerül.

**Később, külön megbeszélve:**
- **Saját, Markdown-szerű formátum**, amely a színezést és az aláhúzást is kezeli. A rács az
  aláhúzást már tudja; tetszőleges betűszínhez a cellában új hely kell, mert ott ma csak a
  tokenfajták férnek el **[K]**.
- **A meglévő, rács alapú Metal megjelenítő** beépítése: választható felület, külön buildben. A helye
  a `FrameRenderer`; a kódját még nem láttam.

**Átadás a ThinkNodesnak**: az 1., 3., 5., 7. és 8. lépés után.

**Feltétel minden lépésnél**: zöld tesztek, Swift 5.9 és 6, a `PerformanceTests` nem romlik, a
színező és az elemző WASM-ra fordítható marad.

### Kockázatok

- **A natív nézet kijelölése és kisegítő lehetőségei**: könnyű alábecsülni. Ezért marad mellette a
  WebKites, amíg nem egyenértékű.
- **iOS-próba**: az érintést és a billentyűzetet valódi készüléken kell nézni. A ThinkNodes terve
  szerint az iPhone-ra telepítés útja erről a gépről még nincs meg.
- **A 8. lépés `UITextInput`-ja** óriásfájlnál: a rendszer elvárásai kis szövegre készültek. Előbb
  kis próba kell.

## 9. Döntések

Elfogadva (2026-12-31):
1. **A `_` a szabvány szerint** dőlt, a `__` félkövér. A motor tud aláhúzni, a Markdown nem kér.
2. **A WebKites nézet marad**, de választható, nem nélkülözhetetlen rész.
3. **Előbb a Markdown-ág**, utána az iOS-es szerkesztő.
4. **iOS-re csak egyszerű bemutató app** készül; a lényeg, hogy a ThinkNodes és mások beágyazhassák.
5. **A saját elemző első változata csak az alapkészletet tudja** (11.2), pontosan a szabvány és a
   GitHub-bővítések szerint.
6. **Nyers HTML-címke egyelőre nem látszik** a natív nézetben, a `<br>` és az `<u>` sem; később dönthető.
7. **HTML-t később írhat az elemző**, ha a natív nézet kész; addig a cmark marad. Úgy kell megírni,
   hogy ez lehetséges legyen.

## 10. Mi nem lett ellenőrizve

- iOS-en semmi nem futott, csak lefordult; iPhone-on és iPaden nincs mérés. Az 1. lépés kódja
  iOS-re még le sem lett fordítva.
- Linuxon az 1. lépés nem futott; macOS-en Swift 6.0.3-mal és 5.9-cel fordul, a WASM-próba is megy.
- A mérések egy gépről valók; a 6.1 mintája mesterséges, a memóriaértékek közelítők.
- A ThinkNodes tárát csak olvastam. A szerverét és a webes felületét nem néztem át részletesen.

## 11. Mit tud a saját Markdown-elemző

### 11.1 Feladata

Bájtokból blokkok és szövegrészek listája, bájthelyekkel. Nem rajzol és nem ír HTML-t. Három
felhasználója van: a natív nézet, a rács kiemelése (a mostani `MarkdownStyles` ebbe olvad bele) és a
címsorok listája.

### 11.2 Alapkészlet: amit a GitHub és a mostani nézet is tud

| Blokkok | Soron belül |
|---|---|
| címsor (`#` és aláhúzott), bekezdés | félkövér, dőlt, áthúzott |
| felsorolás, számozott lista, feladatlista | kód |
| idézet, egymásba ágyazva is | link, kép, `[név]` hivatkozás |
| kódblokk (kerített, behúzott), nyelvvel | `<cím>` és csupasz webcím |
| táblázat, oszlopigazítással | lábjegyzet |
| elválasztó vonal | kemény sortörés, `\` jelek, `&amp;`-féle nevek |

Nyers HTML: felismeri és kihagyja, mint ma. Őre a szabvány 672 és a bővítések 30 példája, meg a
véletlen szövegek összevetése a cmarkkal.

### 11.3 Tulajdonságok, amelyek miatt saját kell

- **Bárhonnan folytatható**: a blokkindex állapotából indul, nem a fájl elejéről.
- **Kétlépcsős**: a blokkok előre, a sorok belseje csak a látható részre.
- **Tömör**: blokkonként néhány szám, nem külön objektumok; a szöveget nem másolja.
- **Kiszámítható**: az idő csak a szöveg hosszával nő, bármi van benne; a mélységnek korlátja van.
- **Csak szabványkönyvtár**, WASM-ra is fordul, tehát a ThinkNodes böngészőben is használhatja.
- **Pontos helyek**: minden rész tudja, melyik bájtokból lett, a jelei külön. Ez kell a követéshez és
  a lapról a forrásra ugráshoz.

### 11.4 Bővítések: az első változatban egyik sincs

Ha később bekerülnek, mind kikapcsolható legyen.

| Bővítés | Példa | Később |
|---|---|---|
| fejléc a fájl elején (YAML) | `---` … `---` | érdemes: ma vonalnak és címsornak látszik |
| GitHub-figyelmeztetés | `> [!NOTE]` | érdemes |
| néhány ártalmatlan címke | `<br>`, `<sub>`, `<sup>`, `<kbd>`, `<u>` | külön döntéssel (az `<u>` már aláhúzás) |
| képlet | `$x$`, `$$…$$` | csak felismeri; rajzolni a WebKites nézet tudná |
| Mermaid | `` ```mermaid `` | kódblokk marad, a befogadó adhat hozzá képet |
| kiemelés, emoji, `[[wiki]]` | `==x==`, `:smile:` | nem; a saját formátumé lehet |

**Előkészítés a saját formátumnak**: a jelek és jelentésük egy táblában legyenek, ne a kódban
szétszórva. Így az új formátum ugyanazt az elemzőt kapja más táblával, a Markdowné pedig szabványos
marad.
