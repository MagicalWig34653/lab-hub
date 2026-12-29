// Renders the German concept paper (card BB3242CC) to concept.pdf. All data in the sketches is invented.
// Usage: node render.mjs <pwa/node_modules> [previewDir]
import { readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const modules = resolve(process.argv[2]);
const { chromium } = createRequire(join(modules, 'x.js'))('playwright');
const font = (family, file) =>
	`@font-face{font-family:'${family}';font-weight:100 900;src:url(data:font/woff2;base64,${readFileSync(join(modules, '@fontsource-variable', file)).toString('base64')})}`;

const css = `
${font('Inter', 'inter/files/inter-latin-wght-normal.woff2')}
${font('Park', 'national-park/files/national-park-latin-wght-normal.woff2')}
@page{size:297mm 210mm;margin:0}
*{box-sizing:border-box;margin:0;padding:0}
body{font-family:Inter;color:#14292d;font-size:12.5px;line-height:1.45;-webkit-print-color-adjust:exact}
.page{width:297mm;height:209.8mm;padding:11mm 13mm;break-after:page;position:relative;overflow:hidden}
h1{font-family:Park;font-size:30px;line-height:1.15;margin-bottom:6px}
h2{font-family:Park;font-size:22px;margin-bottom:2px}
h3{font-family:Park;font-size:15px;margin:10px 0 4px}
.lead{color:#4d6065;margin-bottom:10px;max-width:235mm}
.foot{position:absolute;bottom:5mm;left:13mm;right:13mm;display:flex;justify-content:space-between;color:#6c7f82;font-size:10px}
.row{display:flex;gap:16px;align-items:flex-start}
.check{font-size:12px;margin-top:6px;border-left:3px solid #f4822f;padding-left:8px}
.label{font-weight:600;font-size:12px;margin-bottom:4px}
ul{padding-left:18px}li{margin-bottom:3px}
table{border-collapse:collapse;width:100%;font-size:11.5px}
td,th{border-bottom:1px solid #d5dedf;padding:4px 8px 4px 0;text-align:left;vertical-align:top}
.steps{display:flex;gap:8px;margin:8px 0 14px}
.step{flex:1;border:1px solid #c5d0d2;border-radius:12px;padding:10px;background:#fafcfc}
.step b{display:block;font-family:Park;font-size:15px}
.step.new{border:2px solid #f4822f}
.tag{display:inline-block;background:#f4822f;color:#241003;border-radius:6px;padding:0 6px;font-size:10.5px;font-weight:600}
.box{border:1px solid #c5d0d2;border-radius:12px;padding:12px 14px;background:#fafcfc}

/* sketches, colours of the app */
.ui{--bg:#e6eded;--card:#fafcfc;--fg:#14292d;--mut:#4d6065;--line:#14292d24;--field:#6c7f82;--side:#f7fafa;--err:#a8123a;--soft:#f4822f2b;--ink:#a03f00;
	color:var(--fg);background:var(--bg);border:1.5px solid #8b9a9d;font-size:11px;overflow:hidden}
.ui.dark{--bg:#0d1315;--card:#182225;--fg:#e9f4f4;--mut:#a3b7bb;--line:#ffffff24;--field:#6b7f84;--side:#182225;--err:#ff9aa8;--soft:#ff9a4f30;--ink:#ffb07a}
.desk{display:flex;border-radius:10px}
.side{width:144px;background:var(--side);border-right:1px solid var(--line);padding:9px 6px;flex:none}
.side .brand{font-weight:700;font-size:12px;margin:0 6px 10px}
.side .grp{font-size:8.5px;letter-spacing:.06em;color:var(--mut);margin:8px 6px 3px;font-weight:600}
.side .nav{padding:4px 6px;border-radius:6px;color:var(--mut);white-space:nowrap}
.side .on{background:var(--soft);color:var(--ink);font-weight:600}
.main{flex:1;padding:12px 16px;min-width:0}
.phone{width:236px;border-radius:24px;flex:none}
.phone .bar{display:flex;justify-content:space-between;padding:9px 12px;border-bottom:1px solid var(--line);font-weight:600}
.phone .main{padding:10px}
.ttl{font-family:Park;font-size:19px;font-weight:700;line-height:1.2}
.sub{color:var(--mut);margin-bottom:8px}
.head{display:flex;justify-content:space-between;align-items:flex-start;gap:8px}
.panel{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:10px 12px;margin-bottom:8px}
.pt{font-family:Park;font-weight:700;font-size:13px;margin-bottom:6px}
.f{margin-bottom:6px;flex:1;min-width:0}
.f span{display:block;font-weight:600;font-size:10px;margin-bottom:2px}
.f div{border:1px solid var(--field);border-radius:7px;padding:4px 8px;min-height:24px;background:var(--card);white-space:nowrap;overflow:hidden}
.f.bad div{border:2px solid var(--err)}
.f em{display:block;font-style:normal;color:var(--err);font-size:10px;margin-top:2px}
.f small{display:block;color:var(--mut);font-size:9.5px;margin-top:2px}
.cols{display:flex;gap:8px}
.btn{display:inline-block;background:#f4822f;color:#241003;font-weight:600;border-radius:8px;padding:5px 11px;white-space:nowrap}
.ui.dark .btn{background:#ff9a4f}
.btn.ghost,.ui.dark .btn.ghost{background:var(--card);color:var(--fg);border:1px solid var(--line)}
.btn.danger,.ui.dark .btn.danger{background:var(--card);color:var(--err);border:1px solid var(--err)}
.phone .btn{display:block;text-align:center;padding:9px;margin-top:6px}
.warn{background:#ffe15c;color:#3b3100;border-radius:9px;padding:7px 10px;margin-bottom:8px}
.fail{border:2px solid var(--err);border-radius:9px;padding:7px 10px;margin-bottom:8px;background:var(--card)}
.fail b{color:var(--err)}
.li{display:flex;justify-content:space-between;gap:8px;padding:7px 0;border-bottom:1px solid var(--line)}
.li:last-child{border:0}
.mut{color:var(--mut)}
.sk{height:11px;border-radius:5px;background:var(--line);margin:9px 0}
.seg{display:inline-flex;border:1px solid var(--line);border-radius:8px;overflow:hidden;margin-bottom:8px}
.seg i{font-style:normal;padding:4px 12px;background:var(--card)}
.seg i.on{background:var(--soft);color:var(--ink);font-weight:600}
.tablet{border:8px solid #26383c;border-radius:22px}
.sheetwrap{background:#0005;margin:-10px;padding:34px 0 0}
.sheet{background:var(--bg);border-radius:16px 16px 0 0;padding:10px}
.sheet .sh{display:flex;justify-content:space-between;font-weight:600;margin-bottom:8px}
.gap{display:flex;justify-content:space-between;align-items:center;gap:8px;border-top:1px solid var(--line);padding:6px 0}
.gap .btn,.phone .gap .btn{display:inline-block;margin:0;padding:6px 9px}
.pick{border:1px solid var(--field);border-radius:10px;background:var(--card);padding:4px 10px;margin-bottom:6px}
.pick div{padding:4px 0}.pick .g{font-size:9px;font-weight:600;color:var(--mut);letter-spacing:.06em}
.dialog{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:12px;box-shadow:0 10px 30px -10px #0006}
`;

const side = (on) => `<div class="side"><div class="brand">LAB hub</div><div class="nav">Start</div><div class="grp">RECHNUNGEN</div>${['Belege', 'Fremdaufträge', 'Kunden', 'Absenderdaten', 'Belegtypen und Serien']
	.map((n) => `<div class="nav${n === on ? ' on' : ''}">${n}</div>`)
	.join('')}<div class="grp">EINSTELLUNGEN ›</div></div>`;
const desk = (on, body, { w = 640, h = 420, dark = false } = {}) => `<div class="ui desk${dark ? ' dark' : ''}" style="width:${w}px;height:${h}px">${side(on)}<div class="main">${body}</div></div>`;
const phone = (title, body, { h = 560, dark = false } = {}) => `<div class="ui phone${dark ? ' dark' : ''}" style="height:${h}px"><div class="bar"><span>☰</span><span>${title}</span><span>◯</span></div><div class="main">${body}</div></div>`;
const col = (label, sketch, check) => `<div style="max-width:${sketch.includes('ui phone') ? '236px' : '660px'}"><div class="label">${label}</div>${sketch}<div class="check"><b>Hier prüfen:</b> ${check}</div></div>`;
const f = (label, value = '', { err, help } = {}) => `<div class="f${err ? ' bad' : ''}"><span>${label}</span><div>${value || '&nbsp;'}</div>${err ? `<em>${err}</em>` : ''}${help ? `<small>${help}</small>` : ''}</div>`;
const cols = (...x) => `<div class="cols">${x.join('')}</div>`;
const panel = (title, body) => `<div class="panel">${title ? `<div class="pt">${title}</div>` : ''}${body}</div>`;
const head = (title, sub, action = '') => `<div class="head"><div><div class="ttl">${title}</div><div class="sub">${sub}</div></div>${action}</div>`;
const btn = (text, kind = '') => `<span class="btn ${kind}">${text}</span>`;

const senderDesk = (o) =>
	desk(
		'Absenderdaten',
		`${head('Absenderdaten', 'So steht deine Firma auf Angeboten und Rechnungen.')}
<div class="warn"><b>Für eine vollständige Rechnung fehlt noch:</b> Steuernummer oder USt-IdNr.</div>
<div class="cols"><div style="flex:1">${panel('Firma', f('Name *', 'Werbetechnik Robin Beispiel') + f('Straße und Hausnummer', 'Beispielweg 4') + cols(f('PLZ', '50667'), f('Ort', 'Köln')) + f('Land', 'Deutschland ▾'))}
${panel('Steuer', f('Steuernummer') + f('USt-IdNr.', '', { help: 'z. B. DE123456789' }))}</div>
<div style="flex:1">${panel('Kontakt', f('E-Mail', 'post@beispiel.example') + f('Telefon', '0221 1234567') + f('Website', 'beispiel.example'))}
<div class="panel mut">▸ Weitere Angaben (Währung, Kürzel)</div></div>
<div style="flex:1">${panel('Bankverbindung', f('Bank', 'Beispielbank') + f('IBAN', 'DE89 3704 0044 0532 0130 00') + f('BIC', 'COBADEFFXXX'))}${btn('Speichern')}</div></div>`,
		{ h: 520, w: 1025, ...o }
	);

const list = [
	['Muster GmbH', 'Bonn', 'buchhaltung@muster.example'],
	['Bäckerei Sonnenschein', 'Köln', 'info@sonnenschein.example'],
	['Kim Beispiel', 'Leverkusen', 'kim@beispiel.example'],
	['Sportverein Beispielstadt e. V.', 'Brühl', 'vorstand@sv.example']
];
const listDesk = (o) =>
	desk(
		'Kunden',
		`${head('Kunden', 'Für wen du Angebote und Rechnungen schreibst.', btn('Neuer Kunde'))}
<div class="f" style="max-width:260px"><div class="mut">Name, E-Mail, USt-IdNr. …</div></div>
${panel('', `<table><tr><th>Name</th><th>Ort</th><th>E-Mail</th><th></th></tr>${list.map(([n, c, m]) => `<tr><td><b>${n}</b></td><td>${c}</td><td>${m}</td><td>${btn('Bearbeiten', 'ghost')}</td></tr>`).join('')}</table>`)}`,
		o
	);

const customerForm = panel(
	'',
	`<div class="seg"><i class="on">Firma</i><i>Person</i></div>
${f('Firmenname *', 'Muster GmbH')}${f('Straße und Hausnummer', 'Musterstraße 12')}${cols(f('PLZ', '53111'), f('Ort', 'Bonn'))}${f('Land', 'Deutschland ▾')}
${f('E-Mail', 'buchhaltung@muster', { err: 'Bitte eine vollständige Adresse eingeben, z. B. name@firma.de.' })}${f('USt-IdNr.', 'DE123456789')}${f('Notiz (nur für dich)')}
${btn('Speichern')} ${btn('Abbrechen', 'ghost')}`
);

const customerFields = ({ name = 'Muster GmbH', mail = 'buchhaltung@muster', err = true } = {}) =>
	`<div class="seg"><i class="on">Firma</i><i>Person</i></div>${f('Firmenname *', name)}${f('Straße und Hausnummer', 'Musterstraße 12')}${cols(f('PLZ', '53111'), f('Ort', 'Bonn'))}${f('Land', 'Deutschland ▾')}${f('E-Mail', mail, err ? { err: 'Bitte vollständig, z. B. name@firma.de.' } : {})}${f('USt-IdNr.', 'DE123456789')}${f('Notiz (nur für dich)')}`;
const formPhone = (title, body, o = {}) => phone('Kunden', `<div class="ttl">${title}</div><div class="sub">Diese Angaben stehen auf dem Beleg.</div>${body}`, { h: 610, ...o });
const loadError = `<div class="fail"><b>Die Kunden konnten nicht geladen werden.</b><br>Es ist nichts verloren. Prüfe die Verbindung und versuche es erneut.</div>`;
const smallDesk = (label, sketch, check, zoom = 0.74) => `<div style="width:500px"><div class="label">${label}</div><div style="zoom:${zoom}">${sketch}</div><div class="check"><b>Hier prüfen:</b> ${check}</div></div>`;
const tabletDesk = (on, body) => desk(on, body, { w: 680, h: 535 }).replace('ui desk', 'ui desk tablet');

const menu = (groups, on) => `<div class="side"><div class="brand">LAB hub</div><div class="nav">Start</div>${groups.map(([g, items]) => `${g ? `<div class="grp">${g}</div>` : ''}${items.map((n) => `<div class="nav${on.includes(n) ? ' on' : ''}">${n}</div>`).join('')}`).join('')}</div>`;
const mini = (side, body) => `<div style="zoom:.62"><div class="ui desk" style="width:520px;height:340px">${side}<div class="main">${body}</div></div></div>`;
const variant = (title, sketch, pro, con) => `<div style="width:322px"><div class="label">${title}</div>${sketch}<div class="box" style="margin-top:8px"><b>Dafür:</b><ul>${pro.map((x) => `<li>${x}</li>`).join('')}</ul><b>Dagegen:</b><ul>${con.map((x) => `<li>${x}</li>`).join('')}</ul></div></div>`;
const variantPage = `<h2>Drei Varianten</h2><p class="lead">Die Felder sind in allen drei gleich. Unterschied ist, wo man sie findet. Die folgenden Seiten zeigen Variante A.</p>
<div class="row" style="gap:20px">
${variant('A · Zwei Seiten unter „Rechnungen“ (Empfehlung)', mini(menu([['RECHNUNGEN', ['Belege', 'Fremdaufträge', 'Kunden', 'Absenderdaten', 'Belegtypen und Serien']]], ['Kunden', 'Absenderdaten']), head('Kunden', 'Liste mit Suche', btn('Neuer Kunde')) + panel('', list.slice(0, 3).map(([n, c]) => `<div class="li"><b>${n}</b><span class="mut">${c}</span></div>`).join(''))), ['Alles für die Rechnung steht beisammen.', 'Kurzer Weg beim ersten Mal.'], ['Braucht später eine andere Heimat, falls auch Lieferanten hier gepflegt werden.'])}
${variant('B · „Kontakte“ für alles, Absender in den Einstellungen', mini(menu([['', ['Kontakte']], ['RECHNUNGEN', ['Belege', 'Fremdaufträge', 'Belegtypen und Serien']], ['EINSTELLUNGEN', ['Profil', 'Absenderdaten']]], ['Kontakte']), head('Kontakte', 'Kunden, Lieferanten, Absender', btn('Neuer Kontakt')) + '<div class="seg"><i class="on">Kunden</i><i>Lieferanten</i><i>Alle</i></div>' + panel('', list.slice(0, 3).map(([n, c]) => `<div class="li"><b>${n}</b><span class="mut">${c}</span></div>`).join(''))), ['Eine Adressliste auch für Dokumente.'], ['Mehr Auswahl beim Anlegen.', 'Absenderdaten sind weiter vom Beleg entfernt.'])}
${variant('C · Keine eigenen Seiten, Eingabe im Beleg', mini(menu([['RECHNUNGEN', ['Belege', 'Fremdaufträge', 'Belegtypen und Serien']]], ['Belege']), head('Neuer Auftrag', '&nbsp;') + `<div class="dialog" style="max-width:300px"><div class="pt">Neuer Kunde</div>${f('Firmenname *')}${f('Straße und Hausnummer')}${cols(f('PLZ'), f('Ort'))}${btn('Speichern')} ${btn('Abbrechen', 'ghost')}</div>`), ['Am wenigsten zu bauen.'], ['Kunden lassen sich nirgends ansehen, suchen oder löschen.', 'Absenderdaten brauchen trotzdem einen Ort.'])}
</div>`;

const pages = [
	// 1
	`<h1>Kunden und Absenderdaten: so bauen?</h1>
<p class="lead">Heute kann niemand allein über die Oberfläche eine Rechnung abschließen, weil sich weder Kunden noch die eigenen Firmendaten eintragen lassen. Zwei neue Seiten im Menü „Rechnungen“ schließen diese Lücke. Alle Namen und Zahlen in den Skizzen sind erfunden.</p>
<h3>Der Weg zur fertigen Rechnung</h3>
<div class="steps">
<div class="step new"><span class="tag">neu</span><b>1. Absenderdaten</b>Einmal eintragen: Firma, Steuer, Bank.</div>
<div class="step"><b>2. Belegtypen</b>Einmal: „Standardsatz anlegen“ (ein Klick). Ohne ihn geht kein Auftrag.</div>
<div class="step new"><span class="tag">neu</span><b>3. Kunde anlegen</b>Firma oder Person, auch direkt aus dem Beleg.</div>
<div class="step"><b>4. Auftrag</b>„Neuer Auftrag“ oder „Neues Angebot“, Positionen, abschließen.</div>
<div class="step"><b>5. Umwandeln</b>Am fertigen Auftrag: „Rechnung“.</div>
<div class="step"><b>6. Abschließen</b>Die Rechnung bekommt Nummer und PDF.</div>
</div>
<div class="box" style="border:2px solid #f4822f"><b>Vor deiner Entscheidung wichtig: Mit diesen zwei Seiten entsteht noch keine E-Rechnung.</b> Ohne Fälligkeitsdatum gibt es keine, und die Oberfläche setzt keines. Ein vorhandener Schalter „Nur abschließen, wenn eine E-Rechnung möglich ist“ würde heute jede Rechnung mit offenem Betrag sperren; die neue Seite bietet ihn deshalb nicht an. Bis 31.12.2027 darf, wer höchstens 800.000 € Vorjahresumsatz hat, noch normale Rechnungen schreiben, größere Betriebe ab 1.1.2027 nicht mehr (Stand laut Projektunterlage, nicht neu geprüft). Fälligkeit und E-Rechnung sind eine eigene Aufgabe.</div>
<div class="row" style="margin-top:12px">
<div class="box" style="flex:1"><h3 style="margin-top:0">Frage 1: So bauen?</h3><ul>
<li><b>Ja, wie hier gezeigt (Empfehlung).</b> Variante A: zwei Seiten unter „Rechnungen“.</li>
<li>Ja, aber Variante B: „Kontakte“ für alles, Absenderdaten in den Einstellungen.</li>
<li>Ja, aber Variante C: Eingabe direkt im Beleg. Die drei Varianten stehen auf Seite 2.</li>
<li>Nein, anders (bitte kurz sagen, was).</li></ul></div>
<div class="box" style="flex:1"><h3 style="margin-top:0">Frage 2: Rechnung trotz Lücken abschließen?</h3>
<p style="margin-bottom:5px">Fehlt zum Beispiel die Steuernummer oder die Anschrift des Kunden, lässt sich die Rechnung nach dem Abschließen nicht mehr ändern.</p><ul>
<li><b>Nachfragen, dann erlauben (Empfehlung).</b> Die Liste der Lücken erscheint, du entscheidest.</li>
<li>Sperren, bis alles eingetragen ist.</li></ul></div></div>`,
	variantPage,
	// 2
	`<h2>Absenderdaten am Rechner</h2><p class="lead">Eine Seite, ein Formular, ein Knopf. Nur der Name ist Pflicht. Was für eine vollständige Rechnung noch fehlt, steht oben in Gelb.</p>
<div style="zoom:.89">${col('Rechner · Rechnungen → Absenderdaten', senderDesk(), 'Fehlt ein Feld, das auf deiner Rechnung stehen muss?').replace('max-width:660px', 'max-width:1025px')}</div>
<div class="box" style="margin-top:6px;padding:6px 12px"><ul>
<li>Nach dem Speichern: „Gespeichert.“ mit Link „Zu den Belegen“. Wer die Seite verlässt, ohne zu speichern, wird gefragt.</li>
<li>Änderungen gelten ab der nächsten abgeschlossenen Rechnung. Fertige bleiben, wie sie sind.</li>
<li>Speichern behält, was die Seite nicht zeigt: Zahlungsziel, Fußtext, Warntage für Fremdaufträge (heute 3) und die E-Rechnung-Pflicht. Nichts davon fällt auf den Standard zurück.</li>
<li>„Weitere Angaben“: Währung (Euro), Kürzel für Nummern. Ist die E-Rechnung-Pflicht von früher eingeschaltet, erscheint oben der Hinweis, dass sie jede Rechnung sperrt, mit Knopf „Pflicht ausschalten“.</li></ul></div>`,
	// 3
	`<h2>Absenderdaten am Handy: erster Aufruf und Fehler</h2><p class="lead">Gleiche Felder untereinander.</p>
<div class="row" style="gap:20px">
${col('Handy · noch nichts eingetragen', phone('Absenderdaten', `<div class="ttl">Absenderdaten</div><div class="sub">Noch nichts eingetragen. Ohne diese Angaben kannst du keine Rechnung abschließen.</div>${panel('Firma', f('Name *') + f('Straße und Hausnummer') + cols(f('PLZ'), f('Ort')) + f('Land', 'Deutschland ▾'))}${panel('Steuer', f('Steuernummer'))}<div class="mut">… Kontakt, Bankverbindung</div>${btn('Speichern')}`), 'Ist klar, warum man hier etwas eintragen soll?')}
${col('Handy · Eingabefehler', phone('Absenderdaten', `<div class="fail"><b>Nicht gespeichert.</b> Bitte zwei Felder prüfen.</div>${panel('Firma', f('Name *', '', { err: 'Bitte trage den Namen deiner Firma ein.' }))}${panel('Bankverbindung', f('Bank', 'Beispielbank') + f('IBAN', 'DE89 3704 0044 0532 0130 01', { err: 'Diese IBAN stimmt nicht. Bitte auf Zahlendreher prüfen.' }) + f('BIC', 'COBADEFFXXX'))}${btn('Speichern')}`), 'Stehen die Fehler verständlich direkt am Feld?')}
${col('Handy · keine Verbindung beim Laden', phone('Absenderdaten', `<div class="ttl">Absenderdaten</div><div class="sub">&nbsp;</div><div class="fail"><b>Die Absenderdaten konnten nicht geladen werden.</b><br>Es ist nichts verloren. Prüfe die Verbindung und versuche es erneut.</div>${btn('Erneut versuchen')}`), 'Reicht das als Erklärung?')}
${col('Handy · Absenderdaten, dunkel', phone('Absenderdaten', `<div class="warn">Es fehlt noch: Steuernummer oder USt-IdNr.</div>${panel('Firma', f('Name *', 'Werbetechnik Robin Beispiel') + f('Straße und Hausnummer', 'Beispielweg 4') + cols(f('PLZ', '50667'), f('Ort', 'Köln')))}${panel('Bankverbindung', f('IBAN', 'DE89 3704 0044 0532 0130 00'))}${btn('Speichern')}`, { h: 450, dark: true }), 'Auch dunkel gut lesbar?')}
</div>`,
	// 5
	`<h2>Kunden am Rechner</h2><p class="lead">Eine Liste mit Suche, sortiert nach Name. „Neuer Kunde“ und „Bearbeiten“ öffnen dasselbe Formular. Die Steuerberatung sieht die Liste, kann aber nichts ändern.</p>
<div class="row" style="gap:22px">
${smallDesk('Rechner · Liste', listDesk({ w: 660, h: 340 }), 'Reichen Name, Ort und E-Mail?')}
${smallDesk('Rechner · Liste, dunkel', listDesk({ dark: true, w: 660, h: 340 }), 'Auch dunkel gut lesbar?')}
</div><div class="row" style="gap:22px;margin-top:10px">
${smallDesk('Rechner · noch keine Kunden', desk('Kunden', `${head('Kunden', 'Für wen du Angebote und Rechnungen schreibst.')}${panel('Noch keine Kunden', `<div class="mut" style="margin-bottom:8px">Lege deinen ersten Kunden an. Danach kannst du ein Angebot oder einen Auftrag schreiben.</div>${btn('Ersten Kunden anlegen')}`)}`, { w: 660, h: 270 }), 'Ist der nächste Schritt klar?')}
${smallDesk('Rechner · Laden fehlgeschlagen', desk('Kunden', `${head('Kunden', 'Für wen du Angebote und Rechnungen schreibst.')}${loadError}${btn('Erneut versuchen')}`, { w: 660, h: 270 }), 'Reicht das als Erklärung?')}
</div>`,
	// 6
	`<h2>Kunden am Handy</h2><p class="lead">Aus jeder Tabellenzeile wird ein antippbarer Eintrag. Antippen öffnet „Kunde bearbeiten“.</p>
<div class="row" style="gap:14px;zoom:.83">
${col('Handy · noch keine Kunden', phone('Kunden', `<div class="ttl">Kunden</div><div class="sub">Für wen du Angebote und Rechnungen schreibst.</div>${panel('Noch keine Kunden', '<span class="mut">Lege deinen ersten Kunden an. Danach kannst du ein Angebot oder einen Auftrag schreiben.</span>' + btn('Ersten Kunden anlegen'))}`, { h: 440 }), 'Ist der nächste Schritt klar?')}
${col('Handy · Liste', phone('Kunden', `<div class="ttl">Kunden</div>${btn('Neuer Kunde')}<div class="f" style="margin-top:8px"><div class="mut">Name, E-Mail, USt-IdNr. …</div></div>${panel('', list.map(([n, c]) => `<div class="li"><div><b>${n}</b><div class="mut">${c}</div></div><span class="mut">›</span></div>`).join(''))}`, { h: 440 }), 'Gut lesbar und antippbar?')}
${col('Handy · Suche ohne Treffer', phone('Kunden', `<div class="ttl">Kunden</div>${btn('Neuer Kunde')}<div class="f" style="margin-top:8px"><div>Meier</div></div>${panel('', 'Kein Kunde passt zu „Meier“.' + btn('Suche leeren', 'ghost'))}`, { h: 440 }), 'Kommt man leicht zurück?')}
${col('Handy · lädt', phone('Kunden', `<div class="ttl">Kunden</div><div class="sk" style="height:30px"></div>${panel('', '<div class="sk" style="width:70%"></div><div class="sk" style="width:40%"></div>'.repeat(4))}`, { h: 440 }), 'Platzhalter statt Ladetext.')}
${col('Handy · Laden fehlgeschlagen', phone('Kunden', `<div class="ttl">Kunden</div><div class="sub">&nbsp;</div>${loadError}${btn('Erneut versuchen')}`, { h: 440 }), 'Weiß man, was zu tun ist?')}
</div>`,
	// 7
	`<h2>Kunde anlegen, bearbeiten, löschen am Handy</h2><p class="lead">Pflicht ist nur der Name (bei „Person“ Vor- und Nachname). Ein gelöschter Kunde lässt sich in der Oberfläche nicht zurückholen; das sagt die Rückfrage.</p>
<div class="row" style="gap:20px;zoom:.9">
${col('Handy · Neuer Kunde, Fehler bei der E-Mail', formPhone('Neuer Kunde', `${customerFields()}${btn('Speichern')}${btn('Abbrechen', 'ghost')}`), 'Fehlt ein Feld, das du immer notierst?')}
${col('Handy · Neuer Kunde, dunkel', formPhone('Neuer Kunde', `${customerFields({ mail: 'buchhaltung@muster.example', err: false })}${btn('Speichern')}${btn('Abbrechen', 'ghost')}`, { dark: true }), 'Auch dunkel gut lesbar?')}
${col('Handy · Kunde bearbeiten, unten „Kunde löschen“', formPhone('Muster GmbH', `${customerFields({ mail: 'buchhaltung@muster.example', err: false })}${btn('Speichern')}<div style="margin-top:14px">${btn('Kunde löschen', 'danger')}</div>`), 'Ist Löschen weit genug von Speichern weg?')}
${col('Handy · Rückfrage vor dem Löschen', phone('Kunden', `<div class="ttl">Muster GmbH</div><div class="sub">Kunde bearbeiten</div><div class="dialog"><div class="pt">Muster GmbH endgültig löschen?</div><b>Das lässt sich nicht rückgängig machen.</b><p style="margin-top:6px">Fertige Belege bleiben unverändert. Offene Entwürfe für diesen Kunden brauchen danach einen anderen Kunden.</p>${btn('Abbrechen')}${btn('Endgültig löschen', 'danger')}</div>`, { h: 610 }), 'Ist die Folge klar genug?')}
</div>`,
	// 8
	`<h2>Anschluss an den Beleg</h2><p class="lead">Man verlässt den Beleg nie: Kunde und Absenderdaten öffnen sich als Blatt darüber, mit demselben Formular wie auf der Seite. Schließen führt zum Beleg zurück, alle Eingaben stehen noch da. Steht im Blatt schon etwas, fragt „Abbrechen“ vorher nach.</p>
<div class="row" style="gap:20px">
${col('Handy · Kunde wählen (auch wenn es schon Kunden gibt)', phone('Belege', `<div class="ttl">Neuer Auftrag</div><div class="sub">Entwurf</div>${f('Kunde', 'Auswählen ▾')}<div class="pick"><div class="g">KUNDEN</div><div>Bäckerei Sonnenschein</div><div>Muster GmbH</div><div class="g">WEITERE KONTAKTE</div><div>Papierhaus Beispiel KG</div></div>${btn('+ Neuer Kunde', 'ghost')}<p class="mut" style="margin-top:8px">„Weitere Kontakte“ stammen z. B. aus Dokumenten. Wählst du einen und speicherst, gilt er als Kunde. Nichts wird doppelt angelegt.</p>`, { h: 540 }), 'Findest du hier jeden, den du suchst?')}
${col('Handy · „+ Neuer Kunde“: Blatt über dem Beleg', phone('Belege', `<div class="sheetwrap"><div class="sheet"><div class="sh"><span>Neuer Kunde</span><span>Abbrechen</span></div>${customerFields({ name: 'Kim Beispiel GmbH', mail: '', err: false })}${btn('Speichern und auswählen')}</div></div>`, { h: 540 }), 'Ist klar, dass der Beleg darunter bleibt?')}
${col('Handy · Frage 2: Rechnung mit Lücken', phone('Belege', `<div class="ttl">Rechnung</div><div class="sub">Entwurf · Muster GmbH</div><div class="dialog"><div class="pt">Auf der Rechnung fehlt noch etwas</div><div class="gap"><span>Deine Steuernummer oder USt-IdNr.</span>${btn('Eintragen')}</div><div class="gap"><span>Anschrift von Muster GmbH</span>${btn('Eintragen')}</div><p style="margin-top:6px">„Eintragen“ öffnet das passende Blatt. Nach dem Speichern bist du wieder hier, die Zeile ist abgehakt; ist alles da, steht dort „Abschließen“. Nach dem Abschließen ist nichts mehr änderbar.</p>${btn('Trotzdem abschließen', 'ghost')}${btn('Abbrechen', 'ghost')}</div>`, { h: 540 }), 'So nachfragen, oder lieber sperren?')}
${col('Handy · Entwurf ohne Absenderdaten', phone('Belege', `<div class="warn">Zum Abschließen fehlen deine Absenderdaten.</div>${btn('Absenderdaten eintragen', 'ghost')}<div class="ttl" style="margin-top:10px">Rechnung</div><div class="sub">Entwurf · Muster GmbH</div>${panel('', '<div class="li"><span>Flyer A5, 500 Stück</span><b>120,00 €</b></div><div class="li"><span>Steuer 19 %</span><span>22,80 €</span></div><div class="li"><b>Brutto</b><b>142,80 €</b></div>')}<span class="btn" style="opacity:.45">Abschließen</span>`, { h: 540 }), 'Findet man den Weg ohne Hilfe?')}
</div>`,
	// 9
	`<h2>Rechner und Tablet: leer, Formular, Seitenleiste</h2><p class="lead">Am Tablet wie am Rechner, die Seitenleiste lässt sich mit ☰ ausblenden, Formulare sind zweispaltig.</p>
<div class="row" style="gap:22px">
${smallDesk('Tablet · Neuer Kunde', tabletDesk('Kunden', `${head('☰ Neuer Kunde', 'Diese Angaben stehen auf dem Beleg.')}${panel('', `<div class="seg"><i class="on">Firma</i><i>Person</i></div>${f('Firmenname *')}${cols(f('Straße und Hausnummer'), f('E-Mail'))}${cols(f('PLZ'), f('Ort'))}${cols(f('Land', 'Deutschland ▾'), f('USt-IdNr.'))}${f('Notiz (nur für dich)')}${btn('Speichern')} ${btn('Abbrechen', 'ghost')}`)}`), 'Passt das Formular in die Breite?', 0.71)}
${smallDesk('Tablet · Absenderdaten, noch leer', tabletDesk('Absenderdaten', `${head('☰ Absenderdaten', 'Noch nichts eingetragen. Ohne diese Angaben kannst du keine Rechnung abschließen.')}<div class="cols"><div style="flex:1">${panel('Firma', f('Name *') + f('Straße und Hausnummer') + cols(f('PLZ'), f('Ort')) + f('Land', 'Deutschland ▾'))}${panel('Steuer', f('Steuernummer') + f('USt-IdNr.'))}</div><div style="flex:1">${panel('Kontakt', f('E-Mail') + f('Telefon') + f('Website'))}${panel('Bankverbindung', f('Bank') + f('IBAN') + f('BIC'))}${btn('Speichern')}</div></div>`), 'Ist klar, womit man anfängt?', 0.71)}
</div><div class="row" style="gap:22px;margin-top:8px">
${smallDesk('Rechner · Absenderdaten, noch leer, dunkel', desk('Absenderdaten', `${head('Absenderdaten', 'Noch nichts eingetragen. Darunter folgen dieselben Felder wie am Tablet.')}<div class="cols"><div style="flex:1">${panel('Firma', f('Name *') + f('Ort'))}</div><div style="flex:1">${panel('Bankverbindung', f('IBAN'))}${btn('Speichern')}</div></div>`, { w: 660, h: 232, dark: true }), 'Auch dunkel gut lesbar?')}
<div class="box" style="width:500px;margin-top:18px"><h3 style="margin-top:0">Kunden: kein doppeltes Anlegen</h3><ul>
<li>Heißt ein vorhandener Kontakt ohne Kundenmerkmal genauso, bietet „Neuer Kunde“ beim Namen an: „Diesen Kontakt als Kunden übernehmen“.</li>
<li>Gibt es schon einen Kunden mit derselben USt-IdNr., erscheint nach dem Speichern ein Hinweis mit Link. Nichts wird automatisch zusammengelegt.</li>
<li>Angaben, die die Seite nicht zeigt (weitere Anschriften, Bankdaten), bleiben beim Speichern erhalten.</li></ul></div></div>`,
	// 10
	`<h2>Felder, Rechte, Zustände, was nicht dabei ist</h2>
<div class="row" style="gap:22px;font-size:11px;margin-top:4px"><div style="width:300px"><h3>Kunde</h3><table><tr><th>Feld</th><th>Pflicht</th><th>Wofür</th></tr>
<tr><td>Firma oder Person</td><td>ja</td><td>Art der Anrede und Namensfelder</td></tr>
<tr><td>Firmenname bzw. Vor- und Nachname</td><td>ja</td><td>Empfänger auf dem Beleg</td></tr>
<tr><td>Straße, PLZ, Ort, Land</td><td>nein</td><td>für eine vollständige Rechnung nötig</td></tr>
<tr><td>E-Mail</td><td>nein</td><td>steht in der Kundenliste, für Versand</td></tr>
<tr><td>USt-IdNr.</td><td>nein</td><td>Geschäftskunden, v. a. im Ausland</td></tr>
<tr><td>Notiz</td><td>nein</td><td>nur intern</td></tr></table>
<h3>Absenderdaten</h3><table><tr><th>Block</th><th>Felder</th></tr>
<tr><td>Firma</td><td>Name (Pflicht), Straße, PLZ, Ort, Land</td></tr>
<tr><td>Steuer</td><td>Steuernummer, USt-IdNr.</td></tr>
<tr><td>Kontakt</td><td>E-Mail, Telefon, Website</td></tr>
<tr><td>Bankverbindung</td><td>Bank, IBAN, BIC</td></tr>
<tr><td>Weitere Angaben</td><td>Währung, Kürzel</td></tr></table></div>
<div style="width:330px"><h3>Wer darf was</h3><table><tr><th>Rolle</th><th>Kunden</th><th>Absenderdaten</th></tr>
<tr><td>Inhaber, Buchhaltung</td><td>anlegen, ändern, löschen</td><td>ändern</td></tr>
<tr><td>Mitglied</td><td>anlegen, ändern</td><td>ansehen</td></tr>
<tr><td>Steuerberatung</td><td>ansehen</td><td>ansehen</td></tr></table>
<p class="mut" style="margin-top:4px">Abschließen dürfen wie bisher Inhaber und Buchhaltung. Ohne Recht fehlt der Menüpunkt; wer die Adresse direkt öffnet, liest „Dafür fehlt dir die Berechtigung. Die Inhaberin oder der Inhaber kann sie vergeben.“ Wer die Absenderdaten nur ansehen darf, liest im Beleg statt „Eintragen“, wen man fragen muss. Nur ansehen: Felder gesperrt, kein Speichern-Knopf, ein Satz erklärt warum.</p>
<h3>Zustände beider Seiten</h3><table>
<tr><td>Lädt</td><td>Platzhalter in Form der Seite</td></tr>
<tr><td>Laden fehlgeschlagen</td><td>Erklärung und „Erneut versuchen“</td></tr>
<tr><td>Speichern fehlgeschlagen</td><td>Meldung oben, alle Eingaben bleiben stehen</td></tr>
<tr><td>Feld ungültig</td><td>Text direkt am Feld, Seite springt dorthin</td></tr>
<tr><td>Kunde inzwischen weg</td><td>„Dieser Kunde wurde gelöscht oder zusammengelegt.“ mit Weg zur Liste</td></tr></table></div>
<div style="width:320px"><h3>Nicht dabei (später, wenn gewünscht)</h3><ul>
<li>Doppelte Kunden zusammenlegen, mehrere Anschriften und Ansprechpersonen, Kundennummern, Übernahme aus einer Datei, Wiederherstellen gelöschter Kunden.</li></ul>
<h3>Aufgefallen, eigene Aufgaben</h3><ul>
<li><b>Fälligkeit und E-Rechnung:</b> Rechnungen aus der Oberfläche bekommen kein Fälligkeitsdatum. Deshalb noch keine E-Rechnung und kein Feld „Zahlungsziel“.</li>
<li><b>Warntage Fremdaufträge:</b> wirken, haben aber in der Oberfläche kein Feld. Sie bleiben, wie sie sind.</li>
<li><b>Fußtext:</b> speicherbar, erscheint aber nicht auf dem Beleg.</li>
<li><b>Kleinunternehmer (§ 19):</b> in der Oberfläche noch nicht einstellbar.</li>
<li><b>KI-Zugang:</b> Kunden und Absenderdaten kann ein KI-Assistent noch nicht pflegen. Sollte unabhängig von dieser Entscheidung kommen.</li></ul>
<h3>Aufwand und Prüfung beim Bau</h3><p>Überwiegend Oberfläche. Neu am Server: Kundenliste nach Name sortiert, mit Ort und E-Mail. Die Kundenauswahl bekommt eine Suche (heute höchstens 200 Einträge). Geprüft mit einem Durchlauf nur über die Oberfläche, am Handy und am Rechner: von leer bis zum PDF der Rechnung.</p></div></div>`
];

const html = `<!doctype html><html lang="de"><head><meta charset="utf-8"><title>LAB hub: Konzept Kunden und Absenderdaten</title><style>${css}</style></head><body>${pages
	.map((p, i) => `<section class="page">${p}<div class="foot"><span>LAB hub · Konzept „Kunden“ und „Absenderdaten“ · Skizzen, erfundene Daten</span><span>Seite ${i + 1} von ${pages.length}</span></div></section>`)
	.join('')}</body></html>`;

const browser = await chromium.launch();
const page = await browser.newPage({ viewport: { width: 1123, height: 794 }, deviceScaleFactor: 2 });
await page.setContent(html, { waitUntil: 'load' });
await page.evaluate(() => document.fonts.ready);
// Anything that sticks out of its page or is clipped inside a sketch is a layout error.
const overflow = await page.evaluate(() =>
	[...document.querySelectorAll('.page')].flatMap((p, i) => {
		const limit = p.querySelector('.foot').getBoundingClientRect().top;
		const out = [];
		for (const e of p.querySelectorAll('.page>*:not(.foot),.row>*')) {
			const r = e.getBoundingClientRect();
			if (r.bottom > limit || r.right > p.getBoundingClientRect().right) out.push(`page ${i + 1}: element exceeds page (${Math.round(r.bottom - limit)}px)`);
		}
		for (const u of p.querySelectorAll('.ui')) {
			const m = u.querySelector('.main');
			const last = m.lastElementChild.getBoundingClientRect();
			const box = u.getBoundingClientRect();
			if (last.bottom > box.bottom - 2) out.push(`page ${i + 1}: sketch clipped by ${Math.round(last.bottom - box.bottom)}px (${u.querySelector('.bar,.ttl')?.textContent})`);
			if (m.scrollWidth > m.clientWidth) out.push(`page ${i + 1}: sketch too wide`);
		}
		return out;
	})
);
if (overflow.length) console.log(overflow.join('\n'));
await page.pdf({ path: join(here, 'concept.pdf'), printBackground: true, preferCSSPageSize: true });
if (process.argv[3]) {
	const sections = await page.$$('.page');
	for (const [i, s] of sections.entries()) await s.screenshot({ path: join(resolve(process.argv[3]), `page-${String(i + 1).padStart(2, '0')}.png`) });
}
await browser.close();
