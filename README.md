# Chris Class – Upgrade-Paket

Dieses Paket enthält den bisherigen hochgeladenen Chris-Class-Webstand als saubere GitHub-Pages-Dateistruktur sowie das Supabase-Upgrade für die nächste Entwicklungsstufe.

## Dateien
- `index.html` – bisherige App-Oberfläche (aus dem Upload übernommen)
- `config.js` – vorhandene Supabase-URL und Publishable/Anon-Key
- `manifest.webmanifest` – PWA-Manifest
- `sw.js` – Service Worker mit neuem Cache-Namen
- `icon.svg` – App-Icon
- `supabase/upgrade-v2.sql` – Datenbank-Erweiterung für Freigaben, globalen Admin, gemeinsamen Kalender, Abonnement-Metadaten und Online-Präsenz

## GitHub Pages
1. ZIP entpacken.
2. Alle Dateien und den Ordner `supabase` in das Root-Verzeichnis deines GitHub-Repositories `ChrisClass` hochladen.
3. In GitHub unter **Settings → Pages** `Deploy from a branch` und `main` / `/ (root)` auswählen.
4. Nach dem Deployment `https://noubussichristian-coder.github.io/ChrisClass/` öffnen.
5. Bei Anzeige alter Inhalte einmal hart neu laden oder Browser-Cache leeren.

## Supabase – vor dem SQL
1. Supabase-Projekt öffnen.
2. Unter **Database → Backups** ein Backup erstellen, falls verfügbar.
3. **SQL Editor → New query** öffnen.
4. `supabase/upgrade-v2.sql` vollständig einfügen und ausführen.
5. Einen eigenen Account in **Authentication → Users** anlegen.
6. Die UUID dieses Accounts kopieren.
7. Ganz unten im SQL den kommentierten `insert into public.cc_global_admins...`-Befehl mit deiner UUID aktivieren und separat ausführen.

## Wichtige Hinweise
- Das SQL richtet die Datenbank-Grundlage ein. Die vorhandene `index.html` wurde aus deinem Upload übernommen; die neuen Datenbankfunktionen sind noch nicht automatisch in der bestehenden Oberfläche verdrahtet.
- Insbesondere Registrierung mit Schul-/Klassenauswahl, Admin-Genehmigungsoberfläche, gemeinsame Kalenderansicht, Materialbibliothek und Stripe-Webhook benötigen die dazugehörigen Frontend-/Server-Integrationen als nächsten Entwicklungsschritt.
- Der Browser darf niemals einen Supabase `service_role`-Key enthalten. In `config.js` gehört ausschließlich der öffentliche Publishable/Anon-Key.
- Abo-Status niemals clientseitig setzen. Später über einen geschützten Server-Endpunkt/Webhook aktualisieren.
- Da Schüler minderjährig sein können, Zahlungsmodell, Einwilligungen, Datenschutz, Schulfreigabe und Vertragsfragen vor einem Verkauf mit einer erwachsenen verantwortlichen Person klären.
