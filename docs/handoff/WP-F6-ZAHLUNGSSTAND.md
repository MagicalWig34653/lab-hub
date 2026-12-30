# WP-F6 – Zahlungsstand in der Belegliste

Karte FF6C6457. In „Belege“ steht bei abgeschlossenen Rechnungen der Zahlungsstand. Entwürfe und andere Belegarten führen ihren jeweiligen Belegstatus. Die Belegliste zeigt „Noch keine Belege“ erst nach einer erfolgreichen Abfrage. Eine fehlgeschlagene Abfrage zeigt eine Fehlermeldung. Bei einem Server- oder Verbindungsfehler lässt sie sich wiederholen.

`InvoicePayments.balances` liefert den Saldo für die Belegliste, die offenen Posten und die Detailansicht. Beide Listen liefern das optionale Feld `payment_state` für finale Rechnungen mit `invoice.payment.read`. Die API benötigt keine Migration. Sobald bei positivem Restbetrag das Fälligkeitsdatum vorbei ist, steht in der Liste „Überfällig“. Bei vollständigem Ausgleich allein durch Gutschriften erscheint „Gutgeschrieben“ wie in der Detailansicht.

| Prüfung | Beleg |
| --- | --- |
| Alle fünf Zahlungsstände, die gefilterte Liste und die Anzeige bei HTTP 500 und 403 | `pwa/e2e/invoice-payment-state.spec.ts` am Wegwerf-Stack mit PostgreSQL 17 und der PWA aus dem Image. Vor der Umsetzung auf dem veröffentlichten Stand `baf989a` rot für alle fünf Stände und beide Fehlerfälle. |
| Zahlung und Rücknahme über zwei Anwendungsinstanzen, vollständige Gutschrift, Entwurf, Angebot, Leserecht und Mandantentrennung | `InvoiceOpenItemsTests` in der Swift-Suite. |
| Hell und dunkel bei 390, 820 und 1280 px, mit Daten, leer, ladend, Ladefehler und ohne Recht | `review-pictures-invoice-payment-state` im PR-Lauf. Der Stack-Test prüft zusätzlich den horizontalen Überlauf und die Barrierefreiheit mit axe. |

## Nachforderung aus der Abnahme (30.12.2026)

Die geöffnete Rechnung nimmt ihren Stand aus `payment_state` der Saldoantwort, also aus derselben Berechnung wie die Liste. Eine überfällige Rechnung heißt damit an beiden Stellen „Überfällig“, mit und ohne Teilzahlung. Der Ladefehler der Belegliste steht in Alltagssprache da.

| Prüfung | Beleg |
| --- | --- |
| Saldo und Liste nennen denselben Stand (offen, teilweise bezahlt und überfällig, bezahlt, gutgeschrieben, nicht fällig) | `InvoiceOpenItemsTests.testAKF6FF6C6457_BalanceNamesTheSameStateAsTheList` |
| Geöffnete Rechnung je Stand, Teilzahlung zurückgenommen, Meldung beim Ladefehler | `pwa/e2e/invoice-payment-state.spec.ts`; vor der Änderung am Image von `872d72f` rot („Teilweise bezahlt“ und „Offen“ statt „Überfällig“, „Interner Serverfehler.“). |
| Bilder der geöffneten überfälligen Rechnung (`belegliste-ueberfaellig-geoeffnet-*`) und des Ladefehlers, 390, 820 und 1280 px, hell und dunkel | `review-pictures-invoice-payment-state` im PR-Lauf. |
