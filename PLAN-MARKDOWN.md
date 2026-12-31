# Markdown: osztott nézet

Jóváhagyva 2026-12-30-án. A forrás mellett a formázott oldal, a RawEdit Mac appjában és
(külön engedéllyel, külön lépésben) a ThinkNodesban, ugyanabból a kódból. A mag és a
terminál nem változik.

## Csomagok

| Csomag | Mi van benne | Ki használja |
|---|---|---|
| `RawEditMarkdown/` | az oldal (`MarkdownPreview`), az osztott panel (`MarkdownSplitPanel`), a stíluslap | RawEdit app, ThinkNodes |
| `RawEditMarkdownEngine/` | a bemásolt cmark-gfm (C) és a szövegből HTML-t készítő függvény | RawEdit app; a ThinkNodesnak készül (2026-12-31) |

A motor azért külön csomag, mert a ThinkNodes még a swift-cmarkot linkeli: két példány
C-nevei ütköznének, ezért a kettő közül csak az egyik lehet egy programban. A nézet a motort nem ismeri; a befogadó egy függvényt ad neki.

## Amit a befogadó ad (`MarkdownPreview.Source`)

- `html: @Sendable (String) -> String`: a szövegből a lap tartalma; háttérszálon fut. A
  blokkok a forrássorukat `data-sourcepos`-ban viszik (cmark: `CMARK_OPT_SOURCEPOS`).
- `image: @Sendable (URL) async -> (data, type)?`: a helyi képek; az útvonal ellenőrzése is
  a befogadóé.
- a képek mappája, a stíluslap, a „túl nagy” felirat, a méretkorlát, és mi legyen egy linkkel.

## Viselkedés

- **Három mód**: forrás / mindkettő / csak a formázott. Az `EditorPanel` végig ugyanaz a
  példány: a visszavonás, a kurzor és a görgetés helye megmarad.
- **Frissítés**: az utolsó leütés után 0,3 mp-cel, háttérszálon; elavult eredmény nem
  jelenik meg. Csak a lap egy elemének tartalma cserélődik, a görgetés helye marad.
- **Követés**: a forrás felső sora (`Editor.topLinePosition`, a tördelt sor megtett
  részével) szerint, a blokkok forrássora alapján, két ismert hely közt arányosan. A
  lábjegyzetek kimaradnak. A lap simítva mozog, mert a forrás egész sorokat lép.
- **Tartalomjegyzék**: a címsorokat a panel a kész lapból olvassa ki; ugráskor mindkét oldal
  odaáll.
- **Méretkorlát**: 2 MB (a befogadó állíthatja); fölötte felirat van a lap helyén.
- **Biztonság**: a lap szkriptje nem fut, a hálózatról semmi nem töltődik, a nyers HTML
  kimarad, kép csak a befogadótól jön, a webcím a böngészőben nyílik.

## Az első változatból kimarad

Képpontos görgetés a szerkesztőben (külön döntés), a forrás görgetése az oldalról,
szerkesztés az oldalon, HTML- és PDF-kivitel, Mermaid, képletek, iPad.
