# PLAN-KIT: a RawEdit mint beágyazható szerkesztő (végleges terv)

A RawEdit válasza a `PLAN-THINKNODES.md` kéréseire. Ahol a kettő eltér, **ez a
dokumentum érvényes**. A felhasználóval egyeztetve, 2026-12-29.

**Állapot: csak terv.** Kód még nem változott miatta. A megvalósítás lépésenként
megy, minden lépés előtt egyeztetéssel (`CLAUDE.md`: előbb megbeszélés, utána kód).

## 1. Elvek

Ezekhez mérünk minden kérést, a ThinkNodes-ét is:

1. **A RawEdit önállóan működő program**, és arra való, amire készült: nagy fájlok
   gyors és biztonságos szerkesztésére. Ezt külső kérés sem teljesítményben, sem
   kompatibilitásban nem ronthatja el.
2. **A ThinkNodes kérhet**; a kérés akkor teljesül, ha megfelel az 1. pontnak.
3. **Amit elég nem meghívni, ahhoz nem kell kapcsoló.**
4. **Az új képességek opcionálisak**: külön behúzható könyvtárak a magra építve.
   Aki nem kéri, annak bele sem fordul (lehet, hogy a terminálos RawEdit sem
   használ majd mindent).
5. **Swift 5.9 a cél** (a felhasználó Macjén Xcode 15.2), újabb gépen Swift 6.x
   is fordítja. Ez minden új csomagra is áll. A tesztekhez Swift 6 kell.
6. **A RawEdit angol nyelvű**, és az is marad. Más nyelv a befogadó dolga, a
   3. lépés kódtáblázatával.
7. Minden lépés után lefut a teljes tesztsor és a mérés
   (`PerformanceTests.swift`); ami lassít, nem megy be.

## 2. Döntések

| Kérdés | Döntés |
|---|---|
| Ki menti a ThinkNodes szövegfájljait? | **A ThinkNodes** („B út"). A RawEdit ott a memóriában szerkeszt, a fájlhoz nem ér. Ha nem válik be, új módot készítünk. |
| Nézetek | Külön csomagba kerülnek (`RawEditViews`), a további rétegekre bontás engedélyezett. |
| Funkciókapcsolók (hex, % ugrás, kódolás kikapcsolása) | **Nem lesznek.** A befogadó egyszerűen nem küldi ezeket a parancsokat. |
| Üzenetek nyelve | Kódtáblázat: minden hiba, kérdés és üzenet kódot kap; az angol a programban marad, a többi nyelv JSON-ból jön. |
| CRLF | **Beállítás**: LF (alap, a mostani viselkedés), CRLF, vagy a fájl sorvégeit követi. |
| Napló a ThinkNodes-ban | Új képesség: napló a befogadó által adott szöveghez (4. lépés). |
| WebAssembly | A RawEdit nem fordít és nem tesztel WebAssemblyre. A színező kódja viszont **maradjon arra fordítható stílusú** (lásd 5. fejezet); a fordítást és a próbát a ThinkNodes végzi. |
| HTML-export | Későbbi, opcionális képesség. |
| SVG-export | **Elvetve.** |
| Android | Távoli feladat: csak a belső mag, Swift 6-tal, saját felülettel. Most nem tervezünk rá. |
| Nagy fájl a ThinkNodes-ban | Nem zárható ki, de későbbi mód (6. fejezet). Az alap az 1–10 MB-os fájl. |

A `PLAN-THINKNODES.md`-ből így **kimarad**: a `Session.Features` (3.1), a mentés és a
külső változások figyelésének átalakítása (3.3, a csak olvasható mód kivételével),
a napló áthelyezése a fájl mellől (3.6), a HTML-kimenet visszatétele a színezőbe
(5.1), az SVG (6.3).

## 3. Lépések

### 1. lépés: nézetkönyvtár (`RawEditViews`)

Új csomag a tárban a `RawEditKit` mellett, arra építve; csak AppKit. A `RawEditKit`
felület nélküli marad.

- **Átkerül**: `FrameRenderer`, `CoreTextRenderer`, `GridView`.
- **Új `EditorPanel`**: mindaz, ami ma a `DocumentWindowController`-ben a `Session`
  és a rács összekötése, ablak nélkül: a `wake` fogadása és a `drain()` a
  főszálon, a másodpercenkénti `tick()`, a kurzor villogása, átméretezés és
  kirajzolás, görgetősáv és kerék, a rendszer vágólapja, a parancsok továbbadása,
  betűméret, a megjelenítő cseréje.
- **Nem lehet benne**: `NSWindow`, `NSAlert`, mentési és megnyitási panel, menü,
  `NSApp`, `UserDefaults`, minden ablakra egyszerre ható közös állapot.
- **A befogadó kapja** (protokoll): megjelent vagy megszűnt egy kérdés; változott
  az állapot (állapotsorhoz); szerkesztés történt; elmozdult a nézet (a felső sor
  **opcionális**, mert nagy fájlnál ismeretlen lehet); fájlt húztak rá; súgót kértek.
- **Billentyűk**: két mód. `.terminal` a mostani viselkedés és a RawEdit app alapja;
  `.system` csak a Mac szövegkezelő billentyűit kezeli, minden más a befogadó
  menüiből jön.
- **Megjelenés**: átadható paletta (papír, betű, margó, kijelölés, találat,
  vezérlőjel, a színező fajtái) és betűcsalád. Az alapérték a mostani kinézet. A
  színeket rajzoláskor kell feloldani (világos és sötét mód).
- **A RawEdit appban marad**: ablak, menük, állapotsor (`StatusBarView`), súgó,
  kérdéslapok, a beállítások tárolása. A `DocumentWindowController` lesz a panel
  első befogadója.
- **Kész, ha**: a RawEdit app ugyanúgy viselkedik, a `MacTests` zöld, egy új teszt
  a panelt `AppDelegate` nélkül építi fel, a mérés nem romlott, 5.9-cel is fordul,
  és az `RawEdit.xcodeproj` is frissült.

### 2. lépés: a mag kiegészítései a beágyazáshoz

Mind kicsi, és egyik sem változtat a RawEdit mostani viselkedésén.

- **A befogadó szövege**: fájl nélküli dokumentum már van (`Document(bytes:)`).
  Kell mellé egy „elmentve" jelzés (a „módosítva" állapot törlése, a visszavonás
  megtartásával). A teljes tartalom cseréje egy visszavonható lépésben ma is megy
  (`replace(0..<count, with:)`): ezt használja a befogadó, ha a szinkron új
  szöveget hoz. A `save`, `saveAs`, `quit` parancsot a befogadó nem küldi.
- **Változásjelzés**: a `Document.version` megvan (minden változásnál nő); kell
  mellé visszahívás, hogy ne kelljen figyelni.
- **Csak olvasható mód**: a szerkesztő parancsok elutasítása. (Hogy a RawEdit
  maga kapjon-e rá kapcsolót, eldöntendő; ha igen, a README, a súgó és a
  `LaunchOptions.usage` együtt frissül.)
- **Paraméteres keresés és ugrás**: a `find`, `replace`, `goToLine` ma kérdéssort
  nyit. Kell kérdés nélküli párjuk, amely **adatot ad vissza** (megvan, nincs meg,
  hány csere történt), nem üzenetszöveget. A leendő szövegműveletek és a
  szkriptelés is erre épül.
- **Sorvég-beállítás**: LF / CRLF / a fájlt követi. A fájl sorvégének
  megállapítása **korlátos olvasással** történjen (az 1. elv miatt nem olvashatja
  végig a fájlt).
- **Későbbre**: a nézet helye sorban (a forrás és a formázott nézet együtt
  görgetéséhez); a beviteli módszer félkész szövegének megjelenítése.

### 3. lépés: kódtáblázat a szövegekhez

- Minden hiba, kérdés és üzenet **kódot** kap; a paraméterei (méret, darabszám,
  fájlnév) külön adatként mennek.
- **Az angol szöveg a programba fordítva marad**: a RawEdit egyetlen önálló
  bináris, induláskor nem keres fájlt. Egy teszt őrzi, hogy az `en.json` szó
  szerint egyezzen vele.
- **A többi nyelv JSON**: nyelvenként egy fájl, kód szerinti kulcsokkal. A
  befogadó a sajátját tölti be; a RawEdit későbbi fordítása ugyanezt használhatja.
- A terminál és a Mac app kimenete **betűre ugyanaz marad**.
- Mérete ma: 7 hibafajta, 21 kérdés, 75 tájékoztató üzenet. Két részletben:
  előbb a hibák és a kérdések (ezeket a befogadó a saját felületén mutatja), utána
  az üzenetek.

### 4. lépés: napló a befogadó szövegéhez

A napló ma lemezen lévő fájlhoz kötődik, ezért a B útban nincs. Új belépési pont:

- a befogadó megadja, hová kerüljön a napló (a ThinkNodes-nál **ne** a
  szinkronizált projektmappába);
- a napló megjegyzi az alapszöveg méretét és ellenőrző összegét;
- újranyitáskor csak akkor játszható rá, ha a befogadó ugyanazt a szöveget adja.

A meglévő, fájlhoz kötött napló nem változik. Megjegyzés: a napló már ma is
**minden szerkesztést azonnal** kiír, és másodpercenként ürít a lemezre; N
karakter vagy idő utáni mentés ezért nem kell, legfeljebb az ürítés gyakorisága
lesz állítható.

### Később, opcionális könyvtárként

- szövegműveletek (sorok cseréje, mozgatása, szavak cseréje);
- fejlett keresés és csere;
- szkriptelés (Lua, Swift);
- HTML-export;
- UIKit gazdanézet (iPad, iPhone); Android (csak a mag).

## 4. A színező: egy forrás

- A közös forrás a `RawEditKit/Sources/RawEditHighlight`. A ThinkNodes a saját
  másolata (`ThinkCore/Highlight`) helyett ezt használja.
- **Szabály a RawEditben**: a színező kódja maradjon WebAssemblyre fordítható
  stílusú: csak szabványkönyvtár (Foundation sem), bájtokon dolgozik, nincs szöveg
  kulcsú halmaz vagy szótár, nincs protokoll típusú érték. Ez a RawEditnek nem
  kerül semmibe, a kód ma is ilyen (szövegkereséssel néztem meg, fordítással nem).
- **A ThinkNodes dolga**: a WebAssembly-fordítás és annak próbája. A conf és a
  shell elemző még soha nem volt így fordítva; ha megbukik, a ThinkNodes jelzi, és
  a RawEditben javítjuk.
- **Ami csak a ThinkNodes-nak kell** (HTML-kimenet, a fajták betűkódja, a
  CSS-színszabályok): a ThinkNodes írja meg a saját oldalán, a nyilvános
  színezőre építve. Ha ehhez valami nem nyilvános, kérheti.
- **Tesztminták**: a közös `highlight.json` és a mintafájlok a
  `RawEditKit/Tests/RawEditHighlightTests/Fixtures` mappában maradnak, a formátum
  nem változik.
- A két változat ma: a JavaScript-, Swift- és Markdown-elemző azonos; a JSON,
  HTML és CSS egy-egy sorban tér el; a `CodeHighlight.swift` eltér (a RawEdit
  kiegészítései, illetve a ThinkNodes HTML-kimenete); a conf és a shell csak a
  RawEditben van meg. Az átállás előtt össze kell vetni.

## 5. Amit a ThinkNodes maga csinál

- A `RawEditKit`-et (és az 1. lépés után a `RawEditViews`-t) helyi útvonalról
  húzza be; külön tár nincs.
- A saját fájljait maga menti és szinkronizálja; az ütközéseket a saját
  felületén kezeli.
- Saját keresősáv, saját menük, saját (magyar, később többnyelvű) szövegek.
- A színező átvétele és WebAssembly-próbája (4. fejezet).

## 6. Nyitott pontok

- **A ThinkNodes véleménye a B útról.** Ha nem felel meg neki, új mód készül.
- **Nagy fájl a ThinkNodes-ban**: akkor a fájlt a RawEdit nyitná meg és mentené,
  ahogy a saját appjában; ehhez a szinkronnal való együttműködést kell majd
  megtervezni.
- Kapjon-e a RawEdit saját csak olvasható kapcsolót.
- A „fájlt követi" sorvégmód pontos szabálya (mennyit olvas, mi a vegyes fájl).

## 7. Sorrend

1. nézetkönyvtár;
2. a mag kiegészítései;
3. kódtáblázat (hibák és kérdések, majd üzenetek);
4. napló a befogadó szövegéhez;
5. a később felsoroltak, igény szerint.

Mindegyik lépés önmagában kész állapotot ad, és a RawEdit programjai közben végig
működnek.
