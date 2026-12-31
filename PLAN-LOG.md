# PLAN-LOG: szerkesztési napló (edit journal)

Átadási jegyzet annak, aki ezt a munkát folytatja (másik gépen, Linuxon). Minden,
amit a feladatról, a döntésekről, a tervről és az állapotról tudni kell, itt van.
Készült: 2026-12-28, macOS 13.7 (x86_64), Swift 6.0.3.

> **Állapot, 2026-12-28 este (Linux):** a munka elkészült és a `main`-ben van. A
> 3. fejezet bukó tesztjei a tesztek hibái voltak (kijavítva); a vezérlés, a
> terminál és a Mac bekötése, a tesztek és a mérés megvan. A Mac részek Linuxon
> készültek, **Macen még nem fordultak**. A mostani leírás a `CLAUDE.md`
> „Szerkesztési napló" fejezete; ami alább áll, az a terv, ahogy készült. A 6.
> fejezet nyitott kérdései továbbra is nyitottak.

Ez a dokumentum **felülírja** a `TODO.md` „Naplózott mentés" szakaszát: az még a
korábbi, elvetett tervet írja le (napló csak a mentés idejére, Caxton módra).

---

## 1. A probléma

A RawEdit helyben ment: csak a megváltozott bájtokat írja, és ha a fájl hossza
változik, a fájlon belül mozgatja az adatot (`Saving.swift`, `saveInPlace`,
`saveMemoryInPlace`). Két baj van ezzel:

1. **Félbeszakadt mentés sérült fájlt hagy.** Összeomlás vagy áramszünet a mentés
   közben:
   - `shiftInPlace` (beszúrás/törlés utáni mentés): a fájl félig átrendezve marad;
   - `patchInPlace` (tiszta felülírás): régi és új bájtok keveréke marad, és ez
     ellen a `--safe-save` sem véd, mert a tiszta felülírás ott is helyben megy.
2. **Összeomláskor a nem mentett munka elvész.** A versenytársak (BigText, Caxton,
   EmEditor, vim `.swp`) ezt visszahozzák.

A megoldás egyetlen mechanizmus mindkettőre: **szerkesztési napló**. Minden
szerkesztés azonnal egy külön fájlba (naplóba) íródik a szerkesztett fájl mellé.
Összeomlás után „eredeti fájl + napló = a szerkesztett állapot". Mivel a napló az
összes új bájtot tartalmazza, a félbeszakadt helyben mentés **befejezhető** belőle.

## 2. Döntések (a felhasználóval egyeztetve, 2026-12-28)

| Kérdés | Döntés |
|---|---|
| Hány mechanizmus? | **Egy**: a szerkesztési napló. Kikapcsolva a mentés védelem nélküli, mint eddig. |
| Alapállapot | **Bekapcsolva.** `--no-journal` kapcsoló és Mac menüpont kapcsolja ki. |
| Félbeszakadt mentés után | **A mentés befejeződik** (roll-forward), nem visszaáll. A szerkesztések megmaradnak. |
| Lemezre ürítés (fsync) | Minden szerkesztés azonnal kiíródik (`write`); fsync **kb. másodpercenként** és mentés előtt. |
| A napló helye | **A fájl mellett** (`név.rawedit-journal`); ha ott nem írható, **saját mappában**. |
| Ha a napló nem írható | Az állapotsor **jelzi**, a szerkesztés védelem nélkül megy tovább, **helyben mentés előtt rákérdez**. |

Amit én (Claude) tettem hozzá, és a felhasználó nem kifogásolta:

- A napló csak az **első szerkesztéskor** jön létre (megnyitás, nézegetés nem hagy
  fájlt a mappában).
- Visszaállításkor a **visszavonási előzmények** is visszajönnek (az utolsó mentésig).

A felhasználó megjegyzése a mérésekhez: **időkritikus mérésnél más folyamatok is
futnak, a szám nem lesz pontos.** Ezért: a programon belül mérni, sokszor
ismételve, mediánt és legrosszabb értéket megadni, naplóval és napló nélkül
felváltva futtatva; az eredményt tájékoztató jellegűnek jelölni.

## 3. Hol tart a munka

**Az `origin/main`-en a naplóból semmi nincs, csak ez a terv.**

A félkész kód a `claude/szerkesztesi-naplo` ágon van, **feltöltve**
(`origin/claude/szerkesztesi-naplo`, commit `964895a`, a `main` `8e1da00`
commitjára épül). Ebből kell indulni. Ami azon az ágon van:

| Fájl | Mi van benne | Állapot |
|---|---|---|
| `Sources/RawEditCore/Journal.swift` (új) | fájlformátum, hash, `EditJournal` (író), `JournalReader`, `JournalHeader`, `JournalLocation` | megírva, lefordul |
| `Sources/RawEditCore/Journaling.swift` (új) | a `Document` kiterjesztése: naplózó horgok, napló keresése megnyitáskor, visszajátszás, mentés bejelentése („seal"), a mentés haladási helyei (`SaveSlots`), félbeszakadt mentés befejezése | megírva, lefordul |
| `Sources/RawEditCore/Document.swift` | `Options.journal`, új `Tuning` mezők, horgok a `replace`, `replace(ranges:)`, `undo`, `redo`, `groupingUndo`, `rebase` függvényekben, `deinit` | megírva |
| `Sources/RawEditCore/Saving.swift` | `save(unprotected:)`, `saveInPlace` átírva lépésekre (`MovePlanner`), `saveMemoryInPlace` bejelenti a mentést | megírva, **kipróbálatlan** |
| `Sources/RawEditCore/RandomAccessFile.swift` | `FileMode.createNew`, `FileSource(path:declaredCount:)`, két új `RawEditError` eset | megírva |
| `Tests/RawEditCoreTests/JournalTests.swift` (új) | 11 teszt, hibabefecskendezéssel (`Fault`, `FaultyFile`) | megírva, **részben bukik** |
| `TODO.md` | a naplós szakasz átírva a döntésekkel | megírva |

Egyetlen tesztfutás volt (macOS), annak a kimenetét csak részben láttam:

- A csomag a tesztekkel együtt **lefordul**.
- `theJournalBringsBackUnsavedEdits` **bukik**, de ez **a teszt hibája**: az
  iker-dokumentum véletlenszám-generátorát (`twinRNG`) a ciklus előtt másolom le,
  a ciklus lépésszámát viszont utána húzom az eredetiből, így a kettő szétcsúszik.
  Javítás: a lépésszámot a másolás előtt kell kihúzni.
- `aRecoveryThatIsInterruptedCanBeDoneAgain` **bukik** (a 446. és 448. sornál: a
  helyreállítás után váratlan állapot, és megmarad a naplófájl). Az okát nem
  néztem meg; valódi hiba is lehet a helyreállításban.
- **A többi teszt eredményét nem láttam** (a kimenetet 60 sorra vágtam). Tehát
  azt sem tudom, hogy a korábbi 98 teszt átmegy-e a `saveInPlace` átírása után.
  A munka előtt a `main`-en mind a 98 átment.

Ami **nincs megírva**: a teljes 2. lépés (`RawEditSession`, terminál, Mac), a
mérések, a dokumentáció (README, súgó, `LaunchOptions.usage`, `CLAUDE.md`).

## 4. A terv részletesen

### 4.1 Hol él a napló

- Alapból a fájl mellett: `<a fájl valódi útvonala>.rawedit-journal` (symlinknél a
  cél mellett; `realpath`).
- Ha ott nem hozható létre: saját mappa. macOS: `~/Library/Application
  Support/RawEdit/Journals`, Linux/BSD: `$XDG_STATE_HOME/rawedit/journals`, annak
  híján `~/.local/state/rawedit/journals`. Fájlnév: `<fájlnév>-<az útvonal
  hash-e>.rawedit-journal`.
- Jogosultság `0600` (a begépelt szöveg van benne).
- Létrehozás **kizárólagosan** (`O_CREAT|O_EXCL`): meglévő naplót soha nem ír
  felül. A nyitott naplót `flock` zárja: ha egy másik futó RawEdit már szerkeszti a
  fájlt, a második példány ezt látja.
- Csak fájlhoz tartozó dokumentumnak van naplója (új, még el nem mentett
  dokumentumnak nincs).

### 4.2 Fájlformátum

Fejléc, utána rekordok.

**Fejléc**: `"RawEdJ01"` (8 bájt; `"RawEdJ02"`, ha kívülről jött módosítás vagy kiadandó gyűjtés is van benne, `PLAN-NATIVE.md` 12.9) | jelzők (1: van azonosító, 2: van idő) |
eszköz (u64) | inode (u64) | az alapfájl mérete (u64) | módosítási ideje
(`timeIntervalSinceReferenceDate` bitmintája, u64) | útvonal hossza (u32) |
útvonal (UTF-8) | a fentiek hash-e (u64). Minden szám little-endian.

**Rekord**: `típus (1 bájt) | hossz (4 bájt) | tartalom | ellenőrzés (4 bájt)`.
Az ellenőrzés a típusra, hosszra és tartalomra számolt hash alsó 32 bitje, és **az
előző rekord hash-ével van megalapozva** (lánc; az első rekordé a fejléc hash-ével).
Egy összeomlásban elvágott rekord nem megy át az ellenőrzésen: az olvasás ott
megáll, az előtte lévők érvényesek.

A hash saját, gyors, 8 bájtos szavakban dolgozó, nem kriptográfiai (külső függőség
nem lehet). A számok a tartalomban változó hosszúságúak (7 bit/bájt).

### 4.3 Rekordtípusok

| Típus | Tartalom | Jelentés |
|---|---|---|
| 1 `add` | nyers bájtok | a hozzáadott pufferhez fűzött bájtok |
| 2 `edit` | jelző (1 = coalesce), offset, törölt hossz, darabok | egy csere |
| 3 `ranges` | darabszám, (köz, hossz)…, 0 vagy 1 darab | `replace(ranges:with:)` |
| 4 `undo`, 5 `redo` | n, n × (offset, törölt hossz, darabok) | a visszavonás **tartalmi** hatása |
| 6 `groupBegin`, 7 `groupEnd` | – | `groupingUndo` határai |
| 8 `saveFile` | régi méret, új méret, lépésméret, max. bejegyzés | fájlból olvasó dokumentum helyben mentése elkezdődött; **ez az utolsó rekord**, utána a két haladási hely jön |
| 9 `saveMemory` | új méret | memóriában lévő dokumentum mentése készül |
| 10 `write` | pozíció, bájtok | amit a memóriás mentés a fájlba ír |
| 11 `saveCommit` | – | a `write` lista teljes; innen érvényes a memóriás mentés |

**Darab** (szegmens): `0 = az eredeti fájl (offset, hossz)` vagy `1 = a napló saját
add-bájtjai (relatív offset, hossz)`.

### 4.4 Mit naplózunk, és hol

A `Document` szintjén (a magban), így minden felület megkapja:

- `addPiece` → `add` rekord;
- `replace(_:with:coalesce:)` → `edit`;
- `replace(ranges:with:)` → `ranges` (a visszajátszás ugyanazt a függvényt hívja:
  `replaceRanges(_:replacement:)`);
- `undo()` / `redo()` → `undo` / `redo` rekord, amely **nem jelző, hanem a tényleges
  tartalmi változás** (a visszaállított darabokkal);
- `groupingUndo` → `groupBegin` / `groupEnd`;
- minden nyilvános művelet végén `journalFlush()`: egyetlen `pwrite`.

A kis rekordok memóriában gyűlnek a művelet végéig; a nagy (4 KB fölötti) `add`
közvetlenül megy ki másolás nélkül, 64 MB-os darabokban (a rekord hossza 32 bites).

### 4.5 A hozzáadott puffer és az `addBase`

A napló `add` rekordjai sorban tükrözik a dokumentum hozzáadott pufferét, ezért a
darabok a pufferbeli offsettel hivatkozhatnak rá. A napló csak a **saját korszakában**
hozzáfűzött bájtokat tartalmazza: `addBase` = a puffer hossza a korszak elején, a
naplóbeli offset = pufferoffset − `addBase`.

Ha egy rekordnak korszak előtti add-bájtra kell hivatkoznia (mentés után megmaradt
visszavonási előzmény visszavonása), azokat a bájtokat **újra hozzáfűzzük** a
pufferhez és a naplóhoz, és az új helyre hivatkozunk. Az `addBase`-en átnyúló
darabot ketté kell vágni.

Ha a napló úgy jön létre, hogy a dokumentum már eltér az alaptól (naplózás menet
közbeni bekapcsolása), **ellenőrzőpontot** írunk: `addBase = 0`, egy `add` a teljes
pufferrel, és egy `edit`, amely az egész dokumentumot a mostani darabtáblára cseréli.

### 4.6 Visszajátszás

Érintetlen dokumentumon, rekordról rekordra. Minden mezőt ellenőrizni kell a
dokumentum pillanatnyi állapotához (offset, hossz, darabhatárok), és hibánál
megállni: **sérült naplótól a program nem omolhat össze**; ami előtte van, érvényes.

A visszavonási verem kezelése:

- `edit`, `ranges`: ugyanúgy, mint élőben (`record(apply(…))`).
- `undo`: a naplózott tartalmi változást alkalmazzuk, az inverzét a redo verembe
  tesszük; ha az undo verem nem üres, a tetejét eldobjuk, ha üres (korszak előtti
  csoport visszavonása volt), `savedDepth += 1`.
- `redo`: tartalom alkalmazása, inverz az undo verembe; a redo verem tetejét
  eldobjuk, ha van.

Így a tartalom mindig pontos, a vermek pedig az utolsó mentésig egyeznek az élővel.
A visszajátszás után a dokumentum ugyanabba a naplóba ír tovább (az érvényes rész
végére csonkolva).

### 4.7 Korszakok: mikor törlődik a napló

A napló az **alapfájl egy adott állapotához** képest érvényes. Minden `rebase`
(sikeres mentés, „mentés másként", újratöltés) lezárja a korszakot: a napló
törlődik, a következő szerkesztés újat kezd (`addBase` = a puffer akkori hossza, ha
a visszavonás megmaradt, különben 0). Tiszta bezáráskor is törlődik.

Figyelem: a terminálos program kilépéskor **nem futtat `deinit`-et**, ezért a
`Session`-nek kell kifejezetten zárnia (`document.closeJournal()`), amikor
`isFinished` igaz lesz. A Mac appban ugyanez kell az `applicationWillTerminate`-ben.
Jelre (SIGTERM, SIGHUP) vagy összeomlásra a napló megmarad: ez a cél.

### 4.8 Megtalált napló megnyitáskor

`Document.init(path:)` megnézi mindkét helyet. Amit talál:

- **Zárolt** (másik futó RawEdit szerkeszti): nem ajánljuk fel; ez a példány napló
  nélkül dolgozik, és ezt jelzi (`journalProblem`).
- **Csonka fejléc** vagy **nincs benne szerkesztés**: csendben törlődik.
- **`edits`**: nem mentett szerkesztések. Csak akkor alkalmazható, ha a fájl
  azonosítója, mérete és ideje egyezik a fejléccel.
- **`interruptedSave`**: `saveFile` rekord, vagy `saveMemory` … `saveCommit`. (Egy
  `saveMemory` `saveCommit` nélkül azt jelenti, hogy a fájlhoz még nem nyúltunk:
  ez sima `edits`.) Itt csak az azonosítót ellenőrizzük, a méret és az idő a mi
  írásainktól változott.
- **`unusable`**: más fájlé, a fájl megváltozott, vagy más verzió írta.

A döntésig a dokumentumot nem szabad szerkeszteni. API: `foundJournal`,
`restoreFoundJournal()`, `discardFoundJournal()`, `finishInterruptedSave(progress:)`.

### 4.9 A mentés védelme

Kétféle dokumentum van (lásd `CLAUDE.md`, „Memória mód"), és a kettő másképp ment.

**a) Fájlból olvasó dokumentum** (`saveInPlace`). A mentés:
1. A napló ürítése, `saveFile` rekord, fsync. **Ez a kötelezettségvállalás**: innen
   a mentés befejezhető.
2. Adatmozgatás **lépésekben**. Egy lépés legfeljebb `journalBatchSize` (8 MB)
   bájt és `journalMaxEntries` (4096) különálló darab. Minden lépés:
   beolvasás a fájlból → a lépés (célhelyek + adat + sorszám + hash) beírása a napló
   egyik **haladási helyére** → napló fsync → írás a fájlba. A két hely váltakozik
   (sorszám mod 2); mielőtt egy helyet újraírunk, a fájlt fsync-eljük, hogy a
   két lépéssel korábbi adat biztosan a lemezen legyen.
3. Az új bájtok kiírása (ezek a naplóban és a pufferben megvannak, az írás
   megismételhető), csonkolás, fsync.
4. `rebase` → a napló törlődik.

A lépések sorrendje a meglévő algoritmusé (a vég felé mozgó adat hátulról előre, az
eleje felé mozgó elölről hátra), amely garantálja, hogy **egy feldolgozott lépés
célja soha nem fed át egy még fel nem dolgozott lépés forrásával**. Ezért elég a
legutolsó lépést megismételni a helyéről, és a következőtől a fájlból folytatni. A
lépések felosztása csak a mozgatások listájától és a két korláttól függ
(`MovePlanner`), így a helyreállítás ugyanazt a felosztást kapja.

Miért kell a két hely és a kötegelés: egy „összes cseréje" utáni mentésnél akár
milliónyi apró mozgatás van; darabonkénti fsync órákig tartana.

A két hely helyét a `saveFile` után előre lefoglaljuk (nullákkal), hogy menet közben
ne fogyhasson el a lemez.

**b) Memóriában lévő dokumentum** (`saveMemoryInPlace`, alapból a 10 MB alatti
fájlok). Ez **nem a fájlból olvassa vissza** az áthelyezett adatot, hanem a
memóriából írja ki, tetszőleges irányba, ezért a szerkesztések naplója önmagában
nem elég a befejezéshez. Megoldás: mentés előtt **minden kiírandó bájt** a naplóba
kerül (`saveMemory`, `write`…, `saveCommit`, fsync), utána jön a fájl. A többlet
legfeljebb a fájl mérete.

**Ha a napló nem használható** (nem írható, vagy megtelik a lemez a bejelentés
közben): a mentés `RawEditError.saveNotProtected` hibával megáll, **mielőtt a
fájlhoz nyúlna**, a félig írt bejelentést visszavonja. A felület rákérdez, és igen
esetén `save(unprotected: true)`.

A fsync-ről: macOS-en a sima `fsync` nem üríti a lemez saját gyorsítótárát
(`F_FULLFSYNC` kellene, az lassabb). Jelenleg sima `fsync` van; mérés után eldöntendő.

### 4.10 Félbeszakadt mentés befejezése

- **Memóriás**: a `write` rekordok újraírása a fájlba, csonkolás, fsync, napló
  törlése, a dokumentum újratöltése.
- **Fájlos**: segéddokumentum az eredeti fájl fölött **a régi mérettel**
  (`FileSource(path:declaredCount:)`, mert a fájl pillanatnyi hossza nem mond
  semmit), a szerkesztések visszajátszása, majd a `saveInPlace` „folytatás" módban:
  a legnagyobb sorszámú érvényes hely lépését megismétli, onnan folytat, az új
  bájtokat mind újraírja. Ilyenkor a visszavonás megőrzése és a sorindex foltozása
  ki van kapcsolva (a régi bájtok már nem biztos, hogy megvannak). Végül újratöltés.

A helyreállítás maga is megszakadhat: ugyanaz a napló újra felhasználható.

### 4.11 Ugyanabban a futásban elbukó mentés

Ha a bejelentés után I/O-hiba jön, a napló **megmarad** (hogy újranyitáskor
befejezhető legyen), a naplózás leáll, `journalProblem` jelzi. Újabb mentés:
fájlos dokumentumnál folytatja a megkezdettet, ha közben nem szerkesztettek;
memóriás dokumentumnál a meglévő kód úgyis teljes újraírásra vált, mert a fájl
megváltozott.

## 5. Teendők, sorrendben

### 1. lépés: napló a magban (nagyrészt megvan az ágon)

- [ ] A tesztek zöldre hozása (lásd 3. fejezet): a `twinRNG` teszthiba javítása,
  az `aRecoveryThatIsInterruptedCanBeDoneAgain` kivizsgálása, a teljes futás
  elolvasása.
- [ ] Ellenőrizni, hogy a korábbi 98 teszt átmegy a `saveInPlace` átírása után.

### 2. lépés: vezérlés és felületek (nincs elkezdve)

`RawEditSession`:
- [ ] `LaunchOptions`: `journal = true`, `--no-journal`, a `usage` szövege; a
  `makeSession` adja át a `Document.Options(journal:)`-nek.
- [ ] `Session.start()`: ha `document.foundJournal` van, kérdés (`.choice`):
  - nem mentett szerkesztések: visszaállítás / eldobás / bezárás döntés nélkül;
  - félbeszakadt mentés: befejezés (folyamatjelzéssel) / bezárás;
  - használhatatlan napló: törlés / bezárás.
  Az Esc a nem romboló választ jelentse (bezárás, a napló marad).
- [ ] `Session.tick()`: `document.syncJournal()` (háttérszálon fsync-el), és a
  `journalProblem` egyszeri kiírása üzenetként.
- [ ] `performSave`: `RawEditError.saveNotProtected` elkapása → kérdés → 
  `document.save(…, unprotected: true)`.
- [ ] A nagy mozgató mentés kérdésének szövege: védett mentésnél már nem igaz,
  hogy „a megszakítás tönkreteszi a fájlt".
- [ ] `Command.toggleJournal`; `StatusInfo`-ba a napló állapota.
- [ ] Ahol `isFinished` igazra vált: `document.closeJournal()`.

Terminál (`Sources/rawedit/App.swift`): állapotsor-jelzés, az F1 súgó szövege.

Mac (`Sources/RawEditMac`):
- [ ] Options menü: új pont, `representedObject = "--no-journal"` (egy teszt
  összeveti a menüt a `LaunchOptions.usage` kapcsolóival), `validateMenuItem`.
- [ ] `applicationWillTerminate`: minden ablak dokumentumára `closeJournal()`.
- [ ] `AppDelegate.keys` szövege, `StatusBarView` jelzés.
- [ ] A kérdéslapok (`askToChoose`) a `.choice` interakciót már kezelik.

### 3. lépés: védett helyben mentés (megírva, ellenőrizni kell)

- [ ] Tiszta felülírás, majd adatmozgatás: a hibabefecskendező tesztekkel.
- [ ] Nagy fájlon kézzel is: mentés megszakítása (`kill -9`), újranyitás.

### 4. lépés: tesztek és mérés

- [ ] A megírt tesztek: megszakítás **minden írási lépésnél**, mindkét módban, a
  helyreállítás megszakításával együtt; véletlenszerű szerkesztések.
- [ ] `Session`-tesztek: kérdés megnyitáskor, visszaállítás, eldobás, `--no-journal`,
  kérdés védelem nélküli mentés előtt.
- [ ] Mérés (lásd a 2. fejezet megjegyzését): gépelési késleltetés naplóval és
  anélkül; a mentés lassulása felülírásnál és mozgatásnál.

### Dokumentáció

- [ ] README (kapcsoló, a napló leírása), F1 súgó, `LaunchOptions.usage`:
  **mindhármat** frissíteni kell, ha kapcsoló változik (`CLAUDE.md` szabálya).
- [ ] `CLAUDE.md`: új szakasz a naplóról; `TODO.md`: a naplós rész frissítése.

## 6. Nyitott kérdések

- Másik futó RawEdit ugyanazon a fájlon: most figyelmeztetés és munka napló
  nélkül. A felhasználó ezt még nem hagyta jóvá kifejezetten.
- Nagy beillesztés a naplót is megnöveli (1 GB beillesztés = 1 GB napló): kell-e
  korlát vagy figyelmeztetés.
- `fsync` vagy `F_FULLFSYNC` macOS-en.
- Megnyitáskor a megtalált naplót végig kell olvasni (hash-eléssel). Ez a napló
  méretével arányos, nem a fájléval, de egy óriási beillesztés után másodpercekig
  tarthat: sérti-e ez a „megnyitás mindig azonnali" elvet.
- A fájl-azonosító ellenőrzés után sem tudjuk biztosan, hogy összeomlás és
  újranyitás között más program nem írt-e a félig mentett fájlba.
- Windows: semmi nincs kipróbálva (a `FoundationFile` nem tud zárolni, a
  kizárólagos létrehozás ott nem atomi).

## 7. Folytatás Linuxon

```
git clone <a tár>            # vagy git pull a main-en
make test                    # Swift 6 kell; a Makefile keres egyet
```

- A félkész kód: `git checkout claude/szerkesztesi-naplo`, és a 3. fejezet
  hibáival kezdeni. Az ág a `main` egy korábbi állapotára épül (ez a terv még
  nincs benne): érdemes előbb ráhúzni a `main`-t (`git merge main`).
- A projekt szabályai a `CLAUDE.md`-ben vannak (magyar válaszok, előbb megbeszélés,
  commit és push csak kérésre).
- **Linuxon a közös réteg (`RawEditSession`) bevezetése óta semmi nem futott**,
  és a napló sem. Amit ott külön meg kell nézni: `flock` a naplón, `O_EXCL`,
  `realpath`, a `stat`-alapú `FileIdentity`, az XDG-s tartalék mappa, a
  `Thread.detachNewThread`-es háttér-fsync, és hogy az `fsync` ott ténylegesen a
  lemezig megy (lassabb, mint macOS-en: ez a mérést is érinti).
- A `RawEditMac` cél Linuxon nem fordul (`#if os(macOS)` a `Package.swift`-ben),
  a Mac-es teendőket ott nem lehet kipróbálni.

## 8. Amire a munka közben rájöttem

- **A `Tuning` nem veszítheti el a `Sendable` voltát**: a tesztek globális
  `smallTuning`-ja miatt. Closure mezőt csak `@Sendable`-ként szabad beletenni.
- **A memóriamód mentése mindig megőrzi a visszavonást** (`keepsUndo` igaz), ezért
  ott minden mentés után nem nulla `addBase`-zel indul az új korszak, és a korszak
  előtti visszavonás gyakori eset, nem ritka szél.
- **A mentés közbeni `addPiece` hívásokat** (régi bájtok megőrzése a
  visszavonáshoz) a bejelentés **előtt** naplózni kell, utána már nem; különben a
  puffer és a napló offsetjei szétcsúsznak, ha a mentés elbukik.
- **A napló fejlécének hash-e a rekordlánc magja**: a fejléc utólagos átírása
  (például más útvonalra) az összes rekordot érvényteleníti. Tesztben fájlt
  naplóstul másolni így nem lehet; a fájlt helyben kell visszaállítani
  (az inode megtartásával).
- **Párhuzamos munkamenetek**: ezen a táron egyszerre több Claude-munkamenet
  dolgozott (worktree-kben), és a fő mappában közben merge futott. Nagyobb munka
  előtt: `git worktree list`, `git status`.
