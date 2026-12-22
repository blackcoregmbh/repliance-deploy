# Repliance · Installation beim Kunden

Repliance ist ein Compliance-Dashboard für den Betrieb im eigenen Rechenzentrum. Dieses Repository enthält alles, was für den Betrieb nötig ist. Quellcode ist nicht enthalten. Die Images kommen öffentlich aus `ghcr.io/blackcoregmbh/repliance-panel`, ein Login ist nicht nötig.

Der Stack besteht aus:

| Dienst | Aufgabe |
| --- | --- |
| `init` | legt beim ersten Start Passwörter und `APP_KEY` in Docker-Volumes an (einmalig) |
| `pgsql` | PostgreSQL 18, nur im internen Netz |
| `migrate` | läuft vor jedem Start der App: bei ausstehenden Migrationen erst ein geprüftes Backup, dann die Migration; danach endet der Dienst |
| `app`, `worker`, `scheduler` | Weboberfläche, Hintergrundaufträge, Zeitplan |
| `backup` | tägliches, geprüftes Backup in `./backups` |

Die Dienste verbinden sich direkt mit `pgsql`. Ein Connection-Pooler im Transaktionsmodus (z. B. PgBouncer) wird nicht unterstützt, weil er die Sitzungseinstellungen der App verliert.

## Inbetriebnahme in fünf Schritten

1. **Server:** eine VM bzw. ein Server mit Docker (Engine ≥ 24, Compose v2) oder Podman (≥ 4.7 mit `podman compose`), 2 CPU, 4 GB RAM. Davor steht ein Reverse Proxy mit TLS-Zertifikat, z. B. Traefik oder nginx.
2. **Repository laden:** `git clone https://github.com/blackcoregmbh/repliance-deploy.git && cd repliance-deploy`
3. **Einstellungen:** `cp .env.example .env` und die mit (*) markierten Werte setzen: `REPLIANCE_TAG` (siehe [Versionen](#versionen)), `REPLIANCE_HOST`, `APP_URL` (https), `TRUSTED_PROXIES` (Adresse des Proxys), `MAIL_*` ohne Passwort. Den Zugang wählen Sie über `COMPOSE_FILE` (siehe [Reverse Proxy](#reverse-proxy)). Braucht Ihr SMTP-Server eine Anmeldung, hinterlegen Sie das Passwort nach dem ersten Start mit `./repliance mail-password`. Es liegt dann im Secret-Volume und nicht in `.env`. Ein `MAIL_PASSWORD` in `.env` funktioniert weiterhin, ist aber in `docker inspect` sichtbar, und das Log warnt davor. Optional richten Sie SMS für Eskalationen ein ([SMS](#sms-optional)).
4. **Lizenz:** die Lizenzdatei aus dem Kundenbereich in den Ordner `license/` legen, z. B. `license/muster-gmbh.repliance-license`.
5. **Starten:** `docker compose up -d`

Danach steht der Einrichtungslink im Log:

```sh
docker compose logs app | grep -A1 "not set up yet"     # oder: ./repliance setup-token
```

Öffnen Sie den Link. Der Assistent übernimmt die Lizenz aus `license/` und fragt dann nach der Organisation und dem ersten Administrator.

Prüfen Sie den Stand mit `docker compose ps`: Alle Dienste müssen `healthy` sein, `init` und `migrate` stehen auf `exited (0)`.

## Reverse Proxy

Der App-Port ist nie direkt erreichbar. Repliance spricht nur HTTP hinter dem Proxy, nach außen gilt nur https.

**Traefik** (`COMPOSE_FILE=compose.yaml:compose.traefik.yaml`)
- `TRAEFIK_NETWORK` ist das externe Docker-Netz, in dem Traefik läuft, `TRAEFIK_ENTRYPOINT` der https-Einstiegspunkt, `TRAEFIK_HTTP_ENTRYPOINT` der http-Einstiegspunkt (Anfragen dort werden auf https umgeleitet).
- Router, Dienst und Middleware heißen nach `COMPOSE_PROJECT_NAME`. Mehrere Installationen können also denselben Traefik nutzen.
- HSTS ist gesetzt (ein Jahr).
- Für ACME ergänzen Sie in `compose.traefik.yaml` das Label `traefik.http.routers.<projekt>.tls.certresolver=<resolver>`.
- `TRUSTED_PROXIES` ist die IP von Traefik in diesem Netz. Am sichersten ist ein Netz nur für Traefik und Repliance, in dem Traefik eine feste Adresse hat.

**Eigener Proxy auf dem Host** (`COMPOSE_FILE=compose.yaml:compose.port.yaml`)
- Repliance lauscht auf `127.0.0.1:${APP_PORT}`, Standard ist 8080.
- `TRUSTED_PROXIES=10.231.71.1`. Das ist das Gateway von `REPLIANCE_EGRESS_SUBNET`. Ändern Sie das Subnetz vor dem ersten Start, falls es sich mit einem Ihrer Netze überschneidet.
- Beispiel für nginx:
  ```nginx
  location / {
      proxy_pass http://127.0.0.1:8080;
      proxy_set_header Host $host;
      proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
      proxy_set_header X-Forwarded-Proto https;
      client_max_body_size 50m;
  }
  add_header Strict-Transport-Security "max-age=31536000" always;
  ```

Die App verweigert den Start, wenn `TRUSTED_PROXIES` leer ist oder zu viel vertraut, also bei `*`, bei Netzen größer als /8 (IPv4) bzw. /32 (IPv6) und bei Hostnamen.

## Versionen

`REPLIANCE_TAG` in `.env` legt fest, welche Versionen `docker compose pull` holt. Einen Standard gibt es nicht: Fehlt der Wert, bricht `docker compose` mit einem Hinweis ab.

| Sie nutzen | `REPLIANCE_TAG` | Sie erhalten |
| --- | --- | --- |
| öffentliche Beta | `0` | alle Beta-Versionen 0.x, nie automatisch 1.0 |
| Testlizenz oder Abo | `1` | alle Versionen 1.x |
| Versionslizenz | die gekaufte Nebenversion, z. B. `1.1` | nur Fehlerbehebungen und Sicherheitsupdates 1.1.x |

- Eine volle Versionsnummer wie `1.1.4` bleibt fest auf dieser Version, auch bei Sicherheitsupdates.
- `latest` folgt der höchsten Version über alle Hauptversionen hinweg. Für den Betrieb raten wir davon ab.
- **Von der Beta zu 1.0:** Tragen Sie `1` bzw. `1.0` ein, legen Sie Ihre neue Lizenz in `license/` und führen Sie das Update aus.
- **Neue Nebenversion mit Versionslizenz:** Legen Sie zuerst die neue Lizenz in `license/`, tragen Sie dann z. B. `1.2` ein und führen Sie das Update aus.

## Update

```sh
docker compose pull && docker compose up -d
```

Kanäle laufen nie zurück: Eine Fehlerbehebung für eine ältere Linie (z. B. 1.3.5 nach 1.4.0) bewegt `1` und `latest` nicht.

Hat die neue Version Migrationen, sperrt `migrate` die App kurz aus. Dann erstellt der Dienst ein geprüftes Backup (`backups/<zeit>-pre-migrate-…`) und migriert. Danach starten `app`, `worker` und `scheduler` mit der neuen Version. Ohne ausstehende Migration entsteht kein Backup.

**Lizenz deckt die neue Version nicht ab:** Bei einer Versionslizenz stoppt `migrate` vor dem Backup und der Migration. Die Datenbank bleibt unverändert, die App startet nicht, und `docker compose logs migrate` zeigt `UPDATE STOPPED`. Sie haben drei Möglichkeiten:
- **Bei Ihrer Version bleiben:** `REPLIANCE_TAG` auf Ihre Nebenversion setzen, z. B. `1.1`, dann `docker compose pull && docker compose up -d`.
- **Neue Version kaufen:** die neue Lizenzdatei in `license/` legen, dann `docker compose up -d`.
- **Trotzdem aktualisieren:** `REPLIANCE_ALLOW_UNCOVERED_VERSION=1.2` (die neue Nebenversion) in `.env` setzen, dann `docker compose up -d`. Bestehendes bleibt bearbeitbar, Neues lässt sich nicht anlegen. Der Wert gilt nur für diese Nebenversion.

Hat die neue Version keine Migrationen, startet sie ohne diesen Halt, und die App läuft im Bearbeitungsmodus. Zurück geht es dann allein über `REPLIANCE_TAG`.

**Rückfall:** Scheitert die Migration, startet die App nicht. `docker compose up -d` meldet dann `service "migrate" didn't complete successfully`. `docker compose logs migrate` nennt das gültige Backup von vor dem Update und die vorherige Version.

Dieses Backup ist geschützt:
- Weitere Versuche (`up -d`) legen kein neues Backup an.
- Die Aufbewahrung löscht weder dieses Backup noch das jüngste Tages-Backup.
- Der Schutz endet, sobald eine Migration gelingt oder ein Backup zurückgespielt wird.

Der Rückweg:

```sh
# 1. in .env die vorherige Version eintragen, z. B. REPLIANCE_TAG=1.3.2
./repliance restore <backup-name>      # stoppt die App, spielt zurück, startet wieder
```

Migrationen gehen nur vorwärts. Zurück geht es deshalb immer über das Backup von vor dem Update.

Steht eine ältere Version auf einer neueren Datenbank, z. B. nach einem gescheiterten Update ohne Restore, brechen `migrate` und `app` mit „The database is newer than this image“ ab. Spielen Sie dann das Backup von vor dem Update zurück oder nutzen Sie die Version, die migriert hat.

## Backup

- **Täglich** um `REPLIANCE_BACKUP_TIME` (UTC) sichert der Dienst `backup` die Datenbank (`pg_dump`) und die Dateien (Nachweise, Uploads) nach `./backups/<zeit>-daily-…/`. Fehlt ein Backup der letzten 26 Stunden, sichert er sofort.
- **Geprüft:** Jedes Backup wird probeweise in eine Wegwerf-Datenbank eingespielt und je Tabelle gezählt (`counts.txt`). Prüfsummen stehen in `SHA256SUMS`. Erst dann gilt es (`VERIFIED`).
- **Aufbewahrung:** Es bleiben 14 tägliche, 8 wöchentliche und 5 Backups vor Migrationen. Täglich bzw. wöchentlich zählt jeweils das jüngste Backup des Tages bzw. der Woche. Die Werte stellen Sie über `REPLIANCE_BACKUP_KEEP_*` ein (je mindestens 1, sonst bricht der Dienst mit einer Meldung ab). Das gerade erstellte Backup bleibt immer erhalten.
- **Fehler** stehen in `docker compose logs backup`. Der Dienst ist dann `unhealthy`, bis wieder ein Backup gelingt. Überwachen Sie `docker compose ps` bzw. den Health-Status.
- **Im Panel:** Administratoren der Organisation sehen auf der Lizenzseite das letzte Backup samt Status. Ist der letzte Lauf fehlgeschlagen oder liegt das letzte erfolgreiche Backup mehr als 26 Stunden zurück, erscheint ein Hinweis in „Meine Aufgaben“. Zusätzlich geht einmal je Fehlerzustand eine E-Mail an die Administratoren.
- **Sofort sichern:** `./repliance backup-now` oder `docker compose run --rm --no-deps backup backup run manual`
- **Auflisten:** `./repliance backups`
- **Außer Haus:** Kopieren Sie `./backups` regelmäßig auf ein anderes System, z. B. per `sudo rsync`.
  - Die Dateien gehören root und sind nur für root lesbar (0700/0600), denn jedes Backup enthält den `APP_KEY` (Datei `app_key`).
  - Legen Sie Kopien außer Haus deshalb **verschlüsselt** ab, etwa mit `restic`, `borg` oder `age`, oder auf einem verschlüsselten Ziel.
- Abgebrochene Läufe (`*.partial`) räumt der nächste Lauf auf.

## Restore

```sh
./repliance restore <backup-name>
```

Das entspricht:

```sh
docker compose stop app worker scheduler
docker compose run --rm --no-deps backup backup restore <backup-name>
docker compose up -d
```

Ablauf:
1. **Erst prüfen.** Prüfsummen und die Dateizahl im Archiv werden kontrolliert. Der Dump wird in eine neue Datenbank eingespielt und je Tabelle gezählt. Weicht etwas ab, bleibt alles unverändert.
2. **Dann umschalten.** Die bisherige Datenbank bleibt als `repliance_before_<zeit>` erhalten, die bisherigen Dateien liegen im Volume unter `.before-restore-<zeit>`. Ein abweichender `APP_KEY` aus dem Backup wird übernommen, der alte bleibt gesichert.
3. **Automatisch zurück.** Scheitert ein Schritt nach dem Umschalten, stellt der Restore den vorherigen Stand selbst wieder her: Datenbank, Dateien und `APP_KEY`. Die nicht vollständig wiederhergestellte Datenbank bleibt dann als `repliance_failed_<zeit>` zur Analyse erhalten.
4. Das Image aus dem Backup wird nie automatisch gestartet. Welche Version das Backup erstellt hat, steht in der Ausgabe. Wollen Sie mit dieser Version weiterarbeiten, setzen Sie `REPLIANCE_TAG` entsprechend.

Den alten Stand räumen Sie auf, sobald alles geprüft ist:

```sh
docker compose exec pgsql dropdb -U postgres repliance_before_<zeit>
docker compose run --rm --no-deps --entrypoint sh backup -c 'rm -rf /app/storage/.before-restore-*'
```

**Neuer Server:** Repository klonen, `.env` und `backups/` übernehmen, `docker compose up -d`, dann `./repliance restore <backup-name>`.

## Lizenz

- Lizenzdateien (`*.repliance-license`) gehören in `license/`. Der Ordner ist für die App nur lesbar. Neue Dateien übernimmt die App beim Start des Schedulers, stündlich und spätestens nach zehn Minuten bei der nächsten Abfrage. Eine Verlängerung legen Sie einfach dazu.
- Liegen mehrere Dateien im Ordner, gilt die zuletzt ausgestellte. Dateien, die vor der aktuell gültigen Lizenz ausgestellt wurden, werden ignoriert (Eintrag im Log). Eine liegengebliebene alte Datei verdrängt so nie die neue. Eine schon übernommene Datei wird nicht noch einmal eingelesen.
- Gelesen werden nur reguläre Dateien bis 64 KB, keine symbolischen Links.
- Hochladen über die Lizenzseite in der App geht weiterhin.
- `./repliance license-status` liest den Ordner sofort ein und zeigt den Zustand.
- Ohne gültige Lizenz bleibt alles lesbar, Schreiben ist gesperrt.

<!-- WP-19 SMS-Eskalation -->
## SMS (optional)

Eskalationsstufen können zusätzlich eine kurze SMS senden. Sie enthält nur Art, Stufe, Frist, Einheit und, bei Konten, einen Link, nie Titel, Prüfgegenstand oder Namen. Den Versandweg legen Sie nur in `.env` fest, nie in der App:

| `SMS_SENDER` | Versand | Einstellungen |
| --- | --- | --- |
| `log` (Standard) | kein Versand | – |
| `telnyx` | über Ihr Telnyx-Konto | `SMS_FROM` (Absendernummer) und/oder `TELNYX_MESSAGING_PROFILE_ID`; API-Schlüssel mit `./repliance sms-secret` |
| `http` | über Ihr eigenes SMS-Gateway | `SMS_GATEWAY_URL` (https); Token mit `./repliance sms-secret` |
| `mail` | über ein Mail-zu-SMS-Gateway und Ihren SMTP-Server | `SMS_MAIL_ADDRESS`, z. B. `+{number}@sms.example.com` |

- **Geheimnisse:** `./repliance sms-secret` fragt den Schlüssel bzw. Token verdeckt ab, legt ihn je nach `SMS_SENDER` im Secret-Volume ab (`telnyx_key` oder `sms_gateway_token`) und startet die App neu. Wie beim SMTP-Passwort funktionieren `TELNYX_KEY` bzw. `SMS_GATEWAY_TOKEN` in `.env` weiterhin, sind aber in `docker inspect` sichtbar, und das Log warnt davor. Setzen Sie zuerst `SMS_SENDER` und rufen Sie dann `./repliance sms-secret` auf.
- **HTTP-Gateway:** Die App sendet `POST` mit JSON `{"to": "+43…", "text": "…"}` und `Authorization: Bearer <Token>`. Jede 2xx-Antwort gilt als angenommen. Nach 10 Sekunden ohne Antwort oder bei einem Fehler versucht es die Warteschlange erneut, insgesamt fünfmal.
- **Nummern:** Jede Person hinterlegt ihre Nummer selbst unter „Profil“. Sie gilt erst nach Bestätigung per Code. Administratoren sehen nur, ob eine Nummer hinterlegt ist.
- **Ohne Versandweg** (oder ohne bestätigte Nummer) bekommen Konten die E-Mail. Externe reine SMS-Empfänger werden übersprungen. Beides steht im Versandprotokoll der Aufgabe.
- **Prüfen:** In der App unter „Einstellungen → SMS“ (Recht „Einheiten verwalten“ an der Wurzel) stehen der aktive Versandweg ohne Geheimnisse und „Test-SMS senden“ an die eigene bestätigte Nummer. Kommt nichts an: `docker compose logs worker | grep -i sms`.
- Bei einer nur lesbaren Lizenz pausiert der Versand wie bei E-Mails.
<!-- Ende WP-19 -->

## Podman

`podman compose` nutzt dieselbe `compose.yaml` (ab Podman 4.7 mit Docker Compose v2 oder `podman-compose` ≥ 1.1, das `depends_on: condition` kann).
- Rootless läuft. Für Port 80/443 braucht der Proxy allerdings eigene Rechte.
- Mit SELinux (RHEL, Fedora) hängen Sie an die Bind-Mounts `:Z` an, also `./license:/app/license:ro,Z`, `./backups:/backups:Z` und `./initdb:/docker-entrypoint-initdb.d:ro,Z`. Am einfachsten geht das über eine `compose.override.yaml`.
- Für `./repliance` setzen Sie `COMPOSE="podman compose"`.

## Fehlerbehebung

| Bild | Lösung |
| --- | --- |
| `required variable REPLIANCE_TAG is missing a value` | Den Versionskanal in `.env` eintragen ([Versionen](#versionen)). |
| `UPDATE STOPPED: your license does not cover version …` | Versionskanal zurücksetzen oder neue Lizenz einlegen ([Update](#update)). |
| `migrate` endet mit Fehler | `docker compose logs migrate`: Dort stehen das Backup und der Rückweg ([Update](#update)). |
| `app` startet nicht: `TRUSTED_PROXIES …` | Tragen Sie die echte Proxy-Adresse ein ([Reverse Proxy](#reverse-proxy)). |
| `APP_URL must start with https://` | `APP_URL` korrigieren. |
| `DATABASE_URL is not supported` | `DATABASE_URL` aus `.env` entfernen. Passwörter stehen nur in den Volumes. |
| Anmeldung klappt nicht, Cookie fehlt | Rufen Sie die Seite nur über `https://` auf und prüfen Sie `X-Forwarded-Proto` am Proxy. |
| `backup` ist `unhealthy` | `docker compose logs backup`, Speicherplatz prüfen, dann `./repliance backup-now`. |
| Einrichtungslink verloren | `./repliance setup-token` |
| Lizenz wird nicht übernommen | `docker compose logs scheduler app \| grep -i license`. `key_unknown` bedeutet: Die Datei ist nicht für dieses Produkt signiert. |
| Mails kommen nicht an | `docker compose exec app repliance-entrypoint mail:test adresse@firma.de`. Das SMTP-Passwort setzen Sie mit `./repliance mail-password`. |
| `The database is newer than this image` | Spielen Sie das Backup von vor dem Update zurück oder nutzen Sie die neuere Version ([Update](#update)). |
| `app` ist `unhealthy` | Der Healthcheck prüft `/up` und die Datenbankverbindung der App-Rolle. Während einer Migration bzw. eines Restores ist die Rolle gesperrt. |

## Lizenzhinweis

Repliance ist proprietäre Software der blackcore GmbH. Die Nutzung ist nur mit einer gültigen Lizenz erlaubt (siehe [LICENSE.md](LICENSE.md)).
