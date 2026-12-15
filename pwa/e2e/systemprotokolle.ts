// Regelwerk E2E-SYSTEMPROTOKOLLE (Lino, HITL 3.12. 21:12): E2E-Tests lösen nie mailto:, tel:, sms: oder andere
// Systemprotokolle aus. Anlass: Ein Test klickte einen echten mailto-Link, und Mail.app öffnete sich mit einer Mail an
// einen Kunden. Dieses Fixture gilt automatisch für jeden Test (auto: true): Es fängt solche Navigationen im Browser
// ab, bevor das Betriebssystem sie sieht (erste Linie), und lässt den Test am Ende fehlschlagen. Was trotzdem
// durchrutscht, melden Anfrage-Melder und DevTools (zweite, dritte Linie). Belegt durch tools/test_vorlage_e2e_fixture.py
// im Orchestrator (headless Chromium, Sandbox ohne LaunchServices).
//
// Abweichung zur Vorlage: Die Specs öffnen oft eigene Kontexte (browser.newContext); auch die werden bewaffnet.
//
// Specs importieren test/expect immer von hier, nie direkt aus '@playwright/test'.
// Soll ein Test die erzeugte Adresse prüfen, liest er sie aus `systemprotokolle` und leert die Liste danach:
//   await page.click('a.mail'); expect(systemprotokolle.shift()).toMatch(/^mailto:info@/);
import { test as basis, expect, type BrowserContext, type Page } from '@playwright/test';

// Alles, was der Browser an ein anderes Programm weiterreicht. http(s), data:, blob: und about: bleiben erlaubt.
export const SYSTEMPROTOKOLLE =
  /^(mailto|tel|sms|mms|callto|facetime|facetime-audio|skype|whatsapp|tg|maps|geo|webcal|itms-apps|message|file|x-apple[\w.-]*):/i;

export const test = basis.extend<{ systemprotokolle: string[] }>({
  systemprotokolle: [
    async ({ context, browser }, use) => {
      const abgefangen: string[] = [];
      const alleAbgefangen = new Set<string>();
      const bindung = abgefangen.push.bind(abgefangen);
      abgefangen.push = (...urls: string[]) => { urls.forEach((u) => alleAbgefangen.add(u)); return bindung(...urls); };
      const durchgerutscht: string[] = [];
      const melde = (url: string) => { if (SYSTEMPROTOKOLLE.test(url)) durchgerutscht.push(url); };
      const bewaffne = async (context: BrowserContext) => {
      await context.exposeBinding('__systemprotokollAbgefangen', (_quelle, url: string) => {
        abgefangen.push(url);
      });
      await context.addInitScript((muster: string) => {
        const verboten = new RegExp(muster, 'i');
        const melde = (url: string) => (window as any).__systemprotokollAbgefangen(String(url));
        const ziel = (url: unknown) => {
          try { return new URL(String(url), location.href).href; } catch { return String(url); }
        };
        // Klicks auf Links (auch per Tastatur ausgelöst), vor jedem Seiten-Handler.
        document.addEventListener('click', (e) => {
          const a = (e.target as Element | null)?.closest?.('a[href], area[href]') as HTMLAnchorElement | null;
          if (a && verboten.test(a.href)) { e.preventDefault(); melde(a.href); }
        }, true);
        // Formulare mit action="mailto:…".
        document.addEventListener('submit', (e) => {
          const f = e.target as HTMLFormElement;
          if (f && verboten.test(ziel(f.action))) { e.preventDefault(); melde(f.action); }
        }, true);
        // window.open('mailto:…').
        const oeffne = window.open.bind(window);
        window.open = (url?: string | URL, ...rest: any[]) => {
          if (url !== undefined && verboten.test(ziel(url))) { melde(ziel(url)); return null; }
          return oeffne(url as any, ...rest);
        };
        // location.href = 'mailto:…', location.assign/replace: Navigation API (Chromium), vor dem Systemaufruf.
        (window as any).navigation?.addEventListener('navigate', (e: any) => {
          if (verboten.test(e.destination?.url ?? '')) { e.preventDefault(); melde(e.destination.url); }
        });
        for (const name of ['assign', 'replace'] as const) {
          const original = Location.prototype[name];
          try {
            Location.prototype[name] = function (this: Location, url: string | URL) {
              if (verboten.test(ziel(url))) { melde(ziel(url)); return; }
              return original.call(this, url);
            };
          } catch { /* in manchen Engines nicht überschreibbar: Navigation API oben greift */ }
        }
      }, SYSTEMPROTOKOLLE.source);
      // Zwei unabhängige Linien melden, was am Abfangen vorbeigerutscht ist; der Test schlägt dann fehl.
      // Zweite Linie: Playwright sieht die Navigation als Anfrage (Chromium).
      context.on('request', (r) => melde(r.url()));
      // CDP-MELDER-ANFANG Dritte Linie (nur Chromium): DevTools melden jede angeforderte Navigation und jedes
      // window.open, auch wenn daraus keine Anfrage wird.
      const beobachte = async (seite: Page) => {
        try {
          const cdp = await context.newCDPSession(seite);
          await cdp.send('Page.enable');
          cdp.on('Page.frameRequestedNavigation', (e) => melde(e.url));
          cdp.on('Page.windowOpen', (e) => melde(e.url));
        } catch { /* Firefox/WebKit: ohne DevTools, erste und zweite Linie bleiben */ }
      };
      context.on('page', (seite) => { void beobachte(seite); });
      for (const seite of context.pages()) await beobachte(seite);
      // CDP-MELDER-ENDE
      };
      // Der Test-Kontext besteht schon; jeder später selbst geöffnete wird beim Anlegen bewaffnet.
      await bewaffne(context);
      const neuerKontext = browser.newContext;
      browser.newContext = async (optionen) => {
        const eigener = await neuerKontext.call(browser, optionen);
        await bewaffne(eigener);
        return eigener;
      };

      await use(abgefangen);
      browser.newContext = neuerKontext;

      const offen = [...abgefangen, ...new Set(durchgerutscht.filter((u) => !alleAbgefangen.has(u)))];
      expect(offen, 'E2E-Test hat ein Systemprotokoll ausgelöst (Regel E2E-SYSTEMPROTOKOLLE): '
        + 'Adresse prüfen statt sie auszuführen').toEqual([]);
    },
    { auto: true },
  ],
});

export { expect };
