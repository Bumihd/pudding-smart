# Pudding Smart 🐕

![Pudding, der gelbe Pixel-Hund](docs/pudding.png)

> **Kleines Spaßprojekt.** Pudding ist ein Hobby-Experiment. Kein Produkt, kein Support, keine
> Garantie, dass alles auf jedem Mac läuft. Issues und Ideen sind trotzdem willkommen.
>
> *A small fun project: a German-speaking pixel dog for the macOS desktop that reacts to hand
> gestures, objects and voice commands, fully offline.*

Ein gelber Pixel-Hund wohnt auf deinem Desktop (macOS, Apple Silicon). Er läuft über das Dock,
springt auf Fensterkanten, lässt dort die Beine baumeln und fällt erschrocken herunter, wenn du
das Fenster wegziehst. Er schaut per Webcam zu, reagiert auf Handgesten und Gegenstände und kommentiert alles auf Deutsch.


Das ist die schlaue Version mit Kamera, Mikrofon, lokalem LLM, Chat und Shortcuts. Die
verspielte Version ohne all das, nur Haustier plus Minigames, ist **Pudding Fun** (eigenes Repo).

**Voraussetzungen:** macOS auf Apple Silicon, Webcam und
Mikrofon, [uv](https://docs.astral.sh/uv/), Godot 4. Optional [LM Studio](https://lmstudio.ai) für
die Sprüche vom LLM, sonst kommen sie aus einer JSON-Datei. Sprache der Sprüche: Deutsch.

```
vision/  Python (uv): Webcam → MediaPipe-Gesten + YOLO26n, Mikrofon → Whisper → Events → ws://127.0.0.1:8765
         dog-desktop: Fensterpositionen + Hotkeys → ws://127.0.0.1:8766
pet/     Godot 4: durchsichtiges Overlay, Hund mit Plattform-Physik, Sprechblase, Sprüche
art/     Sprite-Generator (Python/Pillow) für pet/sprites/
start.sh startet alles
```

## Einrichten

Gebraucht werden [uv](https://docs.astral.sh/uv/) und Godot 4 (getestet mit 4.8). `start.sh` findet
uv auch unter `~/.local/bin` (Standalone-Installer) und Godot unter `/Applications` oder
`~/Applications`. Alternativ den Pfad per `GODOT=...` setzen.

```bash
curl -LsSf https://astral.sh/uv/install.sh | sh     # oder: brew install uv
# Godot: macOS-Zip von https://godotengine.org/download nach ~/Applications entpacken
./start.sh --setup    # einmalig mit Internet: Pakete und Modelle
./start.sh            # danach immer offline
```

`--setup` installiert die Python-Pakete (u.a. PyTorch) und lädt das MediaPipe-Gestenmodell, die
YOLO26n-Gewichte und das Whisper-Modell nach `vision/models/`. Das ist der einzige Schritt mit
Internet, siehe [Privacy](#privacy). Beim ersten echten Start fragt macOS nach dem Kamerazugriff für dein Terminal: erlauben unter
*Systemeinstellungen → Datenschutz & Sicherheit → Kamera*.

**Doppelklick-Start:** `./install_launcher.sh` legt `Pudding.command` (mit Hunde-Symbol) auf den
Schreibtisch. Ein Doppelklick öffnet ein Terminal-Fenster und startet alles, auch den
LM-Studio-Server mit dem Modell aus `pet/data/llm.json`. Das Fenster offen lassen. Startet es aus
der App „Terminal“, fragt macOS dort einmal nach Kamera und Mikrofon.

| Befehl | Wirkung |
|---|---|
| `./start.sh` | Kamera + Hund |
| `./start.sh --demo` | ohne Kamera, spielt alle Events im 8-s-Takt durch (Shortcuts nur vorgespielt) |
| `./start.sh --pet` | nur der Hund |
| `./start.sh --no-pet --debug` | nur Vision, mit Roh-Erkennungen im Log |
| `./start.sh --camera 1` | andere Kamera |
| `./start.sh --test-llm` | 5 Beispiel-Events an das LLM, Sprüche mit Quelle und Dauer ausgeben |
| `DOG_LLM=0 ./start.sh` | ohne LLM, nur JSON-Sprüche |
| `./start.sh --no-voice` | ohne Mikrofon/Wort-Erkennung |

Den Hund mit kurzem Klick streicheln oder wecken. Gedrückt halten oder ziehen hebt ihn hoch (er
zappelt), loslassen lässt ihn fallen, mit Schwung auch im Bogen. Rechtsklick auf den Hund öffnet
das Menü (dort auch Beenden). Klicks neben den Hund gehen ans Fenster dahinter.

## Gesten-Shortcuts (`config.json`)

| Geste | Aktion | Hund |
|---|---|---|
| ✌️ `Victory` | Screenshot (`screencapture -i`, Bereich/Fenster wählen) | bellt, versteckt sich während der Aufnahme |
| 👍 `Thumb_Up` | `open -a "Microsoft Edge"` | apportiert die App |
| 🤟 `ILoveYou` | `open -a "Microsoft Teams"` | apportiert die App |
| ☝️ `Pointing_Up` | `open -a "Microsoft Outlook"` | apportiert die App |
| ✋ `Open_Palm` 1,5 s halten | „Komm her" | rennt/springt zur Mitte unten, setzt sich, wedelt |
| ✊ `Closed_Fist` | nur Reaktion | duckt sich |
| 👎 `Thumb_Down` | nur Reaktion | schmollt |

- App-Namen, Aktionen und Haltezeiten stehen in `config.json` im Projektordner. Nach Änderungen neu starten.
- Shortcut-Gesten: 1 s stabil (Komm her 1,5 s), 10 s Cooldown pro Geste. Sie feuern erst wieder,
  nachdem die Hand zwischendurch weg war. Alle anderen Gesten: 1 s, 60 s Cooldown. Objekte: 1 s, 30 s Cooldown (`config.json` → `objects`).
- **Hotkey ⌃⌥⌘G** (`shortcuts.hotkey`) schaltet die App-Gesten (Screenshot, Apps) ein und aus.
  Ausgeschaltet reagiert der Hund auf diese Gesten nur noch. „Komm her" bleibt immer aktiv.
  Der Hotkey läuft im `dog-desktop`-Helper über `RegisterEventHotKey` und braucht keine
  Bedienungshilfen-Berechtigung.
- Screenshots landen auf dem Schreibtisch (`screenshot.folder`). Beim ersten Mal fragt macOS evtl.
  nach der Bildschirmaufnahme-Berechtigung für dein Terminal.
- `./start.sh --demo` spielt die Shortcuts nur vor, es öffnet sich keine App.

## Diagnose (⌃⌥⌘D)

**⌃⌥⌘D** oder Rechtsklick → *Diagnose an* öffnet rechts unten ein Fenster, das live zeigt:

- **Kamera:** Bilder pro Sekunde, Hand und Zeigefinger erkannt, rohe Geste mit Sicherheit, Fortschritt
  der Kreisgeste (und warum sie nicht zählt: „Linie, kein Kreis“, „zu klein“ …), jeder Gegenstand ab
  20 % mit Sicherheit, Größe im Bild und Grund (✓ zählt, ✗ unsicher / zu klein), dazu der Fortschritt
  bis zum Event (0,5/1,0 s) oder die verbleibende Pause.
- **Mikrofon:** Pegel gegen die Sprechschwelle, zuletzt erkannter Befehl mit Dauer. Sätze ohne
  „Pudding“ erscheinen nur als „X Wörter verworfen“, nie als Text.
- **Hund:** Zustand, Tageszeit, wann er wieder sprechen darf, und die letzten Entscheidungen
  („Geste Thumb_Up erkannt → Aktion open_app“, „Befehl fly ging nicht (Zustand air)“ …).

Es wird nichts gespeichert: Das Fenster ist reine Anzeige. Wenn etwas nicht klappt, Diagnose an,
nachstellen und einen Screenshot des Fensters in ein Issue hängen.

## Tricks, Menü und Alltag

- **Rechtsklick auf den Hund** öffnet ein Menü: Füttern (Knochen ziehen), Rolle, Sitz, Schlafen,
  Stumm, Gesten an/aus, Beenden. Ein Klick daneben schließt es.
- **Füttern:** Knochen aus dem Menü ziehen (oder anklicken und dann irgendwo ablegen). Auf dem Hund
  frisst er sofort, sonst fällt der Knochen zu Boden und Pudding rennt hin.
- **Rolle:** Zeigefinger in der Luft kreisen lassen (eigene Erkennung über die Hand-Landmarks,
  dafür läuft die Kamera mit 12 statt 4 Bildern/s, solange eine Hand im Bild ist), im Chat `/rolle`,
  per Sprache „Pudding, Rolle“ oder übers Menü. Danach wartet er 5 s auf Lob: Daumen hoch, ein Klick
  oder „braver Hund“ gibt einen Freudensprung, sonst seufzt er beleidigt. Während er wartet, öffnet
  Daumen hoch nicht Edge. Pointing_Up (Outlook) zählt nur, wenn der Finger ruhig ist.
- **Tagesrhythmus** (`config.json` → `daily`): morgens verschlafen (gähnt, läuft langsamer, döst),
  mittags hungrig (bettelt), ab 22 Uhr gähnt er und legt sich lange schlafen.
- **Pausen-Erinnerung** (`break`): nach 90 Minuten ohne Pause (5 min ohne Maus/Tastatur) bringt er
  einen Ball und schaut auffordernd. Klick auf ihn = Pause angenommen. Danach alle 30 min erneut.
- **Regenbogen-Flug** (`rainbow`): alle 25–60 Minuten fliegt er mit Regenbogen-Spur quer über den
  Bildschirm und kommt von rechts zurück nach Hause. Im Chat auch mit `/flieg`.
- **Sounds** (`sound`): nur zwei, sehr leise: ein gedämpftes „Wuff“ bei „Komm her“ und ein kleines Fiepen beim
  Klick (höchstens alle 8 s). Lautstärke Standard 20 %. **⌃⌥⌘S** schaltet stumm. Automatisch stumm,
  solange ein anderes Programm vom Mikrofon aufnimmt (Teams, Zoom, Webex …), erkannt über CoreAudio.
  Die Sounds sind mit `art/generate_sounds.py` synthetisiert (CC0, kein fremdes Material).

## Chat mit Pudding (Doppelklick)

- **Doppelklick auf den Hund** öffnet ein kleines Chatfenster direkt über ihm. Befehle: `/rolle`, `/flieg`. Enter sendet,
  Shift+Enter macht eine neue Zeile, Esc oder ein Klick daneben schließt es (ein Doppelklick auf den
  Hund auch). Solange es offen ist, nimmt das Overlay alle Klicks an; danach gehen sie wieder durch.
- Pudding setzt sich, schaut zum Fenster und wackelt beim Nachdenken mit den Ohren. Die Antwort
  kommt gestreamt Wort für Wort von LM Studio.
- **Klemmbrett-Button** unter jeder Antwort: kopiert die Antwort, bei Code nur den Codeblock. Pudding
  freut sich kurz, daneben steht „kopiert!“.
- Verlauf: die letzten 6 Nachrichten, auch als Kontext fürs Modell. Ist das Fenster 5 Minuten zu,
  wird er gelöscht.
- Eigener Systemprompt, getrennt von den Sprüchen: `pet/data/llm.json` → `chat` (max_tokens 350,
  temperature 0.6, reasoning aus, Beispiel-Dialoge in `chat.examples`, Details unter
  „LLM als Spruchquelle“). Ohne LM Studio: „*legt Pfote auf die Tastatur* Mein Gehirn schläft.“
- Nach dem Chat (und nach einem Klick auf den Hund) bekommt die App, in der du vorher warst, den Fokus
  zurück. Die merkt sich der Desktop-Helper.
- Ohne Fenster testen:
  ```bash
  Q="Wie viele Beine hat eine Spinne?" ~/Applications/Godot.app/Contents/MacOS/Godot --headless --path pet -s res://tools/chat_cli.gd
  ```

## Wort-Erkennung (`config.json` → `voice`)

- Läuft lokal mit [faster-whisper](https://github.com/SYSTRAN/faster-whisper) (Modell `small`,
  ca. 480 MB, per `./start.sh --setup` nach `vision/models/whisper`). Nichts geht ins Internet, Audio
  bleibt nur im RAM. Eine Erkennung dauert etwa 0,75 s.
- Kommandos brauchen das Weckwort: „Pudding, komm her“. Nur „Pudding“: er setzt sich und schaut.
- Standard-Kommandos: komm her, sitz, platz (schlafen), spring (auf ein Fenster), braver hund,
  nein (schmollt), foto/screenshot, outlook/mails, teams, edge/browser. Weitere in `voice.commands`.
  Kurze Wörter (bis 4 Buchstaben) müssen exakt passen, sonst würde „ein Foto“ zu „nein“.
- Screenshot und Apps per Sprache folgen dem App-Gesten-Hotkey ⌃⌥⌘G.
- Beim ersten Start fragt macOS nach dem Mikrofon für dein Terminal.
- Läuft in einem eigenen Prozess (`[voice]` im Log). faster-whisper bringt PyAV mit, dessen
  Kamera-Klassen mit OpenCV kollidieren; im selben Prozess würde die Kamera nicht mehr aufgehen.
- Im Log stehen nur erkannte Kommandos, keine anderen Gespräche.

**Hotkey ⌃⌥⌘M** (`sensors.hotkey`) schaltet Kamera und Mikrofon zusammen ab und wieder an. Die
Kamera wird dann wirklich freigegeben (Lämpchen aus) und der Mikrofon-Stream geschlossen. Der Hund
sagt dir, ob beides an oder aus ist.

## Sprüche

- Pudding spricht **höchstens alle 3 Minuten** (`speech.min_interval_s`), sonst bleibt es bei der
  Animation. Ausnahmen: Hotkey-Rückmeldung, fehlende App und Tschüss.
- Quelle: erst LM Studio, sonst `pet/data/lines.json`. Die JSON-Sprüche folgen denselben Regeln wie
  der LLM-Prompt: Pudding-Charakter, höchstens 8 Wörter (Aktionen in `*...*` zählen nicht),
  Hundelogik, keine Emojis. 8 Varianten pro Event, nie zweimal hintereinander dieselbe.

## Leben auf dem Desktop

- **Fenster** (`vision/dog_vision/desktop.py`): liest alle 500 ms per `CGWindowListCopyWindowInfo`
  Position und Größe der normalen App-Fenster. Dafür braucht es keine Bildschirmaufnahme-Berechtigung,
  Titel und Inhalte werden nicht gelesen. Daraus werden die *sichtbaren* Stücke der Oberkanten:
  Was ein Fenster weiter vorn verdeckt, fällt weg. Debug: `uv run --directory vision dog-desktop --print`
- **Overlay**: Das Godot-Fenster liegt durchsichtig über dem ganzen Hauptbildschirm (unter der
  Menüleiste). Nur das Rechteck um den Hund nimmt Klicks an, solange du ihn hältst das ganze Fenster.
- **Zuhause** (`config.json` → `home`): Pudding lebt unten rechts (Standard: rechte 12 % des
  Bildschirms). Dort läuft und schläft er, und er springt nur auf Fenster in der Nähe. Landet er
  woanders, läuft er zurück.
- **Physik** (`pet/scripts/dog.gd`): Schwerkraft, Sprung im Bogen auf Fensterkanten (beliebig hoch,
  der Bogen bleibt unter der Menüleiste), Ausholen und Landen mit Squash & Stretch. Kanten sind nur
  von oben begehbar.
- **Fällt herunter**, wenn sein Fenster verschoben, geschlossen oder an seiner Stelle verdeckt wird.
  Dann mit erschrockenem Gesicht und Spruch (`pet:fell`).
- **Ab und zu** setzt er sich an eine Fensterecke und lässt die Beine baumeln, oder er hält zu Hause
  am Boden ein Nickerchen. Nach 4 min ohne Interaktion schläft er dort, bis du ihn weckst.
- Läuft der Helper nicht, lebt der Hund einfach am Boden.
- Physik-Test ohne Fenster: `~/Applications/Godot.app/Contents/MacOS/Godot --headless --path pet -s res://tools/test_physics.gd`

## Vision-Service

- 4 FPS, Frames bleiben nur im Speicher, nichts wird gespeichert.
- Gesten: `Thumb_Up`, `Thumb_Down`, `Open_Palm`, `Closed_Fist`, `Victory`, `ILoveYou`
- Objekte: `cup`, `cell phone`, `banana`, `scissors`, `cat`, `pizza`, `person`
- Gegenstände (`config.json` → `objects`): zählen ab 35 % Sicherheit (Tasse 55 %, Person 50 %) und
  nur, wenn sie mindestens 1,2 % des Bildes füllen. So lösen kleine Dinge im Hintergrund nichts aus.
  Erkennt er zu wenig, `min_conf` senken; erkennt er Dinge, die nicht da sind, erhöhen.
- Entprellung (`dog_vision/debounce.py`): Ein Label muss ≥ 1 s stabil sein. Danach gilt 60 s
  Cooldown pro Label, und es feuert erst wieder, nachdem es zwischendurch weg war. So meldet eine
  dauerhaft sichtbare Tasse oder Person nicht jede Minute.
- Event: `{"type": "gesture", "label": "Thumb_Up", "confidence": 0.91, "ts": 1734380000.1}`

Optionen: `uv run --directory vision dog-vision --help`

## Pet anpassen

- **Reaktionen** (`pet/data/reactions.json`): Event → State + Dauer.
  States: `idle walk sleep happy sad scared jealous beg cower sulk sit`. Dazu kommen
  `jump land fall held dangle fetch bark`, die der Hund selbst steuert.
- **Sprüche** (`pet/data/lines.json`): mehrere Varianten pro Event. Platzhalter `{hour}`,
  `{minute}`, `{weekday}`, `{state}`, `{label}`. Fehlt ein Key, greift z.B. `object:*`.
- **Sprites** (`pet/sprites/`): 32×32-PNGs, im Pet 2× skaliert (64 pt). Erzeugt werden sie von
  `uv run art/generate_sprites.py`. Das Script legt auch eine Übersicht an (`art/preview.png`) und
  animierte GIFs (`art/preview/<state>.gif`).
  - Jede Datei `<state>_<n>.png` ist ein Frame: transparent, Hund schaut nach rechts, Pfoten auf
    Zeile 29, Hundemitte bei x=18.
  - `animations.json` legt pro State Reihenfolge und Dauer fest: `[[frame, ms], ...]`. So kann ein
    Frame mehrfach vorkommen, z.B. fürs Blinzeln. `floor_row` ist die Konturzeile direkt über dem
    Boden: 30, nur bei `dangle` 23 (Hinterteil auf der Kante, Beine hängen darunter).
  - `jump` wird nicht abgespielt, sondern nach Bewegung gewählt: 0 Ausholen, 1 Absprung,
    2 Steigen, 3 Scheitel, 4 Sinken.
  - In Aseprite einfach die PNGs gleichnamig überschreiben. Danach das Script **nicht** erneut
    laufen lassen, sonst überschreibt es deine Grafiken.
- **Neues Event**: in `vision/dog_vision/detectors.py` zu `GESTURES` oder `OBJECTS` hinzufügen.
  Dazu je einen Eintrag in `reactions.json` und `lines.json`.

## LLM als Spruchquelle (Pudding)

Sprüche kommen zuerst von einem lokalen LLM über LM Studio (OpenAI-kompatibel). Konfiguriert wird
in `pet/data/llm.json`: URL, Modell (`google/gemma-4-e4b`, ~7 GB RAM), Systemprompt,
`temperature` 0.7, `top_p` 0.9, `max_tokens` 24 und 3 s Timeout (gemessen: 0,3–0,6 s pro Spruch).
Klappt das nicht, nimmt `LineService` die JSON-Sprüche aus `pet/data/lines.json`.

- **Wie die Qualität zustande kommt** (statt Fine-Tuning, siehe unten):
  - Systemprompt verlangt einfaches, korrektes Deutsch, keine erfundenen Wörter, höchstens eine Aktion.
  - Few-Shot-Beispiele pro Event in `pet/data/llm_examples.json` (ohne `*starrt*`, das hat das
    Modell sonst fast jedem Spruch vorangestellt).
  - **Der Code würfelt die Aktion**: pro Spruch je ein Drittel „ohne Aktion“, „Aktion vorne“,
    „Aktion hinten“, mit drei zufälligen, zuletzt nicht benutzten Aktionen als Vorschlag.
  - Niedrigere Temperatur (0.9 → 0.7) und `top_p` 0.9 gegen kaputte Wörter wie „*Schnゅüffft*“.
- **Chat**: eigener Systemprompt mit klaren Regeln (erster Satz beantwortet die Frage, 2–4 ganze
  Sätze, höchstens 60 Wörter, duzen, höchstens eine Aktion aus einer festen Liste; Code vollständig
  im Markdown-Codeblock, Listen nummeriert). Dazu vier Beispiel-Dialoge in `chat.examples`
  (Fakt, Shell-Befehl, Liste, Smalltalk), die vor dem Verlauf mitgeschickt werden. Temperatur 0.6,
  `max_tokens` 350, damit Code nicht abgeschnitten wird. Antworten kommen in 0,7–3 s.

- **Start**: `start.sh` prüft, ob der LM-Studio-Server antwortet. Wenn nicht, startet es ihn mit
  `lms server start` und lädt das Modell vor (`lms load`). Ohne LM Studio läuft der Hund normal
  weiter, nur ohne LLM.
- **Kontext pro Anfrage**: das Event (z.B. `cup`, `Thumb_Down`), Wochentag und Uhrzeit, wie oft das
  Event heute schon kam, und die letzten 10 Sprüche, damit sich nichts wiederholt. Die Tageszählung
  liegt in `user://event_counts.json`.
- **Gemma 4 denkt standardmäßig nach** und verbraucht damit alle Tokens. Deshalb wird
  `"reasoning_effort": "none"` mitgeschickt (Sprüche und Chat).
- **Säubern** (`clean()` in `scripts/lines/llm_line_provider.gd`): Thinking-Tags, Anführungszeichen,
  Vorspann wie „Pudding:“, Emojis und weitere Zeilen werden entfernt. Aktionen werden vereinheitlicht
  („*Starrt Tasse an.*“ → „*starrt Tasse an*“), nur die erste Aktion bleibt. Aktionen zählen nicht
  zu den 8 Wörtern. Bei mehr als 8 Wörtern wird am Satzende oder mit „…“ gekürzt. Mehr als
  14 Wörter, eine reine Aktion, nicht-lateinische Zeichen oder eine Wiederholung führen zum Fallback.
- **Andere Modelle** testen: `DOG_LLM_MODEL=qwen/qwen3.6-35b-a3b ./start.sh --test-llm` (gilt auch
  für den Chat). Qwen 3.6 35B-A3B ist bei Fakten und Shell-Befehlen sicherer und ähnlich schnell
  (~0,4–0,5 s pro Spruch), braucht aber ~19 GB RAM statt ~7 GB. Die Sprüche sind nicht besser.
  Deshalb bleibt Gemma 4 E4B der Standard.
- **Fine-Tuning (LoRA mit mlx-lm)** wäre möglich, lohnt sich aber derzeit nicht: Es bräuchte einige
  hundert handverlesene Pudding-Antworten, `mlx-lm` als zusätzlichen Download, Training und Fusen
  des 4-Bit-Modells, und ein eigenes Modell in LM Studio. Es verbessert den Stil, nicht das Wissen
  oder die Grammatik eines 4B-Modells. Prompt, Beispiele, Sampling und `clean()` haben die
  sichtbaren Probleme (*starrt*-Anfang, Aktionsflut, Telegrammdeutsch, Länge) schon behoben.
- **Ausfälle**: Bei einem Verbindungsfehler oder zwei Timeouts in Folge pausiert das LLM für 30 s.
  So wartet nicht jedes Event 3 s.
- **Technische Meldungen** (`system:*`, z.B. Kamera weg oder Tschüss) kommen immer sofort aus der JSON.
- Andere Quelle: `DOG_LLM_URL=http://host:port/v1 ./start.sh`. Eigene Quellen können
  `scripts/lines/line_provider.gd` erweitern.

## Privacy

Zur Laufzeit gehen keine Daten nach außen. Internet braucht nur `./start.sh --setup` (Pakete und
Modelle laden).

- **Ultralytics-Telemetrie aus:** Ultralytics schickt standardmäßig anonyme Nutzungsdaten an Google
  Analytics und prüft beim Import per DNS, ob Internet da ist. `vision/dog_vision/offline.py` setzt
  vor jedem Import `YOLO_OFFLINE=1` und erzwingt beim Laden der Gewichte `settings.update({"sync": False})`.
  Zusätzlich wird der Event-Sammler im laufenden Prozess abgeschaltet. Das steht fest im Code, nicht in
  einer Einstellung.
- **Modelle nur lokal:** Gestenmodell, YOLO26n und Whisper werden nur aus `vision/models/` geladen
  (Whisper mit `local_files_only`, dazu `HF_HUB_OFFLINE=1`). Fehlt eine Datei, bricht der Start mit
  einem Hinweis auf `--setup` ab, statt sie nachzuladen. `start.sh` setzt außerdem `UV_OFFLINE=1`,
  damit auch uv nichts nachlädt.
- **Server nur auf 127.0.0.1:** Vision (8765), Desktop-Helper (8766) und der Test-Server binden fest
  an `127.0.0.1`, eine `--host`-Option gibt es nicht mehr. LM Studio wird mit `--bind 127.0.0.1`
  gestartet. Der Hund akzeptiert als LLM-Adresse nur `localhost`, `127.0.0.1` oder `::1`. Jede
  andere Adresse (auch per `DOG_LLM_URL`) schaltet das LLM ab.
- **Keine Aufnahmen:** Kamerabilder und Audio leben nur im Arbeitsspeicher und werden nach der
  Auswertung verworfen. Fenster werden nur nach Position und Größe abgefragt, nicht nach Titel oder
  Inhalt. Mit ⌃⌥⌘M sind Kamera und Mikrofon ganz aus.
- **Geprüft** mit einem Python-Audit-Hook (DNS, Verbindungen, URL-Aufrufe) und `lsof`: Beim Laden aller
  Modelle und bei der Erkennung gibt es keinen Netzwerkzugriff. Die Server lauschen nur auf `127.0.0.1`.
- **Außerhalb dieses Projekts:** LM Studio und Godot sind eigene Programme mit eigenen Einstellungen
  (z.B. Update-Prüfung in LM Studio).

## Lizenz

[AGPL-3.0](LICENSE). Der Grund: Die Objekterkennung nutzt [Ultralytics YOLO](https://github.com/ultralytics/ultralytics),
das unter AGPL-3.0 steht. Wer nur das Haustier ohne Kamera will, findet in **Pudding Fun** eine
MIT-lizenzierte Version.

Verwendete Projekte und Modelle (werden per `./start.sh --setup` geladen, nicht mitgeliefert):

| Was | Lizenz |
|---|---|
| [Godot Engine](https://godotengine.org) | MIT |
| [Ultralytics](https://github.com/ultralytics/ultralytics) und YOLO26n-Gewichte | AGPL-3.0 |
| [MediaPipe](https://github.com/google-ai-edge/mediapipe) und Gesture-Recognizer-Modell | Apache-2.0 |
| [faster-whisper](https://github.com/SYSTRAN/faster-whisper) / Whisper `small` | MIT |
| OpenCV, websockets, sounddevice, PyObjC, quickmachotkey | Apache-2.0 / BSD / MIT |

Alle Sprites und Sounds in diesem Repo sind per Code erzeugt (`art/`), ohne fremdes Material.
