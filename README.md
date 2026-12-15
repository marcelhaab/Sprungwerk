# Sprungwerk im Browser bereitstellen

1. Lade den Inhalt dieses Ordners in ein privates GitHub-Repository. Die Dateien `render.yaml` und `server.cjs` gehören ins Hauptverzeichnis.
2. Erstelle in Render über **New → Blueprint** einen Dienst aus diesem Repository. Wenn Render nach Umgebungsvariablen fragt, trage die Project URL als `NEXT_PUBLIC_SUPABASE_URL` und den Publishable Key als `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` ein.
3. Render vergibt eine HTTPS-Adresse mit der Endung `.onrender.com`. Setze in Supabase unter **Authentication → URL Configuration** die **Site URL** auf diese Adresse. Füge bei **Redirect URLs** dieselbe Adresse mit `/?account=1` am Ende hinzu.
4. Richte für Anmeldelinks an externe Spieler einen eigenen SMTP-Dienst in Supabase ein. Supabase beschränkt den Standard-Mailversand auf Adressen des Projektteams. https://supabase.com/docs/guides/auth/auth-smtp
5. Öffne die Render-Adresse in zwei Browsern. Erstelle in einem Browser einen Versus-Raum und teste im anderen den Beitrittslink. Prüfe danach die E-Mail-Anmeldung mit zwei erlaubten Adressen.

Der kostenlose Render-Dienst kann bei Inaktivität einschlafen. Laufende Versus-Räume liegen im Arbeitsspeicher und gehen beim Neustart des Servers verloren. Anzeigenamen speichert Supabase im Konto. Quick Pairing verwendet einen extragroßen Parkour mit Zughinweisen und zufälliger roter Figur.

## Elo und Kontoverwaltung

- Öffne in Supabase **SQL Editor**, füge `ratings.sql` ein und führe es aus.
- Lege in Render unter **Environment** die Variable `SUPABASE_SECRET_KEY` mit einem Supabase Secret Key an. Der Schlüssel gehört ausschließlich auf den Server. Ohne ihn sind Quick-Pairing-Rennen ungewertet.
- Ergänze in den erlaubten Redirect-URLs neben `/?account=1` auch `/?account=recovery` auf der öffentlichen Spieladresse. Passwort-Reset und E-Mail-Änderung brauchen funktionierenden Mailversand.
- Elo startet bei 1000 und gilt für Quick Pairing. Die Rangliste zeigt die ersten 100 Plätze.

## Tagesrangliste

Führe zusätzlich `daily.sql` im Supabase SQL Editor aus. Die Wertung verwendet denselben Render-Schlüssel `SUPABASE_SECRET_KEY` wie die Elo-Rangliste. Jeder darf die Tagesrangliste ansehen. Für einen Eintrag muss ein angemeldeter Spieler im Tagesrennen auf **Gewerteten Lauf starten** klicken. Die Rangliste behält nur die schnellste bestätigte Zeit je Konto und Berliner Kalendertag.

## Accuracy

Führe vor dem Deploy `accuracy.sql` im Supabase SQL Editor aus. Die Spielerstatistik erfasst ab dann abgeschlossene Solo- und Versus-Läufe mit Konto. Die vier Größen werden getrennt ausgewertet. Für Versus zählen Ranked, Quick Play und private Räume. Gastläufe und Tagesrennen liefern keine Accuracy-Daten.

## Correspondence

Führe vor dem Deploy `correspondence.sql` im Supabase SQL Editor aus. Zwei angemeldete Spieler fahren eine Serie mit 1–50 Maps derselben Größe zu unterschiedlichen Zeiten. Der Gastgeber kann direkt loslegen. Der Gegner findet eine direkte Freundeseinladung unter **Versus → Correspondence → Your challenges** oder kommt über den geteilten Link dazu. Gewertet wird die schnellere Zeit auf jeder gemeinsamen Map. Der Spielstand liegt in Supabase und bleibt bei Render-Neustarts erhalten.

Ab Version 3.17.1: Führe die aktualisierte `correspondence.sql` erneut aus. Sie setzt `player-stats.sql` und `social.sql` voraus. Sobald beide Spieler alle Maps beendet haben, werden die Einzelresultate der vorhandenen Elo der Map-Größe zugerechnet. Zeitgleichstände ändern die Elo nicht. Vor dem Update bereits abgeschlossene Challenges bleiben ungewertet.

Ab Version 3.17.2: Führe `correspondence.sql` erneut aus, damit auch ältere abgeschlossene Challenges in der Historie abrufbar sind.

Ab Version 3.17.3: Führe `correspondence.sql` erneut aus, um Replays zu speichern. Ein Replay ist verfügbar, sobald beide Streckenaufzeichnungen einer Map vorliegen. Vorher gespeicherte Zeiten bleiben erhalten.

Ab Version 3.17.4: Führe `correspondence.sql` erneut aus. Die normale Elo wird je Map aktualisiert, sobald beide Zeiten vorliegen. Bereits abgerechnete Ergebnisse werden beim erneuten Ausführen nicht doppelt gewertet.

Ab Version 3.17.6: Führe `correspondence.sql` erneut aus, damit neue Abschlüsse einen Zeitstempel erhalten. Für ältere abgeschlossene Challenges ohne Zeitstempel verwendet die Historie das Erstellungsdatum.

Ab Version 3.18.0: Führe zuerst die aktualisierte `correspondence.sql` und dann `head-to-head.sql` aus. Die Freundesbilanz zählt gewonnene Maps oder Live-Runden. Frühere gewertete Live-Runden ohne Moduskennzeichnung erscheinen separat. Ungewertete Live-Runden werden ab diesem Update erfasst.

Ab Version 3.18.1: Führe die aktualisierte `correspondence.sql` erneut aus, damit offene eingehende Einladungen im Spiel angezeigt werden.

Für Correspondence-Accuracy im Profil zuerst die aktualisierte `accuracy.sql` und dann `correspondence.sql` ausführen. Neue gewertete Correspondence-Versuche zählen pro Map-Größe unter **Versus**, auch wenn der Gegner noch nicht fertig ist. Ältere Läufe werden nicht nachträglich eingetragen, da pro Map kein verlässlicher Start- oder Abschlusszeitpunkt gespeichert wurde.

Ab Version 3.19.0: Führe `correspondence.sql` erneut aus. **Random** speichert eine eigene Größe pro Map, und jede Map zählt für ihre jeweilige Elo. Neu abgeschlossene Challenges erscheinen beim wartenden Spieler als Hinweis mit Elo vor und nach den gewerteten Maps.
