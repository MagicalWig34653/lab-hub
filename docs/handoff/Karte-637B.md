# Karte L-637B: vom Angebot zur Rechnung am echten Stack (30.12.2026)

- Neu: `pwa/e2e/invoice-order.spec.ts` (echtes Backend und Worker): Angebot → Auftrag → Lieferschein → Rechnung, je Beleg PDF; Auftrag ohne Angebot → Rechnung direkt; Stand am Auftrag „Offen“, „Geliefert“, „Abgerechnet“. Läuft mit `scripts/e2e-invoice-stack.sh`.
- Kurzschritt in `docs/ANLEITUNG-SWARM-START.md`.
- Offen (Nebenfund, nicht geändert): Auch bei „Abgerechnet“ legt „Rechnung erzeugen“ einen weiteren Entwurf über den vollen Betrag an.
