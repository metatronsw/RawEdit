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

## Kódszínezés kézi kapcsolása

A mostani felismerés (`Editor.chooseLanguage(forPath:)`: shebang, kiterjesztés,
fájlnév) a listában nem szereplő fájlt nem színez. Kell egy kézi mód, amely felülírja.

- [ ] Színezés kényszerítése olyan fájlra is, amelynek kiterjesztése vagy neve nincs
  a listában; a kényszerített nyelv az automatikus felismerést írja felül.
- [ ] Külön almenü a Macen (View alatt): automatikus / kikapcsolva / nyelv kézi
  választása a listából.
- [ ] Terminál: billentyű a színezés kikapcsolására és nyelv választására, a
  parancssorban kapcsoló a kezdő nyelvhez (`--syntax` jellegű, a `LaunchOptions`
  szerint).
- [ ] Az új kapcsolók és billentyűk a menüben, a README-ben, az F1 súgóban és a
  `LaunchOptions.usage`-ben; a `Texts.swift` szövegei a `en.json`-ban is.
- [ ] Teszt: kényszerített nyelv minden kiterjesztésre, és visszaállás az
  automatikus módra.

## Szerkesztési napló (folyamatos mentés külön fájlba)

Egyetlen mechanizmus két célra: összeomlás után visszahozza a nem mentett
szerkesztéseket, és a félbeszakadt helyben mentést befejezhetővé teszi. Minta: a
vim `.swp` fájlja, a BigText és a Caxton „recovery journal"-ja. Ez váltja a
korábbi, csak a mentés idejére szóló napló tervét.

A mostani helyzet (`Saving.swift`): a `saveInPlace` védelem nélkül ír. Félbeszakadt
`shiftInPlace` után sérült fájl maradhat, félbeszakadt `patchInPlace` után a régi
és az új bájtok keveredhetnek (ez utóbbi `--safe-save` mellett is).

### Döntések (2026-12-28)

- **Alapból be van kapcsolva**; kapcsolóval (`--no-journal`) és a Mac appban
  menüponttal kapcsolható ki. Kikapcsolva a mentés védelem nélküli, mint ma.
- **Félbeszakadt mentés után a mentés befejeződik** (nem visszaáll): a napló az új
  bájtokat tartalmazza, a szerkesztések megmaradnak.
- **Lemezre ürítés (fsync) kb. másodpercenként** és mentés előtt; maga a kiírás
  minden szerkesztés után azonnal megtörténik.
- **Helye**: a szerkesztett fájl mellett (`név.rawedit-journal`; symlinknél a cél
  mellett); ha ott nem írható, saját mappában (macOS:
  `~/Library/Application Support/RawEdit`, Linux: `~/.local/state/rawedit`).
- **Ha nem írható**: az állapotsor jelzi, a szerkesztés védelem nélkül
  folytatódik, helyben mentés előtt a program rákérdez.

### Terv

1. Napló a magban (`RawEditCore`)
   - [x] Formátum: fejléc (verzió, a fájl azonosítója, mérete, módosítási ideje),
     utána hozzáfűzött bejegyzések hosszal és ellenőrző összeggel, hogy a csonka
     vég felismerhető és eldobható legyen.
   - [x] Bejegyzések a `Document` szerkesztőfüggvényeiből: `replace`, `insert`,
     `delete`, `overwrite`, `replace(ranges:)`, `undo`, `redo`, a csoportosítás
     határai.
   - [x] A napló az első szerkesztéskor jön létre (megnyitás és nézegetés nem hagy
     fájlt), sikeres mentés és tiszta bezárás után törlődik.
   - [x] Visszajátszás megnyitáskor: az eredeti fájl + a napló = a szerkesztett
     állapot, a visszavonási előzményekkel együtt.
2. Vezérlés (`RawEditSession`) és felületek
   - [x] Megnyitáskor, ha van napló: visszaállítás / eldobás / mégse. Ha a fájl
     közben megváltozott (más azonosító, méret vagy idő), a napló nem játszható
     rá: ezt közölni kell.
   - [x] Időzített ürítés (`tick()`), állapotsor-jelzés, ha a napló nem írható.
   - [x] `--no-journal` kapcsoló, Mac menüpont; README, F1 súgó és
     `LaunchOptions.usage` frissítése.
3. Védett helyben mentés
   - [x] Mentés előtt a napló ürítése, majd „mentés elkezdve" bejegyzés.
   - [x] `patchInPlace`: az írások megismételhetők, helyreállításkor a napló
     alapján újra lefutnak.
   - [x] `shiftInPlace`: a mentés alatt a haladás és az éppen mozgatott darab is
     a naplóba kerül (két váltott hely, hogy egy csonka írás ne vigye el a
     haladást); a fájl ürítése megelőzi a hely újrahasználatát.
   - [x] Megnyitáskor „mentés elkezdve" bejegyzésnél a mentés befejezése,
     folyamatjelzéssel.
4. Tesztek és mérés
   - [x] Véletlenszerű szerkesztések: a visszajátszott állapot bájtra egyezik.
   - [x] A mentés megszakítása minden írási lépésnél, utána helyreállítás és
     bájtonkénti összevetés.
   - [x] Mérés: gépelés késleltetése naplóval, a mentés lassulása.

### Még eldöntendő

- Mi legyen, ha ugyanazt a fájlt egy másik futó RawEdit már szerkeszti (a napló
  zárolt): figyelmeztetés és megnyitás napló nélkül, vagy csak olvasásra.
- Új, még el nem mentett dokumentum (nincs útvonala): az első változatban nincs
  naplója.
- Nagy beillesztés a naplót is megnöveli (1 GB beillesztés = 1 GB napló); kell-e
  korlát vagy figyelmeztetés.
- macOS-en a sima `fsync` nem üríti a lemez saját gyorsítótárát (`F_FULLFSYNC`
  kellene hozzá, az lassabb): mérés után eldönteni.
- Windows: semmi nincs kipróbálva.
