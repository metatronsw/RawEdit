# PLAN-KIT: a RawEdit mint beágyazható szerkesztő (végleges terv)

A RawEdit válasza a `PLAN-THINKNODES.md` kéréseire. Ahol a kettő eltér, **ez a
dokumentum érvényes**. A felhasználóval egyeztetve, 2026-12-29.

**Állapot: az 1–4. lépés elkészült** (2026-12-29). A közben hozott döntések a
8. fejezetben vannak. A „Később" felsoroltakból semmi nem készült.

A ThinkNodes munkamenete a tervet véleményezte (2026-12-29): a B út megfelel neki,
a kiegészítései be vannak építve. **A ThinkNodes az 1. és 2. lépés elkészültéig
nem kezd semmit**; amikor kész, a felhasználónak kell szólni, a ThinkNodes oldali
munkát ő indítja el.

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
| Hogyan kerül a kód a ThinkNodes-ba | Szinkronizált másolatként, nem almodulként (a ThinkNodes szervere Fedorán is fordítja a színezőt). A RawEdittől ez nem kér semmit. |
| Mi kell az első beágyazáshoz | Az 1. és a 2. lépés. A kódtáblázat és a napló ráér. |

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
  menüiből jön. A `.system` módból a Ctrl-betűk és az F-billentyűk mellett az
  **Insert és a Help is kimarad** (ma a `GridView` felülíró módba vált rájuk).
- **Vágólap**: két beállítás a panelen, a RawEdit appban mindkettő a mostani
  viselkedést adja:
  - a nyers bájttípus (`com.metatron.rawedit.bytes`) **tiltható**, különben érvénytelen
    UTF-8 kerülhetne a befogadó szövegébe;
  - beillesztéskor a sorvégek **átalakíthatók** a dokumentuméra (a ThinkNodes-ban
    LF-re). A RawEdit appban ez ki van kapcsolva: ott a bájtok változatlanul
    kerülnek be.
- **Megjelenés**: átadható paletta (papír, betű, margó, kijelölés, találat,
  vezérlőjel, a színező fajtái) és betűcsalád. Az alapérték a mostani kinézet. A
  színeket rajzoláskor kell feloldani (világos és sötét mód).
- **A rajz kettévágása**: a `CoreTextRenderer` rajza `CGContext`-be dolgozó,
  platformfüggetlen rész legyen, és csak a vékony gazdanézet `NSView` (később
  `UIView`). Az áthelyezéskor a legolcsóbb megcsinálni. Feltétel: a mérés nem
  romolhat. Az UIKit gazdanézet nem része ennek a körnek.
- **A RawEdit appban marad**: ablak, menük, állapotsor (`StatusBarView`), súgó,
  kérdéslapok, a beállítások tárolása. A `DocumentWindowController` lesz a panel
  első befogadója.
- **Kész, ha**: a RawEdit app ugyanúgy viselkedik, a `MacTests` zöld, egy új teszt
  a panelt `AppDelegate` nélkül építi fel, a mérés nem romlott, 5.9-cel is fordul,
  és az `RawEdit.xcodeproj` is frissült.

### 2. lépés: a mag kiegészítései a beágyazáshoz

Mind kicsi, és egyik sem változtat a RawEdit mostani viselkedésén.

- **Szerkesztő bájtokból, a `LaunchOptions` nélkül**: a
  `Session(document: Document(bytes:), editor:)` út legyen teljes értékű; a
  beállítások (tördelés, sorszám, színezés) tulajdonságként adhatók meg.
- **A nyelvet a befogadó adja meg**, és az megmarad. Ma a színezés
  visszakapcsolása (és több más hely a `Session`-ben) a `document.path`-ból
  választ nyelvet; fájl nélkül ez `nil`, tehát a kívülről megadott nyelv elveszne.
- **„Elmentve" jelzés**: a „módosítva" állapot törlése, a visszavonás megtartásával.
  A `save`, `saveAs`, `quit` parancsot a befogadó nem küldi.
- **A teljes tartalom cseréje a `Session` parancsaként** (amikor a szinkron új
  szöveget hoz, vagy ütközésnél a másik változat marad): visszavonható, a nézet
  gyorsítótárait (sorok, színek, oszloptérkép) frissíti, a kurzort és a görgetést
  értelmes helyen hagyja. A puszta `Document.replace` erre nem elég, mert a
  `Session` alatt nyúlna a dokumentumhoz.
- **Változásjelzés visszahívással**, a `Session` szálán; szerkesztésnél,
  visszavonásnál, újra-végrehajtásnál és a teljes cserénél is jön. (A
  `Document.version` megvan, de azt figyelni kellene.)
- **Csak olvasható mód**: a szerkesztő parancsok elutasítása. (Hogy a RawEdit
  maga kapjon-e rá kapcsolót, eldöntendő; ha igen, a README, a súgó és a
  `LaunchOptions.usage` együtt frissül.)
- **Kérdés nélküli keresés, csere és sorra ugrás**: a `find`, `replace`,
  `goToLine` ma kérdéssort nyit. Kell párjuk, amely **adatot ad vissza** (megvan,
  nincs meg, hány csere történt), nem üzenetszöveget. A leendő szövegműveletek és
  a szkriptelés is erre épül.
- **A nézet helye sorban**: olyan ugrás, amely a megadott sort **a nézet tetejére**
  teszi (nem csak a kurzort viszi oda), és a felső sor jelzése a befogadónak. A
  forrás és a formázott nézet együtt görgetéséhez kell. Memóriában a sorindex
  azonnal teljes, törtrész nem kell; nagy fájlnál a sor ismeretlen lehet, ezért a
  jelzésben opcionális.

Ami ebből a körből **kimaradt, és ráér**:

- **Sorvég-beállítás** (LF / CRLF / a fájlt követi): a ThinkNodes-nak nem kell,
  mert a memóriában mindig LF-et tart, és mentéskor teszi vissza a CRLF-et. Ez a
  RawEdit saját igénye. Ha elkészül, a fájl sorvégének megállapítása **korlátos
  olvasással** történjen (az 1. elv miatt nem olvashatja végig a fájlt).
- A beviteli módszer félkész szövegének megjelenítése; VoiceOver.

### Mikor adható át a ThinkNodes-nak

Az 1. és a 2. lépés után, ha:

- a RawEdit app ugyanúgy viselkedik, mint előtte;
- egy teszt a panelt `AppDelegate` nélkül, **bájtokból** építi fel;
- a kód Swift 5.9-cel és 6-tal is fordul;
- a tesztek zöldek, a mérés nem romlott.

Ekkor a felhasználónak kell szólni. A ThinkNodes ezután veszi át a másolatot, és a
színező WebAssembly-próbája is csak ekkor fut le.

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
- **A nyilvános felület ne változzon**: amire a ThinkNodes saját HTML-kimenete
  épül (`CodeScanner.bytes`, `tokens`, `steps`, `CodeHighlight.stepLimit`, a nyelv
  kiválasztása, a `scan`), az ma nyilvános, és az is maradjon.
- A két változat ma: a JavaScript-, Swift- és Markdown-elemző azonos; a JSON,
  HTML és CSS egy-egy sorban tér el; a `CodeHighlight.swift` eltér (a RawEdit
  kiegészítései, illetve a ThinkNodes HTML-kimenete); a conf és a shell csak a
  RawEditben van meg. Az átállás előtt össze kell vetni.

## 5. Amit a ThinkNodes maga csinál

Mindezt csak az átadás után kezdi (a ThinkNodes-ban közben nagy átalakítás folyik).

- A RawEdit kódját **szinkronizált másolatként** veszi át a saját tárába.
- A saját fájljait maga menti és szinkronizálja; az ütközéseket a saját
  felületén kezeli. A dokumentumosztálya ma is így működik, csak a szöveg forrása
  változik. Az automatikus mentés a változásjelzésre indul.
- Saját keresősáv, saját menük, saját (magyar, később többnyelvű) szövegek.
- A színező átvétele és WebAssembly-próbája (4. fejezet). Ha a conf vagy a shell
  elemző megbukik, az visszajön a RawEdithez javításra.
- iPaden és iPhone-on a ThinkNodes régi szerkesztője marad, amíg nincs UIKit
  gazdanézet.

## 6. Nyitott pontok

- **Nagy fájl a ThinkNodes-ban**: akkor a fájlt a RawEdit nyitná meg és mentené,
  ahogy a saját appjában; ehhez a szinkronnal való együttműködést kell majd
  megtervezni.
- Kapjon-e a RawEdit saját csak olvasható kapcsolót.
- A „fájlt követi" sorvégmód pontos szabálya (mennyit olvas, mi a vegyes fájl).

## 7. Sorrend

1. nézetkönyvtár;
2. a mag kiegészítései; **utána átadás a ThinkNodes-nak**;
3. kódtáblázat (hibák és kérdések, majd üzenetek);
4. napló a befogadó szövegéhez;
5. a később felsoroltak, igény szerint.

Mindegyik lépés önmagában kész állapotot ad, és a RawEdit programjai közben végig
működnek.

## 8. Megvalósítás: közben hozott döntések

A felhasználó kérésére megállás nélkül készült; ezek a döntések visszavonhatók.

1. **A felső sor nem az értesítésben jön**, hanem lekérdezhető (`panel.topLine`).
   *Miért:* a sorszám kiszámolása olvasással jár, és a RawEditnek nem kell; így csak
   az fizet érte, aki kéri.
2. **Az „elmentve" jelzés verziót kap** (`markSaved(version:)`). *Miért:* mentés
   közben is lehet gépelni; verzió nélkül a közben írt szöveg is mentettnek látszana.
3. **A teljes csere csak az eltérő részt cseréli**, és csak olvasható dokumentumban is
   működik. *Miért:* a kurzor és a nézet így marad a helyén, és a szinkron a csak
   olvasható fájlokat is frissíti.
4. **Új keresés leállítja az előzőt** (`.cancelled`). *Miért:* gépelés közbeni
   kereséshez ez kell.
5. **`fixedLanguage`** az `Editor`-ban. A sima `language` továbbra is írható, de a
   színezés ki-be kapcsolása után csak a `fixedLanguage` jön vissza.
6. **A panel ismeri az Edit menü szokásos parancsait** (másolás, beillesztés,
   visszavonás). *Miért:* a befogadó menüi így bekötés nélkül működnek.
7. **A saját csak olvasható kapcsoló kimaradt** a RawEditből (6. fejezet nyitott
   pontja). *Miért:* új kapcsoló; a felhasználó döntse el.
8. **A rendszer hibaszövegei** (például „Permission denied") nem kapnak kódot, úgy
   jelennek meg, ahogy a rendszer adja.
9. **Ismert korlát**: ha a befogadó épp egy régebbi változatot ment, és közben
   összeomlik, az azóta írt szerkesztések naplója nem illik az új fájlhoz. A következő
   sikeres `markSaved` ezt megszünteti.
10. **A `StatusBarView` az appban maradt**, a `Sources/Mac/Views` mappa megszűnt.

11. **A ThinkNodes véleménye után** (2026-12-29, a felhasználó engedélyével): a mentés
    jelzése nem szakítja meg a keresést (`Document.snapshotVersion`: csak akkor nő, ha
    egy korábbi pillanatkép már nem jó); a Shift-Tab nem szúr be tabot; hívható a sor
    és a minden kijelölése, a kijelölt törlése és tetszőleges tartomány kijelölése.

12. **Szövegműveletek** (2026-12-29, a ThinkNodes véleményéből, a felhasználó
    engedélyével): keresés kis- és nagybetűtől függetlenül (`--ignore-case`, alapból ki;
    a pontos keresés kódja nem változott), sorok be- és kihúzása, dupla és tripla
    kattintás. A RawEditben a Tab változatlanul lecseréli a kijelölést; a Shift-Tab
    kihúz. **Nem készült el**: a felső sor törtrésze (Markdown együtt görgetése).

Ellenőrizve (az első változatnál): 136 teszt (Swift 6.0.3), fordítás Xcode 15.2-vel (Swift 5.9), a nézetcsomag
fordítása iOS-re, valódi ablakos próba, a terminál összeomlás-próbája. A régi és az új
rajzoló képe bitre azonos, a mérés nem mutat lassulást.
**Nem futott**: Linuxon és Swift 6.3-mal semmi, WebAssembly-fordítás, igazi befogadó app.
