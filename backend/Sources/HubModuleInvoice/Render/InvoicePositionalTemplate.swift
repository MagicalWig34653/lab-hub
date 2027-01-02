// Typst template for positional layouts (schema 2). Everything is placed by coordinates from `data.json` (`InvoicePositionalData`); strings are never evaluated
// as Typst source and nothing is imported. Rows grow with their text, the column header repeats on every page and rows marked `keep` stay with the next one.
// A visible change here changes the PDF bytes of new documents; finished documents keep their stored PDF.

enum InvoicePositionalTemplate {
    static let template = #"""
    #let d = json("data.json")
    #set document(title: d.title + " " + d.number, author: d.senderName, date: auto)
    #set text(font: "Roboto", lang: "de", hyphenate: false, ligatures: false, features: (calt: 0))
    #set page(margin: 0pt)

    #if d.attach {
      pdf.attach("factur-x.xml", relationship: "alternative", mime-type: "text/xml", description: "Factur-X E-Rechnung")
    }

    // Text of one element. Baselines are fixed by the layout (ascent, pitch), never by the font in use.
    #let styled(e, body) = {
      set text(font: e.family, weight: e.weight, size: e.size * 1pt, fill: rgb(e.color), tracking: e.kern * 1pt, top-edge: e.ascent * 1pt, bottom-edge: "baseline")
      set par(leading: (e.pitch - e.ascent) * 1pt, spacing: (e.pitch - e.ascent) * 1pt, linebreaks: "simple", justify: false)
      if e.underline { underline(body) } else { body }
    }
    #let sides = (left: left, center: center, right: right)
    #let set-text(e) = block(width: e.w * 1pt, align(sides.at(e.align), styled(e, e.text)))

    // Words wider than the frame are broken into pieces, so they never run into the next column.
    #let fit(e) = {
      if e.shrink {
        let width = measure(styled(e, e.text)).width.pt()
        if width > e.w { e.size = e.size * e.w / width; e.kern = e.kern * e.w / width }
        return e
      }
      let too-wide(s) = measure(styled(e, s)).width > e.w * 1pt
      let word(s) = {
        if s.len() * e.size <= e.w or not too-wide(s) { return s }
        let (out, line) = ("", "")
        for c in s.clusters() {
          if line != "" and too-wide(line + c) { out += line + "\n"; line = c } else { line += c }
        }
        out + line
      }
      e.text = e.text.split("\n").map(l => l.split(" ").map(word).join(" ", default: "")).join("\n", default: "")
      e
    }
    #let line-count(e) = if e.text == "" { 0 } else { calc.round((measure(set-text(e)).height.pt() - e.ascent) / e.pitch) + 1 }
    #let text-height(e) = { let n = line-count(e); if n == 0 { 0 } else { calc.ceil(n * e.pitch) + 2 } }

    // Splits a text after at most `lines` lines; both parts keep every word.
    #let split-text(e, lines) = {
      let units = e.text.split("\n").map(l => l.split(" ").intersperse(" ")).intersperse(("\n",)).flatten()
      let (low, high) = (0, units.len())
      while low < high {
        let mid = calc.quo(low + high + 1, 2)
        if line-count((..e, text: units.slice(0, mid).join("", default: ""))) <= lines { low = mid } else { high = mid - 1 }
      }
      let part(u) = (..e, text: u.join("", default: "").trim())
      (part(units.slice(0, low)), part(units.slice(low)))
    }

    // Row: elements placed relative to the row; texts grow downwards, followers move along.
    #let lay(row) = {
      let (growth, items, bottom) = ((:), (), row.height)
      for e in row.elements {
        let shift = if e.at("follows", default: none) != none { growth.at(e.follows, default: 0) } else { 0 }
        let (y, h) = (e.y + shift, e.h)
        if e.kind == "text" {
          e = fit(e)
          h = calc.max(h, text-height(e))
          growth.insert(e.id, shift + h - e.h)
        }
        items.push((..e, y: y, h: h))
        bottom = calc.max(bottom, y + h)
      }
      (items: items, height: bottom, keep: row.keep)
    }

    // Cuts a row that is taller than a whole page. The rest becomes a row of its own.
    #let split-row(row, room) = {
      let (head, tail, cross) = ((), (), none)
      for e in row.items {
        let content = if e.kind == "text" { line-count(e) * e.pitch } else { e.h }
        if e.y + content <= room { head.push(e) }
        else if e.kind == "text" and room - e.y >= e.pitch {
          let (a, b) = split-text(e, calc.floor((room - e.y) / e.pitch))
          head.push(a)
          cross = (end: e.y + e.h, height: text-height(b))
          tail.push((..b, y: 0, h: 0, follows: none))
        } else { tail.push((..e, follows: none)) }
      }
      let start = calc.min(..tail.map(e => e.y), row.height)
      let rest = tail.map(e => if e.y == 0 { e } else { (..e, y: if cross != none { e.y - cross.end + cross.height } else { e.y - start }) })
      (head, (height: 0, elements: rest, keep: false))
    }

    #let draw(e, dx, dy) = {
      let (x, y) = ((e.x + dx) * 1pt, (e.y + dy) * 1pt)
      if e.kind == "text" { if e.text != "" { place(top + left, dx: x, dy: y, set-text(e)) } }
      else if e.kind == "image" { place(top + left, dx: x, dy: y, box(width: e.w * 1pt, height: e.h * 1pt, align(center + horizon, image(e.file, width: e.w * 1pt, height: e.h * 1pt, fit: "contain")))) }
      else {
        let (stroke, fill) = (e.at("stroke", default: none), e.at("fill", default: none))
        let ink = if stroke != none and e.width > 0 { e.width * 1pt + rgb(stroke) } else { none }
        if e.kind == "line" {
          if ink != none {
            if e.h > e.w { place(top + left, dx: x + e.w * 0.5pt, dy: y, line(length: e.h * 1pt, angle: 90deg, stroke: ink)) }
            else { place(top + left, dx: x, dy: y + e.h * 0.5pt, line(length: e.w * 1pt, stroke: ink)) }
          }
        } else { place(top + left, dx: x, dy: y, rect(width: e.w * 1pt, height: e.h * 1pt, fill: if fill != none { rgb(fill) }, stroke: ink)) }
      }
    }

    #context {
      let sheet(i) = d.pages.at(calc.min(i, d.pages.len() - 1))
      let header = if d.at("header", default: none) != none { lay(d.header) }
      let header-height = if header != none { header.height } else { 0 }
      let queue = d.rows.map(lay)
      let finished = ()
      // The opening text pushes the table down; what does not fit on the page continues on the next one.
      let first = sheet(0)
      let (fixed, table-y, room-end) = ((), first.table.y, first.table.y + first.table.h)
      let skip-table = false
      for e in first.elements {
        if e.kind == "text" and e.push {
          e = fit(e)
          let need = text-height(e)
          if e.y + need > room-end - 60 {
            let (a, b) = split-text(e, calc.floor((room-end - e.y) / e.pitch))
            e = a
            skip-table = true
            if b.text != "" { queue.insert(0, lay((height: 0, keep: false, elements: ((..b, x: b.x - first.table.x, y: 0, h: 0, follows: none),)))) }
          } else { table-y = calc.max(table-y, table-y + need - e.h) }
        }
        fixed.push(e)
      }
      let index = 0
      while queue.len() > 0 or index < 1 {
        let s = sheet(index)
        let placed = ()
        if not (index == 0 and skip-table) {
          let top = if index == 0 { table-y } else { s.table.y }
          let bottom = s.table.y + s.table.h
          let y = top
          if header != none { placed.push((header.items, y)); y += header-height }
          let start = y
          let later = sheet(index + 1)
          let capacity = later.table.h - header-height
          while queue.len() > 0 {
            let row = queue.first()
            // rows that belong together (heading and position, totals)
            let (group, n) = (row.height, 0)
            while queue.at(n).keep and n + 1 < queue.len() { n += 1; group += queue.at(n).height }
            if group > capacity { group = if n > 0 { row.height + 60 } else { row.height } }
            if y + group > bottom {
              if row.height > capacity and bottom - y >= calc.min(120, bottom - start) {
                let (head, rest) = split-row(row, bottom - y)
                if head.any(e => e.kind == "text" and e.text != "") {
                  placed.push((head, y))
                  queue.at(0) = lay(rest)
                  break
                }
              }
              if y > start { break }
            }
            placed.push((row.items, y))
            y += row.height
            queue = queue.slice(1)
          }
        }
        finished.push((sheet: s, fixed: if index == 0 { fixed } else { s.elements }, rows: placed))
        index += 1
      }
      for (i, p) in finished.enumerate() {
        page(width: p.sheet.width * 1pt, height: p.sheet.height * 1pt, margin: 0pt, {
          for e in p.fixed {
            if e.at("trailing", default: none) != none {
              // Title and number share the space of both frames; the title shrinks if they do not fit, the number follows it.
              let (head, n) = (e, fit(e.trailing.first()))
              let (gap, end) = (head.size * 0.28, n.x + n.w)
              head.w = end - head.x - measure(styled(n, n.text)).width.pt() - gap
              head.shrink = true
              head = fit(head)
              n.x = head.x + measure(styled(head, head.text)).width.pt() + gap
              n.w = end - n.x
              draw(head, 0, 0)
              draw(n, 0, 0)
            } else { draw(if e.kind == "text" { fit(e) } else { e }, 0, 0) }
          }
          for (items, y) in p.rows { for e in items { draw(e, p.sheet.table.x, y) } }
          if d.preview { place(top + center, dy: 14pt, text(font: "Inter", size: 10pt, weight: "bold", fill: rgb("#B00020"))[ENTWURF – Vorschau, kein gültiger Beleg]) }
        })
      }
    }
    """#
}
