# TODO

## Ismert gyengeségek (2027-01-01)

- [x] **Nagy Markdown-fájl első lapja**: csak a debug build lassú (2 MB kb. 1 s, 8 MB kb. 4 s). Kiadási buildben
  2 MB 66 ms, 8 MB 0,17 s, 32 MB 0,62 s (2027-01-01, `PLAN-NATIVE.md` 12.14): nem kell vele mit tenni.
- [ ] **Mentés a háttérben a Macen**: most a főszálon fut, nagy mentés alatt az ablak nem válaszol, csak a
  folyamatot írja ki. Közben a szerkesztésnek tiltva vagy védve kell lennie; a napló lépései nem változhatnak.
- [ ] **JavaScript és Swift színezése 256 KB fölött**: az elemzőjük állapotot visz (zárójelverem), nincs
  újrakezdési pontjuk. Lehetséges út: a Markdown blokkindexének mintájára időnként elmentett állapot.
- [ ] **Oldalirányú görgetés képpontonként** a szerkesztőben (tördelés nélkül); ma egész cellákat lép, a Macen
  és iOS-en is. Függőlegesen már képpontos.
- [ ] **A szöveg kövesse a formázott lap görgetését** is; ma csak a lap követi a szöveget. Figyelni kell, hogy a
  kettő ne kergesse egymást.

## A saját Markdown-lap hiányai a WebKiteshez képest (2027-01-01)

Az elemző nem tud kevesebbet a cmarknál; ezek a megjelenítőből (`RawEditMarkdown`, `RawEditPage`) hiányoznak. A
WebKites lap addig is választható (View > Markdown > Preview in WebKit).

Előbb, kisebb munkák:

- [ ] **Formázott másolás**: a sima szöveg mellé RTF és HTML is, hogy Wordbe vagy levélbe illesztve a félkövér, a
  linkek és a táblázat megmaradjon. HTML-hez a `MarkdownWriter` használható.
- [ ] **A linkek és képek felirata** (`[szöveg](cím "felirat")`): az elemző már adja (`MarkdownInlines.title(of:)`),
  a lap nem mutatja.
- [ ] **A rendszer menüje a Macen**: szótár (Look Up), fordítás, megosztás, felolvasás, Services.

Később:

- [ ] **VoiceOver**: a táblázat és a lista legyen annak jelölve; ma csak címsor, szöveg és link van. Kézzel is
  kipróbálni, Macen és iPhone-on.
- [ ] **Mozgó GIF**: ma csak az első képkocka látszik.
- [ ] **512 KB-nál hosszabb bekezdés**: ma csak az eleje látszik (`PageStyle.longestText`); legalább jelezze a lap.
- [ ] **Kinézet**: ma színek, betűk és méret állítható; eldönteni, kell-e több (térközök, címsorok mérete).

Szándékos, nem hiba: nincs alávágás és ligatúra, mert csak így egyeznek a sorok minden kliensen
(`PLAN-NATIVE.md` 12.13).

Egyik lap sem tudta eddig, külön döntés kell hozzá: nyers HTML (`<br>`, `<u>`, `<kbd>`), képletek, Mermaid, hálózati
képek.

## Élő weblap a HTML-kód mellett

A HTML színezése kész (a benne lévő CSS és JavaScript is). Kell mellé a weblap WebKitben, ugyanabban az osztott
nézetben, mint a Markdown lapja. Külön megbeszélés után kezdhető.

- [ ] Az osztott nézet HTML-fájlra is (`MarkdownSplitPanel.makePage` másféle lapot is fogad); a View menüben a
  Markdown mellett vagy vele közös néven.
- [ ] A lap a szerkesztett, még nem mentett szövegből készül, gépelés után kb. 0,3 s-mal; a görgetés helye megmarad.
- [ ] A fájl melletti képek, CSS- és JS-fájlok betöltése, csak a fájl mappájából és alóla.
- [ ] **JavaScript**: javaslat: alapból tiltva, kapcsolóval engedhető.
- [ ] **Hálózat**: javaslat: alapból tiltva, külön kapcsolóval engedhető.
- [ ] Méretkorlát, mert a WebKit nagy lapon lassú; mérés után.
- [ ] Követés: csak arányosan, mert a HTML-nél nincs pontos megfeleltetés sor és hely között.
- [ ] iPaden is, `WKWebView`-val.

Korlát marad: futó szkript mellett minden frissítés újraindítja a lapot (kitöltött űrlap elveszik); fejlesztői szervert
igénylő projektek (React, Vue) nem működnek így.

## Szkriptelés: Lua és Swift

A README ígéri, kód még nincs hozzá. Előbb terv és megbeszélés kell.

- [ ] Mit érjen el egy szkript: a parancsok azonosító szerint (`Command.list`, már megvan), a szöveg olvasása és
  módosítása, kijelölés, keresés; egy szkript egy visszavonási lépés legyen.
- [ ] Nagy fájl: a szkript is csak darabokban olvashat, ne lehessen véletlenül az egészet memóriába kérni.
- [ ] Lua: a tár külső függőség nélküli, ezért eldöntendő, hogy a Lua forrása bemásolva kerüljön-e be (mint a
  cmark), vagy a gépen lévőt használjuk.
- [ ] Swift: eldöntendő, hogy külön futó program legyen, vagy bővítményként betöltött könyvtár.
- [ ] Hol vannak a szkriptek, hogyan indulnak (menü, billentyű, parancssori kapcsoló), minden felületen egyformán.
- [ ] Biztonság: mit tehet a szkript a szerkesztett fájlon kívül; megállítható legyen, ha nem ér véget.
- [ ] iOS-en külön megnézni, mit enged az App Store.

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

## Nagy Markdown-fájlok: előnézet és színezés részletekben

**Állapot (2027-01-01)**: az alapértelmezett lapot már a RawEdit maga rajzolja (`PLAN-NATIVE.md` 12.14), 64 MB-ig,
az egész szövegből, pontosan. A lenti, WebKites blokkonkénti pontok ezzel feleslegessé váltak; ami nyitva maradt:
64 MB fölötti fájl lapja.

A színezés már bármekkora fájlban működik (2026-12-31, blokkindex: `PLAN-NATIVE.md` 12.11), a WebKites
előnézet 2 MB-ig, mert a fájl elejéről indul. Cél: bármekkora fájlnál legyen mindkettő, csak a látható rész
környékére.

**Két mód, egyetlen közös határral** (a felhasználó kérése, 2026-12-31): a színezés és az
előnézet ugyanannál a méretnél vált. A határig mindkettő a teljes fájlból készül és
pontos, fölötte mindkettő részleges. A váltás magától történik, akkor is, ha a fájl
szerkesztés közben lépi át a határt; a felület jelzi, hogy a lap részleges.

- [ ] **Közös határ**: egy helyen megadott érték a mostani `MarkdownSplitPanel.limit` (2 MB)
  helyett; a befogadó állíthatja. A színezésnek már nincs határa, ez csak az előnézeté.
- [x] **Színezés a határig pontosan**: gépeléskor csak az utolsó biztonságos kezdőponttól
  elemez újra.

- [ ] **Blokkok**: üres sortól a következő üres sorig, legfeljebb egy megadott méretig. Nem
  határ az üres sor kódblokkon belül, és ha utána behúzott vagy listajellel kezdődő sor
  jön (a lista folytatódik). A blokk eleje a biztonságos kezdőpont; a színezés és az
  előnézet ugyanezt használja.
- [x] **Kódblokkok határai**: a kerítések (` ``` `, `~~~`) helyét a háttérben gyűjteni, mint a
  sorindexet, korlátos memóriával; szerkesztés után csak az érintett rész készüljön újra.
  Amíg az index nem ért oda, becslés.
- [x] **Színezés a határ fölött**: a Markdown elemzője legyen újrakezdhető
  (`isRestartable`), a kezdőponttól a kép végéig.
- [ ] **Előnézet blokkonként**, a mostani WebKites nézettel: csak a látható rész körüli
  blokkok vannak a lapon, görgetéskor a szélein cserélődnek, ugrás és villanás nélkül;
  gépeléskor csak a megváltozott blokk készül újra.
- [ ] **Mindez a `RawEditMarkdown` csomagban**, hogy a ThinkNodes Mac-változata a kódja
  módosítása nélkül megkapja: a befogadó `html` függvénye ugyanaz marad, csak a teljes
  szöveg helyett darabokat kap. A csomag dolga:
  - a darab első sorának számát hozzáadni a forrássorokhoz;
  - kódblokk közepén kezdődő darab elé a nyitó kerítést tenni;
  - a háttérben összegyűjtött `[név]: cím` sorokat a darab végére tenni;
  - a lábjegyzeteket összevonni vagy elrejteni, mert a motor minden darab végére külön
    lábjegyzetrészt tenne (a legkényesebb pont).
- [ ] **Egyetlen óriási blokk vagy sor** (nincs biztonságos kezdőpont a közelben): korlátos
  darab, becsült kezdéssel; soha nem olvas korlátlanul.
- [ ] Mérés 10 és 100 GB-os fájlon: megnyitás, gépelés, görgetés, ugrás a végére.

Ami a részleges módban becslés vagy hiány marad:

- a `[név]: cím` linkek és a lábjegyzetek feloldatlanok, amíg a háttérben futó gyűjtés
  oda nem ér;
- a címsorok listája csak a betöltött részt mutatja;
- az előnézet saját görgetősávja csak a részt jelenti; a követés a szöveg felől teljes.

Még eldöntendő: a közös határ 1 vagy 2 MB legyen (első lap: 1 MB-nál kb. 0,3 s, 2 MB-nál
kb. 1,9 s, debug build). A Markdown színezésének ideje ekkora fájlon még nincs megmérve;
a döntés előtt kell.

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
