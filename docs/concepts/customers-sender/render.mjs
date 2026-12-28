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
<div class="panel mut">▸ Weitere Angaben (Währung, Kürzel, E-Rechnung)</div></div>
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

const menu = (groups, on) => `<div class="side"><div class="brand">LAB hub</div><div class="nav">Start</div>${groups.map(([g, items]) => `${g ? `<div class="grp">${g}</div>` : ''}${items.map((n) => `<div class="nav${on.includes(n) ? ' on' : ''}">${n}</div>`).join('')}`).join('')}</div>`;
const mini = (side, body) => `<div style="zoom:.62"><div class="ui desk" style="width:520px;height:340px">${side}<div class="main">${body}</div></div></div>`;
const variant = (title, sketch, pro, con) => `<div style="width:322px"><div class="label">${title}</div>${sketch}<div class="box" style="margin-top:8px"><b>Dafür:</b><ul>${pro.map((x) => `<li>${x}</li>`).join('')}</ul><b>Dagegen:</b><ul>${con.map((x) => `<li>${x}</li>`).join('')}</ul></div></div>`;
const variantPage = `<h2>Drei Varianten</h2><p class="lead">Die Felder sind in allen drei gleich. Unterschied ist, wo man sie findet. Die folgenden Seiten zeigen Variante A.</p>
<div class="row" style="gap:20px">
${variant('A · Zwei Seiten unter „Rechnungen“ (Empfehlung)', mini(menu([['RECHNUNGEN', ['Belege', 'Fremdaufträge', 'Kunden', 'Absenderdaten', 'Belegtypen und Serien']]], ['Kunden', 'Absenderdaten']), head('Kunden', 'Liste mit Suche', btn('Neuer Kunde')) + panel('', list.slice(0, 3).map(([n, c]) => `<div class="li"><b>${n}</b><span class="mut">${c}</span></div>`).join(''))), ['Alles für die Rechnung steht beisammen.', 'Kurzer Weg beim ersten Mal.'], ['Braucht später eine andere Heimat, falls auch Lieferanten hier gepflegt werden.'])}
${variant('B · „Kontakte“ für alles, Absender in den Einstellungen', mini(menu([['', ['Kontakte']], ['RECHNUNGEN', ['Belege', 'Fremdaufträge', 'Belegtypen und Serien']], ['EINSTELLUNGEN', ['Profil', 'Absenderdaten']]], ['Kontakte']), head('Kontakte', 'Kunden, Lieferanten, Absender', btn('Neuer Kontakt')) + '<div class="seg"><i class="on">Kunden</i><i>Lieferanten</i><i>Alle</i></div>' + panel('', list.slice(0, 3).map(([n, c]) => `<div class="li"><b>${n}</b><span class="mut">${c}</span></div>`).join(''))), ['Eine Adressliste auch für Dokumente.'], ['Mehr Auswahl beim Anlegen.', 'Absenderdaten sind weiter vom Beleg entfernt.'])}
${variant('C · Keine eigenen Seiten, Eingabe im Beleg', mini(menu([['RECHNUNGEN', ['Belege', 'Fremdaufträge', 'Belegtypen und Serien']]], ['Belege']), head('Neuer Auftrag', '&nbsp;') + `<div class="dialog" style="max-width:300px"><div class="pt">Neuer Kunde</div>${f('Firmenname *')}${f('Straße und Hausnummer')}${cols(f('PLZ'), f('Ort'))}${btn('Speichern')} ${btn('Abbrechen', 'ghost')}</div>`), ['Man bleibt im Beleg.'], ['Kunden lassen sich nirgends ansehen, suchen oder löschen.', 'Absenderdaten brauchen trotzdem einen Ort.'])}
</div>`;

const pages = [
	// 1
	`<h1>Kunden und Absenderdaten: so bauen?</h1>
<p class="lead">Heute kann niemand allein über die Oberfläche eine Rechnung abschließen, weil sich weder Kunden noch die eigenen Firmendaten eintragen lassen. Zwei neue Seiten im Menü „Rechnungen“ schließen diese Lücke. Alle Namen und Zahlen in den Skizzen sind erfunden.</p>
<h3>Der Weg zur fertigen Rechnung</h3>
<div class="steps">
<div class="step new"><span class="tag">neu</span><b>1. Absenderdaten</b>Einmal eintragen: Firma, Steuer, Bank.</div>
<div class="step new"><span class="tag">neu</span><b>2. Kunde anlegen</b>Firma oder Person, mit Anschrift.</div>
<div class="step"><b>3. Auftrag</b>„Neuer Auftrag“ oder „Neues Angebot“, Positionen eintragen, abschließen.</div>
<div class="step"><b>4. In Rechnung umwandeln</b>Am fertigen Auftrag: „Rechnung“.</div>
<div class="step"><b>5. Abschließen</b>Die Rechnung bekommt ihre Nummer und das PDF.</div>
</div>
<p class="mut">Schritt 3 bis 5 gibt es schon. Ein Standardsatz Belegtypen wird auf „Belegtypen und Serien“ mit einem Klick angelegt.</p>
<div class="row" style="margin-top:14px">
<div class="box" style="flex:1"><h3 style="margin-top:0">Frage 1: So bauen?</h3><ul>
<li><b>Ja, wie hier gezeigt (Empfehlung).</b> Variante A: zwei Seiten unter „Rechnungen“.</li>
<li>Ja, aber Variante B: „Kontakte“ für alles, Absenderdaten in den Einstellungen.</li>
<li>Ja, aber Variante C: Eingabe direkt im Beleg. Die drei Varianten stehen auf Seite 2.</li>
<li>Nein, anders (bitte kurz sagen, was).</li></ul></div>
<div class="box" style="flex:1"><h3 style="margin-top:0">Frage 2: Rechnung trotz Lücken abschließen?</h3>
<p style="margin-bottom:5px">Fehlt zum Beispiel die Steuernummer oder die Anschrift des Kunden, ist die Rechnung nach dem Abschließen nicht mehr änderbar.</p><ul>
<li><b>Nachfragen, dann erlauben (Empfehlung).</b> Die Liste der Lücken erscheint, du entscheidest.</li>
<li>Sperren, bis alles eingetragen ist.</li></ul></div></div>`,
	variantPage,
	// 2
	`<h2>Absenderdaten am Rechner</h2><p class="lead">Eine Seite, ein Formular, ein Knopf. Nur der Name ist Pflicht. Was für eine vollständige Rechnung noch fehlt, steht oben in Gelb.</p>
${col('Rechner · Rechnungen → Absenderdaten', senderDesk(), 'Fehlt ein Feld, das auf deiner Rechnung stehen muss?').replace('max-width:660px', 'max-width:1025px')}
<div class="box" style="margin-top:6px;padding:6px 12px"><ul>
<li>Nach dem Speichern: „Gespeichert.“ mit Link „Zu den Belegen“. Wer die Seite verlässt, ohne zu speichern, wird gefragt.</li>
<li>Änderungen gelten ab der nächsten abgeschlossenen Rechnung. Fertige bleiben, wie sie sind.</li>
<li>„Weitere Angaben“: Währung (Euro), Kürzel für Nummern, Schalter „Nur abschließen, wenn eine E-Rechnung möglich ist“ (aus).</li></ul></div>`,
	// 3
	`<h2>Absenderdaten am Handy: erster Aufruf und Fehler</h2><p class="lead">Gleiche Felder untereinander.</p>
<div class="row" style="gap:20px">
${col('Handy · noch nichts eingetragen', phone('Absenderdaten', `<div class="ttl">Absenderdaten</div><div class="sub">Noch nichts eingetragen. Ohne diese Angaben kannst du keine Rechnung abschließen.</div>${panel('Firma', f('Name *') + f('Straße und Hausnummer') + cols(f('PLZ'), f('Ort')) + f('Land', 'Deutschland ▾'))}${panel('Steuer', f('Steuernummer'))}<div class="mut">… Kontakt, Bankverbindung</div>${btn('Speichern')}`), 'Ist klar, warum man hier etwas eintragen soll?')}
${col('Handy · Eingabefehler', phone('Absenderdaten', `<div class="fail"><b>Nicht gespeichert.</b> Bitte zwei Felder prüfen.</div>${panel('Firma', f('Name *', '', { err: 'Bitte trage den Namen deiner Firma ein.' }))}${panel('Bankverbindung', f('Bank', 'Beispielbank') + f('IBAN', 'DE89 3704 0044 0532 0130 01', { err: 'Diese IBAN stimmt nicht. Bitte auf Zahlendreher prüfen.' }) + f('BIC', 'COBADEFFXXX'))}${btn('Speichern')}`), 'Stehen die Fehler verständlich direkt am Feld?')}
${col('Handy · keine Verbindung beim Laden', phone('Absenderdaten', `<div class="ttl">Absenderdaten</div><div class="sub">&nbsp;</div><div class="fail"><b>Die Absenderdaten konnten nicht geladen werden.</b><br>Es ist nichts verloren. Prüfe die Verbindung und versuche es erneut.</div>${btn('Erneut versuchen')}`), 'Reicht das als Erklärung?')}
${col('Handy · Absenderdaten, dunkel', phone('Absenderdaten', `<div class="warn">Es fehlt noch: Steuernummer oder USt-IdNr.</div>${panel('Firma', f('Name *', 'Werbetechnik Robin Beispiel') + f('Straße und Hausnummer', 'Beispielweg 4') + cols(f('PLZ', '50667'), f('Ort', 'Köln')))}${panel('Bankverbindung', f('IBAN', 'DE89 3704 0044 0532 0130 00'))}${btn('Speichern')}`, { h: 450, dark: true }), 'Auch dunkel gut lesbar?')}
</div>`,
	// 4
	`<h2>Kunden am Rechner</h2><p class="lead">Eine Liste mit Suche. „Neuer Kunde“ und „Bearbeiten“ öffnen dasselbe Formular.</p>
${col('Rechner · Rechnungen → Kunden', listDesk({ w: 1025, h: 320 }), 'Reichen Name, Ort und E-Mail, um den richtigen Kunden zu finden?').replace('max-width:660px', 'max-width:1025px')}
<div class="row" style="margin-top:10px"><div><div class="label">Dasselbe dunkel</div><div style="zoom:.6">${listDesk({ dark: true, w: 660, h: 345 })}</div></div>
<div class="box" style="flex:1;margin-top:20px"><h3 style="margin-top:0">So verhält sich die Seite</h3><ul>
<li>Sortiert nach Name. Die Suche findet Teile von Name, E-Mail oder USt-IdNr.</li>
<li>Bei vielen Kunden: Knopf „Mehr laden“.</li>
<li>Die Auswahl „Kunde“ im Beleg zeigt genau diese Kunden.</li>
<li>Die Steuerberatung sieht die Liste, kann aber nichts ändern.</li></ul></div></div>`,
	// 5
	`<h2>Kunden am Handy: leer, gefüllt, Suche ohne Treffer, lädt</h2><p class="lead">Am Handy wird aus jeder Tabellenzeile ein antippbarer Eintrag.</p>
<div class="row" style="gap:18px">
${col('Handy · noch keine Kunden', phone('Kunden', `<div class="ttl">Kunden</div><div class="sub">Für wen du Angebote und Rechnungen schreibst.</div>${panel('Noch keine Kunden', '<span class="mut">Lege deinen ersten Kunden an. Danach kannst du ein Angebot oder einen Auftrag schreiben.</span>' + btn('Ersten Kunden anlegen'))}`, { h: 440 }), 'Ist der nächste Schritt klar?')}
${col('Handy · Liste', phone('Kunden', `<div class="ttl">Kunden</div>${btn('Neuer Kunde')}<div class="f" style="margin-top:8px"><div class="mut">Name, E-Mail, USt-IdNr. …</div></div>${panel('', list.map(([n, c]) => `<div class="li"><div><b>${n}</b><div class="mut">${c}</div></div><span class="mut">›</span></div>`).join(''))}`, { h: 440 }), 'Gut lesbar und antippbar?')}
${col('Handy · Suche ohne Treffer', phone('Kunden', `<div class="ttl">Kunden</div>${btn('Neuer Kunde')}<div class="f" style="margin-top:8px"><div>Meier</div></div>${panel('', 'Kein Kunde passt zu „Meier“.' + btn('Suche leeren', 'ghost'))}`, { h: 440 }), 'Kommt man leicht zurück?')}
${col('Handy · lädt', phone('Kunden', `<div class="ttl">Kunden</div><div class="sk" style="height:30px"></div>${panel('', '<div class="sk" style="width:70%"></div><div class="sk" style="width:40%"></div>'.repeat(4))}`, { h: 440 }), 'Platzhalter statt Ladetext.')}
</div>`,
	// 6
	`<h2>Kunde anlegen und bearbeiten</h2><p class="lead">Pflicht ist nur der Name (bei „Person“ Vorname und Nachname). Die Anschrift braucht man erst für die Rechnung.</p>
<div class="row">${col('Rechner · Neuer Kunde, mit Fehler bei der E-Mail', desk('Kunden', `${head('Neuer Kunde', 'Diese Angaben stehen auf dem Beleg.')}<div style="max-width:380px">${customerForm}</div>`, { w: 560, h: 512 }), 'Fehlt ein Feld, das du bei Kunden immer notierst?')}
${col('Handy · Kunde löschen', phone('Kunde', `<div class="ttl">Muster GmbH</div><div class="sub">Kunde bearbeiten</div>${panel('', f('Firmenname *', 'Muster GmbH'))}<div class="dialog"><div class="pt">Muster GmbH löschen?</div>Fertige Belege bleiben unverändert. Offene Entwürfe für diesen Kunden brauchen danach einen anderen Kunden.${btn('Abbrechen')}${btn('Kunde löschen', 'danger')}</div>`, { h: 390 }), 'Ist die Folge klar genug?')}
<div style="width:190px"><div class="box"><h3 style="margin-top:0">Außerdem</h3><ul>
<li>Gibt es schon einen Kunden mit derselben USt-IdNr., erscheint nach dem Speichern ein Hinweis mit Link. Es wird nichts automatisch zusammengelegt.</li>
<li>Angaben, die die Seite nicht zeigt (weitere Anschriften, Bankdaten), bleiben beim Speichern erhalten.</li></ul></div></div></div>`,
	// 7
	`<h2>Anschluss an den Beleg</h2><p class="lead">Wo heute „eine eigene Seite dafür folgt“ steht, führt künftig ein Knopf direkt dorthin und danach wieder zurück.</p>
<div class="row" style="gap:36px">
${col('Handy · „Neuer Auftrag“ ohne Kunden', phone('Belege', `<div class="ttl">Neuer Auftrag</div><div class="sub">&nbsp;</div>${panel('Noch keine Kunden', 'Ein Beleg braucht einen Kunden.' + btn('Kunden anlegen'))}<div class="mut">Nach dem Speichern geht es hier weiter, der neue Kunde ist ausgewählt.</div>`, { h: 430 }), 'Passt der Rückweg?')}
${col('Handy · Entwurf ohne Absenderdaten', phone('Belege', `<div class="warn">Zum Abschließen fehlen deine Absenderdaten.</div>${btn('Absenderdaten eintragen', 'ghost')}<div class="ttl" style="margin-top:10px">Rechnung</div><div class="sub">Entwurf · Muster GmbH</div>${panel('', '<div class="li"><span>Flyer A5, 500 Stück</span><b>120,00 €</b></div><div class="li"><span>Steuer 19 %</span><span>22,80 €</span></div><div class="li"><b>Brutto</b><b>142,80 €</b></div>')}<span class="btn" style="opacity:.45">Abschließen</span>`, { h: 430 }), 'Findet man den Weg ohne Hilfe?')}
${col('Handy · Frage 2: Rechnung mit Lücken', phone('Belege', `<div class="ttl">Rechnung</div><div class="sub">Entwurf · Muster GmbH</div><div class="dialog"><div class="pt">Auf der Rechnung fehlt noch etwas</div><ul><li>deine Steuernummer oder USt-IdNr.</li><li>die Anschrift des Kunden</li></ul><p style="margin-top:6px">Nach dem Abschließen lässt sich die Rechnung nicht mehr ändern.</p>${btn('Erst ergänzen')}${btn('Trotzdem abschließen', 'ghost')}</div>`, { h: 430 }), 'So nachfragen, oder lieber sperren?')}
</div>`,
	// 9
	`<h2>Felder, Rechte, Zustände</h2>
<div class="row" style="gap:28px"><div style="flex:1">
<h3>Kunde</h3><table><tr><th>Feld</th><th>Pflicht</th><th>Wofür</th></tr>
<tr><td>Firma oder Person</td><td>ja</td><td>Art der Anrede und Namensfelder</td></tr>
<tr><td>Firmenname bzw. Vor- und Nachname</td><td>ja</td><td>Empfänger auf dem Beleg</td></tr>
<tr><td>Straße, PLZ, Ort, Land</td><td>nein</td><td>für eine vollständige Rechnung nötig</td></tr>
<tr><td>E-Mail</td><td>nein</td><td>E-Rechnung an Behörden</td></tr>
<tr><td>USt-IdNr.</td><td>nein</td><td>Geschäftskunden, v. a. im Ausland</td></tr>
<tr><td>Notiz</td><td>nein</td><td>nur intern</td></tr></table>
<h3>Absenderdaten</h3><table><tr><th>Block</th><th>Felder</th></tr>
<tr><td>Firma</td><td>Name (Pflicht), Straße, PLZ, Ort, Land</td></tr>
<tr><td>Steuer</td><td>Steuernummer, USt-IdNr.</td></tr>
<tr><td>Kontakt</td><td>E-Mail, Telefon, Website</td></tr>
<tr><td>Bankverbindung</td><td>Bank, IBAN, BIC</td></tr>
<tr><td>Weitere Angaben</td><td>Währung, Kürzel, Schalter E-Rechnung</td></tr></table></div>
<div style="flex:1">
<h3>Wer darf was</h3><table><tr><th>Rolle</th><th>Kunden</th><th>Absenderdaten</th></tr>
<tr><td>Inhaber, Buchhaltung</td><td>anlegen, ändern, löschen</td><td>ändern</td></tr>
<tr><td>Mitglied</td><td>anlegen, ändern</td><td>ansehen</td></tr>
<tr><td>Steuerberatung</td><td>ansehen</td><td>ansehen</td></tr></table>
<p class="mut" style="margin-top:4px">Abschließen dürfen wie bisher Inhaber und Buchhaltung. Ohne Recht fehlt der Menüpunkt; wer die Adresse direkt öffnet, liest „Dafür fehlt dir die Berechtigung. Die Inhaberin oder der Inhaber kann sie vergeben.“ Nur ansehen: Felder gesperrt, kein Speichern-Knopf, ein Satz erklärt warum.</p>
<h3>Zustände beider Seiten</h3><table>
<tr><td>Am Tablet</td><td>Wie am Rechner, Seitenleiste ausblendbar, Formular zweispaltig</td></tr>
<tr><td>Lädt</td><td>Platzhalter in Form der Seite</td></tr>
<tr><td>Laden fehlgeschlagen</td><td>Erklärung und „Erneut versuchen“</td></tr>
<tr><td>Speichern fehlgeschlagen</td><td>Meldung oben, alle Eingaben bleiben stehen</td></tr>
<tr><td>Feld ungültig</td><td>Text direkt am Feld, Seite springt dorthin</td></tr>
<tr><td>Kunde inzwischen weg</td><td>„Dieser Kunde wurde gelöscht oder zusammengelegt.“ mit Weg zur Liste</td></tr></table></div></div>`,
	// 10
	`<h2>Was nicht dabei ist</h2><p class="lead">Bewusst weggelassen oder beim Lesen des Bestands aufgefallen. Nichts davon wird mit diesen zwei Seiten gebaut.</p>
<div class="row" style="gap:28px"><div class="box" style="flex:1"><h3 style="margin-top:0">Später, wenn gewünscht</h3><ul>
<li>Doppelte Kunden zusammenlegen.</li>
<li>Mehrere Anschriften und Ansprechpersonen je Kunde.</li>
<li>Kundennummern.</li>
<li>Kunden aus einer Datei übernehmen.</li></ul></div>
<div class="box" style="flex:1"><h3 style="margin-top:0">Aufgefallen, eigene Aufgaben</h3><ul>
<li><b>Zahlungsziel:</b> Rechnungen aus der Oberfläche bekommen kein Fälligkeitsdatum. Deshalb zeigt die neue Seite noch kein Feld „Zahlungsziel“, es hätte keine Wirkung.</li>
<li><b>Fußtext:</b> Ein allgemeiner Fußtext lässt sich speichern, erscheint aber nicht auf dem Beleg. Deshalb fehlt auch dieses Feld.</li>
<li><b>Kleinunternehmer (§ 19):</b> lässt sich in der Oberfläche noch nicht einstellen.</li>
<li><b>KI-Zugang:</b> Kunden und Absenderdaten kann ein KI-Assistent noch nicht pflegen. Das sollte unabhängig von dieser Entscheidung kommen.</li></ul></div></div>
<h3>Aufwand und Prüfung beim Bau</h3><p>Überwiegend Oberfläche: Der Server kann Kunden und Absenderdaten schon speichern. Neu am Server ist nur, dass die Kundenliste nach Name sortiert ist und Ort und E-Mail mitliefert. Geprüft wird mit einem Durchlauf am echten System: frisch einrichten, Absenderdaten eintragen, Kunden anlegen, Auftrag schreiben, umwandeln, Rechnung abschließen, PDF öffnen. Alles nur über die Oberfläche, am Handy und am Rechner.</p>`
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
