# RawEdit: átadási jegyzet a következő munkamenetnek

Swift nyelvű szöveg- és hexszerkesztő óriási fájlokhoz. Alapelv: **a fájlméret nem
számíthat**. Mindig korlátos mennyiséget olvas, soha nem fagy le, mentéskor csak a
megváltozott bájtokat írja. A mag önálló, különböző felületek csatlakoznak rá;
jelenleg a terminálos és a macOS-es (AppKit) felület létezik.

## Munkaszabályok (a felhasználó kérései)

- **Magyarul válaszolj**, röviden. Hosszú kifejtés nem kell.
- **Előbb megbeszélés, utána kód.** Csak elfogadott változtatást kezdj el megírni.
  A nyitott döntésekhez kérdéspanelt (AskUserQuestion) szeret, ajánlással.
- **Az új kódot tabulátorral húzd be** (2026-12-29-i kérés); a meglévő szóközös
  sorokat ne alakítsd át.
- **Kézi módosítás menete** (2027-01-02-i kérés), amikor a felhasználó kér valamit:
  1. **Módosítás után**: nem kell tesztet futtatni, és a README-t sem kell átírni. Debug build, majd az app **elindítása**;
     ha már fut, előbb `kill`, kérdés nélkül, akkor is, ha van benne megnyitva valami.
  2. **Ha a felhasználó elfogadta** (előbb ne): release build ide: `/Users/Metatron/X-Code/Project/RawEdit/RawEdit.app`.
  3. **Utána a tesztek.** Ha mind jó: a README átírása, majd **commit és push kérdés nélkül**. Ha valami elbukik, nincs
     commit: előbb javítás, és szólni kell róla.
- **Commit és push máskor csak kérésre.** A távoli tár az `origin`, az ág a `main`.
- **Ami a terminálban `--kapcsolóval` elérhető, annak a macOS appban a
  menüben is ott kell lennie** (2026-12-28-i kérés): ami a megjelenésé, az a View-ban, a
  többi az Options-ben (2026-12-29-i kérés). Új kapcsolónál: a
  `LaunchOptions.usage`-be és a feldolgozásba, a `Command`-ba és a `Command.list`-be (hogy
  futás közben is állítható legyen, minden felületen; `state(of:)`-ben az állapota), és az `AppDelegate`
  View vagy Options menüjébe olyan menüpontként, amelynek `representedObject`-je a kapcsoló
  neve. Az `everyMenuCommandHasAReceiverAndItsOwnKey` teszt elbukik, ha a két lista
  eltér.
- **A macOS appot érintő minden változtatás után egyetlen fordítás kell, az Xcode-projekté** (2027-01-01-i kérés), az Xcode
  saját build mappájába, hogy a felhasználó onnan rögtön indíthassa:
  `xcodebuild -project RawEdit.xcodeproj -scheme macOS -configuration Debug build` (`-derivedDataPath` nélkül).
  `make debug-app` és külön 5.9-es `swift build` nem kell mellé: az Xcode úgyis az 5.9-es Swifttel fordít (a terminálos
  programot a `Terminal` séma). A tesztek Swift 6-tal futnak (hogy mikor: lásd a kézi módosítás menetét).
  **A release build mindig ide kerül** (2027-01-02-i kérés): `RawEdit.app` a tár gyökerében. Ugyanaz a fordítás
  `-configuration Release`-zel, majd a kész app átmásolása (`ditto`) a régi helyére.
  **Egyszerre mindig csak egy példány fusson** (2026-12-31-i kérés): indítás előtt a futót zárd be,
  kérdés nélkül, `kill PID`-del (sima TERM, soha nem `-9`): így a nem mentett szerkesztés a naplóban megmarad, és a fájl
  következő megnyitásakor visszaállítható.
- **A README szövege a felhasználóé**: a platformokról (macOS, Linux, FreeBSD,
  Windows, mindegyikhez terminálos változat) és a szkriptelhetőségről (Lua, Swift)
  szóló állításokat ne írd át és ne tegyél melléjük megjegyzést.
- **Tesztfájlok a munkamappában nem kerülhetnek a gitbe.** A `.git/info/exclude`
  zárja ki őket (nem a `.gitignore`): `TOLSZTOJ.txt` (3,7 MB magyar szöveg),
  `LOREM_10GB.txt`, `ONE_LINE_10MB.json` (10 MB, egyetlen sor). Ezek csak a
  fejlesztői gépen vannak meg.
- Ami nincs kipróbálva, azt mondd ki. Windowson semmi nem lett futtatva. macOS-en
  (13.7, x86_64) a tesztek és egy pty-s próba lefutott; a kézi használatot a
  felhasználó maga próbálja. Linuxon (Fedora, Swift 6.3.2) 2026-12-28-án a
  tesztek és pty-s terminálpróbák lefutottak a közös réteggel (`RawEditSession`)
  is; a Mac cél ott nem fordul, tehát a Linuxon készült Mac-változtatások
  (menü, súgószöveg) **nincsenek lefordítva, amíg Macen nem futott build**.

## Fordítás, futtatás, teszt

```
make                      # optimalizált build: .build/release/rawedit
make run FILE=valami.txt  # ARGS="--hex" kapcsolókat ad át
make test                 # minden teszt: előbb a közös mag (RawEditKit), aztán a felületek
make test-kit             # csak a közös mag tesztjei
make test-views           # a RawEditViews, a két Markdown-csomag és a RawEditHTML tesztjei (macOS)
make app                  # macOS: RawEdit.app ebbe a mappába (ad hoc aláírással)
make debug-app            # ugyanaz optimalizálás nélkül, ellenőrzésekkel
make run-app FILE=...     # macOS: megépíti és megnyitja
make ios                  # macOS: a bemutató app iPad- és iPhone-szimulátorra
make install              # mindig újrafordít, aztán másol a $(PREFIX)/bin alá
make static               # Linux: --static-swift-stdlib (a fejlesztői gépen nem
                          # fordult le, mert a csomagból telepített Swiftben
                          # nincsenek statikus könyvtárak; máshol nincs kipróbálva)
```

- Fordításhoz Swift 5.9, a tesztekhez Swift 6 kell, külső függőség nincs; a kapcsolókat a
  `LaunchOptions` (RawEditSession) kézzel dolgozza fel, mindkét felületnek.
- `make BUILD=/mappa`: a build kimenete máshová megy (`--scratch-path`).
- A Makefile magától keres Swift 6-ot, ha a `swift` régebbi; egyébként
  `make SWIFT=/útvonal/usr/bin/swift`, vagy `export SWIFT=…`. Fordításhoz nem kell
  `sudo`, csak az `install`-hoz (ott a `SWIFT=` is kell, ha nem a PATH-on lévő jó).
- A felhasználó Macjén a Swift 6.3 nem fut (macOS 14 kellene hozzá), a 6.0.3-mal
  fordul: `/Users/Metatron/X-Code/RunTime/Swift/6.0.3/usr/bin/swift` (a Makefile ezt
  nem találja meg magától, `SWIFT=` kell).
- Ott a `.build/x86_64-apple-macosx` a `sudo make install` miatt a root tulajdona:
  felhasználóként `--scratch-path` máshová, vagy előbb `sudo chown`.

## Felépítés

Hat Swift-csomag van egy tárban:

- **`RawEditKit/`**: a közös mag, önálló csomag (macOS, iOS, Linux), függőség nélkül.
  Más projekt (ThinkNodes) helyi útvonalról húzza be; külön tárat a felhasználó most
  nem akar. Leírása: `RawEditKit/README.md`.
- **`RawEditViews/`**: az AppKit-szerkesztőnézet külön csomagban (2026-12-29), hogy
  más Mac-program (ThinkNodes) is beágyazhassa. Leírása: `RawEditViews/README.md`.
- **`RawEditMarkdown/`** (két termék, 2027-01-01 óta: a `RawEditMarkdown` saját lapja WebKit nélkül, macOS és iOS;
  a `RawEditMarkdownWeb` a WebKites): a Markdown formázott nézete a szerkesztőpanel mellett
  (2026-12-30), motor nélkül; a ThinkNodesnak is szánva.
- **`RawEditMarkdownEngine/`**: a bemásolt cmark-gfm (C) és a `MarkdownHTML.render`; csak a
  RawEdit appé és a ThinkNodesé (2026-12-31 óta). **Swift-cmark mellé nem húzható be**: a két
  példány C-nevei ütköznének; a ThinkNodes azt már elhagyta.
- **`RawEditHTML/`** (2027-01-01): a HTML-fájl weblapja szerkesztés közben, WebKitben, csak macOS. Két termék: a
  `RawEditHTML` (`HTMLPreview`) semmitől nem függ, a `RawEditHTMLPanel` teszi a szerkesztő mellé. **A ThinkNodesnak nem
  kell: más csomag nem függhet tőle** (a felhasználó kérése), csak a RawEdit app. Leírása: `RawEditHTML/README.md`.
- **a gyökér `Package.swift`**: a programok (`rawedit`, `RawEditMac`), a magra építve.
  A tesztjeik: `Tests/TerminalTests`, `Tests/MacTests`.

**Xcode**: `RawEdit.xcodeproj`, `macOS` (Mac app, homokozóval), `Terminal`, `iOS` (bemutató app iPadre és iPhone-ra,
`Sources/iOS`, csak itt fordul, `Package.swift`-ben nincs benne) és `Tests` sémával. Az
Xcode maga fordít, a `RawEditKit`-et és a `RawEditViews`-t helyi csomagként húzza be. A `Sources/Mac` vagy a
`Sources/Terminal` alá kívülről felvett új fájlt a projekthez is hozzá kell adni; a
`RawEditKit` új fájljai maguktól megjelennek. Az Xcode-ban a terminálos program neve
`rawedit-cli` (a `RawEdit` modullal ütközne egy kis- és nagybetűt nem különböztető lemezen).

**App Store és webes kiadás** (2027-01-02, a felhasználó döntései): egyetlen Mac-target van, a `macOS`, homokozóval
(`Support/macOS/AppStore.entitlements`); a Cloud is ezt a sémát fordítja. Az app neve rawED, a verziója az `Info.plist`-ben áll
(az Xcode-ban beírt név és verzió nem számít). **A webes kiadáshoz később készül homokozó nélküli target**, ugyanabból a kódból.
A terminálos program nem kerül az appba: homokozóban, a Terminalból indítva egy megadott fájlt sem nyithat meg (kipróbálva).
Homokozóban a beállításfájl az app saját mappájában van.

**Engedélyezett mappák** (`FolderAccess.swift`, 2027-01-02, az ImageConverter mintájára): csak homokozóban, ami futáskor dől el
(`FolderAccess.isSandboxed`); máshol `AppDelegate.folders` nil, és semmi nem fut belőle. A könyvjelzők a `folders.json`-ban
vannak, az app saját mappájában. A hozzáférést induláskor egyszer kéri el, és kilépésig tartja, mert egy nyitott dokumentum
végig olvas; elavult könyvjelzőt megújít, az elérhetetlent megtartja (lemez csatlakozásakor újra próbálja). Felülete: Settings >
Folders, és sáv a lap fölött (`FolderBar`), ha a homokozó (`EPERM`) egy képet vagy stílust megtagadott. Külön próbaappal
homokozóban kipróbálva: megadás, újraindítás, átnevezett mappa; a mappaválasztó és a sáv kézzel nem. Törölt mappa az adott
futásban még elérhető maradhat.

**Xcode Cloud** újabb SDK-val fordít, mint az itteni: a WebKit `decidePolicyFor` kérdésére az `async` alak felel, mert annak a
típusa mindkét SDK-ban ugyanaz; `@preconcurrency` megfelelés csak a 6.0-s fordítónak kell (`!compiler(>=6.1)`).

**Swift-verziók**: a kódnak **5.9-cel (Xcode 15.2, a felhasználó régi Macje) és Swift 6-tal
(máshol 6.3) is fordulnia kell** (a felhasználó kérése). A csomagleírók 5.9-esek;
`#if compiler(>=6.0)` alatt kapják a tesztcélokat (Swift Testing) és a 6-os nyelvi módot.
Ami 5.9-ben nincs (`nonisolated(unsafe)`, `extension X: @preconcurrency P`,
`MainActor.assumeIsolated` macOS 13-on), azt `#if compiler` alá kell tenni, a főszálas
visszahívásokhoz `onMainThread` van. Ellenőrzés: `xcrun swift build --scratch-path /máshová`.
A teszteket az Xcode `Tests` sémája külön telepített Swift 6-tal futtatja
(`Support/Xcode/run-tests.sh`, `RAWEDIT_SWIFT`).

Rétegek, lefelé függnek:

| Cél | Mappa | Szerep |
|---|---|---|
| `RawEditText` | `RawEditKit/Sources/RawEditText` | A szövegmag: darabtábla, visszavonás, sorindex, keresés, módosítások ki és be. Csak szabványkönyvtár, WASM-ra is fordul. |
| `RawEditCore` | `RawEditKit/Sources/RawEditCore` | Rá épül: fájl, mentés, napló (`Document: TextBuffer`), Foundationnel. Nem függhet termináltól, AppKit-től. |
| `RawEditHighlight` | `RawEditKit/Sources/RawEditHighlight` | Kódszínező elemzők (a ThinkNodes-ból átvéve). Csak szabványkönyvtár; a `RawEditCore` nem függ tőle. |
| `RawEditEditor` | `RawEditKit/Sources/RawEditEditor` | Felületfüggetlen szerkesztőállapot; cellarácsot (`Frame`) ad ki. Csak a `RawEditText`-re és a színezőre épül. |
| `RawEditPage` | `RawEditKit/Sources/RawEditPage` | A formázott Markdown-lap elrendezése (sorok, helyek, magasságok), rajz nélkül. Csak szabványkönyvtár, WASM-ra is fordul. |
| `RawEditSession` | `RawEditKit/Sources/RawEditSession` | Felületfüggetlen vezérlés egy nyitott dokumentumhoz. Csak Foundation. |
| `rawedit` | `Sources/Terminal` | Vékony terminálos felület saját ANSI réteggel. |
| `RawEditViews` | `RawEditViews/Sources/RawEditViews` | Beágyazható AppKit-nézet: rajz, rács, `EditorPanel`. Ablak, menü, kérdéslap, `UserDefaults` nem lehet benne. |
| `RawEditMarkdown` | `RawEditMarkdown/Sources/RawEditMarkdown` | `MarkdownView` (a saját lap), `MarkdownSplitPanel` (három mód, Mac); a WebKites `MarkdownPreview` a `RawEditMarkdownWeb`-ben. A HTML-t a befogadó függvénye adja. |
| `RawEditMac` | `Sources/Mac/App` | macOS app: ablak, menük, állapotsor, kérdéslapok. A `Package.swift`-ben `#if os(macOS)` alatt. |

### RawEditText és RawEditCore
- `PieceTable.swift`, `TextBuffer.swift` (Text), `Document.swift` (Core): darabtábla megváltoztathatatlan források
  fölött (0 = eredeti fájl `pread`-del, 1 = hozzáadott puffer). Visszavonás
  megfordítható rekordokkal; `UndoResult.changed` a megváltozott tartomány.
- `NewlineIndex.swift`: ritka sorindex (64 KiB-onként összesített LF-szám), háttérben
  tölti a `LineIndexer`. A `Document.line(at:)` és `offset(ofLine:)` addig válaszol,
  ameddig az index elért.
- `TextSnapshot.swift` (a Core-ban `DocumentSnapshot` néven is): `Sendable` pillanatkép háttérmunkához;
  `lineFeed(atOrAfter:)` / `lineFeed(before:)` az indexen át keres, eredménye
  `.found / .none / .unknown`.
- `Delta.swift`, `Changes.swift`: módosítások összefűzése és átszámolása (lásd „Szövegmag”).
- `Saving.swift`: mentési stratégiák `.nothing / .patchInPlace / .shiftInPlace /
  .rewrite`. Alapból helyben ment; `--safe-save` új másolatot ír.
- `RandomAccessFile.swift`: fájlelérés, opcionális zárolás.

### RawEditEditor
- `Editor.swift` (a legnagyobb fájl): kurzor, kijelölés, mozgás, szerkesztés,
  sorgyorsítótár (`[Row]`), előtöltés, állapotsor adatai (`status()`), szöveg- és
  hexrajzolás.
- `TextLayout.swift`: tiszta elrendező függvények (`rows`, `advance`, `window`).
- `Commands.swift`: a `Command`, a menüknek való lista azonosítókkal (`Command.list`, a címek a
  `Texts.swift`-ben `command.…` kóddal), `state(of:)`, és az `Editor.perform`: minden, amihez nem
  kell fájl, kérdés vagy keresés (a `Session` csak a többit végzi). Az azonosítók nem változhatnak.
- `Grid.swift`: `Cell`, `CellStyle` (selected, gutter, control, match, dim,
  underline), `Frame`, `Row`, `LayoutParams`, `WrapMode`.
- `TextEncoding.swift`: UTF-8, Latin-1, Latin-2, Windows-1250, Windows-1252;
  `columnWidth` a megjelenítési szélességhez.

### RawEditSession
- `Session.swift`: egy dokumentum + `Editor` vezérlése. A felület `Command`-okat ad
  (`perform`), a `Session` kérdez vissza adatként (`interaction`: `.prompt`,
  `.choice`, `.busy`), amire a felület `answer(prompt:)` / `answer(choice:)` /
  `cancelBusy()` hívással felel. Itt vannak a háttérmunkák (indexelés, előtöltés,
  oszlopmérés, keresés), a mentés lépései, a külső változás figyelése (`tick()`),
  a `+LINE`, az állapotsor adatai (`statusInfo()`).
- A felület adja: `wake` (bármely szálról hívható; utána a saját szálán `drain()`),
  `copyToSystemClipboard`, `showProgress`, és `confirmsOverwrite`.
- Egy szálon használandó. Minden esemény után `scheduleBackgroundWork()`.
- `LaunchOptions.swift`: kapcsolók, használati szöveg, `makeSession(path:)`.

### rawedit
- `App.swift`: főciklus, billentyűk → `Command`, a kérdéssor szövegének gépelése,
  állapotsor kattintható zónákkal, F1 súgó, kirajzolás.
- `Input.swift`: billentyű- és egérdekódoló (SGR egér, beillesztés).
- `Terminal.swift`: nyers mód, alternatív képernyő, ébresztő cső, jelkezelők.
- `main.swift`: indítás.

### RawEditViews
- `EditorController.swift` (2026-12-31): a `Session` futtatása a főszálon, nézet és AppKit nélkül (iOS-re is
  fordul): `wake`/`drain`, `tick`, villogás, a frissítés és az értesítések sorrendje, a beillesztés szabályai.
  A megjelenítés helye az `EditorSurface`. **Ami nem AppKit, az ide kerül, ne a panelbe.**
- `EditorPanel.swift`: vékony AppKit-nézet a vezérlő körül: görgetősáv, vágólap, betű, paletta, margó,
  `cellShape`. A befogadó az `EditorPanelDelegate`-en át kap jelzést (minden metódusa elhagyható).
- `GridBox.swift`: cellák száma és helye egy margós dobozban.
- `GridPainter.swift`: a rajz `CGContext`-be, nézet nélkül (iOS-re is fordul):
  cellánként, betűnként; ami a betűből hiányzik, ahhoz a rendszer keres másikat. A részlet
  egész képpontra kerekül, és egy-egy szomszéd sor is újrarajzolódik (a betűk kilógnak): ettől
  azonos a dobozba festett kép nyugalomban és szerkesztve; a `BoxTests` őrzi. `CellShape`: a
  cella mérete kívülről (alapból a betűé; a ThinkNodes 1266 / 2048 em-et kér).
- `EditorPalette.swift`: a színek; a megjelenítő minden rajzoláskor elkéri.
- `FrameRenderer.swift`: a cserélhető megjelenítő protokollja. **A leendő Metal
  megjelenítő ezt valósítja meg**; `EditorPanel.renderer` cseréli.
- `CoreTextRenderer.swift`: a mostani megjelenítő, vékony `NSView` a `GridPainter` körül.
- `GridView.swift`: gazdanézet: billentyű, egér, görgő, fájl ráhúzása. A
  megjelenítő nézete nem kap eseményt. A billentyűk sorrendje a `keyDown`-ban:
  előbb **a terminál billentyűi** (Ctrl-betűk, Ctrl/Alt-nyilak, Home/End, PageUp/Down,
  F1/F3/F4, Insert: ezeknek a terminállal egyezniük kell, a felhasználó kérése),
  utána a Mac sajátjai (`interpretKeyEvents` → `insertText`, `doCommand(by:)`). A
  Ctrl-nyilakat és a Ctrl-Szóközt a rendszer elveheti (Mission Control, beviteli
  forrás), akkor ide nem jutnak el. Ez a `.terminal` mód (a RawEdit appé); `.system`
  módban csak a Mac saját szövegbillentyűi élnek, a többit a befogadó küldi.

### RawEditMac
- `DocumentWindowController.swift`: ablakonként egy `EditorPanel` és állapotsor;
  kérdések lapként (`NSAlert`, `NSSavePanel`), menüparancsok, bezárás.
- `FindPanel.swift`: a keresés és a csere saját kis ablaka (nem lap, logó nélkül), a
  dokumentum fölött marad; a `Session` program felőli hívásait használja (`find`,
  `replaceFound`, `replaceAll`, `count`), nem a kérdéseit. A terminál a kérdéseknél maradt.
- `SaveSheet.swift` (2027-01-01): a mentés lapja a TextEdit mintájára, saját ablakként, mert a rendszerének nincs nyilvános
  harmadik gombja (a belső `_setDontSaveButtonTitle:` kipróbálva: nem jelenik meg). A bal gomb új, soha nem
  mentett dokumentum bezárásakor Delete, meglévő, módosított fájlénál Don't Save, sima mentésnél nincs (a felhasználó
  kérése). Meglévő fájlnál a ⌘S kérdés nélkül ment; bezáráskor változatlan hely és kódolás mellett a szokásos gyors mentés fut.
- `ChangeMark.swift` (2027-01-01): a nem mentett módosítás színes csillaga a lábléc bal szélén, a súgóbuborékban az
  utolsó mentés és módosítás ideje (`StatusInfo.lastSaved`, `lastModified`). A címsorban sima `*` karakter a név előtt,
  színezés nélkül (a felhasználó kérése); a terminálban `*` a lábléc bal szélén.
- `StatusBarView.swift`: lábléc; balra ikongombok mutatják és váltják az állapotot (2027-01-01-i kérés; `showIcons`), a
  kódolásé és a tördelésé menüt nyit, a memóriáé a Settings-et; keskeny ablakban hátulról tűnnek el. Jobbra szöveg; a kattintható részek (`HoverButton`) egér alatt
  kiemelődnek, a mutató kézzé válik.
- `WindowToolbar.swift` (2027-01-02, a felhasználó kérése): 38 pontos fejléc (`unifiedCompact`), mint az Xcode-é, jobbra a lapot nyitó gombbal
  (`togglePage`; ahol nincs lap, ott szürke). A címsor szövegmezőjét a `titleField` keresi meg.
- **A lábléc közepe a hibáké** (`NoticeView`, 2027-01-02, a felhasználó kérése): a legújabb hiba pirosan, különben a tartós
  figyelmeztetés sárgán (`StatusBarView.warning`), különben debug buildben a „debug”. Hogy mi hiba, azt a `TextCode.isProblem`
  (`Problems.swift`, RawEditSession) dönti el; a felület saját szövegéhez `session.report(problem:)`. Új hibaszövegnél a
  `message.` és `setting.` kezdetűeket ott fel kell venni. A többi üzenet maradt balra.
- **Szkript letiltva**: `HTMLPreview.hasScripts`, a szövegből (`HTMLMarks`), mert a WebKit a tiltott szkriptet már a beolvasáskor
  kihagyja a lapból.
- `AppDelegate.swift`: menük, megnyitás, kilépés, súgó. File > Open Recent a rendszer listájából. Az ablak helye és mérete
  (`place`, `noteFrame`): az utoljára használt ablaké marad meg, az üres ablak helyére nyíló fájl az üresét kapja;
  `setFrameAutosaveName` nem jó rá, mert egyszerre csak egy ablakot szolgál ki. Settings > Theme: a szöveg betűje (a lapé
  nem), minden ablakra, megjegyezve („FontName”); csak fix szélességű lehet, ezt méréssel dönti el (`isFixedWidth`).
- `Support/macOS/Info.plist`: a `make app` ezt teszi a csomagba, az ikonnal
  (`AppIcon.icns`) együtt. Az ikon forrása a felhasználó 1024 × 1024-es képe
  (`AppIcon.png`); ha az változik, `make icon` készíti újra az `.icns`-t.

## Beágyazás és szövegek (2026-12-29)

- **A befogadó szövege**: `Document(bytes:)`; a `Session` beágyazó hívásai az
  `Embedding.swift`-ben és a `Session.swift` „Searching for a program" részében. A
  `contentVersion` csak tartalomváltozáskor nő (a `version` mentéskor is). A keresés a
  `snapshotVersion`-t nézi: az akkor nő, ha egy korábbi pillanatkép már nem használható.
- **Kis- és nagybetűtől független keresés** (`FoldedPattern`, `Session.ignoresCase`,
  `--ignore-case`): külön keresőciklus, a pontos keresésé változatlan. Csak azok a betűk
  párosulnak, amelyek két alakja ugyanannyi bájt az adott kódolásban.
- **Minta** (`SearchPattern`: `.exact`, `.folded`, `.regex`): minden keresés, csere és
  számlálás ezen megy át. A szövegből mintát az `Editor.searchPattern`, cserét az
  `Editor.replacement` készít; hibát dobhatnak, a felület kiírja.
- **Regex** (`RawEditCore/Regex`, saját motor, függőség nélkül): `Session.searchSyntax`,
  `.toggleRegex`, `--regex`, a terminálban Alt-R (a keresőkérdés közben is:
  `togglePromptSyntax`), a Macen jelölőnégyzet. Bájtokon dolgozik, blokkonként olvas, soha nem
  lép vissza, ezért az idő csak a fájlmérettel nő; **emiatt nincs `\1` a mintában és nincs
  előre- vagy hátranézés**. A `RegexScanner` két gépe: a menet közben kitöltött táblázat
  (`glance`: van-e találat, hol a vége, honnan kezdődhet) és a pontos gép (`exact`: `\b`
  mellett, és a csoportokhoz). A találat elejét a táblázat lehorgonyzott próbái adják
  (`placed`), a pontos gép csak végső eset. Állapotkorlát: 4096, utána üríti a táblázatot.
  - `^` és `$` soronként értendő (CRLF-fel is), a `.` nem sorvég; érvénytelen UTF-8 bájtra
    semmi nem illik. A hex oszlopban egy bájt egy karakter.
  - Üres találat is van (`^` → sorok elé írás): `Editor.isMatchSelected` mondja meg, hogy a
    találat van-e kijelölve, ne a `selection`-nel hasonlíts.
  - Visszafelé (`lastMatch`) sorkezdettől indulva, növekvő darabokban keres előre: több soron
    átnyúló találatnál a visszafelé talált más lehet, mint az előre talált.
  - Találatonként eltérő csere: `Document.replace(ranges:with:ends:)`, egy visszavonási
    lépés, a naplóban egy sima `edit` rekord (a formátum nem változott).
  - Mérés: `RAWEDIT_REGEX_BENCH=fájl swift test … -c release --filter measureRegular`.
- **Számlálás**: `Session.count` háttérszálon, a kereséstől függetlenül; kérés nélkül csak a
  `memoryLimit` méretéig (`countsUnasked`).
- **Mentés más kódolásban** (`Command.saveAs(path:encoding:)`, `TextConverter`; a terminálban nincs hozzá kérdés): háttérben,
  darabokban ír egy ideiglenes fájlba, és csak a végén cserél (`Document.save(to:written:)`); a visszavonás ilyenkor
  elvész, kivéve ha egy bájt sem változott. Amit a kódolás nem ismer, arra előbb rákérdez (`askLost`).
- **Be- és kihúzás** (`Indenting.swift`): az érintett sorok egyetlen cserével, egy
  visszavonási lépésben; 16 MB (`indentLimit`) kijelölés fölött nem fut. A terminálban
  behúzásra nincs billentyű (a Shift-Tab kihúz), és dupla kattintás sincs.
- **`replaceContent`** csak az eltérő középső részt cseréli, ezért a kurzor, a nézet, a
  színek és a visszavonás megmarad.
- **Napló a befogadó szövegéhez** (`HostedContent`): a fejlécben az idő helyén a
  tartalom ellenőrző összege áll (4-es jelző); a fájlos naplók formátuma változatlan.
- **Minden szöveg a `RawEditCore/Texts.swift`-ben van**, kóddal. A `Session` `say(…)`,
  `ask(…)`, `choose(…)` kódot kap, soha nem kész mondatot. Új szövegnél a
  `RawEditKit/Texts/en.json`-t is frissíteni kell (teszt őrzi).

## Szövegmag (2026-12-31)

A `PLAN-NATIVE.md` 3. lépése; az eredménye és a mérések a 12.9-ben. Ami a kódból nem látszik azonnal:

- **Embedded Swift**: a `RawEditText`, `RawEditHighlight` és `RawEditEditor` egyetlen modulként WASM-ra is
  fordul. A forrásban sima `throws` van (az 5.9 nem ismeri a megnevezett hibatípust), a
  `RawEditKit/Tests/Wasm/prepare.py` írja át a másolatot (szövegállandóhoz nem nyúl; a közös
  színezési mintákat a `check.sh` a másolatból fordított natív és WASM-modulon is ellenőrzi). Nem lehet bennük: Foundation, `map(\.x)`, `??`
  jobb oldalán hibát dobó hívás. Ellenőrzés (kb. 4 perc, a `make test` nem futtatja):
  `SWIFT_BIN=…6.3/usr/bin HOST_SWIFT_BIN=…6.0.3/usr/bin NODE=… RawEditKit/Tests/Wasm/check.sh`.
- **A napló** az `EditRecorder` protokollon át kap mindent a `TextBuffer`-től, a módosítás **előtt**.
- **Módosítások ki és be**: `collectsChanges` (alapból ki, akkor semmi nem gyűlik), `takeChanges`,
  `acknowledge`, `apply`; a `Session`-ben is. A kívülről jött módosítás nem visszavonható lépés: a hossza a
  legfelső lépés `outside` mezőjéhez gyűlik, és visszavonáskor számolódik át. A `Cuts` mondja meg, mi
  maradt meg egy több helyen történt csere között. Ugyanott a szerver által előbb elfogadott áll elöl.
- **Napló, `RawEdJ02`**: csak ha gyűjtés vagy kívülről jött módosítás van; a sima napló formátuma a régi.
- **Szélességek**: egyetlen tábla (`CharacterWidths.swift`, Unicode 18), a `Support/character-widths.py`
  készíti; a terminálé is ez. Az U+FE0F az előtte álló egycellás emodzsit kétcellássá teszi
  (`isWidened`; a megjelenítőknek `Cell.isEmojiForm`), a terminál ilyenkor utána a helyére lép (`ESC[nG`).
- **`Editor.gridRules`**: `.plain` a RawEdité, `.browser` a ThinkNodesé (törés kötőjel és kérdőjel után,
  kilógó szóközök). A közös minta: `RawEditEditorTests/Fixtures/grid-rows.json`; változtatni velük egyeztetve.
- **Módosítás után a kész sorok megmaradnak** (`keepRowsBelow`): a szerkesztett sor alattiak eltolódnak.

## Saját Markdown-lap, iOS (2027-01-01)

A `PLAN-NATIVE.md` 7–12. lépése, az eredmények ott a 12.13–12.18-ban. Ami a kódból nem látszik azonnal:

- **Az app alapból a saját lapot mutatja** (`MarkdownView`, Core Text); a WebKites a View > Preview > Markdown: Show in
  WebKit alatt van, arra vonatkozik a következő fejezet nagy része. Közös vezérlő mindkét rendszeren: `PageController`.
- **`RawEditPage`**: csak a látható blokkok tördelődnek, a többi magassága becslés (`guess`). A sorok azért egyeznek
  más klienssel, mert a szélességet a betű táblázata adja, alávágás és összevont betű nélkül; ezeket bekapcsolni tilos.
  `rounded()` nem kerülhet bele (a böngészőben nincs meg), helyette `toWhole`.
- **Képpontos görgetés**: `Editor` rész-sora (`topShift`), `render(extraRows:)`; a terminál nem kér ilyet. Oldalra
  egész cellákat lép, a Macen és iOS-en is.
- **Szerkesztés alatti szöveg**: `Composing.swift`, `EditorController.compose`; a dokumentumba csak készen kerül.
- **iOS-es `EditorPanel`** (`EditorTouchPanel.swift`, `GridTouchView.swift`): egy „végtelen” `UIScrollView`, amelyet a
  `settle` visszaállít középre; a billentyűzet csak a kurzor sorának 512–512 bájtját látja (`Nearby`).
- **Mentés, ahol a fájl mellé nem írhatunk** (homokozó): a másolat a saját mappába kerül, a napló bejelenti
  (`saveCopy`, 17-es rekord), utána íródik a fájlra; megszakítva befejezhető. Előbb a napló törlődik, aztán a másolat.
  A napló nevében és fejlécében az app mappájának azonosítója helyén `*` áll (`JournalLocation.settled`).
- **`Document.Options.coordinates`** (`NSFileCoordinator`): iOS-en alapból be. `Session.rest()` / `goOn()`: háttérbe
  kerülés előtt lemezre írja és elengedi a naplót.
- **Azonosítók** (2027-01-01, a felhasználó döntése): a Mac- és az iOS-app is `com.metatron.rawedit`, a nyers bájtok
  vágólaptípusa `com.metatron.rawedit.bytes`.
- **Az `iOS` séma hibakereső nélkül indít**: a hibakereső ezen a Macen percekig tölt, addig a telefonon fekete a kép.
  A felhasználó iPhone 12 Pro Maxán fut az app; iPaden és szimulátorban nem próbálta senki.
- **iOS-es fordítás**: `make ios BUILD=…` (szimulátorra, az Xcode 5.9-es Swiftjével).

## A WebKites Markdown-nézet és a motor (2026-12-30)

A terv a `PLAN-MARKDOWN.md`. View > Preview (⌥⌘1–3), csak a Macen; a mód megmarad
(`UserDefaults`, „MarkdownMode”), Go > Go to Heading. Ami a kódból nem látszik azonnal:

- **A cmark forrása változatlan**; frissíteni a fájlok újramásolásával kell (a csomag
  README-je írja, melyikeket). Saját fájl csak az `include/module.modulemap`.
- **A motor kimenete a ThinkNodesszal közös** (`MarkdownHTML.Options`): a `thinknodes.json`
  mintáinak bájtra egyezniük kell; ami ezen változtat, azt velük egyeztetni kell. A
  `render(utf8:)` bájtból bájtba dolgozik és Embedded Swiftben, WASM-ra is fordul (Unicode-táblát
  igénylő művelet ne kerüljön bele); próbája a `Tests/Wasm/check.sh`, a `make test` nem futtatja:
  `SWIFT_BIN=~/X-Code/RunTime/Swift/6.3/usr/bin NODE=~/X-Code/RunTime/NodeJS/current/bin/node`.
- **Saját elemző** (2026-12-31, a `PLAN-NATIVE.md` 6. lépése, 12.12): `MarkdownDocument` a
  `RawEditHighlight`-ban (blokkok: `MarkdownBlockParser`, a sorok belseje: `MarkdownInlines`), az oldalt a
  `MarkdownWriter` írja (`MarkdownHTML.write`). **A lapot még a cmark adja**; a `WriterTests` a kettőt bájtra
  összeveti, a cmark furcsaságaival együtt. Az `Editor` kiemelése és a blokkindex már ezt az elemzőt használja.
  A `MarkdownTables.swift` gépi: `RawEditKit/Support/markdown-tables.py`. Ha eltérés gyanús, több véletlen
  szöveg: `RAWEDIT_MARKDOWN_ROUNDS=10`.
- **A lap szkriptje tiltva van**, a miénk (`MarkdownPreview.script`) elkülönített világban fut,
  `callAsyncJavaScript`-tel. Képet csak a `rawedit-file:` séma ad, a befogadó függvényén át.
- **Követés**: a `marks` tábla (forrássor ↔ hely a lapon) a `data-sourcepos`-ból készül, és a
  lap méretváltozásakor újramér. Nem látható ablakban (tesztek) a lap simítás nélkül ugrik.
- **`EditorPanel.companion`**: a delegate mellett hallgató második; ezen át követ a
  `MarkdownSplitPanel`, a befogadónak semmit nem kell továbbítania.
- **Csak a formázott lap látszik** (`.page`): a szövegen dolgozó parancs előbb visszahozza a
  szöveget (`DocumentWindowController.showText`).
- **Mérés** (macOS x86_64, debug build; `RAWEDIT_MARKDOWN_BENCH=1`, `measureMarkdownPages`):
  az első lap 1 MB-nál kb. 0,3 s, 2 MB-nál 1,9 s, 8 MB-nál 6 s, a java a WebKité, külön
  folyamatban. Ezért 2 MB a korlát; közben mindig csak a legújabb szöveg kerül sorra.
- Nincs: a forrás követése a lapról, HTML-kivitel,
  Mermaid, képletek, iPad. Hálózati kép (pl. jelvény) szándékosan nem látszik.

## A HTML-fájl weblapja (2027-01-01)

View > Preview, ugyanazokkal a billentyűkkel, mint a Markdown; a módja külön megmarad („HTMLMode”). A felhasználó
döntései: a szkript és a hálózat alapból tiltva, a kapcsolójuk csak az ablakra szól és nem jegyződik meg (másik
fájlnál visszaáll); a világos / sötét (`look`, „HTMLLook”) viszont megmarad, és csak a lapra szól; helyi fájl a
webhely mappájából jöhet (`HTMLFiles.site`). Ami a kódból nem látszik azonnal:

- **Minden a `rawedit-page:` sémán át jön**: a lap maga a memóriából, a többi a lemezről. Minden szerkesztés teljes
  újratöltés; a görgetés helyét a mi szkriptünk még az első kirajzolás előtt visszaállítja.
- **A hálózatot tiltólista (`WKContentRuleList`) zárja**; ha nem készül el, a lap be sem töltődik. A `preconnect` és a
  `dns-prefetch` **átmenne rajta**, ezért kiadáskor kitakarjuk a szövegből (`withoutConnections`). macOS 13-on egy
  engedélyezett szkript így is nyithat üres kapcsolatot; 14-től egy sehová nem vezető proxy zárja (nincs kipróbálva).
- **Linket csak a felhasználó kattintása nyit** (`hasJustBeenUsed`): egy szkript különben a böngészőn át küldhetne ki adatot.
- **Beragadt szkript**: ha az új lapot 3 s-ig senki nem veszi át, új `WKWebView` jön a helyére (`renew`).
- **Engedett szkriptnél a régi lap képe marad elöl** (`cover`), amíg az új szkriptjei be nem fejezték az első munkát (a
  betöltés után 0,25 s, legfeljebb 1,5 s), különben minden szerkesztésnél felvillanna a szkriptek nélküli lap.
- **Követés**: a törzs eleje, vége és az `id`-s elemek az ismert helyek (`HTMLMarks`), köztük arányosan.
- Mérés: `RAWEDIT_HTML_BENCH=1`, `measurePages`; MB-onként kb. 0,6 s a WebKité, ezért 4 MB a korlát.

## Fontos tervezési döntések

- **Kirajzolás**: soronként bájttömb, csak a megváltozott sorok mennek ki. Görgetésnél
  a terminál saját sorbeszúrása/-törlése mozgat (`scrollShift`), és legfeljebb két
  eltérő sort tűr el a görgetés mellett (a hex nézet aláhúzása miatt kell).
- **Tördelés**: szó (alap), karakter, vagy kikapcsolva; ablakszélességnél vagy fix
  oszlopnál.
- **Tördelés nélkül egy sor egy sor marad**, bármilyen hosszú. A `longLineLimit`
  (4096 bájt) fölötti sor „hosszú" sor: cellái csak a látható oszlopokra készülnek
  (`TextLayout.window`).
- **Oszloptérkép hosszú sorokhoz** (`ColumnMap` az `Editor.swift`-ben): pontos
  ellenőrzőpontok 16 KiB-onként (bájt, oszlop, karakterszám). `columnReach` (8 MB)
  távolságig azonnal kiszámolja a helyet; azon túl becslés (`anchor`), amit a
  háttérben futó `ColumnJob` pontosít. Ha a becslés pontosra vált, a nézet a
  különbséggel elmozdul, hogy ugyanaz a szöveg maradjon a képen.
- **Szerkesztés megtartja a kimért részt**: `invalidateMaps` a szerkesztés utáni
  ellenőrzőpontokat eltolja ahelyett, hogy eldobná (visszavonásnál is). Kivétel: ha
  a sorban tab van és az eltolás nem egész tabhely, újramér.
- **`Col N/összes` karakterben számol**: ékezetes betű, tab, dupla széles karakter
  egyaránt 1; a kombinálódó ékezet a betűjéhez tartozik. Óriássornál `~` jelzi a
  becsült helyet és `?` a még ismeretlen összeget. A kurzor sorát az `Editor`
  megjegyzi a képkockák között (`knownLine`).
- **Sorhatár, amíg az index nem ért oda**: ideiglenes sorhatárok
  (`endIsProvisional`), amelyeket a `resolveProvisionalRows()` később kitölt.
- **Százalékos ugrás** bájt alapú, mindig sor elejére áll; sortörés nélküli fájlban
  karakterhatárra.
- **Betű és kombinálódó ékezete egy lépés** (2026-12-29): a nyilak, a Backspace és a Delete
  egyben veszik (`Editor.nextBoundary`, `previousBoundary`), legfeljebb 64 jelig; sor elején
  álló jel önálló. Hex nézetben továbbra is bájtonként megy.
- **Kérdéssor a terminálban** (`App.choiceLine`): ha nem fér ki, előbb a kérdés szövege
  rövidül, a válaszok mind látszanak.
- **Hex nézet**:
  - a kurzor alatti bájt (vagy a kijelölés) párja alá van húzva a másik oszlopban;
  - vezérlőkarakterek jelei: `↵` újsor, `←` kocsivissza, `→` tab, a többi a Unicode
    vezérlőkép (`␛` stb.), a NUL halvány pont marad, a szóköz üres; Ctrl-K kapcsolja;
  - többbájtos UTF-8 karakter az első bájtjánál látszik, a többi bájt helyén halvány
    `·`, sortörésen átnyúlva is; a sor utolsó bájtján kezdődő dupla széles karakter
    eggyel kilóg jobbra.
- **Sorszámozás ki/be** (`Editor.showLineNumbers`, `Command.toggleLineNumbers`,
  `--no-line-numbers`): a közös rétegben van, hogy minden felület megkapja (a
  felhasználó kérése). Kikapcsolva a `gutterWidth` 0, a szöveg megkapja a helyet.
  Terminál: Ctrl-T. Mac: ⇧⌘L vagy Ctrl-T, **minden ablakra egyszerre** hat, és a
  beállítás megmarad (`UserDefaults`, „LineNumbers"). A terminál nem jegyzi meg,
  mert nincs beállításfájlja; ott a kapcsoló adja az induló állapotot.
- **A görgetés vége** (2026-12-29): az utolsó sor legfeljebb a nézet közepéig jön fel, ami
  egészben elfér, az nem görgethető (`Editor.clampedTop`, `lastHexTop`); a `render` is
  betartatja, így átméretezés és törlés után is igaz, a terminálban is. A görgetősáv az
  `Editor.scrollExtent()`-ből él: a vége után is egy teli képernyőnyit mutat, ezért nem
  zsugorodik; az utolsó sorok mérete megjegyzett (`Tail`), és a korábbi helyen történt
  szerkesztést túléli.
- **A `~` jelek** (`Editor.showEndMarks`, `.toggleEndMarks`, `--no-tildes`): mint a
  sorszámozás, a Macen minden ablakra egyszerre, megjegyezve („EndMarks").
- **Ctrl-H** vált szöveg és hex között (F4 is). Ha a terminál Backspace-e maga
  Ctrl-H-t küld (`VERASE`), ott az a bájt törlés marad.

## Memória mód (2026-12-28)

A legfeljebb 10 MB-os fájl (`Document.defaultMemoryLimit`, az `Options.memoryLimit`
alapértéke; ez az egyetlen hely) megnyitáskor egyszer beolvasódik, és a 0. forrás
`MemorySource` lesz. Nincs második pufferszerkezet: a darabtábla ugyanaz.
`--memory` mindig, `--no-memory` soha (`Options.memory`), `--memory-limit SIZE` a
határt állítja (bájt, vagy `K`, `M`, `G` utótaggal 1024-es szorzó; a `0` ugyanaz,
mint a `--no-memory`). A három kapcsoló közül a parancssorban utolsó számít.
Lekérdezés: `Document.isInMemory`; az állapotsorban `MEM` (mindkét felületen).

- **A mód megnyitáskor és újratöltéskor dől el** (akkor az aktuális méret szerint).
  Mentés nem vált módot: a határ fölé nőtt dokumentum memóriában marad, a fájlból
  olvasó dokumentum fájl marad akkor is, ha kicsire zsugorodott. Az új (fájl
  nélküli) dokumentum memóriában van és mentés után is ott marad; `--no-memory`
  mellett az első mentés után a fájljából olvas, mint eddig.
- **A fájl bezárul** beolvasás után; csak `--lock` mellett marad nyitva
  (`DiskCopy.lockFile`), a zár kedvéért. A fájl azonosítóját (`FileIdentity`)
  megjegyzi, ezzel működik tovább a „kicserélték / törölték” védelem.
- **A sorindex megnyitáskor azonnal teljes** (a főszálon fut le; 10 MB-on debug
  buildben is kb. 50 ms), így nincs ideiglenes sorhatár és becsült sorszám.
- **Mentés** (`Saving.swift`, `saveMemoryInPlace`): helyben csak a megváltozott
  darabokat írja; mivel semmit nem olvas a fájlból, az adat bármerre mozoghat (a
  fájl módban `.rewrite`-ot kívánó átrendezés itt `.shiftInPlace`). Előtte
  **bájtról bájtra összeveti a fájlt** a memóriában lévő eredetivel
  (`holdsOriginal`), mert a méret + idő bélyeg nem vesz észre minden változást, és
  a foltozás idegen tartalomba keveréket hagyna; eltérésnél `fileChangedOnDisk`.
  Ha a fájl megváltozott vagy eltűnt, illetve a felhasználó a „felülírás”-t
  választja, a teljes tartalom megy ki új fájlba (`.rewrite`).
- **A visszavonás minden mentést túlél** (`keepsUndo` mindig igaz): mentés után a
  tartalom egy új `MemorySource` lesz (a tábla egy darabra esik össze), a
  visszavonási rekordok által hivatkozott régi eredeti részek pedig egyszer
  átmásolódnak a hozzáadott pufferbe (`keepOriginalBytesForUndo`).
- **Kíméletes újratöltés** (2027-01-01, `Session.reload`, `Document.reloadFromDisk(asEdit:)`): memóriában lévő
  dokumentumnál csak az eltérő helyek cserélődnek, egy visszavonási lépésként (`Editor.replaceContent`, soronként a
  `LineDiff` keresi meg őket): a kurzor, a kép és a visszavonás megmarad. Ilyenkor a napló áll, mert a fájlban már az új
  tartalom van. 64 MB (`reloadKeepLimit`) gyűjtött szöveg fölött az előzmény elvész. Az üresen talált fájlt a `tick`
  csak a következő másodpercben hiszi el. Mérve: 10 MB, 20 helyen változva: 0,05 s. Fájlból olvasónál a régi út maradt.
- **Külső változás**: a figyelés a `FileStamp` alapján ugyanaz. A bélyeg a
  beolvasás *előtti*, hogy az olvasás közbeni változás később feltűnjön. Ha a fájl
  eltűnt, a `tick()` egyszer figyelmeztet, és nem próbál újratölteni (ez fájl
  módban is így van mostantól).
- **Futás közbeni állítás** (2026-12-28-i döntés): a `.toggleMemoryAlways`,
  `.toggleMemoryNever`, `.memoryLimit` parancs csak a beállítást írja át
  (`Document.setMemory`), **a nyitott dokumentumot nem mozdítja**: a következő
  megnyitáskor vagy újratöltéskor számít, és ezt az üzenet ki is mondja
  (`Session.memoryNotice`). A fájlból memóriába olvasott dokumentum mentéskor is
  ott marad, ha közben `.never` lett a beállítás. A Macen ez egy közös választás
  minden ablakra és a később megnyitott fájlokra (`AppDelegate.setMemory`);
  2027-01-01 óta megjegyzi (a beállításfájlban), a parancssori kapcsoló
  csak az adott futásra szól. A RawEdit > Settings… (⌘,, `SettingsWindow.swift`) ugyanezt állítja, MB-ban.
- **Zárolás futás közben** (`Document.setLocked`): memóriában lévő dokumentumnál a
  fájl csak a zár kedvéért nyílik meg újra (`DiskCopy.lockFile`).
- A tesztek a `RawEditKit/Tests/RawEditCoreTests/MemoryTests.swift`-ben vannak; a régi
  magtesztek `onDisk` (`memory: .never`) beállítással nyitnak, mert a fájlból
  olvasást próbálják.

## Szerkesztési napló (2026-12-28)

A részletes terv és a fájlformátum a `PLAN-LOG.md`-ben van (a `main`-en); itt az áll,
ami a kódból nem látszik azonnal.

- **Mit ad**: minden szerkesztés azonnal egy naplófájlba íródik a fájl mellé
  (`név.rawedit-journal`; ha ott nem írható, a saját mappába:
  `$XDG_STATE_HOME/rawedit/journals`, macOS-en `~/Library/Application
  Support/RawEdit/Journals`). Összeomlás után „eredeti fájl + napló" visszaadja a
  nem mentett munkát a visszavonási előzményekkel, és a félbeszakadt helyben mentés
  **befejeződik** a naplóból (nem visszaáll).
- **Alapból be van kapcsolva**; `--no-journal`, futás közben `.toggleJournal` (Mac:
  Options > Edit Journal, ablakonként). Kikapcsolva a mentés védelem nélküli, mint
  régen.
- **Életciklus**: az első szerkesztéskor jön létre, mentés / „mentés másként" /
  újratöltés (`rebase`) és tiszta bezárás törli. A terminál kilépéskor nem futtat
  `deinit`-et, ezért a `Session.finish()` hívja a `document.closeJournal()`-t; a
  Macen az `applicationWillTerminate` is. Jelre vagy összeomlásra megmarad: ez a cél.
- **Hol van a kód**: `Journal.swift` (formátum, író, olvasó), `Journaling.swift` (a
  `Document` kiterjesztése: horgok, keresés megnyitáskor, visszajátszás, a mentés
  bejelentése, a félbeszakadt mentés befejezése), `Saving.swift` (`saveInPlace`
  lépésekben, `MovePlanner`). A naplózás a `Document` szintjén van, így minden
  felület megkapja.
- **Megnyitáskor talált napló** (`Document.foundJournal`): a `Session.start()` kérdez,
  és a válaszig semmi más nem megy (a `perform` nem fut, amíg kérdés van nyitva):
  nem mentett szerkesztések → visszaállít / eldob / bezár; félbeszakadt mentés →
  befejez / bezár; használhatatlan (a fájl közben megváltozott, más fájlé) → töröl /
  bezár. Az Esc mindig a bezárás, a napló marad.
- **Védett mentés**: fájlból olvasó dokumentumnál a mentés bejelentése (`saveFile`
  rekord + fsync) után az adat 8 MB-os lépésekben mozog, minden lépés előbb a napló
  két váltott „haladási helyének" egyikébe kerül; memóriában lévő dokumentumnál
  minden kiírandó bájt előbb a naplóba megy. Ha a napló nem írható, a mentés
  `RawEditError.saveNotProtected` hibával megáll, **mielőtt a fájlhoz nyúlna**; a
  `Session` rákérdez, és igen esetén `save(unprotected: true)`.
- **Jelzés**: `StatusInfo.journalProblem` → `NO-JOURNAL` az állapotsorban (mindkét
  felületen), és egyszeri üzenet (`Session.noteJournalProblem`). Ok lehet: nem
  írható hely, vagy a fájlt egy másik futó RawEdit szerkeszti (a napló `flock`-kal
  zárolt): ilyenkor a második példány napló nélkül dolgozik.
- **fsync**: a `Session.tick()` másodpercenként kéri (`syncJournal`, háttérszálon),
  és mentés előtt. Linuxon a `/tmp` gyakran memóriában van (tmpfs): ott az fsync
  ingyen van, **mérni valódi lemezen kell**.
- **Tesztek**: `RawEditKit/Tests/RawEditCoreTests/JournalTests.swift` (hibabefecskendezés: a
  mentés megszakítása minden írásnál, a helyreállítás megszakítása is),
  `RawEditKit/Tests/RawEditSessionTests/JournalSessionTests.swift` (kérdések, kapcsoló,
  védelem nélküli mentés, befejezés). A tesztben fájlt visszaírni csak az inode és a
  módosítási idő megtartásával szabad (`putBack`), különben a napló nem illik rá.
- **Mérés**: `RawEditKit/Tests/RawEditSessionTests/PerformanceTests.swift`
  (`RAWEDIT_BENCH=mappa RAWEDIT_BENCH_SOURCE=nagyfájl RAWEDIT_BENCH_SIZES=1M,100M,10G
  swift test --package-path RawEditKit -c release -Xswiftc -enable-testing --filter measureEverydayWork`):
  megnyitás, lépés, lapozás, ugrás, gépelés, beillesztés, mentés; naplóval és anélkül
  felváltva, medián és legrosszabb érték.
- **Nyitva maradt** (a felhasználó még nem döntött): korlát vagy figyelmeztetés
  óriási beillesztés naplójára (1 GB beillesztés = 1 GB napló); `fsync` vagy
  `F_FULLFSYNC` macOS-en; a megtalált napló végigolvasása megnyitáskor a napló
  méretével arányos; Windows.

## Sorműveletek, összecsukás, beállítások (2027-01-01)

A felhasználó kérése; a részletek az én döntéseim, finomításuk még hátravan. Ami a kódból nem látszik azonnal:

- **A közös magban van minden, amit lehet** (a felhasználó kérése); a terminál csak **olvassa** a közös beállításfájlt,
  új menüje vagy saját új billentyűje nincs (a `shortcuts`-ban kaphat).
- **Beállításfájl**: `Settings` (RawEditSession), `~/.config/rawedit/config.json`, minden rendszeren ugyanott; írni csak
  `Settings.update`-tel szabad (újraolvassa, az ismeretlen kulcsokat megtartja). A Macen `AppSettings.swift`:
  `remember { }`; a parancssori kapcsoló csak az adott futásra szól. A betű, a lapok módja, az ablakok helye maradt a
  `UserDefaults`-ban. **A tesztek `AppDelegate(settingsPath: settingsPath())`-tal dolgoznak**, hogy a felhasználó fájljához ne nyúljanak.
- **Gyorsbillentyűk** (`ShortcutTable`): a táblázat a kész menüből és a `Command.list` `keys` csoportjából készül, ezért
  új menüpont magától bekerül. Azonosító: a `Command.list`-é, másnál `app.` + a cím. A menüpont az első ⌘-s billentyűt
  mutatja, a többit a `panel.onKey` adja. Mentés csak ütközés nélkül. Új parancs alapbillentyűje: `AppDelegate.listedKeys`.
- **Összecsukás** (2027-01-02): ahol a nyelvnek vannak zárójelei, a `{ }` blokkok szerint (lásd lent), máshol (Python, YAML)
  behúzás szerint (`Structure.swift`), Markdownban a címsorok szerint. A felső sorok mindenhol a behúzásból. Ahol nincs felismert fájltípus, nincs (`TextStructure.none`). A terminálban ki van kapcsolva.
- **Automatikus mentés** (`Session.saveIfDue`): soha nem kérdez; ami kérdést kívánna, elvenné a visszavonást vagy 32
  MB-nál többet írna, azt a felhasználóra hagyja. Alapból ki.
- **Megjegyzésjel** (`CommentStyle`): kiterjesztés, fájlnév, nyelv, végül a szöveg alapján; különben `//`.
- Korlátok: sorművelet 64 MB (`scanLimit`), „Fold All” 16 MB (`foldLimit`).
- **Rendezés**: `Editor.lineSorter`; a `Session`-é a rendszer sorrendje több szálon (`LineSorting`), nélküle a karakterek számai szerint.
- A Settings IDE lapja szándékosan üres, a helye van meg.
- Mérve (release, 4 MB kód, 160 × 50): görgetés +0,1 ms, betű +0,03 ms az összecsukás jeleivel és a felső sorokkal; 175
  ezer sor rendezése 0,9 s (`measureFoldingAndLines`, `measureSorting`).

## Kódsegítők az Xcode mintájára (2027-01-01)

A felhasználó kérése: a magban legyenek, hogy a ThinkNodes is használhassa; mindegyik külön kapcsolható. Irány: később
VSCode-szerű IDE, de **külön modulokban**, amelyek a magot és más programot nem terhelnek. Ami a kódból nem látszik azonnal:

- **Mi hová kerül** (a felhasználó döntése, 2027-01-01): a magban az marad, ami egyetlen szövegen dolgozik, és kikapcsolva
  nem kerül semmibe (szalag, kurzorsor, azonos szavak, zárójelpárok, behúzás, sorműveletek, színezés, összecsukás). Ami
  projektet, folyamatot vagy hálózatot kezel, az külön modul (projektfa, fülek, keresés több fájlban, fordítás, futtatás,
  hibalista, terminál, LSP, git, hibakereső), és **sem a mag, sem a ThinkNodes nem függhet tőle**. Ezekből még semmi nincs
  megrendelve.
- **Az `Editor`-ban alapból minden ki van kapcsolva** (`foldingStyle`, `marksCursorLine`, `marksWords`, `closesBrackets`),
  a `Frame` új részei ilyenkor üresek. Az app kapcsolja be őket (`CodeAids`, `app.aids`, `setAids`); a terminálban nincsenek.
- **Szalag** (`Ribbon.swift`): a blokkok képkockánként, csak a látható sorokhoz; a nézet alatti és fölötti
  sorokba épp csak belenéz. A záró sor a blokké, kivéve ha új blokkot is nyit (`} else {`). Hogy a nézetben látszó rész az
  egésznek a darabja, azt a véletlenszerű `blocksInViewArePartsOfTheWhole` őrzi.
- **A szalag rajza** (`GridPainter.drawRibbon`, 2027-01-02, a felhasználó Xcode-képeiről kimérve): az egér alatti blokk majdnem
  papírszínű, 1 képpontos kerettel és nyilakkal, a benne lévők árnyalata elölről kezdődik; a szöveg háttere nem változik.
- **Blokkok zárójelek szerint** (`BracketBlocks.swift`, `Editor.blockRules`): az Auto Indent elemzője jár végig a sorokon
  (`BlockScan`), 4 KB-onként megjegyzett állapottal (`KeptScans`); szerkesztés a mögötte állókat dobja el. Soronként csak a
  legkülső blokk számít, a záró sor mindig látszik, a fájl végéig nyitva maradó `{` nem blokk. Az összecsukott részt átlépi,
  nem olvassa. A fájl első 1 MB-ja pontos; azon túl 64 KB-ról indul (`KeptScans.reach`), a kezdet
  becslés, külön megjegyezve (`keptScansFarAway`): 1 MB-os nekifutással egy ugrás 53 ms volt, így 5 (rajzzal). `#else` után az `#if` előtti állapot tér vissza.
- **Több kurzor** (`Carets.swift`, 2027-01-02): a `cursor` a legutóbbi, a többi az `otherCarets`-ben, legfeljebb 10 000;
  `allowsSeveralCarets` nélkül nincs. Gépelés: egyetlen `replace(ranges:withEach:)`, egy visszavonási lépés és egy naplórekord.
  Ami egy helyre szól (ugrás, keresés, hex), eldobja a többit: új szerkesztő műveletnél a `didEdit` is, ezért vagy az
  `editCarets`, vagy az `atEachCaret` kell hozzá. Egér (Mac): Ctrl + húzás minden szöveges sorba egyet (a felhasználó kérése),
  Ctrl-Shift-kattintás, Option + húzás, ⌃⇧↑ / ⌃⇧↓ az Xcode szerint. A nézetnek ne legyen `menu(for:)`-ja, mert a
  Ctrl-kattintást az vinné el.
- **Ráhúzott fájl** (2027-01-02, a felhasználó döntése): az ablakba húzott fájl nem nyílik meg, a tartalma beszúródik,
  üres ablakban is; alapból a kurzorhoz (mint a ⌘V), ⌥-tal az egérhez, a Settings > Editor lapon fordítva
  (`droppedFiles`). `EditorPanel.dropPlace` nélkül (ThinkNodes) a panel csak továbbadja a fájlokat, jel nélkül. Az olvasás és
  a kódolás: `Session.content(ofFiles:)`; 64 MB fölött kérdez (`dropLimit`). A beszúrójel saját kis nézet, nem a rajz része.
- **Return** (`Brackets.swift`, `breakLine`): `keepsIndentation` (az appban alapból be), és a beállítástól független
  `.plainNewline` (⌥↩) és `.indentedNewline` (⌃↩).
- **Embedded Swift**: hibát dobó záró blokknak ki kell írni a típusát (`{ () throws -> Void in …`).
- **Azonos szavak** (`MarkedWords.swift`): csak a látható sorokban keres; a várakozás az `EditorController.wordDelay`.
- **Zárójelpárok** (`Brackets.swift`): csak a magával hozott zárójelen lép át (`broughtBrackets`), a már ott lévőn nem.
  Idézőjel nem jön párban.
- **Auto Indent** (`AutoIndent.swift`): zárójelek szerint, saját kis elemzővel; ahol a behúzás jelentés (Python, YAML) vagy
  nincs zárójel, nem fut. A lépést a szöveg előtte álló részéhez igazítja. A `thisProjectIsIndentedRight` ennek a tárnak a
  kódján próbálja; `RAWEDIT_INDENT=1` kiírja az eltéréseket. Több soros szöveg és megjegyzés belseje a helyén marad.
- **Kijelölés a `{ }` között** (`Blocks.swift`, `.selectBlock`, ⇧⌘B; újra: a következő külső): az Auto Indent elemzőjével,
  hogy a szövegben és megjegyzésben álló zárójel ne számítson. Előtte 1 MB-ot, utána legfeljebb 8 MB-ot olvas, növekvő
  darabokban; ami messzebb nyílik vagy záródik, azt nem találja meg.
- **Egység kijelölése** (`Units.swift`, `.selectUnit`, ⌥⌘B; újra: a következő külső; a felhasználó döntése: lépcsőzetesen,
  függvény, majd class): ugyanaz az elemző, a `{` előtti szavakból (`UnitHeader.isUnit`) dől el, hogy egység-e; az `if`, a
  `for` és a closure nem az. Egész sorok, a fölötte álló dokumentáló megjegyzéssel és `@…` sorokkal. HTML-ben elem, CSS-ben
  szabály, Markdownban a címsor szakasza; JSON-ban, Pythonban, shellben nincs. Új nyelv: `unitStyle` és a szólisták. A
  `unitsOfThisProjectAreFound` ennek a tárnak a kódján, a behúzásból számolt véggel veti össze.
- **A `MarkdownSplitPanel` elválasztója csak két oldalnál létezik** (`shouldHideDividerAt`, `effectiveRect`): különben a jobb
  szélen elvenné az egeret az ablak szélétől, és kihúzható lenne az üres oldal.
- **Betű fajtánként** (`LetterFont`, `tokenFonts`, beállításban `theme.fonts`): egy méret, a cella a fő betűé. A View > Font
  menü megszűnt, a helye a Settings > Theme.
- **Téma fájlfajtánként** (`FileKind`, Settings.swift, 2027-01-02): a beállításfájlban `theme.kinds.<fajta>`: `light`, `dark`,
  `fonts`, `font` (üres: a rendszeré). Amelyik megvan, az egészében a közös helyére lép, nem ráíródik; az üres színlista a
  szokásos színek. A méret közös. Az ablak fajtája az `Editor.fileLanguage`-ből jön (színezés nélkül is); ha változik,
  `onKindChanged` → `applyTheme`.
- Mérés: `RAWEDIT_MEASURE=4 … --filter measureAids` (mag), `RAWEDIT_DRAW_BENCH=1 … --filter measureDrawing` (rajz),
  `--filter measureCarets` (több kurzor), `RAWEDIT_SCROLL_BENCH=10 … --filter measureScrolling` (RawEditViews: görgetés rajzzal).

## Kódszínezés

- **Egy helyen fejlődjön**: a felhasználó célja, hogy a színező közös forrása a
  `RawEditHighlight` legyen, és a ThinkNodes ezt használja a saját másolata helyett.
  Ezért Foundation sem kerülhet bele (a ThinkNodes WebAssemblyre is fordítja).
- **Honnan van**: a `RawEditKit/Sources/RawEditHighlight` a ThinkNodes `ThinkCore/Highlight`
  mappájának másolata (JSON, HTML/XML, CSS, JavaScript, Swift, Markdown), a
  HTML-kimenet nélkül; a megjegyzései magyarul maradtak. A RawEdit kiegészítései
  `RawEdit:` jelzésűek: `CodeScanner.restarts` / `atTopLevel()` (újrakezdési pont:
  ahol a nyelv fő ciklusa állapot nélkül áll, legfeljebb 256 bájtonként egy),
  `CodeLanguageKind.isRestartable`, `CodeHighlight.language(forPath:)` és
  `language(forShebang:)`, valamint két saját nyelv, amely a ThinkNodes-ban nincs
  meg: `ConfLanguage.swift` és `ShellLanguage.swift` (lásd lent). A közös
  tesztminták (`RawEditKit/Tests/RawEditHighlightTests/Fixtures`) is onnan valók; ha a
  ThinkNodes színezője az átállása előtt változik, kézzel kell áthozni. A `sample.conf` és a
  `sample.sh` a RawEdit saját mintája (a `highlight.json`-ban nem szerepelnek).
- **Félkövér, dőlt, aláhúzott** (2026-12-31; `TextStyles.swift`, `MarkdownStyles.swift`): a tokenektől
  külön hívás (`CodeLanguageKind.textStyles(in:)`), hogy a ThinkNodes kimenete ne változzon; a cellában
  a `CellStyle` 10–11. bitje és az `.underline`. A Markdown a szabványt követi, **aláhúzást nem ad** (a
  felhasználó döntése); a `StyleTests` a cmarkkal veti össze. A `settled` mondja meg, meddig nem
  változtathat rajta a folytatás: nem a fájl végéig érő elemzésnél a szakasz eddig (vagy a kért rész
  végéig) érvényes. A terv folytatása: `PLAN-NATIVE.md`.
- **Csak ami látszik**: a színek bájtpozíció szerint élnek az `Editor.colours`-ban
  (`Colouring.swift`), nem a sorgyorsítótár soraiban. A `renderText` kéri el a
  képernyő bájtjaihoz (hosszú sornál csak a látható oszlopokhoz), és a cella
  `CellStyle`-jának 6–9. bitjébe írja a `TokenClass`-t (a `Cell` 6 bájt maradt). A
  kijelölés és a találat jelzőbit marad mellette; hogy azok az erősebbek, azt a
  megjelenítők döntik el (`App.sgr`, `CoreTextRenderer.foregroundKind`).
- **Szakaszok**: egy szakasz egyben elemzett rész. Új szakasz legfeljebb 64 KiB-bal
  (`lead`) a kért rész előtt indul, az ottani első sorkezdeten, alaphelyzetből; a
  nekifutás első fele nem számít megbízhatónak (`trusted`). Folytatni az utolsó
  újrakezdési ponttól lehet; szerkesztés a szakaszt a módosítás előtti (64 bájttal
  korábbi) újrakezdési pontig vágja vissza, így gépeléskor csak onnan a kép végéig
  elemez újra. A háttér-előtöltés (`PrefetchJob`) a puffer sorait is kiszínezi.
- **Becslés marad** (nincs megrendelve a pontos, háttérben mért megoldás):
  - ha egy megjegyzés, CDATA, címke vagy `<script>` 64 KiB-nál régebben kezdődött,
    a kép úgy színeződik, mintha nem lenne nyitva;
  - sortörés nélküli JSON-ban nincs sorkezdet: az elemző mindkét állapotból
    elindul (szövegen kívül / belül), és az marad, amelyik tovább érvényes JSON
    (megjegyzésnek látszó rész érvénytelennek számít: többnyire egy cím `//`-je);
  - 256 KiB-nál (`resumeLimit`) hosszabb egyetlen token mögött újra találgat;
  - ha egy képen sok, egymástól távoli hosszú sor látszik, a nekifutás soronként
    4 KiB-ra csökken (képkockánként összesen 4 × 64 KiB jár).
- **JavaScript, Swift**: ezek elemzője állapotot visz (zárójelverem), nincs
  újrakezdési pontja, ezért csak 256 KiB-ig színeződnek, mindig a fájl elejétől
  (pontosan, de minden gépelés a fájl elejétől a képig elemez).
- **Markdown bármekkora fájlban** (2026-12-31, a `PLAN-NATIVE.md` 5. lépése; mérés a 12.11-ben):
  - `MarkdownState`: ami egy sor elején nyitva van (`Open` lista a blokkokról, kívülről befelé), a színek és a
    stílusok elemzőjének külön, mert a kettő nem mindenben egyezik. Bekezdés közepén nincs ilyen hely;
    ezért 64 KiB-nál (`longestLine`) hosszabb bekezdés több darabnak számít, és a sort is az első 64 KiB-ja dönti el.
  - `BlockIndex` (`RawEditEditor`): kb. 64 KiB-onként egy állapot, a háttérben készül
    (`Editor.blockJob` / `apply`, a `Session` hívja). A `known` rész érvényes; szerkesztéskor a mögötte állók
    a `later`-be kerülnek, közös `shift`-tel, és a munka az első olyan régi helyig megy, ahol az állapot
    ugyanaz. **A `changedEnd` előtti régi hely nem fogadható el** (különböző időből valók egymás mellett).
  - Ahol az index még nem járt, a szakasz becslés (`Segment.isGuess`), és magától újrakészül. Becslés marad:
    256 KiB-nál hosszabb sor távoli része, és 256 KiB-nál régebben kezdődött ismert nyelvű kódblokk belseje.
  - Melléktermék: `Editor.outline()`, a címsorok és a `[név]: cím` sorok helye (együtt legfeljebb 100 000);
    felület még nem használja. A címsorokat a `StyleTests` a cmarkkal veti össze.
- **Conf és shell** (2026-12-28, a RawEdit saját elemzői, mindkettő
  `isRestartable`):
  - **Conf** (`.conf`): egy általános elemző minden beállításfájlra (INI, systemd,
    `kulcs = érték`, YAML és TOML saját elemző nélkül, Apache/nginx irányelvek,
    fstab, crontab, ignore fájlok). Soronként dolgozik, sorok között nincs
    állapota: minden sor első nem szóköz bájtja újrakezdési pont, ezért a fájl
    közepén is pontos (kivéve a 64 KiB-nál hosszabb sor belsejét: ott a nekifutás
    sorkezdetnek veszi a sor közepét, és egy nyitott idézőjelet nem lát). Sor elején: `#` / `;` megjegyzés, `[szakasz]` (`.type`),
    `<Címke>`, `kulcs =` / `kulcs:` (`.name`; a `:` csak szóköz vagy sorvég előtt
    választ el), YAML `- ` után kulcs, betűvel kezdődő első szó irányelv
    (`.keyword`), ha még következik valami. A 48 bájtnál hosszabb kulcsot nem nézi.
    Értékben: szöveg, szám mértékegységgel, `true/no/null…`, `$nev`, `${nev}`,
    írásjelek; a sor közbeni `#` szóköz után megjegyzés, kivéve a 3, 4, 6, 8
    hexa jegyű színt; a sor közbeni `;` nem megjegyzés. **Ismert tévedés**: ahol a
    `#` csak sor elején megjegyzés (systemd, fstab, crontab), ott egy érték vége
    szürke lehet; a `kulcs:szám` (`root:x:0:0`) számai színesek.
  - **Shell** (`.shell`): megjegyzés, `'…'`, `"…"` (benne a kifejtések), `$'…'`,
    `$nev` / `${…}`, `$(…)` és fordított aposztróf, heredoc, `NEV=` parancshelyen,
    fenntartott szavak és beépített parancsok parancshelyen, függvénynév, önálló
    szám, műveleti jelek. A fő ciklus állapota (parancshely, szó eleje, függő
    heredocok) egy sornál tovább nem él, ezért újrakezdési pont az olyan sor első
    nem szóköz bájtja, amelyhez sima újsorral jutott (nem `\`-folytatás, nem
    többsoros szöveg vagy heredoc belseje). Idézőjelen kívül a `$(` és a `)` csak
    jel, a belsejét ugyanaz a ciklus olvassa (állapot nélkül); `"…"` belsejében
    külön ciklus, legfeljebb 8 mélységig. A `((…))` a sor végéig tart legfeljebb.
    **Becslés marad**: ha a nézet egy 64 KiB-nál nagyobb szkript közepére ugrik,
    és a nekifutás többsoros szöveg, heredoc vagy `\`-folytatás belsejében kezdődik,
    a színek elcsúszhatnak (egy többsoros `'…'` után akár a fájl végéig, mert az
    idézőjelek párossága megfordul); a kisebb fájl mindig az elejétől elemződik.
    Nem színeződik névként az `export NEV=…` / `local NEV=…` (nem parancshely).
- **Felismerés**: shebang → kiterjesztés → fájlnév
  (`Editor.chooseLanguage(forPath:)`). Az `Editor` a dokumentum első 128 bájtját
  nézi (`shebangReach`); ha a `#!` sor ismert shellt nevez meg (`sh bash zsh ksh
  ksh93 mksh pdksh dash ash`, `env` után az első szó, amely nem kapcsoló és nem
  `NEV=érték`), az nyer, különben a név dönt: előbb a kiterjesztés, aztán a teljes
  fájlnév (`fstab`, `.bashrc`, `PKGBUILD`; kis- és nagybetű számít) vagy az eleje
  (`.env.`). A névlisták a két nyelv fájljában vannak (`fileNames`). A
  `chooseLanguage` megnyitáskor, „Save as” után, **sima mentés és újratöltés
  után**, valamint a színezés bekapcsolásakor fut; gépelés közben nem, tehát az
  új fájlba írt `#!/bin/sh` az első mentéstől színez.
- Nyelv a névből vagy a shebangből (lásd fent); `--no-color`
  kikapcsolja; futás közben a `.toggleSyntaxColours` parancs (a Macen View >
  Syntax Colours, ablakonként). Nyelvválasztó nincs.
- **Mérés** (2026-12-28, macOS x86_64, release, a szál processzorideje, mert a gép
  terhelt volt; `RAWEDIT_MEASURE=12 swift test --package-path RawEditKit -c release -Xswiftc -enable-testing
  --filter measure`, 12 MB-os fájlok, csak `Editor` + `render()`, háttérmunka
  nélkül). A színezés többlete műveletenként: lépés +0,01–0,02 ms (sok soros JSON
  és XML), +0,09 ms (egysoros JSON tördelve), +0,00 ms (tördelés nélkül); gépelés
  +0,04–0,12 ms; lapozás +0,02–0,15 ms; ugrás máshová +0,5–1,2 ms (itt fut a
  64 KiB-os nekifutás). Az elemző magában 64 (XML) – 138 (JSON) MB/s. Az egysoros
  JSON 2000 véletlen helyéből a találgatással 0 volt hibás, nélküle 437.

## Billentyűk és kapcsolók

A teljes lista a `README.md`-ben és az F1 súgóban (`App.help`) van; **ha billentyű
vagy kapcsoló változik, mindhármat frissíteni kell** (README, súgó,
`LaunchOptions.usage`). A Mac billentyűi a menükben és az `AppDelegate.keys`
szövegében vannak. Az állapotsorban kattintható: `Ln`, `Col`, a hex bájtpozíció,
a `%` és az `F1 help`.

## Tesztek és ellenőrzés

- `make test`: 436 teszt (Swift Testing) hat csomagban (2027-01-02, macOS: mag 278, motor 30, nézet 37, HTML 14, Markdown
  25, programok 52). Az érintéses (UIKit) felületre nincs automatikus teszt. Az
  előző állapot 118 volt (Linuxon 110, mert a
  `RawEditMacTests` 8 tesztje ott nem fordul; 2026-12-28-án Fedorán, Swift
  6.3.2-vel mind a 110 átment; ebből egy a mérőteszt, amely csak `RAWEDIT_BENCH` mellett fut): a `raweditTests` az
  `InputParser`-t, a `RawEditSessionTests` a közös vezérlést (keresés, csere,
  mentés, bezárás, ugrások), a `RawEditMacTests` a Mac felületet próbálja, a
  `RawEditHighlightTests` a színező elemzőket (a ThinkNodes közös mintáival).
- **Mac felület ellenőrzése**: képernyőfelvételre ebből a munkamenetből nincs jog,
  ezért a tesztek képernyőn kívül rajzolják ki az ablakot; `RAWEDIT_SNAPSHOT_DIR=mappa`
  mellett PNG-ket is írnak, azokat lehet megnézni. `RAWEDIT_UI_TESTS=1` mellett fut
  az a teszt, amely valódi lapokat tesz ki és valódi billentyűeseményeket küld (egy
  pillanatra ablak jelenik meg). Főszálat blokkoló tesztben a `Task { @MainActor }`
  nem fut le: az ilyen teszt legyen `async`.
- Vannak köztük véletlenszerű tesztek, amelyek a
  gyorsítótáras kirajzolást a nulláról számolt elrendezéssel vetik össze, és a
  hosszú sorok becsült/pontos oszlopait szerkesztés közben ellenőrzik. Az `Editor`
  belső hangolói (`longLineLimit`, `columnReach`, `checkpointSpacing`,
  `columnJobSlice`, `countReach`, `editReach`, `estimateReach`) azért `internal`-ok,
  hogy a tesztek kicsire állíthassák őket.
- **Ha egy alsó modul adatszerkezete változik**, a növekményes build a rá épülő másik csomag moduljait néha nem
  fordítja újra, és a tesztek „signal code 11"-gyel állnak le. Ilyenkor nem a kódot kell keresni: a build
  mappából a `.build` nevű modulmappákat kell törölni, és újra fordítani.
- A terminálos felületet eddig Python pty-szkriptek ellenőrizték (pty + `pyte`
  képernyőemuláció: görgetés egyezik-e a teljes újrarajzolással, billentyűk,
  állapotsor-kattintások, késleltetés). Ezek ideiglenes mappában voltak, **nincsenek
  a tárban**; ha kellenek, újra kell írni őket.
- Mérési tanulság: a késleltetést a programon belül vagy processzoridővel érdemes
  mérni; a kimenet mérete torzítja a kívülről mért időt.

Legutóbbi mért értékek (Linux, release build):
- Egy lépés vagy görgetés: 1–2 ms a programon belül, szöveg és hex nézetben is.
- 10 MB-os egysoros JSON: gépelés, visszavonás 3–7 ms.
- 3 GB-os egyetlen sor: megnyitás kb. 1 s, műveletek 2–12 ms, a pontos oszlopok
  háttérmérése 13–16 s, memória kb. 30 MB.

## Állapot

Megvan és Linuxon ki volt próbálva (a közös réteg előtt): terminálos felület,
szöveg- és hex nézet, keresés és csere, visszavonás, mentés, külső változás
figyelése, opcionális zárolás, kódolások, tördelési módok, százalékos és bájtra
ugrás, egér.

macOS app (2026-12-28): minden, amit a terminál tud, natív ablakban. Tesztelve:
kirajzolás (pillanatképek), gépelés és szerkesztőbillentyűk, egér, görgetősáv,
vágólap, menük bekötése, kérdéslapok, bezárás. **Élőben, kézzel még senki nem
próbálta**: megnyitás Finderből és ráhúzással, mentés másként, kilépés több
módosított ablakkal, beviteli módszerek (a szerkesztés alatti szöveg 2027-01-01 óta látszik),
nagy fájlok viselkedése az ablakban.

Nincs kipróbálva: FreeBSD-n a futás, a `make static`. A 2026-12-28-i javítások
(lefagyás ismeretlen sorkezdet előtt, sorra ugrás összeomlása indexelés közben,
mentés külső csere / törlés / symlink esetén, fél hex bájt újratöltés után,
`+LINE` nem blokkol, kettévágott ESC-szekvencia, „Save as" rákérdez, összeomláskor
a terminál visszaáll) macOS-en készültek; Linuxon a rájuk írt tesztek átmennek, de
kézzel ott nem lettek külön végigpróbálva (főleg a `Terminal.swift` jelkezelője).

Még nem készült el (korábban szóba került, de nincs megrendelve):
- a felhasználó saját Metal rácskonzolja mint megjelenítő (`FrameRenderer`
  megvalósításaként; a képernyőn kívüli pufferelés maradjon);
- Linux grafikus felület (a `RawEditSession`-re épülhet, mint a másik kettő);
- Mac: vízszintes görgetősáv; a
  mentés a főszálon fut (nagy mentés alatt az ablak nem válaszol, csak a
  folyamatot írja ki);
- Windows terminál és zárolás, UTF-16;
- Lua és Swift szkriptelés;
- nano-szerű alsó súgósáv; a terminálban nincs billentyű a tördelési oszlopra, a
  zárolásra, a biztonságos mentésre, a pufferre, a memória módra és a színezésre (a
  `Session` parancsai megvannak: `.wrapColumn`, `.toggleLock`, `.toggleSafeSave`,
  `.bufferScreens`, `.toggleMemoryAlways`, `.toggleMemoryNever`, `.memoryLimit`,
  `.toggleSyntaxColours`);
- szótördeléssel a százalékos ugrás óriássoron belül 40–90 ms (tördelés nélkül
  3–4 ms): gyorsítható lenne.

Nyitott kérdés: a felhasználó egyszer „nagyon lassú lépkedést" tapasztalt a hex nézet
karakter oszlopában; mérésben nem sikerült előidézni (mindkét oldalon 1–2 ms), nem
derült ki, melyik fájlon és terminálban történt.
