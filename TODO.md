# TODO

## UTF-16 támogatás

- [ ] UTF-16 LE és BE olvasása, megjelenítése és szerkesztése.

Amire figyelni kell:

- **Sortörés**: a kód ma mindenhol egyetlen `0x0A` bájtot keres (`NewlineIndex`,
  `DocumentSnapshot.lineFeed`, `TextLayout`, `Editor`). UTF-16-ban ez két bájt
  (`0A 00` vagy `00 0A`), páros határon; más karakterben is előfordul `0x0A` bájt
  (pl. `Ċ`, U+010A), az nem sortörés. A CRLF felismerése ugyanígy érintett.
- **Dekódolás**: a `TextEncoding.decode` a `0x80` alatti bájtot egybájtos
  karakternek veszi; UTF-16-ban ez nem igaz. Kellenek a helyettesítő párok
  (4 bájt), a pár nélküli fél pedig érvénytelen bájtként jelenjen meg.
- **Igazítás**: ugrás, százalékos ugrás és hosszú sorok ablaka csak páros bájtra
  állhat. Páratlan hosszú fájl végén marad egy fél egység.
- **BOM**: felismerés megnyitáskor, megőrzés mentéskor; BOM nélkül kézzel
  választható legyen.
- **Keresés és csere**: a keresett szöveg UTF-16-ban, a találat csak páros
  határon érvényes.
- A README, a súgó és a `LaunchOptions.usage` frissítése az új kódolásokkal.

## Naplózott mentés

- [ ] Helyben mentésnél napló, hogy egy félbeszakadt mentés (összeomlás,
  áramszünet) után a fájl helyreállítható legyen. Minta: a Caxton „patch
  journal"-ja (<https://caxton.app/docs/how-it-works>).

A mostani helyzet (`Saving.swift`): a `saveInPlace` napló nélkül ír.

- `shiftInPlace`: félbeszakadva sérült fájl maradhat. A `--safe-save` ezt elkerüli,
  de teljes másolatnyi szabad hely kell hozzá.
- `patchInPlace`: félbeszakadva a régi és az új bájtok keveredhetnek, `--safe-save`
  mellett is, mert a tiszta felülírás ott is helyben történik.

A Caxton megoldása: az első írás előtt minden érintett rész eredeti bájtjait
naplóba írja és lemezre üríti; ha a program közben leáll, a következő indításkor
felajánlja a visszaállítást.

Terv:

- [ ] `patchInPlace`: a Caxton módszere szerint. A napló mérete a módosított
  bájtokéval arányos.
- [ ] `shiftInPlace`: az eredeti bájtok teljes naplózása itt akár a fájl
  méretét is elérné. Javaslat: korlátos méretű napló a mentés tervével, az új
  bájtokkal, a haladással és az éppen mozgatott darabbal, amelyből a mentés
  **befejezhető** (nem visszavonható). Eldöntendő.
- [ ] Sorrend: napló lemezre ürítve, utána írás a fájlba, a fájl ürítése, végül a
  napló törlése.
- [ ] Megnyitáskor: ha van napló a fájlhoz, a `Session` kérdezzen rá a
  helyreállításra. A napló azonosítsa a fájlt, hogy közben kicserélt fájlra ne
  lehessen ráengedni.
- [ ] Eldöntendő: hol legyen a napló (a fájl mellett vagy saját mappában), és mi
  történjen, ha nem írható vagy nincs hely.
- [ ] Teszt: a mentés megszakítása minden írási lépésnél, utána helyreállítás és
  bájtonkénti összevetés. Mérés: mennyit lassít a mentésen.
