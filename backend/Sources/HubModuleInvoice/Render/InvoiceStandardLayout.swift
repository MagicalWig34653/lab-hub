// WP-R6b: Standardlayout 1 für alle fünf Belegarten (Typst). Alle Werte kommen als Zeichenketten aus `data.json` (`InvoiceRenderData`); Zeichenketten
// werden in Typst nie als Quelltext ausgewertet. Keine Paketimporte. Ligaturen und kontextabhängige Ersetzungen sind aus, damit Nutzertext Zeichen
// für Zeichen erscheint. Jede sichtbare Änderung an dieser Vorlage ändert die PDF-Bytes: dann `version` erhöhen und die Referenzen neu erzeugen.

enum InvoiceStandardLayout {
    static let key = "standard"
    static let version = 2

    static let template = #"""
    #let d = json("data.json")
    // WP-R6d: Layoutparameter (fehlen sie, gilt das Standardlayout unverändert; leere Argumentlisten ändern nichts)
    #let L = d.at("layout", default: none)
    #let ink = if L != none { (fill: rgb(L.text)) } else { (:) }
    #let accent = if L != none { (fill: rgb(L.accent)) } else { (:) }
    #let preview = d.at("preview", default: none) == true
    // WP-R6: Standardlayout (`standard` ohne Layout und für R6d-Layouts; `compact`, `classic`)
    #let base = if L != none { L.at("base", default: "standard") } else { "standard" }
    #let compact = base == "compact"
    #let classic = base == "classic"
    #set document(title: d.title + " " + d.number, author: d.senderName, date: auto)
    #set text(font: if L != none { L.font } else { "Inter" }, size: if compact { 8pt } else { 9pt }, lang: "de", hyphenate: false, ligatures: false, features: (calt: 0), ..ink)
    #set par(leading: 0.55em)

    #let footer = context {
      set text(size: 7pt, fill: luma(80))
      line(length: 100%, stroke: 0.4pt + luma(160))
      grid(columns: (1fr, 1fr, 1.2fr), column-gutter: 6mm, ..d.footerColumns.map(column => column.map(entry => [#entry]).join(linebreak())))
      align(right)[Seite #counter(page).display() von #counter(page).final().first()]
    }
    #set page(
      paper: "a4",
      margin: if compact { (left: 15mm, right: 15mm, top: 15mm, bottom: 32mm) } else { (left: 22mm, right: 18mm, top: 22mm, bottom: 36mm) },
      footer: footer,
      header: context if preview { align(center, text(size: 10pt, weight: "bold", fill: rgb("#B00020"))[ENTWURF – Vorschau, kein gültiger Beleg]) } else if counter(page).get().first() > 1 { align(right, text(size: 8pt, fill: luma(80))[#d.title #d.number]) },
    )

    #if d.attach {
      pdf.attach("factur-x.xml", relationship: "alternative", mime-type: "text/xml", description: "Factur-X E-Rechnung")
    }

    // Logo (Dateiname kommt aus dem Code, nie vom Nutzer); bei `classic` steht es neben dem mittigen Briefkopf
    #let has-logo = L != none and L.at("logo", default: none) != none
    #let beside = has-logo and L.logo.at("beside", default: false)
    #if has-logo and not classic and not beside {
      align(if L.logo.align == "left" { left } else { right }, image(L.logo.file, width: L.logo.width * 1mm))
      v(3mm)
    }

    // Briefkopf: rechts (standard), links in einer Zeile (compact), mittig mit Linie (classic)
    #if compact [
      #text(size: 12pt, weight: "bold", ..accent)[#d.senderName] \
      #text(size: 7pt, fill: luma(80), d.senderLines.map(entry => [#entry]).join(" · "))
      #v(4mm)
    ] else if classic [
      // drei Spalten, die äußeren gleich breit: der Name bleibt mittig, das Logo steht links oder rechts und wird höchstens so breit wie seine Spalte
      #let logo-cell(side) = if has-logo and L.logo.align == side {
        layout(size => image(L.logo.file, width: calc.min(L.logo.width * 1mm, size.width)))
      }
      #grid(
        columns: (1fr, auto, 1fr), column-gutter: 4mm, align: (left + top, center + top, right + top),
        logo-cell("left"), text(size: 16pt, weight: "bold", ..accent)[#d.senderName], logo-cell("right"),
      )
      #align(center, text(size: 8pt, fill: luma(80), d.senderLines.map(entry => [#entry]).join(" · ")))
      #line(length: 100%, stroke: 0.8pt + if L != none { rgb(L.accent) } else { black })
      #v(4mm)
    ] else if beside [
      // Logo of the tenant left of the letterhead, at most 25 mm high: the address keeps its place
      #grid(
        columns: (auto, 1fr), column-gutter: 8mm,
        context {
          let picture = image(L.logo.file, width: L.logo.width * 1mm)
          if measure(picture).height > 25mm { image(L.logo.file, height: 25mm) } else { picture }
        },
        align(right)[
          #text(size: 14pt, weight: "bold", ..accent)[#d.senderName] \
          #text(size: 8pt, fill: luma(80), d.senderLines.map(entry => [#entry]).join(linebreak()))
        ],
      )
      #v(6mm)
    ] else [
      #align(right)[
        #text(size: 14pt, weight: "bold", ..accent)[#d.senderName] \
        #text(size: 8pt, fill: luma(80), d.senderLines.map(entry => [#entry]).join(linebreak()))
      ]
      #v(6mm)
    ]

    // Anschrift und Kopfdaten
    #grid(
      columns: (85mm, 1fr),
      column-gutter: 8mm,
      [
        #text(size: 6.5pt, fill: luma(100))[#underline(d.senderLine)] \
        #v(1mm)
        #d.recipientLines.map(entry => [#entry]).join(linebreak())
      ],
      align(right, table(
        columns: 2, stroke: none, inset: (x: 3pt, y: 2pt), align: (left, right),
        ..d.meta.map(m => ([#m.label], [#m.value])).flatten(),
      )),
    )
    #v(if compact { 6mm } else { 10mm })

    #text(size: if compact { 12pt } else { 13pt }, weight: "bold", ..accent)[#d.title #d.number]
    #v(3mm)
    #if L != none and L.at("headerText", default: none) != none [
      #L.headerText
      #v(3mm)
    ]
    #if d.at("headerText", default: none) != none [
      #d.headerText
      #v(3mm)
    ]

    // Positionstabelle
    #let widths = (position: 8mm, description: 1fr, quantity: auto, price: auto, tax: auto, total: auto)
    #let left-aligned = ("position", "description")
    #table(
      columns: d.columns.map(c => widths.at(c.key)),
      align: (x, y) => if d.columns.at(x).key in left-aligned { left + top } else { right + top },
      inset: (x: 3pt, y: if compact { 2.5pt } else { 4pt }),
      // compact: Zeilen abwechselnd hinterlegt; classic: Gitter und hinterlegter Kopf
      fill: (x, y) => if classic and y == 0 { luma(235) } else if compact and calc.even(y) and y > 0 { luma(245) } else { none },
      stroke: (x, y) => if classic { 0.4pt + luma(140) } else { (bottom: if y == 0 { 0.8pt } else { 0.3pt + luma(200) }) },
      table.header(..d.columns.map(c => text(weight: "bold")[#c.label])),
      ..d.rows.map(row => {
        if row.kind == "text" {
          (table.cell(colspan: d.columns.len(), align: left)[#row.text],)
        } else if row.kind == "heading" {
          // a heading of level two stays with the position below it
          (table.header(level: 2, repeat: false, table.cell(colspan: d.columns.len(), align: left, inset: (top: 9pt), text(size: 1.1em, weight: "bold", ..accent)[#row.text])),)
        } else {
          row.cells.enumerate().map(((i, value)) => {
            let (more, detail) = (row.at("more", default: none), row.at("detail", default: none))
            if d.columns.at(i).key == "description" and (more != none or detail != none) {
              [#if more != none [#text(weight: "bold")[#value] \ #more] else [#value]#if detail != none [ \ #text(size: 7.5pt, fill: luma(90))[#detail]]]
            } else {
              [#value]
            }
          })
        }
      }).flatten(),
    )

    // Summenblock: zusammenhalten, solange er auf eine Seite passt; ein höherer (viele Zusatzkosten) bricht um, statt über den Rand zu laufen
    #if d.totals.len() > 0 {
      let summary = table(
        columns: (auto, auto), stroke: none, inset: (x: 3pt, y: 2.5pt), align: (left, right),
        ..d.totals.map(t => {
          if t.strong {
            (table.hline(stroke: 0.8pt), text(weight: "bold")[#t.label], text(weight: "bold")[#t.value])
          } else {
            ([#t.label], [#t.value])
          }
        }).flatten(),
      )
      v(2mm)
      layout(size => {
        let tall = measure(summary, width: size.width).height > 120mm
        block(breakable: tall, width: 100%, align(right, summary))
      })
    }

    #for note in d.notes {
      v(3mm)
      par[#note]
    }
    #if d.at("footerText", default: none) != none [
      #v(4mm)
      #d.footerText
    ]
    #if L != none and L.at("footerText", default: none) != none [
      #v(4mm)
      #L.footerText
    ]
    """#
}
