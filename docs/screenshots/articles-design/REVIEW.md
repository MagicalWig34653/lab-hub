# Entwurf: Artikelseite in LAB hub (zum Ansehen, noch nicht gebaut)

Karte 3749F9ED. Alle Daten in den Bildern sind erfunden. Gebaut wird erst nach deinem Ja.

## Was du bekommst

- Im Menü unter „Rechnungen“ steht **Artikel**, zwischen Kunden und Absenderdaten.
- **Liste mit Suche** (Name oder Artikelnummer), am Handy als Zeilen, sonst als Tabelle.
- **Anlegen und Ändern** auf einer eigenen Seite, wie bei den Kunden. **Löschen** fragt vorher nach.
- Im Angebot, Auftrag oder in der Rechnung gibt es **„Artikel einfügen“**. Du kannst mehrere nacheinander antippen, dann „Fertig“. An jedem Artikel steht, wie oft er schon im Beleg ist („2× im Beleg“).
- Fehlt ein Artikel beim Schreiben, legst du ihn **direkt im Einfügen-Fenster** an („Speichern und einfügen“). Der angefangene Beleg bleibt stehen. Wer nicht anlegen darf, bekommt „Position selbst schreiben“.
- Der Beleg bekommt eine **Kopie** von Name, Beschreibung, Preis, Einheit und Steuersatz. Änderst du den Artikel später, bleiben alte Belege gleich.
- Ein Preis mit Steuer wird beim Einfügen auf den Preis ohne Steuer umgerechnet. Das steht in der Auswahl dabei.

- Artikel sollen auch über die KI-Schnittstelle (MCP) angelegt, geändert und gelöscht werden können. Das gibt es heute noch nicht und kommt beim Bau mit; in den Bildern siehst du es nicht.

## Zwei Dinge, die sich anders anfühlen können

- Ein Artikel, der schon in einem Beleg steht, lässt sich **nicht löschen** (so arbeitet der Server heute). Die Seite bietet dann „Nicht mehr anbieten“ an.
- Anlegen, ändern und löschen dürfen nur Buchhaltung und Inhaber. Alle anderen Mitglieder sehen die Liste und können Artikel einfügen.

## Deine Entscheidung

**Soll eine spätere Übernahme aus Totals gelöschte Artikel wieder anlegen?**

- **Nein (Empfehlung):** Was du gelöscht hast, bleibt gelöscht. So ist es bei Kunden schon heute. Fehlt doch einer, legst du ihn neu an.
- Ja, wie bisher: Gelöschte Artikel kommen bei der nächsten Übernahme zurück.

## Bilder (dieser Ordner)

| Gerät | Ablauf, hell / dunkel | Leer, ladend, Fehler, hell / dunkel |
|---|---|---|
| Handy | `A-handy-hell.png` / `A-handy-dunkel.png` | `D-zustaende-handy-hell.png` / `D-zustaende-handy-dunkel.png` |
| Tablet | `B-tablet-hell.png` / `B-tablet-dunkel.png` | `E-zustaende-tablet-hell.png` / `E-zustaende-tablet-dunkel.png` |
| Rechner | `C-rechner-hell.png` / `C-rechner-dunkel.png` | `F-zustaende-rechner-hell.png` / `F-zustaende-rechner-dunkel.png` |
