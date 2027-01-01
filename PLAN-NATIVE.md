# PLAN-NATIVE: közös szövegmag, Apple-felület és saját Markdown-nézet

2026-12-31. **Az irány elfogadva (9. fejezet), mind a 12 lépés elkészült (8. fejezet); az eredmények a
12.6–12.18-ban, amit senki nem próbált ki, az a végükön.** Átdolgozva ugyanaznap a ThinkNodes közös
szerkesztője miatt (12. fejezet): új a sorrend, és a szövegmag WASM-ra is készül. Kinek szól: a
RawEdit következő munkameneteinek és a ThinkNodesnak (nekik főleg az 1., a 7–9. és a 12. fejezet).

A vizsgált állapot (a 2. fejezeté): RawEdit `b9dac62`, ThinkNodes `89a21130`.
Jelek: **[E]** most lefordítva, lefuttatva vagy megmérve; **[K]** a kódból kiolvasva;
**[B]** becslés, a lépés előtt meg kell nézni.

## Elért eredmények (2027-01-01)

Mind a 12 lépés kész (`0c17f75`). A részletek és a mérés körülményei a 12. fejezetben; minden idő kiadási
fordítással, i5-7600-as Macen **[E]**.

**Mit tud most**
- Egy mag minden felületnek: terminál, macOS, iOS, és WASM-ban a böngésző. A próbákban a WASM és a natív kép azonos.
- A formázott Markdown-lapot a RawEdit maga elemzi, tördeli és rajzolja, WebKit és cmark nélkül, Macen és iOS-en.
  Az elemző HTML-je bájtra egyezik a cmarkéval, két szándékos eltéréssel (12.12).
- Markdown-színezés, félkövér és dőlt bármekkora fájlban.
- Képpontos görgetés, a szerkesztés alatti szöveg megjelenítése, érintéses szerkesztő iOS-re.
- Mentés és napló homokozóban is, megszakítás után befejezhetően.

**Mennyivel gyorsabb**

| | Előtte | Most |
|---|---|---|
| a formázott lap legnagyobb fájlja | 2 MB | 64 MB (iOS-en 32 MB) |
| első lap, 1 MB | 301 ms (WebKit) | 49 ms |
| első lap, 2 MB | 338 ms (WebKit) | 66 ms |
| első lap, 8 MB | nem volt | 171 ms |
| első lap, 32 MB | nem volt | 623 ms |
| első ugrás a lapon, 2 MB | 1307 ms (WebKit) | kb. 1 ms |
| gépelés 200 KB-os Markdownban | 2,71 ms | 0,28 ms |
| Markdown színezése | 256 KB-ig | bármekkora fájlban |
| Markdown HTML-re, 8 MB | 520 ms (cmark) | 272 ms (saját; a lap nem ezt használja) |

**Ellenőrizve**: 305 teszt macOS-en; Swift 5.9 és 6.0.3; a WASM-próba 7 mintán; a bemutató app a felhasználó
iPhone 12 Pro Maxán elindul, a szöveg és a lap is működik.

**Ami nyitva maradt**: a kipróbálatlan részek a 12.13–12.18 végén, az ismert gyengeségek a `TODO.md` elején.

## 1. Röviden

- Az elképzelés megvalósítható, a mag szerkezete alkalmas rá. A `RawEditKit` (14 100 sor)
  egyetlen sora sem függ AppKittől, és iOS-re is lefordul.
- **AppKit és UIKit**: közös lehet a rajz, a vezérlés és a Markdown-nézet tördelése. Külön
  ág kell a bevitelnek (billentyűzet, érintés, kijelölés), a görgetésnek, a vágólapnak, a
  fájlelérésnek és az app keretének.
- **Félkövér és dőlt a rácson**: kész, a terminálban is. A motor aláhúzni is tud, a Markdown nem él vele.
- **Saját Markdown-nézet**: Core Texttel, blokkonként, csak a látható részre. Ehhez saját
  elemző kell (11. fejezet); a cmark és a WebKit megmarad külön választható csomagban.
- **Az alap egy fájlkezelés nélküli szövegmag** (12.2): a RawEdit, a ThinkNodes Mac- és
  iPad-appja és a böngésző is ugyanazt használja. Ez készül el először.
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
| A RawEdit a ThinkNodes része | **Igaz, másolatként.** Mind a négy csomag fájljai azonosak a mieinkkel **[E]**. A letöltött swift-cmarkot már elhagyta (a `100ff6f` óta a mi `CLAUDE.md`-nk is így írja). |
| A WASM megoldott | **A színezőre és a Markdown-motorra igaz.** A szerkesztő magja ma nem fordul WASM-ra; a szövegmaggal cél lett (12.2). |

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

### 4.1 Elkészült (1. lépés, 2026-12-31, `100ff6f`)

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
- **Elkészült** (5. lépés, 12.11).
- **A szövegmagra épül** (3. lépés), ezért csak utána készül: így nem kell kétszer megírni.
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
| Tördelés | `RawEditKit`, csak szabványkönyvtár, ha a P2 sikerül (12.4) | sorok a betű szélességtáblájából, minden kliensen azonosan |
| Rajz | új, közös Apple-réteg (Core Text, `CGContext`) | a kész sorok kirakása, blokkonként gyorsítótárazva, felső korláttal |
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
A saját elemző HTML-kimenetét a teszt a cmarkéval veti össze. Így a natív
nézet és a ThinkNodes webes nézete ugyanazt mutatja. A szándékos eltéréseket listában vezetjük.

### 6.5 Csomagok

- `RawEditMarkdown`: az osztott panel és a natív nézet, WebKit nélkül.
- `RawEditMarkdownWeb` (új termék): a mostani WebKites nézet. **Marad és működik**: összehasonlításhoz,
  és hogy legyen hol megjeleníteni azt, amihez böngésző kell (Mermaid, képletek). Ezeket ma még ez
  sem tudja. A rendszer többi része nem függhet tőle.
- `RawEditMarkdownEngine` (cmark, HTML): változatlan. A ThinkNodes szervere, WASM-modulja és
  SVG-rajzolója is erre épül.
- Ha a saját elemző minden mintán bájtra egyező HTML-t ad, a cmark mindenhol kiváltható (9.7).

## 7. A ThinkNodes és más programok

### 7.1 Mit lehet beemelni

| Igény | Csomag | Hol fut |
|---|---|---|
| csak kódszínezés | `RawEditHighlight` | bárhol, WASM-ban is |
| nagy fájl olvasása, keresése, darabokban kiadása | `RawEditCore` | macOS, iOS, Linux |
| szerkesztő saját felülettel | `RawEditSession` | macOS, iOS, Linux |
| szöveg, visszavonás, szerkesztés fájl nélkül | a szövegmag, a 3. lépés után | bárhol, WASM-ban is |
| Markdown HTML-ként | `RawEditMarkdownEngine` | szerver, WASM, Apple |
| kész szerkesztőnézet | `RawEditViews` | macOS; iOS a 10. lépés után |
| kész Markdown-nézet | `RawEditMarkdown` | macOS; iOS a 9. lépés után |

- **Streamelés**: a módosítások folyamatos ki- és bevezetése a 3. lépésben készül (12.3). A
  darabokban letöltött nagy fájl későbbi, külön terv; olvasni darabokban ma is lehet
  (`DocumentSnapshot.read`, `write`).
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

### 7.3 A ThinkNodes válaszai a kérdéseinkre (2026-12-31)

1. A C1 és a D1 lépésük **elmarad**.
2. A paletta CSS helyett jó. Az viszont nem elég, hogy a web és az app csak felépítésében egyezik:
   **a sortörésnek minden kliensen azonosnak kell lennie** (12.4).
3. iOS-en elsőként képernyő-billentyűzet, kijelölés és külső billentyűzet kell; a diktálás és a
   Pencil később.
4. Streamelés alatt most a módosítások folyamatos ki- és bevezetését értik.
5. A `GithubMarkdownBox` átmenetileg marad a cmarkon, a közös tördelő váltja ki.

## 8. Lépések

Mindegyik önmagában kész állapotot ad; a terminál és a Mac app közben végig működik.

| # | Lépés | Méret | Előfeltétel |
|---|---|---|---|
| 1 | Félkövér, dőlt, aláhúzott: mag, terminál, Mac. **Kész** | S–M | – |
| 2 | **Két próba, éles kód nélkül.** P1: a rács rajza idegen felületen, nagyítva, eltolva, képpontra azonos-e nyugalomban és szerkesztve. P3: a szövegmag WASM-ban, 1 MB-os szöveggel. **Kész, mindkettő járható** (12.6) | S–M | – |
| 3 | **Szövegmag** leválasztása (12.2), a módosítások kiadása, bevezetése és összehangolása (12.3), a rács szabályai és a közös szélességtábla (12.1). **Kész** (12.9) | L | 2 |
| 4 | `EditorController`, dobozba ágyazás, pontos cellaszélesség, parancslista (12.1). **Kész** (12.10) | L | 3, P1 |
| 5 | Blokkindex; Markdown-színezés bármekkora fájlban. **Kész** (12.11) | L | 3 |
| 6 | Saját Markdown-elemző, HTML-kimenettel, összevetve a cmarkkal. **Kész** (12.12) | L | 5 |
| 7 | Közös tördelő (külön, előbb átadva), majd natív nézet macOS-en, a WebKites mellett, kapcsolóval. **Kész** (12.13, 12.14) | L | 4, 6, a P2 próba |
| 8 | Képpontos görgetés és a szerkesztés alatti szöveg (Mac). **Kész** (12.15) | M | 4 |
| 9 | Natív Markdown-nézet iOS-en. **Kész** (12.16) | M | 7 |
| 10 | UIKites szerkesztő, a 3.4 javításaival. **Kész** (12.17) | L | 4, 8 |
| 11 | Egyszerű bemutató app iPadre és iPhone-ra. **Kész** (12.18) | S | 9, 10 |
| 12 | A natív nézet lesz az alap, a WebKites választható. **Kész** (12.14) | S | 7, a 6.3 pótlása |

**Sorrend**: előbb a közös alap (2–4.), utána a Markdown-ág (5–7.), végül az iOS-es szerkesztő. A
korábbi terv a Markdown-ágat vitte előre; ennek ára, hogy a 256 KB fölötti Markdown-színezés
később készül el. A 3. lépés önmagában is hasznos a ThinkNodesnak: a különbség alapú szinkronja
ennek a kimenetére köthető.

**Később, külön megbeszélve:**
- **Saját, Markdown-szerű formátum**, amely a színezést és az aláhúzást is kezeli. A rács az
  aláhúzást már tudja; tetszőleges betűszínhez a cellában új hely kell, mert ott ma csak a
  tokenfajták férnek el **[K]**.
- **A meglévő, rács alapú Metal megjelenítő** beépítése: választható felület, külön buildben. A helye
  a `FrameRenderer`; a kódját még nem láttam.

**Átadás a ThinkNodesnak**: az 1., 3., 4., 5., 7., 9. és 10. lépés után.

**Feltétel minden lépésnél**: zöld tesztek, Swift 5.9 és 6, a `PerformanceTests` nem romlik, a
színező, a szövegmag, az elemző és a tördelő WASM-ra fordítható marad.

### Kockázatok

- **A natív nézet kijelölése és kisegítő lehetőségei**: könnyű alábecsülni. Ezért marad mellette a
  WebKites, amíg nem egyenértékű.
- **iOS-próba**: az érintést és a billentyűzetet valódi készüléken kell nézni. A ThinkNodes terve
  szerint az iPhone-ra telepítés útja erről a gépről még nincs meg.
- **A szövegmag leválasztása** a napló és a mentés alól húzza ki az alapot. Kizárólag úgy
  mehet, hogy a naplózás és a mentés hibabefecskendezéses tesztjei változatlanul átmennek, és
  óriásfájlon a sebesség méréssel igazoltan nem romlik.
- **Két gazdája van a magnak**: ami a ThinkNodesnak kell, az nem lassíthatja és nem bonyolíthatja a
  RawEditet. Ha a kettő ütközik, beállítás lesz belőle, vagy a felhasználó dönt.
- **A 10. lépés `UITextInput`-ja** óriásfájlnál: a rendszer elvárásai kis szövegre készültek. Előbb
  kis próba kell.

## 9. Döntések

Elfogadva (2026-12-31):
1. **A `_` a szabvány szerint** dőlt, a `__` félkövér. A motor tud aláhúzni, a Markdown nem kér.
2. **A WebKites nézet marad**, de választható, nem nélkülözhetetlen rész.
3. **Előbb a közös alap** (szövegmag, `EditorController`), utána a Markdown-ág, végül az iOS-es
   szerkesztő. (Korábban a Markdown-ág volt elöl; módosítva 2026-12-31.)
4. **iOS-re csak egyszerű bemutató app** készül; a lényeg, hogy a ThinkNodes és mások beágyazhassák.
5. **A saját elemző első változata csak az alapkészletet tudja** (11.2), pontosan a szabvány és a
   GitHub-bővítések szerint.
6. **Nyers HTML-címke egyelőre nem látszik** a natív nézetben, a `<br>` és az `<u>` sem; később dönthető.
7. **Az elemző a 6. lépésben HTML-t is ír**; ha minden mintán egyezik, a cmark kiváltható. (Korábban a
   natív nézet utánra szólt; módosítva 2026-12-31, mert a ThinkNodes webes átállása erre épül.)
8. **A szövegmag WASM-ra is forduljon.** (Korábban nem volt cél; módosítva 2026-12-31.)
9. **A RawEdit app és a terminál tördelése és cellaszélessége marad a mai**; a ThinkNodes
   beállításként kéri a sajátját (12.1).
10. **A jelek szélessége a Unicode szabványa szerint**, egy közös táblából; ez a RawEdit appot és a
    terminált is érinti (12.1).
11. **A mag összehangolja az egyidejű módosításokat** (12.3).

## 10. Mi nem lett ellenőrizve

(A terv készítésekor; a későbbi lépéseké a 12. fejezetben áll.)

- iOS-en semmi nem futott, csak lefordult; iPhone-on és iPaden nincs mérés. Az 1. lépés kódja
  iOS-re még le sem lett fordítva.
- Linuxon az 1. lépés nem futott; macOS-en Swift 6.0.3-mal és 5.9-cel fordul, a WASM-próba is megy.
- A mérések egy gépről valók; a 6.1 mintája mesterséges, a memóriaértékek közelítők.
- Az 1. lépés tesztjeit a készítője futtatta (203, mind átment); a commit előtt nem futottak újra.
- A szövegmagról csak egy próbafordítás van (12.2): működő WASM-változat nincs.
- A ThinkNodes tárát csak olvastam. A szerverét és a webes felületét nem néztem át részletesen.

## 11. Mit tud a saját Markdown-elemző

### 11.1 Feladata

Bájtokból blokkok és szövegrészek listája, bájthelyekkel. Nem rajzol; HTML-t külön író készít belőle. Három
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
marad. **A 6. lépésben ez nem készült el**: a jelek a kódban vannak, mert a cmarkkal bájtra egyező
viselkedés sok kivételt kíván. A saját formátum előtt kell pótolni.

## 12. Közös szerkesztő a ThinkNodesszal

Az ő tervük: `ThinkNodes/docs/plan/plan-kozos-szerkeszto.md`. A cél: egyetlen Swift-mag minden
kliensen, a böngészőben WASM-ként, a JavaScript csak közvetít. A fájl a vászon dobozában is
szerkeszthető, 1 MB-ig. **A RawEdit marad a mag gazdája**, a ThinkNodes másolatban veszi át;
mindkét munkamenet csak a saját tárát írja.

### 12.1 A hat kérésük

| Kérés | Válasz | Mi hiányzik nálunk |
|---|---|---|
| Rajz a vászon dobozában | igen, 4. lépés | A `GridPainter` már `CGContext`-be fest, nézet nélkül. Kell: átlátszó háttér (ma kitölti a területet), kívülről adott cellaszélesség, margó **[K]**. |
| Közös betűrács | igen, **beállításként**: a szabályok a 3., a cellaszélesség a 4. lépésben | Az eltérések lejjebb. A RawEdit és a terminál a maiét tartja. |
| Szövegmag Foundation nélkül | igen, 3. lépés | 12.2 |
| Módosítások ki és be | igen, 3. lépés | 12.3 |
| A Markdown-jelek bájthelye | igen, 6. lépés | már a 11.3 is így írja |
| Parancslista azonosítókkal | igen, 4. lépés | a `Command` megvan, azonosítója és nyilvános listája nincs |

**A két tördelés eltérései [K]:**

| Mi | RawEdit | ThinkNodes (`MonoRows`) |
|---|---|---|
| Cellaszélesség | fél pontra felfelé kerekítve | pontosan 1266/2048 em |
| Törési hely | szóköz és tabulátor után | kötőjel és kérdőjel után is |
| Sorvégi szóköz | nem lóghat ki, ezért egy éppen kiférő szó továbbléphet | kilóghat |
| Kétcellás jel | felsorolt tartományok | a pótpárok mind, így pl. a matematikai betűk is |
| Nulla széles jel | a Unicode kategóriája szerint | rövid lista |
| A szöveget záró sorvég után | van üres sor | ma nincs; **átállnak a miénkre** |

**Szélességek**: a törési szabály és a cellaszélesség beállítás, a jelek szélessége viszont **egyetlen
közös tábla**, a Unicode adataiból előállítva, mindkét programnak és a terminálnak is:

- U+0300 alatt minden jel 1 cella; a tabulátort a rács kezeli.
- `Mn`, `Me`, `Cf` kategória: 0. East Asian Width `W` és `F`: 2. Minden más: 1.
- **Összetett emodzsi** (elfogadva 2026-12-31): minden jel a saját szélességét kapja, az összekötő
  (U+200D) nullát; az összefűzött emodzsi részei külön látszanak, mint ma, tehát a rajzoló is külön
  rajzolja őket.
- **Színező jel (U+FE0F)**: maga nulla, de ha közvetlenül olyan 1 cellás jel után áll, amelynek a Unicode
  szerint van emodzsi-változata (`emoji-variation-sequences.txt`, a 0–9, `#`, `*` kivételével), az a jel
  2 cella lesz (❤ + FE0F, ⚠ + FE0F). 2 cellás jel után nem változtat. Sortörés nem választhatja el őket.
  A szélesség tehát egyetlen helyen függ a következő jeltől; ezt a tördelő, az oszlopszámolás és a hosszú
  sorok ellenőrzőpontjai is vegyék figyelembe.
- **Mi változik nálunk [E]**: a ✅ ❌ ⭐ ⚡ 🟢 ma 1, helyesen 2; a 🌶 ma 2, helyesen 1. A Unicode 13
  adataival mintegy 8600 jel tér el, szinte mind emodzsi és ritka írás; a betűk és az általános
  írásjelek nem. A tábla készítésekor a legfrissebb Unicode kell, és a változata legyen beleírva.

**Közös minták** (szöveg, oszlopszám, sorkezdetek bájtban): a ThinkNodes elkészítette, 46 eset, a
`grid-rows.json` a tárában (még nincs commitolva, itt még nem próbáltuk; az FE0F-re a
fenti szabályt követi). Három szabály, amely a leírásból hiányzott: nulla széles jel előtt nem törhet a sor; CRLF végén a
CR nem foglal cellát; kötőjel után nem ASCII betű előtt nincs törés, kérdőjel után van.

### 12.2 A szövegmag

Új cél a `RawEditKit`-ben, csak szabványkönyvtárral; a `RawEditCore` (fájl, mentés, napló) **ráépül**,
nem másolat készül. Benne: darabtábla, módosítás, visszavonás, sorindex, pillanatkép, és rajta az
`Editor` kurzora, kijelölése, rácsa és szerkesztési szabályai.

- **Próbafordítás másolaton** (Embedded Swift, wasm32) **[E]**: 95 hiba, szinte mind a fájlkezelés, a
  napló, az `NSLock` és az üzenetszövegek miatt. A `RawEditEditor` nem importál Foundationt. Ezek
  leválasztása után kevés igazítás kellett, és az egész lefordult és futott (12.6, P3).
- **A napló** ma a `Document`-be van beépítve. A szövegmag a változásait jelenti, a napló erre
  iratkozik fel, a mai sorrend és védelem megtartásával.
- **Zár**: a sorindex háttérszálon töltődik; WASM-ban nincs szál, ott a zár üres és az index azonnal kész.
- **Üzenetek**: a mag csak kódot ad, a szöveg a `Texts.swift`-ben marad.

**A nyilvános felület eredeti vázlata** (ami végül elkészült, az a 12.9-ben áll):

```swift
public final class TextBuffer {                  // szöveg, módosítás, visszavonás
	public init(bytes: [UInt8])
	public var count: Int { get }
	public var version: Int { get }              // minden változáskor nő
	public func bytes(in range: Range<Int>) throws -> [UInt8]
	public func snapshot() -> TextSnapshot       // Sendable, háttérmunkához

	public func replace(_ range: Range<Int>, with bytes: [UInt8], coalesce: Bool)
	public func apply(_ changes: [TextChange]) throws   // kívülről jött, nem a saját visszavonásba
	public func undo() -> Range<Int>?
	public func redo() -> Range<Int>?

	public var collectsChanges: Bool             // alapból nem; csak a szinkronhoz kell
	public func takeChanges() -> ChangeBatch     // ami az előző hívás óta történt, összevonva
	public func acknowledge(upTo version: Int)   // eddig a szerver is megkapta
}

public struct TextChange: Sendable {             // UTF-8 bájtokban
	public var offset: Int, removed: Int, inserted: [UInt8]
}
public struct ChangeBatch: Sendable {
	public var from: Int, to: Int                // melyik változatból melyikbe visz
	public var changes: [TextChange]             // sorrendben alkalmazandók
}

public struct GridRules: Sendable {              // a mai LayoutParams bővítése
	public var columns: Int, tabWidth: Int, wrap: WrapMode
	public var breaksAfterMarks: Bool            // kötőjel és kérdőjel után is
	public var hangsSpaces: Bool                 // a sorvégi szóköz kilóghat
}
```

Az `Editor` marad, ami ma: kurzor, kijelölés, parancsok, és a kész sorok (`Row`: bájthely, cellák,
stílusok). A böngésző ebből a látható sorokat kéri el, tartomány szerint. A kiadás **lekérdezés, nem
visszahívás** (`takeChanges`), mert az a WASM határán és a legfeljebb másodperces ütemhez is
egyszerűbb. A határfelület (`tc_…`) a ThinkNodesé.

### 12.3 Módosítások ki és be

**Ki**: minden változás megjelenik a `takeChanges`-ben: a gépelés, a csere, a visszavonás és a napló
visszaállítása is. A kívülről bevezetett változás nem, így nem verődik vissza a küldőjéhez.

**Be, a saját visszavonás megtartásával.** A visszavonási rekord ma hely, beszúrt hossz és a kivett
darabok **[K]**. Javaslat:

- A kívülről jött változás **megjelölt bejegyzésként** kerül a visszavonási sorba. A visszavonás
  átlépi: a legfelső saját lépést átszámolja a fölötte álló kívülről jöttekre, és azt fordítja meg.
  Így a bevezetés olcsó, a számolás csak visszavonáskor jelentkezik.
- **Ha nem érnek egymáshoz**, csak a hely tolódik.
- **Ha egymásba érnek**: a visszavonás a saját, még meglévő bájtokat veszi ki, és a saját maga
  törölteket teszi vissza; **a más által írt szöveget soha nem törli**, a más által töröltet nem
  hozza vissza. Ha a saját beszúrás közepébe írtak, két rekord lesz belőle.
- A gépelés a kívülről jött változás után új lépést kezd. A kurzor, a kijelölés és a görgetés a
  szövegéhez kötve marad; ha a helye törlődött, a törlés helyére kerül.
- A `replaceContent` megmarad, változatlanul a saját visszavonásba dolgozik.

**Egyidejű módosítások.** Ha külső változás érkezik, miközben van még ki nem adott, vagy kiadott, de a
szerver által nem nyugtázott saját módosítás, a külső változás egy korábbi szövegre vonatkozik. A mag
ezt is átszámolja, a fenti szabállyal: a bejövőt a függő sajátokra, a függő sajátokat a bejövőre.

- **Ugyanarra a helyre írva** a szerver által előbb elfogadott szöveg áll elöl, ezért minden kliensen
  ugyanaz a sorrend jön ki.
- A magnak tudnia kell, meddig nyugtázták a sajátokat: a felület kap erre egy hívást. A változatszám
  helyi; a szerveréhez a ThinkNodes rendeli hozzá.
- **Önálló használatnál nem fut**: ha senki nem kéri a módosításokat, a mag nem gyűjti őket, tehát a
  RawEdit sebessége és memóriája nem változik.

**A naplóban**: új rekordfajta a kívülről jött változásnak, hogy az összeomlás utáni visszajátszás
ugyanazt a szöveget és ugyanazt a visszavonási sort adja. A régi naplók olvashatók maradnak. Előtte
meg kell nézni, mit tesz egy régebbi RawEdit az ismeretlen rekorddal: nem szabad csendben kihagynia.

**Helyesség**: véletlen saját és kívülről jött módosítások, minden visszavonással és újrával; két
példány a kiadott különbségekből bájtra ugyanazt a szöveget kapja, naplóból visszaállítva is, és
akkor is, ha a módosítások késve, egymást keresztezve érkeznek.

### 12.4 Közös tördelő a formázott szöveghez

Csak akkor nálunk, ha a ThinkNodes P2 próbája (szállított betű, közös szélességtábla) sikerül.
Tisztázandó benne: az alávágás (kerning), az összetett írások, és a szállított betűből hiányzó jelek
szélessége. Ha nem sikerül, a natív nézet Core Texttel tördel, és a sorok kliensenként eltérhetnek.
**Sikerült**, feltétellel: a 12.13 írja le.

### 12.5 Ki mit csinál

RawEdit: P1, P3, szövegmag, szerkesztési szabályok, rács, elemző, tördelő, Apple-nézetek.
ThinkNodes: P2, a WASM-modul és betöltője, a böngésző eseményei, a szinkron és a szerver, a doboz és
a menük. Az ő különbség alapú szinkronjuk tőlünk függetlenül indulhat.

A közös munkát a ThinkNodes munkamenete fogja össze (közös terv, követelmények, átvétel). A mag
belső felépítéséről, a RawEdit appról és a terminálról itt döntünk; vitás kérdésben a felhasználó
dönt. A gépen egyszerre csak egy fordítás fusson.

### 12.6 A két próba

Éles kód egyik tárban sem változik; a számok javaslatok, a próba pontosíthatja őket.

| | P1: rajz a dobozban | P3: szövegmag a böngészőben |
|---|---|---|
| **Kérdés** | Ugyanaz a rajzoló idegen `CGContext`-ben, nagyítva és eltolva, ugyanazt a képet adja-e nyugalomban és szerkesztve? | Lefordul és fut-e a szövegmag és az `Editor` Embedded Swiftben, és elég gyors-e? |
| **Mivel** | `GridPainter`, kód, magyar szöveg, kétcellás és kombinált jelek; 1, 1,25, 2 és 3-szoros nagyítás, tört képpontos eltolás | 1 MB szöveg, kód, Markdown, és egyetlen 1 MB-os sorból álló JSON; Node, Chrome és WebKit, a mostani `Tests/Wasm` mintájára |
| **Sikeres, ha** | 0 eltérő képpont a nyugalmi és a kurzor, kijelölés nélküli szerkesztési kép között; egészben és részletekben festve is; átlátszó háttérrel is | 10 000 véletlen módosítás, visszavonás és újra után bájtra és soronként azonos a natívval; egy leütéstől a látható sorokig 5 ms alatt (a mediánt és a legrosszabb értéket is kiírva); a natív `PerformanceTests` nem romlik |
| **Ha nem** | a dobozba ágyazás nyugalomban is a szerkesztő rétegét használja | a mag kisebb része megy át: szöveg, módosítás, visszavonás, rács; az `Editor` többi része natív marad |

#### Eredmény (2026-12-31, Intel i5-7600, macOS 13.7) **[E]**

Másolatokon, ideiglenes mappában készült; éles kód nem változott, ezért a natív `PerformanceTests` sem futott.

**P1: járható, két feltétellel.** 144 beállítás (kerekített és pontos cellaszélesség, két betű, négy
nagyítás, három eltolás, fedő és átlátszó háttér):

- Egészben festve a szerkesztés utáni kép mindig képpontra azonos a nyugalmival, 0 eltérés.
- Részletekben festve csak akkor 0, ha (1) az újrafestett terület **egész képpontra van kerekítve**, és
  (2) a felette és alatta lévő **egy-egy sor is újrarajzolódik**, a területre vágva. Az első nélkül
  legfeljebb 43 842, a második nélkül 238 képpont tér el (a betűk kilógnak a sorukból). A `GridPainter`
  ma egyiket sem teszi meg: a 4. lépésbe tartozik.
- `NSView` és fedő hátterű `CALayer`: 0 eltérés. **Átlátszó `CALayer`** a vászonra közvetlenül festett
  képhez képest legfeljebb 2/255 árnyalattal más (a keverés kerekítése); ha nyugalomban és szerkesztve is
  rétegbe kerül, ez sem számít.
- Nem próbáltuk: iOS, a ThinkNodes valódi vászna, élő képernyő.

**P3: járható, egy javítandóval.** A darabtábla, az `Editor`, a színezők és a reguláris kifejezések
együtt fordulnak Embedded Swiftre; `libswiftUnicodeDataTables` is kell hozzá. A modul **764 KB, tömörítve
279 KB**.

- **Mit kellett igazítani**: típusos hibajelzés (`throws(RawEditError)`), hat hely, ahol a szabványkönyvtár
  `any Error`-t adna tovább, négy kulcsútvonal, a fájl és a napló leválasztása. Az `Int` ott 32 bites.
- **Azonosság**: hat 1 MB-os vagy 250 KB-os minta, hét beállítással, mindegyiken 10 000 véletlen lépés (gépelés, törlés, csere,
  visszavonás, újra, keresés, görgetés): a teljes szöveg, a sorkezdetek, minden cella, a kurzor és az
  állapotsor adatai végig egyeztek a módosítatlan natív maggal. Chromiumban és WebKitben három minta ×
  1000 lépés is ugyanazt adta.
- **Leütéstől a kész sorokig**, 100 × 40 cella, ms (medián / legrosszabb megismételhető érték; a „szerkesztett”
  2000 lépés után, 1100–1300 darabbal). A böngésző saját rajzolása nincs benne:

| Minta | Node | Chromium | WebKit |
|---|---|---|---|
| 1 MB magyar szöveg | 0,23 / 0,33 | 0,22 / 0,38 | 0,24 / 0,38 |
| 1 MB shell, színezve | 0,22 / 0,62 | 0,20 / 0,55 | 0,22 / 0,66 |
| 1 MB Markdown (színezés nélkül, 256 KB fölött) | 0,18 / 0,29 | 0,17 / 0,30 | 0,18 / 0,32 |
| 250 KB Markdown, színezve | 2,5 / 4,5 | 2,6 / 4,4 | 3,0 / **5,2** |
| 250 KB Swift, színezve | 1,4 / 2,2 | 1,2 / 1,9 | 1,4 / 2,3 |
| 1 MB egysoros JSON, tördelve | 0,25 / 0,38 | 0,21 / 0,33 | 0,28 / 0,38 |
| ugyanaz tördelés nélkül | 0,47 / 2,2 | 0,44 / 2,0 | 0,52 / 2,0 |
| ugyanaz tördelés nélkül, szerkesztett | 4,1 / **9,0** | 3,7 / **8,6** | 4,8 / **10,9** |

- A natív mag ugyanezt nagyjából ugyanennyi idő alatt végzi. Egyszeri kiugrások voltak (Node 26 ms, WebKit
  58 ms, natívan 110 ms), ugyanazokat a leütéseket megismételve eltűntek.
- **Az 5 ms-ot egy eset lépi túl érdemben**: tördelés nélkül, óriási sorok között gépelve. Mérve natívan is:
  minden leütésnél a sorok végének keresése (`lineFeed(atOrAfter:)`) legfeljebb 1 MB-ot olvas végig, pedig a
  memóriában lévő szövegnek teljes sorindexe van. A 3. lépésben az indexből kell venni; a natív RawEditet is
  gyorsítja. A javítás hatása nincs kimérve.
- Nem próbáltuk: módosítások kiadása és összehangolása (még nincs ilyen kód), Firefox, telefon, a Chrome maga
  (nincs a gépen; a beépített böngésző Chromium 156-os), a Safari maga (a rendszer WebKitje futott).
- A Tolsztoj-szöveg és a 10 MB-os JSON nincs ezen a gépen, a minták a tár szövegeiből és generált JSON-ból
  készültek.

### 12.7 Mit vehet át a ThinkNodes, lépésenként

| Lépés után | Átvehető |
|---|---|
| 1. (kész, `100ff6f`) | félkövér és dőlt a rácson, a Mac-appban |
| 2. | semmi; az eredmény leírása és a mérések |
| 3. | szövegmag és `Editor` natívan és WASM-ra; módosítások ki és be, összehangolva; a rács szabályai (`GridRules`) és a közös szélességtábla. A böngészős rácshoz ez elég. |
| 4. | dobozba ágyazható rajz, `EditorController`, a pontos cellaszélesség beállításként, parancslista |
| 5. | Markdown-színezés 256 KB fölött is, címsorok listája |
| 6. | saját elemző jelhelyekkel (`MarkdownDocument`) és HTML-kimenettel (`MarkdownHTML.write`) |
| 7. | előbb a közös tördelő (WASM-ra is), utána a natív Markdown-nézet macOS-re |
| 9., 10. | natív Markdown-nézet, illetve szerkesztő iPaden és iPhone-on |

### 12.8 Nyitott kérdések

- 1 MB fölötti fájl a böngészőben, darabokban: külön terv, később.

### 12.9 A 3. lépés eredménye (2026-12-31)

**Csomag**: új `RawEditText` cél (csak szabványkönyvtár; a sorindex zárja kivétel, WASM-ban üres). A
`RawEditCore` erre épül és továbbadja, a `RawEditEditor` már nem függ a `RawEditCore`-tól.

**Végleges felület** (az eltérések a 12.2 vázlatától):
- `TextBuffer`, ennek alosztálya a `Document`. `takeChanges() -> ChangeBatch?` (`nil`, ha nem történt
  semmi); a `ChangeBatch` **sorszámot** kap (`number`, 1-től hézag nélkül), nem `from`/`to` változatot.
  `acknowledge(upTo:)`, `unacknowledged` (újraküldéshez, a szerver mostani szövegéhez átszámolva).
- `apply(_:)`: egy hívás = a szerver által egyben elfogadott egység, a szerver szövegére vonatkozó
  helyekkel. Visszaadja, mi történt a helyi szövegen. `Editor.apply` és `Session.apply` a kurzort, a
  kijelölést, a találatot és a nézetet is viszi.
- `TextChange.moved(_:over:othersFirst:)` és `TextChange.apply(_:to:)`: ugyanaz az átszámolás a
  szervernek.
- `Editor.gridRules` (`.plain` a miénk, `.browser` a ThinkNodesé), `GridRules.rowStarts(…)` a
  sorkezdetekhez szerkesztő nélkül, `gridWidth(of:)` a táblából (Unicode 18.0.0).
- A visszavonási sor nem kapott külön bejegyzést: a kívülről jött módosítás hossza a legfelső lépéshez
  gyűlik, és visszavonáskor számolódik át.

**Napló**: új rekordok (12–16) csak akkor, ha kívülről jött módosítás vagy gyűjtés van; az ilyen
napló fejléce `RawEdJ02`, ezért egy régebbi RawEdit azt mondja rá, hogy nem használható, és nem hagy
ki belőle csendben. A sima naplók formátuma nem változott.

**Próbák [E]**: 150 véletlen eset három klienssel és egy szerverrel, késő és egymást keresztező
módosításokkal, a felében összeomlással és naplóból visszaállítva: mindenhol ugyanaz a szöveg. 400
eset a visszavonásra, betűnként követve. A ThinkNodes 46 rácsmintája egyezik, 4000 véletlen szöveg is
a szabályok külön leírt változatával. `RawEditKit/Tests/Wasm/check.sh`: hat beállítás, 3000 lépés,
natívan és WebAssemblyben azonos; a modul 855 KB, tömörítve 302 KB.

**Sebesség [E]** (i5-7600, macOS 13.7, kiadási build, 1 MB, előtte → utána, medián): gépelés
0,44 → 0,19 ms; hosszú, tördeletlen sorok között 4,1 → 0,7 ms. Oka: a módosítás alatti kész sorok csak
eltolódnak, a sor vége pedig a sorindexből jön. A lapozás 2–10%-kal lassabb lett (kb. 0,02–0,04 ms).

**Nincs kipróbálva**: Linux, böngésző ezzel a változattal (csak Node), iOS-en futás (lefordul), a
ThinkNodes valódi szinkronja.

### 12.10 A 4. lépés eredménye (2026-12-31)

**`EditorController`** (`RawEditViews`, nézet és AppKit nélkül, iOS-re is fordul): `wake`/`drain`, időzítők,
villogás, a frissítés és az értesítések sorrendje, vágólap-szabályok. A helyet, ahol a rács látszik, az
`EditorSurface` protokoll írja le (cellaszám, képkocka, görgetés, vágólap). Az `EditorPanel` erre épülő
vékony AppKit-nézet; nyilvános neve és hívásai megmaradtak.

**Rajz a dobozban**:
- `CellShape`: cellaszélesség a betűméret arányában (a ThinkNodesé 1266 / 2048), sormagasság, alapvonal.
  Alapból a betűé, a RawEdité nem változott.
- `GridBox`, `GridMargins`: hány cella fér el, melyik hol van; `GridPainter.draw(_:in:box:…)` a margót
  érintetlenül hagyja. Átlátszó papírnál a háttér látszik.
- Az újrafestett terület egész képpontra kerekül, és a fölötte-alatta lévő sor is újrarajzolódik (a P1 két
  feltétele). `clears`: saját rétegben a rajz előtt letörli a területet.
- `EditorPanel`: `cellShape`, `margins`, `showsScroller`, átlátszó papír.

**Parancslista** (`RawEditEditor/Commands.swift`, WASM-ban is): `Command.list`: 49 parancs azonosítóval,
csoporttal és lefordítható címmel (`Texts/en.json`, `command.…`); `Command(id:)`; `state(of:)` mondja meg,
elérhető-e és be van-e kapcsolva. A `Command` az `Editor`-hoz került, és amihez nem kell fájl vagy kérdés, azt
az `Editor.perform` maga végrehajtja, tehát a böngészőben is. A mozgás és a gépelés nincs a listán. A Mac app
menüi ugyanezt az állapotot kérdezik, a címeik egyezését teszt őrzi.

**Próbák [E]**: 24 beállítás (három cellaméret, négy nagyítás és eltolás, fedő és átlátszó papír): részletekben
újrafestve 0 eltérő képpont; ha a két feltétel bármelyike kimarad, a teszt elbukik. A panel képe 1, 1,5 és
2-szeres felbontásban képpontra azonos a nézet nélkül rajzolttal. A WASM-próba a parancsokkal is egyezik
(905 KB, tömörítve 318 KB). Rajz és gépelés ideje változatlan: egy képernyő 2,3 ms, egy leütés 0,36 ms.

**Nincs kipróbálva**: iOS-en futás, a ThinkNodes valódi vászna, élő képernyőn nagyított (átméretezett) nézet.
A doboz alján félig látszó sor a 8. lépéssel megjött (12.15).

### 12.11 Az 5. lépés eredménye (2026-12-31)

**Blokkindex** (`RawEditEditor/BlockIndex.swift`, WASM-ban is): kb. 64 KB-onként feljegyzi, mi van nyitva a sor
elején (`MarkdownState`: kerítés, lista, idézet, HTML-blokk). A háttérben készül, 16 MB-os darabokban;
`Editor.blockJob()` és `apply(_:)`, a `Session` magától futtatja. Szerkesztés után csak addig dolgozik, amíg a régi
állapothoz vissza nem ér: többnyire egy darab. Mentés után megmarad.

**Színezés**: a Markdown színei és a félkövér, dőlt bármekkora fájlban, bárhol pontosak, ha az index odaért; addig
becsült a kép, és magától javul. Gépeléskor csak a közeli rész elemződik újra, kis fájlban is. A közös
színminták (`highlight.json`) nem változtak.

**Melléktermék**: `Editor.outline()`: a címsorok helye és szintje, a `[név]: cím` sorok helye, együtt legfeljebb
100 000. Felület még nem használja.

**Ami becslés marad**: 256 KB-nál hosszabb sor távoli része; 256 KB-nál hosszabb, ismert nyelvű kódblokk belseje.
A 64 KB-nál hosszabb bekezdés több darabnak számít. A `[szöveg][név]` továbbra is mindig link: a címek helye már
ismert, de a stílusok még nem használják.

**Régi hibák, amelyeket a cmarkkal való összevetés talált** (javítva): idézet után `>` nélkül kezdődő kódblokk;
behúzott `>`; idézetből kilépő HTML-blokk és lista; üres listaelem két üres sorral.

**Próbák [E]**: hatszor 250 lépés véletlen szerkesztés, futó munkák közben is: az index minden érvényes helye egyezik a
teljes bejárással. 700 KB-os szövegen 60 lépés: a kép minden cellája egyezik a teljes elemzéssel. 40 000 véletlen
szöveg és a szabvány példái: a címsorok egyeznek a cmarkéval. WASM: hét beállítás azonos (960 KB, tömörítve
339 KB).

**Sebesség [E]** (i5-7600, kiadási build, medián; a `PerformanceTests` első köre):

| | előtte | utána |
|---|---|---|
| gépelés, 200 KB-os Markdown | 2,71 ms | 0,28 ms |
| gépelés, 8 MB-os Markdown | 0,09 ms (szín nélkül) | 0,31 ms |
| lapozás, 8 MB-os Markdown | 0,33 ms (szín nélkül) | 0,42 ms |
| ugrás, 8 MB-os Markdown | 0,88 ms (szín nélkül) | 1,83 ms |
| gépelés, 1 MB-os sima szöveg | 0,19 ms | 0,20 ms |

Index: 12 MB 41 ms; 10 GB-os fájl 86 s (lemezről), 163 000 hely, 25 MB memória; benne a gépelés 0,24 ms. (A 10 GB-os
mérés a fenti hibajavítások előtt készült.)

**Nincs kipróbálva**: Linux, iOS-en futás (lefordul), böngésző (csak Node), a ThinkNodes kódja.

### 12.12 A 6. lépés eredménye (2026-12-31)

**Elemző** (`RawEditHighlight`, csak szabványkönyvtár, WASM-ban is): `MarkdownDocument`. Két lépcső: a blokkok
előre, a sorok belseje (`inlines(of:budget:)`) csak a kért blokkra. Egy blokk 56 bájt, egy sor 12; a szöveget nem másolja: 8 MB-os
szöveghez 7,6 MB. Minden rész tudja, melyik bájtokból lett (`ranges(of:in:)`), táblázatban és idézetben is. Nem
önhívó, tehát a mélység nem okoz gondot.

**Egy helyen a szabályok**: az `Editor` félkövér és dőlt kiemelése, a blokkindex és a címsorok listája is ezt az
elemzőt használja; a régi `MarkdownStyles` elemzője megszűnt.

**HTML** (`MarkdownHTML.write`): külön író a motor csomagjában. **A lapot továbbra is a cmark adja**; hogy
kiváltsa-e, külön döntés.

**Összevetés a cmarkkal [E]**: bájtra azonos a szabvány 672 és a bővítések 30 példáján (idézetben, listában, CRLF-fel,
csonkán is), a ThinkNodes mintáin (a kimenetükön is), a 727 fájlos mintamappán és 1,8 millió véletlen szövegen,
sorhelyekkel és nélkülük. WASM-ban is, 2894 oldalon. A mag
WASM-mérete 960 KB-ról 1055 KB-ra nőtt (tömörítve 339-ről 373 KB-ra).

**Szándékos eltérés, összesen kettő**, mindkettő lábjegyzetnek látszó, de nem létező névnél:
- `[^[]]` és hasonlók: a cmark a név vége után tovább olvas a memóriában, és a lapja ott megszakad; a mienk
  kiírja a szöveget.
- `[^név]`, ha a névben kód vagy HTML és sortörés is van: a cmark mást ír sorhelyekkel és nélkülük; a mienk
  mindkétszer ugyanazt.

A cmark többi furcsaságát átvettük, hogy a két lap egyezzen (pl. feladat jelölője idézetben nem számít annak).

**Sebesség [E]** (i5-7600, kiadási fordítás):

| | cmark | saját |
|---|---|---|
| 1 MB (a tár leírásai) HTML-re | 62 ms | 34 ms |
| 8 MB HTML-re | 520 ms | 272 ms |
| ebből a blokkok, 8 MB | – | 38 ms |

Az 50 lassításra szánt alakzat mindegyikén a hosszal arányos az idő. Az `Editor` sebessége (gépelés, lapozás, ugrás) a
mérés szórásán belül maradt; a blokkindex 8 MB-on 31 ms helyett 36 ms.

**Nem készült el**: a jelek táblája (11.4). **Nincs kipróbálva**: Linux, iOS-en futás (lefordul), böngésző (csak Node), a
ThinkNodes kódja.

### 12.13 A P2 próba eredménye (2027-01-01)

**Kérdés**: ugyanabból a szélességtáblából ugyanott törik-e a sor a Core Textben, a WebKitben és a Chromiumban?
**Igen, ha az alávágás és az összevont betűk (ligatúrák) ki vannak kapcsolva**: a táblához képest a Core Text 0, a
WebKit legfeljebb 0,016, a Chromium 0,007 képponttal tér el **[E]**. Alapbeállítással 8–30 képpont az eltérés egy
soron, akkor a sorok nem egyeznek.

- CSS: `font-kerning: none; font-variant-ligatures: none; font-feature-settings: "calt" 0, "liga" 0, "kern" 0;
  text-rendering: geometricPrecision`. A `font` rövidítés ezeket visszaállítja, tehát utána kell állniuk.
- Kínai, japán és emodzsi: 1 em. Koreai: 0,865 em, 1 em-es helyen.
- Arab, héber, dévanágari, thai: a szó egészét a rendszer méri, ezért ott a sor kliensenként eltérhet.
- **Nincs kipróbálva**: böngésző Windowson és Linuxon; formázott szöveg szerkesztése böngészőben.

### 12.14 A 7. és a 12. lépés eredménye (2027-01-01)

**`RawEditPage`** (új cél a `RawEditKit`-ben, csak szabványkönyvtár): `PageContent` (miből áll a szöveg),
`PageLayout` (sorok, magasságok, helyek), a betűk szélességét a `PageFonts` adja kívülről. Csak a látható blokkokat
tördeli; a többi magassága becslés, és ha pontosra vált, a látható szöveg a helyén marad. Nem rajzol.

**`MarkdownView`** (`RawEditMarkdown`): Core Text rajz, sem WebKit, sem cmark. Kijelölés, másolás, linkek, képek,
keresés (`FindBar`), nyomtatás, nagyítás, világos és sötét szín, VoiceOver-elemek. Széles kód és táblázat magában
görgethető oldalra.

**Az alap a saját lap**; View > Markdown > Preview in WebKit adja a régit. A korlát 2 MB helyett 64 MB.

**A csomag kettévált**: a WebKites `MarkdownPreview` külön termék, `RawEditMarkdownWeb`. Aki azt használja:
`import RawEditMarkdownWeb`, és `MarkdownSplitPanel(editor:web:)`.

| Saját lap, kiadási fordítás **[E]** | 1 MB | 8 MB | 32 MB |
|---|---|---|---|
| tartalom (háttérben) | 4,2 ms | 35 ms | 136 ms |
| az elrendezés kezdete | 0,2 ms | 1,3 ms | 5 ms |
| egy képernyő | 0,26 ms | 0,26 ms | 0,26 ms |

Az appban, a mód bekapcsolásától a kész lapig (kiadási fordítás, három futás mediánja, kb. 20 ms pontosság;
`RAWEDIT_MARKDOWN_BENCH=1`, `measureMarkdownPages`) **[E]**:

| | 256 KB | 1 MB | 2 MB | 8 MB | 32 MB |
|---|---|---|---|---|---|
| saját lap | 25 ms | 49 ms | 66 ms | 171 ms | 623 ms |
| WebKites lap | 456 ms | 301 ms | 338 ms | – | – |
| WebKites lap, az első ugrás ezen felül | 204 ms | 643 ms | 1307 ms | – | – |

Ugrás a saját lapon 0,5–1,3 ms. (A 256 KB-os WebKites lap volt az első, abban a WebKit indulása is benne lehet.)

**Kimaradt**: jelek táblája, Mermaid, képletek; a szöveg nem követi a lapot. **Nincs kipróbálva**: VoiceOver és a
nyomtatási ablak kézzel.

### 12.15 A 8. lépés eredménye (2027-01-01)

- **Képpontos görgetés**: az `Editor` a felső sor mellett a rész-sort is kezeli (`topShift`), és eggyel több sort ad
  (`render(extraRows:)`). Oldalra továbbra is egész cellákat lép. A terminálban az eltolás mindig 0.
- **Szerkesztés alatti szöveg** (`Composing.swift`): a kurzornál látszik aláhúzva, a dokumentumba csak készen kerül, a
  visszavonásba és a naplóba sem. `EditorController.compose`, `Frame.composed`.
- **Nincs kipróbálva**: valódi trackpad, élő kínai vagy japán bevitel a Macen.

### 12.16 A 9. lépés eredménye (2027-01-01)

`MarkdownView` iOS-en (`MarkdownTouchView.swift`): ugyanaz a vezérlő (`PageController`), elrendezés és rajz, mint a
Macen; külön csak a görgetés, az érintéses kijelölés (`TouchSelection`), a menü és a VoiceOver. A lap korlátja 32 MB.
Az osztott panel (`MarkdownSplitPanel`) csak Macen van; iOS-en a befogadó teszi egymás mellé a kettőt.

### 12.17 A 10. lépés eredménye (2027-01-01)

**`EditorPanel` iOS-en**: ugyanaz a név, delegált és parancsok, mint a Macen. Képpontos görgetés, koppintás, hosszú
nyomás, fogantyúk, betűméret két ujjal, görgetőfogantyú, képernyős és valódi billentyűzet, beviteli módszerek. A
rendszer billentyűzete csak a kurzor körüli sort látja, soha nem az egész szöveget.

**A 3.4 javításai**:
- a napló neve és fejléce nem függ az app mappájának változó azonosítójától;
- ahol a fájl mellé nem írhatunk, a mentés a saját mappán át megy, a naplóba bejelentve, megszakítás után befejezhetően;
- `NSFileCoordinator` a megnyitás, újratöltés és mentés körül (`Document.Options.coordinates`, iOS-en alapból be);
- háttérbe kerülés előtt a napló lemezre kerül, és a zárja elengedve (`Session.rest()`, `goOn()`).

**Próbák [E]**: öt teszt a mentésről mappa nélkül, minden írásnál megszakítva is, az elköltözött app-mappáról, a pihenő
naplóról és az összehangolt fájlelérésről (Macen futnak, a mag közös).

### 12.18 A 11. lépés eredménye (2027-01-01)

Bemutató app: `Sources/iOS`, a `RawEdit.xcodeproj` `iOS` sémája, `make ios`. Saját fájllista és fájlválasztó, új fájl,
szerkesztő, Markdown-lap, a parancsok menüje a `Command.list`-ből, kérdések, állapotsor. Induláskor egy mintafájlt nyit
meg (`Welcome.md`). Az `iOS` séma hibakereső nélkül indít: a hibakereső ezen a gépen percekig tölt, és addig az app
felfüggesztve, fekete képernyővel áll.

**Kipróbálva**: a felhasználó iPhone 12 Pro Maxán (iOS 18.7) elindul, a szöveg és a formázott lap is működik.

**Nincs kipróbálva**: iPad; szimulátor (ezen a gépen nem indult el); VoiceOver; kínai, japán bevitel; iCloudos fájl;
valódi billentyűzet; az app leállítása utáni visszaállítás a telefonon; nagy fájl és a rajz sebessége készüléken.
Automatikus teszt az érintéses felületre nincs.
