# RawEdit a ThinkNodes-ban: útmutató a RawEdit fejlesztéséhez

Kinek szól: a RawEdit projekt következő munkameneteinek. Azt írja le, mit kell a RawEditben átszervezni és pótolni, hogy a
ThinkNodes ugyanazt a kódot használhassa, másolat nélkül. A ThinkNodes oldali teendők csak ott szerepelnek, ahol a RawEdit
döntéseit befolyásolják.

Készült: 2026-12-29, a két tár akkori állapotának átolvasásából. Semmi nem lett lefordítva vagy kipróbálva; ahol egy állítás
nincs ellenőrizve, ott ez ki van írva.

## 1. Mit vesz át a ThinkNodes, és mit nem

| Rész | Átveszi? | Hol használja |
|---|---|---|
| `RawEditHighlight` | igen | szerver (natívan), böngésző (Embedded WebAssembly), Mac-app |
| `RawEditCore`, `RawEditEditor`, `RawEditSession` | igen | a Mac-app külön ablakos szövegfájl-szerkesztője |
| a Mac-nézetek (`Sources/Mac/Views`) | igen, ha könyvtár lesz belőlük | ugyanott, SwiftUI-ba ágyazva |
| terminálos felület, `AppDelegate`, menük, állapotsor | nem | |

Amit a ThinkNodes nem cserél le: a webes szerkesztő (JavaScript marad) és a doboz helyben írt szövege a vásznon (arányos betű,
a vászon tördelője; a rács oda nem való).

A ThinkNodes környezete, amihez igazodni kell:

- Swift 6.0 a fejlesztőgépen (macOS 13), a szerveren mindig a legújabb; a RawEdit 5.9-es csomagleírója ezzel nem ütközik.
- A színezőt a ThinkNodes Embedded WebAssemblyre is fordítja, egyetlen modulként a saját magjával (`ThinkCore/Scripts/build-wasm.sh`).
- A felület magyar, SwiftUI-app (`NSViewRepresentable`), később iPadre és iPhone-ra is.
- A projektmappa fájljait a ThinkNodes a szerverrel szinkronizálja: ami a szövegfájl mellé kerül, az feltöltődik.

## 2. A kezelőfelület szétválasztása

Ma a nézetek a `RawEditMac` futtatható célban vannak, `internal` láthatósággal, és a `Session` bekötése a
`DocumentWindowController`-ben él az ablakkal, a menüparancsokkal és a kérdések megjelenítésével együtt. Más program így nem
tudja beágyazni.

### 2.1 Három réteg

| Réteg | Mi van benne | Ki használja |
|---|---|---|
| nézetkönyvtár | `FrameRenderer`, `CoreTextRenderer`, `GridView`, és egy új `EditorPanel` | RawEdit app, ThinkNodes |
| befogadó | ablak, menük, állapotsor, a kérdések megjelenítése, beállítások tárolása | mindkét app a sajátját írja |
| mag | `RawEditKit`, változatlan szerepben | minden felület |

Javaslat a helyére: külön csomag a tárban, `RawEditViews/`, a `RawEditKit` mellett, amely a magtól függ. Így a `RawEditKit`
megmarad felület nélkülinek (a README-je ezt ígéri), Linuxon feltétel nélkül fordul, és a ThinkNodes szervere soha nem látja az
AppKit-kódot.

### 2.2 Az `EditorPanel` feladata

Mindaz, ami ma a `DocumentWindowController`-ben a `Session` és a rács összekötése, ablak nélkül:

- a `session.wake` fogadása bármely szálról, és a `drain()` a főszálon;
- a másodpercenkénti `tick()` és a kurzor villogása;
- átméretezéskor `editor.resize`, utána `render()` és `renderer.show`;
- a görgetősáv (bájtban), a kerék és a húzás;
- a rendszer vágólapja mindkét irányban, a saját nyers bájttípussal együtt;
- a `GridView` parancsainak továbbadása a `session.perform`-nak;
- betűméret és megjelenítő cseréje.

Amit nem tartalmazhat: `NSWindow`, `NSAlert`, `NSSavePanel`, `NSOpenPanel`, menü, `NSApp`, `UserDefaults`, osztályszintű közös
állapot (ma ilyen a memóriabeállítás és a sorszámozás, amely minden ablakra egyszerre hat: ez a befogadó döntése legyen).

### 2.3 Amit a befogadó kap

Vázlat, a nevek szabadon változhatnak:

```swift
@MainActor public protocol EditorPanelDelegate: AnyObject {
    /// A Session kérdése (prompt, choice, busy) megjelent vagy megszűnt: a befogadó a saját felületén mutatja,
    /// és a panel `answer(…)` hívásaival felel.
    func editorPanel(_ panel: EditorPanel, interactionChanged interaction: Session.Interaction?)
    /// Új kép készült: állapotsor, cím, a „módosítva” jel frissíthető.
    func editorPanel(_ panel: EditorPanel, statusChanged status: Session.StatusInfo)
    /// A szöveg megváltozott (szerkesztés, visszavonás, újratöltés).
    func editorPanelDidEdit(_ panel: EditorPanel)
    /// A nézet elmozdult: a felső sor törtrésszel, és hogy a szöveg végén áll-e.
    func editorPanel(_ panel: EditorPanel, scrolledTo line: Double, atEnd: Bool)
    /// A befogadó dönti el, megnyitja-e (a ThinkNodes nem fogja).
    func editorPanel(_ panel: EditorPanel, droppedFiles paths: [String])
    func editorPanelShowHelp(_ panel: EditorPanel)
}
```

A RawEdit saját ablakvezérlője ennek az első megvalósítója lesz: megmarad benne az ablak, az állapotsor, az `NSAlert` és a
mentési panel.

### 2.4 Billentyűk

A `GridView` ma előbb a terminál billentyűit nézi (Ctrl-betűk, F1, F3, F4, Insert), utána a Mac sajátjait. A ThinkNodes-ban a
Ctrl-betűk és az F-billentyűk mást jelentenek. Kell egy beállítás, például `GridView.Keys`:

- `.terminal`: a mostani viselkedés, a RawEdit app alapja;
- `.system`: csak a Mac szövegkezelő billentyűi (`interpretKeyEvents`), minden más a befogadó menüin át érkezik.

### 2.5 Megjelenés

A `CoreTextRenderer` színei ma a kódban állnak (`tokenColors`, rendszerszínek). Legyen egy átadható paletta:

```swift
public struct EditorPalette {
    public var paper, ink, gutter, selection, inactiveSelection, match, control: CGColor
    public var token: (TokenClass) -> CGColor
}
```

Az alapértéke a mostani kinézet. A ThinkNodes a sajátját adja (világos és sötét mód, a doboz színeihez igazítva). A betűméret már
állítható; a betűcsalád is legyen az.

### 2.6 Előkészítés iPadre és iPhone-ra

A `CoreTextRenderer` rajza Core Text és Core Graphics, tehát hordozható. Úgy érdemes kettévágni, hogy a rajz egy
`CGContext`-be dolgozó, platformfüggetlen típus legyen, és csak a vékony gazdanézet legyen `NSView` (később `UIView`). Az UIKit
gazdanézet megírása nem része ennek a körnek.

### 2.7 A könyvtár szabályai

- Minden, amit a befogadó elér, `public`; a típusok `@MainActor`-ok.
- 5.9-cel és 6-tal is fordul, mint a mag.
- Nincs benne felhasználónak szóló angol szöveg, amelyet a befogadó nem tud lecserélni (lásd 3.4).
- A RawEdit app viselkedése a kiemelés után változatlan; a `MacTests` zöld marad, és egy új teszt a panelt `AppDelegate` nélkül
  építi fel.

## 3. Amit el kell különíteni: a ThinkNodes-nak nem kell

### 3.1 Funkciók kapcsoló mögé

A ThinkNodes szövegfájljai UTF-8-asak, és a szerkesztője kódhoz, szöveghez és Markdown-forráshoz kell. Ezeket ki kell tudnia
kapcsolni, úgy, hogy billentyűről se legyenek elérhetők (a kikapcsolt parancsot a `Session.perform` hagyja figyelmen kívül):

| Funkció | Parancsok |
|---|---|
| hex nézet | `toggleHex`, `goToByte`, a hex beillesztés |
| kódolások | `nextEncoding`, `setEncoding` |
| terminálos kijelölő mód | `toggleSelecting` |
| felülíró mód | `toggleOverwrite` |
| százalékos ugrás | `jump(byFraction:)`, `goToPercent` |
| fájlműveletek | `saveAs`, `quit` |
| futás közbeni beállítások | `toggleLock`, `toggleSafeSave`, `toggleMemoryAlways`, `toggleMemoryNever`, `memoryLimit`, `bufferScreens`, `toggleJournal` |

Javasolt alak: egy `Session.Features` halmaz, az alapértéke minden; a ThinkNodes szűkíti.

### 3.2 Indítás és kapcsolók

A `LaunchOptions` (parancssori kapcsolók, használati szöveg) a RawEdit programjaié. A ThinkNodes a `Document.Options` és a
`Session(document:editor:)` útján épít; ennek a `LaunchOptions` nélkül teljes értékűnek kell lennie. Ellenőrizendő, hogy a
`Session` sehol nem hivatkozik a `LaunchOptions`-re.

### 3.3 Mentés és a fájl figyelése

A ThinkNodes-ban a mentés magától megy gépelés után, a külső változást a saját ütközéskezelése mutatja, és a fájlt a szerverrel
való szinkron is írhatja. Ehhez kell:

- kérdés nélküli mentés: olyan hívás, amely eredményt ad vissza (elmentve, a fájl közben megváltozott, a fájl eltűnt, a mentés nem
  védett), és nem nyit kérdést;
- a külső változás adatként: a `tick()` ne kérdezzen, hanem jelezzen, és a befogadó dönthessen (újratöltés, felülírás, másolat);
- újratöltés és a teljes tartalom cseréje egy visszavonható lépésként, amikor a szinkron új szöveget hoz;
- csak olvasható mód: ma nincs (a magban nem találtam rá kapcsolót), a ThinkNodes-ban a közös könyvtár fájljai és a jog nélküli
  megnyitás miatt kötelező.

### 3.4 Szövegek

A `Session` ma 63 helyen ír angol mondatot a `message`-be, és a kérdések címkéi is angolok. A ThinkNodes felülete magyar. Az
üzenet és a kérdés legyen azonosító a paramétereivel, mellette az alapértelmezett angol szöveggel; a befogadó az azonosítóból
fordíthat. A terminál és a RawEdit app az alapértelmezettet írja ki, tehát náluk semmi nem változik.

### 3.5 Keresés és ugrás saját felületről

A `find`, `replace`, `goToLine` ma kérdéssort nyit. A ThinkNodes saját keresősávot tesz az ablakba, ezért paraméteres párjuk is
kell (például `find(text:backward:)`, `replace(text:with:all:)`, `goTo(line:column:)`). Az `Editor` ehhez szükséges függvényei
megvannak (`find(_:backward:)`, `searchJob`, `findAllJob`), csak a `Command` szintjén hiányoznak.

### 3.6 Szerkesztési napló

A napló a fájl mellé kerül (`név.rawedit-journal`). A ThinkNodes projektmappájában ez feltöltődne a szerverre, és a többi
szerkesztőnél is megjelenne. Kell:

- a `Document.Options.journalDirectory` legyen `public`;
- legyen olyan mód, amely soha nem ír a fájl mellé, csak a megadott mappába.

### 3.7 Ami a RawEdit appban marad

Az állapotsor (`StatusBarView`), a súgó, a fájl ráhúzásával megnyitás, az Options menü és a `UserDefaults`-ban tárolt
beállítások. A panel ezekhez csak adatot ad (`StatusInfo`) és eseményt küld.

## 4. Ami a ThinkNodes-nak kell, és ma hiányzik

| Igény | Miért | Állapot a RawEditben |
|---|---|---|
| változásjelzés | a Markdown előnézete és az automatikus mentés ebből indul | nem ellenőriztem, van-e |
| a nézet helye sorban, és ugrás sorra | a forrás és a formázott nézet együtt görög | görgetés bájtban és törtben van |
| a beviteli módszer félkész szövege látsszon | holt billentyű, kínai, japán bevitel | a `GridView` ma nem mutatja |
| paletta, betűcsalád | a ThinkNodes témái | lásd 2.5 |
| a nyelv megadása kívülről | a ThinkNodes a kiterjesztésből dönt | az `Editor.language` nyilvános; az írhatóságát nem ellenőriztem |
| sorvég | a CRLF-es fájlban az Enter CRLF-et szúrjon be | nem ellenőriztem |
| kisegítő lehetőségek (VoiceOver) | a rendszer szövegmezője ezt adta | nincs; későbbi kör |

## 5. Színező: egy forrás

A `RawEditHighlight` a ThinkNodes `ThinkCore/Highlight` mappájának elágazása. A cél, hogy a ThinkNodes törölje a sajátját, és ezt
használja. Ehhez a RawEdit változatából négy dolog hiányzik.

### 5.1 Ami visszakerül

- `CodeTokenKind.code`: a nyers érték ASCII-kódja; a böngészős határfelület ezt adja át.
- HTML-kimenet: `html(_:ext:)` és a közös lépéskerettel dolgozó `html(_:ext:steps:)`. A kimenet osztályos (`<span class="hl-k">`),
  a `&`, `<`, `>` jelek kódolva. Legyen paramétere az osztály előtagja (alap: `hl-`) és a színezés határa bájtban (a ThinkNodes
  100 000-et ad; a RawEditnek saját határai vannak).
- A paletta mint adat: a hat alapszín és a két halványítás (lásd lent), és belőle a CSS-szabályok szövege
  (`cssRules(prefix:)`). A ThinkNodes `colourRules` listája ebből lesz, és a tesztje továbbra is szó szerint összeveti a saját
  stíluslapjával.
- Külön fájlba kerüljenek (például `HighlightHTML.swift`, `HighlightPalette.swift`), hogy a RawEdit kiegészítései és a közös rész
  jól elváljanak.

A paletta ma négy helyen van leírva (a ThinkNodes stíluslapja, a szerver SVG-rajzolója, a Mac-app, a RawEdit
`CoreTextRenderer.tokenColors`). Az értékek:

| Fajta | Szabály |
|---|---|
| megjegyzés | a betűszín 55%-a, dőlt |
| írásjel | a betűszín 65%-a |
| szöveg | a betűszín 35%-a keverve `#2f9e44`-gyel (oklab) |
| szám | `#e8750a` |
| kulcsszó | `#d6336c` |
| név | `#1c7ed6` |
| típus | `#0c9aa6` |
| függvény | `#7950f2` |

### 5.2 Az Embedded WebAssembly feltételei

A `RawEditHighlight` minden fájljára, a conf és a shell elemzőre is:

- csak a szabványkönyvtár, Foundation nélkül (ez ma is szabály);
- nincs szöveg-összevetés, szöveg kulcsú halmaz vagy szótár: ezek Unicode-táblákat húznak be, és a ThinkNodes fordítója a váratlan
  importnál megáll. A bájtokon dolgozó `WordSet` megfelel;
- nincs protokoll típusú érték (`any CodeLanguage`); a nyelvválasztás maradjon a `CodeLanguageKind` felsorolás `switch`-e;
- a fájlnevek ne ütközzenek a ThinkNodes magjának fájlneveivel, mert a WASM-fordítás egy modulba teszi őket. A mostani nevek
  nem ütköznek.

A conf és a shell elemző még soha nem volt így fordítva. Az első lépés egy próbafordítás a ThinkNodes szkriptjével; ami
megbukik, azt a RawEditben kell átírni.

### 5.3 Tesztminták

A közös `highlight.json` és a mintafájlok egy helyen legyenek: a `RawEditKit/Tests/RawEditHighlightTests/Fixtures` mappában. A
formátum ne változzon, mert a ThinkNodes WASM-egyezési próbája (`parity.mjs`) is ezt olvassa majd. A conf és a shell mintái
bekerülhetnek a közös fájlba.

## 6. HTML és SVG a RawEditből

### 6.1 Az osztályos HTML azonnal használható

Az 5.1 `html()` függvényével a RawEdit rögtön tud „Copy as HTML” vagy „Export as HTML” parancsot adni: `<pre>` a kimenettel, elé
`<style>` a `cssRules()` szövegével. Korlátok:

- a függvény a szöveget az elejétől elemzi, tehát kijelölésre és korlátos méretű fájlra való, nem a 10 GB-os fájlra;
- a szabályok `color-mix`-et használnak: böngészőben működnek, más programba (Mail, Pages, Word) beillesztve nem.

### 6.2 Önálló HTML, konkrét színekkel

Ahová stíluslap nem megy, oda a színeket ki kell számolni: `style="color:#rrggbb"` a megadott betűszínre és papírszínre. Az
oklab keveréshez köbgyök kell, az Foundation nélkül nincs, ezért ez nem a `RawEditHighlight`-ba való. Javasolt hely: egy új
cél a magban, például `RawEditExport`, amely a `RawEditHighlight`-ra és a Foundationre épül. A Mac-nézet ugyanebből a vágólapra
formázott szöveget is tehet.

### 6.3 SVG a rácsból

A rács miatt egyszerű: soronként egy `<text>`, színfutamonként egy `<tspan fill="…">`, a vízszintes hely az oszlop szorozva a
betűszélességgel. A ThinkNodes szerverének rajzolója (`ThinkRender`, `monoRowsSVG`) ugyanezt csinálja; a tapasztalatai:

- az SVG-szöveg a szóközöket összevonja, a sor elején elhagyja: a sor eleji és az egymást követő szóköz nem törő szóköz
  (U+00A0) legyen, a tabulátor szóközökre bontva;
- a megjegyzés és az írásjel halványítása `fill-opacity`, a megjegyzés dőlt;
- a betűcsalád, a betűméret, a sormagasság és a betűszélesség paraméter;
- a dupla széles karakter két oszlopot foglal;
- a forrás ne a képernyő `Frame`-je legyen, hanem egy bájttartomány sorai (`TextLayout.rows`), hogy a kimenet ne függjön az ablak
  méretétől.

Ez is a `RawEditExport`-ba való.

### 6.4 Amit a ThinkNodes ebből átvesz

- Az osztályos HTML-t azonnal (a szerver kódblokkjai és fájldobozai ezt adják ki).
- A palettát mindenhol.
- Az SVG-rajzolót egyelőre nem: a ThinkNodes nyugalmi képe a saját tördelőjével (`MonoRows`) készül, amely a böngészőben is fut,
  és sorra egyezik a kijelölt doboz nézetével. A két tördelő összevonása külön, későbbi kérdés.

## 7. Sorrend

Mindegyik lépés önmagában kész állapotot ad, és a RawEdit programjai közben végig működnek.

1. **Színező kiegészítése** (5.1), és próbafordítás WebAssemblyre (5.2). Kész, ha a RawEdit tesztjei zöldek, és a ThinkNodes
   szkriptje lefordítja a mappát.
2. **`RawEditViews` kiemelése** (2. fejezet). Kész, ha a RawEdit app ugyanúgy viselkedik, és a panel egy tesztben `AppDelegate`
   nélkül megáll.
3. **Elkülönítés és hiánypótlás** (3. és 4. fejezet), ebben a sorrendben: csak olvasható mód, kérdés nélküli mentés és a külső
   változás adatként, a napló helye, változásjelzés, paraméteres keresés, üzenetazonosítók, funkciókapcsolók, paletta,
   billentyűk, a nézet helye sorban, a beviteli módszer szövege.
4. **Export** (6.2, 6.3): a többitől független, bármikor mehet.

## 8. Nyitott döntések

- A ThinkNodes-ban ki írja a fájlt: a `Session` (helyben mentés, nagy fájl) vagy a ThinkNodes mostani dokumentumosztálya. A
  3.3 az elsőre készít fel; ez a javaslat.
- A napló a ThinkNodes-ban: kikapcsolva, vagy az app saját mappájában.
- A `RawEditViews` külön csomag legyen-e (javaslat), vagy feltételes cél a `RawEditKit`-ben.
