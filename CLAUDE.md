# RawEdit: átadási jegyzet a következő munkamenetnek

Swift nyelvű szöveg- és hexszerkesztő óriási fájlokhoz. Alapelv: **a fájlméret nem
számíthat**. Mindig korlátos mennyiséget olvas, soha nem fagy le, mentéskor csak a
megváltozott bájtokat írja. A mag önálló, különböző felületek csatlakoznak rá;
jelenleg a terminálos felület létezik.

## Munkaszabályok (a felhasználó kérései)

- **Magyarul válaszolj**, röviden. Hosszú kifejtés nem kell.
- **Előbb megbeszélés, utána kód.** Csak elfogadott változtatást kezdj el megírni.
  A nyitott döntésekhez kérdéspanelt (AskUserQuestion) szeret, ajánlással.
- **Commit és push csak kérésre.** A távoli tár az `origin`, az ág a `main`.
- **A README szövege a felhasználóé**: a platformokról (macOS, Linux, FreeBSD,
  Windows, mindegyikhez terminálos változat) és a szkriptelhetőségről (Lua, Swift)
  szóló állításokat ne írd át és ne tegyél melléjük megjegyzést.
- **Tesztfájlok a munkamappában nem kerülhetnek a gitbe.** A `.git/info/exclude`
  zárja ki őket (nem a `.gitignore`): `TOLSZTOJ.txt` (3,7 MB magyar szöveg),
  `LOREM_10GB.txt`, `ONE_LINE_10MB.json` (10 MB, egyetlen sor). Ezek csak a
  fejlesztői gépen vannak meg.
- Ami nincs kipróbálva, azt mondd ki. Windowson semmi nem lett futtatva. macOS-en
  (13.7, x86_64) a tesztek és egy pty-s próba lefutott; a kézi használatot a
  felhasználó maga próbálja.

## Fordítás, futtatás, teszt

```
make                      # optimalizált build: .build/release/rawedit
make run FILE=valami.txt  # ARGS="--hex" kapcsolókat ad át
make test                 # swift test (Swift Testing)
make install              # mindig újrafordít, aztán másol a $(PREFIX)/bin alá
make static               # Linux: --static-swift-stdlib (a fejlesztői gépen nem
                          # fordult le, mert a csomagból telepített Swiftben
                          # nincsenek statikus könyvtárak; máshol nincs kipróbálva)
```

- Swift 6 kell (`swift-tools-version: 6.0`), külső függőség nincs; a kapcsolókat a
  `main.swift` kézzel dolgozza fel (nincs swift-argument-parser).
- A Makefile magától keres Swift 6-ot, ha a `swift` régebbi; egyébként
  `make SWIFT=/útvonal/usr/bin/swift`, vagy `export SWIFT=…`. Fordításhoz nem kell
  `sudo`, csak az `install`-hoz (ott a `SWIFT=` is kell, ha nem a PATH-on lévő jó).
- A felhasználó Macjén a Swift 6.3 nem fut (macOS 14 kellene hozzá), a 6.0.3-mal
  fordul: `/Users/Metatron/X-Code/RunTime/Swift/6.0.3/usr/bin/swift` (a Makefile ezt
  nem találja meg magától, `SWIFT=` kell).
- Ott a `.build/x86_64-apple-macosx` a `sudo make install` miatt a root tulajdona:
  felhasználóként `--scratch-path` máshová, vagy előbb `sudo chown`.

## Felépítés

Három réteg, lefelé függnek:

| Cél | Mappa | Szerep |
|---|---|---|
| `RawEditCore` | `Sources/RawEditCore` | Felületfüggetlen motor. Nem függhet termináltól, AppKit-től. |
| `RawEditEditor` | `Sources/RawEditEditor` | Felületfüggetlen szerkesztőállapot; cellarácsot (`Frame`) ad ki. |
| `rawedit` | `Sources/rawedit` | Vékony terminálos felület saját ANSI réteggel. |

### RawEditCore
- `PieceTable.swift`, `Document.swift`: darabtábla megváltoztathatatlan források
  fölött (0 = eredeti fájl `pread`-del, 1 = hozzáadott puffer). Visszavonás
  megfordítható rekordokkal; `UndoResult.changed` a megváltozott tartomány.
- `NewlineIndex.swift`: ritka sorindex (64 KiB-onként összesített LF-szám), háttérben
  tölti a `LineIndexer`. A `Document.line(at:)` és `offset(ofLine:)` addig válaszol,
  ameddig az index elért.
- `DocumentSnapshot.swift`: `Sendable` pillanatkép háttérmunkához;
  `lineFeed(atOrAfter:)` / `lineFeed(before:)` az indexen át keres, eredménye
  `.found / .none / .unknown`.
- `Saving.swift`: mentési stratégiák `.nothing / .patchInPlace / .shiftInPlace /
  .rewrite`. Alapból helyben ment; `--safe-save` új másolatot ír.
- `RandomAccessFile.swift`: fájlelérés, opcionális zárolás.

### RawEditEditor
- `Editor.swift` (a legnagyobb fájl): kurzor, kijelölés, mozgás, szerkesztés,
  sorgyorsítótár (`[Row]`), előtöltés, állapotsor adatai (`status()`), szöveg- és
  hexrajzolás.
- `TextLayout.swift`: tiszta elrendező függvények (`rows`, `advance`, `window`).
- `Grid.swift`: `Cell`, `CellStyle` (selected, gutter, control, match, dim,
  underline), `Frame`, `Row`, `LayoutParams`, `WrapMode`.
- `TextEncoding.swift`: UTF-8, Latin-1, Latin-2, Windows-1250, Windows-1252;
  `columnWidth` a megjelenítési szélességhez.

### rawedit
- `App.swift`: főciklus, billentyűk, kérdéssor, állapotsor kattintható zónákkal,
  kirajzolás.
- `Input.swift`: billentyű- és egérdekódoló (SGR egér, beillesztés).
- `Terminal.swift`: nyers mód, alternatív képernyő, ébresztő cső.
- `main.swift`: kapcsolók.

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
- **Hex nézet**:
  - a kurzor alatti bájt (vagy a kijelölés) párja alá van húzva a másik oszlopban;
  - vezérlőkarakterek jelei: `↵` újsor, `←` kocsivissza, `→` tab, a többi a Unicode
    vezérlőkép (`␛` stb.), a NUL halvány pont marad, a szóköz üres; Ctrl-K kapcsolja;
  - többbájtos UTF-8 karakter az első bájtjánál látszik, a többi bájt helyén halvány
    `·`, sortörésen átnyúlva is; a sor utolsó bájtján kezdődő dupla széles karakter
    eggyel kilóg jobbra.
- **Ctrl-H** vált szöveg és hex között (F4 is). Ha a terminál Backspace-e maga
  Ctrl-H-t küld (`VERASE`), ott az a bájt törlés marad.

## Billentyűk és kapcsolók

A teljes lista a `README.md`-ben és az F1 súgóban (`App.help`) van; **ha billentyű
vagy kapcsoló változik, mindhármat frissíteni kell** (README, súgó, `main.swift`
használati szöveg). Az állapotsorban kattintható: `Ln`, `Col`, a hex bájtpozíció,
a `%` és az `F1 help`.

## Tesztek és ellenőrzés

- `swift test`: 48 teszt (Swift Testing) három tesztcélban; a `raweditTests` a
  terminálos felület `InputParser`-ét próbálja (`@testable import rawedit`). Vannak
  köztük véletlenszerű tesztek, amelyek a
  gyorsítótáras kirajzolást a nulláról számolt elrendezéssel vetik össze, és a
  hosszú sorok becsült/pontos oszlopait szerkesztés közben ellenőrzik. Az `Editor`
  belső hangolói (`longLineLimit`, `columnReach`, `checkpointSpacing`,
  `columnJobSlice`, `countReach`, `editReach`, `estimateReach`) azért `internal`-ok,
  hogy a tesztek kicsire állíthassák őket.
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

Megvan és Linuxon ki van próbálva: terminálos felület, szöveg- és hex nézet,
keresés és csere, visszavonás, mentés, külső változás figyelése, opcionális zárolás,
kódolások, tördelési módok, százalékos és bájtra ugrás, egér.

Nincs kipróbálva: FreeBSD-n a futás, a `make static`. A 2026-12-28-i javítások
(lefagyás ismeretlen sorkezdet előtt, sorra ugrás összeomlása indexelés közben,
mentés külső csere / törlés / symlink esetén, fél hex bájt újratöltés után,
`+LINE` nem blokkol, kettévágott ESC-szekvencia, „Save as" rákérdez, összeomláskor
a terminál visszaáll) csak macOS-en futottak; **Linuxon még nem** (ott főleg a
`Terminal.swift` jelkezelőjét és a `FileIdentity` `stat` hívását kell megnézni).

Még nem készült el (korábban szóba került, de nincs megrendelve):
- macOS grafikus felület; a felhasználó saját Metal rácskonzolja mint megjelenítő
  (ne ehhez igazíts most semmit, de a képernyőn kívüli pufferelés maradjon);
- Windows terminál és zárolás, UTF-16;
- Lua és Swift szkriptelés;
- fix tördelési oszlop futás közbeni állítása, nano-szerű alsó súgósáv;
- szótördeléssel a százalékos ugrás óriássoron belül 40–90 ms (tördelés nélkül
  3–4 ms): gyorsítható lenne.

Nyitott kérdés: a felhasználó egyszer „nagyon lassú lépkedést" tapasztalt a hex nézet
karakter oszlopában; mérésben nem sikerült előidézni (mindkét oldalon 1–2 ms), nem
derült ki, melyik fájlon és terminálban történt.
