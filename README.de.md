<p align="center"><img src="docs/icon.png" width="128" alt="MirrorAct-Symbol"></p>

# MirrorAct

iPhone, iPad oder Android-Telefon auf dem Mac spiegeln, rahmen und aufnehmen – per Kabel oder kabellos.
Open Source, ohne Telemetrie: Alles bleibt auf deinem Mac, ausser du wählst zum Übersetzen einen
Online-Dienst oder lässt über die Fernsteuerungs-API ein Programm herein.

*English: [README.md](README.md)*

<p align="center"><img src="docs/mirror.jpg" width="800" alt="MirrorAct spiegelt ein iPhone, mit Werkzeugleiste und Stil-Panel"></p>

## Warum

Apples *iPhone Mirroring* gibt es in der EU nicht; Apple begründet das mit dem Digital Markets
Act. Daher der Name. MirrorAct zeigt den Bildschirm von iPhone, iPad oder Android-Telefon im
Gerätrahmen auf dem Mac – für Demos, Präsentationen, Screenshots und Bildschirmaufnahmen.
Android-Telefone und, mit einem kleinen Test-Agent, auch iPhone und iPad lassen sich dabei mit Maus
und Tastatur bedienen – und über die experimentelle Fernsteuerungs-API auch von Skripten und
KI-Agenten wie Claude Code.

## Loslegen

### 1. Installieren

Mit [Homebrew](https://brew.sh):

```bash
brew install --cask sopitz/tap/mirroract
```

Oder `MirrorAct-<version>.zip` unter [Releases](https://github.com/sopitz/MirrorAct/releases)
laden, entpacken und MirrorAct in den Ordner Programme ziehen. MirrorAct braucht macOS 15 oder
neuer auf einem Mac mit Apple Silicon. Die App ist mit einer Developer ID signiert und von Apple
notarisiert. Aktualisieren mit `brew upgrade --cask mirroract`.

### 2. Gerät verbinden

MirrorAct öffnen. Das Startfenster zeigt deine Geräte, den Code für kabellos und eine Anleitung
zum Verbinden.

- **iPhone oder iPad per Kabel:** Gerät anschliessen und entsperren, «Diesem Computer vertrauen» bestätigen, dann im Startfenster anklicken. Beim ersten Mal fragt macOS nach dem Kamerazugriff – so stellt macOS den Gerätebildschirm bereit.
- **iPhone oder iPad kabellos:** Auf dem Gerät Kontrollzentrum → Bildschirmsynchronisierung → «MirrorAct». Beim ersten Mal den Code aus dem Startfenster eingeben. Erscheint «MirrorAct» nicht, in macOS den AirPlay-Empfänger einschalten (Allgemein → AirDrop & Handoff).
- **Android-Telefon:** MirrorAct braucht adb, aus Homebrew (`brew install android-platform-tools`) oder aus dem Android-SDK (`~/Library/Android/sdk`). Einmalig USB-Debugging einschalten (Einstellungen → Telefoninfo → siebenmal auf «Build-Nummer» tippen, dann Einstellungen → Entwickleroptionen → USB-Debugging), Telefon anschliessen, auf dem Telefon «Zulassen» tippen und es im Startfenster anklicken. Für WLAN: Rechtsklick auf das Telefon im Startfenster → «WLAN statt Kabel verwenden» und danach das Kabel abziehen – ein offenes Fenster läuft über WLAN weiter –, oder ohne Kabel unter Gerät verbinden → Android koppeln (ab Android 11).

**Menüleiste statt Dock:** Unter Einstellungen → Allgemein → Menüleiste «In der Menüleiste statt
im Dock zeigen» einschalten. MirrorAct startet dann ohne Fenster und ohne Dock-Symbol und zeigt
deine Geräte, den AirPlay-Namen und den Code in einem Panel unter seinem Symbol in der Menüleiste;
von dort spiegelst du ein Gerät oder öffnest Startfenster, Editor und Einstellungen. Die
Spiegelfenster behalten ihre Werkzeugleiste und das Rechtsklick-Menü. Mit «Dock-Symbol zeigen,
solange ein Fenster offen ist» erscheinen das Dock-Symbol und die Menüs wieder, solange ein Fenster
von MirrorAct offen ist – so funktionieren ⌘-Tab und das Menü «Gerät» auch für die Spiegelfenster.
Unter macOS 27 (geprüft bis 27.2) kann eine App, die das Dock verlassen hat, nicht zurück, solange
sie läuft: Dort wirkt diese Option nicht, und das Ausschalten der Menüleiste wirkt erst nach einem
Neustart.

### 3. Rahmen, festhalten, präsentieren

Das Spiegelfenster zeigt nur das Gerät im Rahmen. Fährt die Maus darüber, erscheint daneben eine
Werkzeugleiste; ein Rechtsklick zeigt alle Funktionen.

- Am Gerät ziehen verschiebt das Fenster, an seinem Umriss ziehen ändert die Grösse, an jeder Kante und Ecke. Auch Auf- und Zuziehen mit zwei Fingern auf dem Trackpad und ⌘+ / ⌘− ändern sie. Das Gerät behält seine Form, und das Fenster jedes Geräts öffnet sich wieder in der Grösse und an dem Ort, wo du es gelassen hast.
- ⌘S macht einen Screenshot, ⌘R startet und beendet eine Aufnahme. Screenshots lassen sich direkt aus dem Fenster ziehen.
- ⌘K öffnet das Stil-Panel: Grösse, Rahmenfarbe, Hintergrund, Abstand, Schatten, Format.
- ⌃⌘F präsentiert das Gerät im Vollbild auf dem Hintergrund. Esc, nochmals ⌃⌘F oder «Präsentation beenden» oben links beenden es; der Knopf erscheint, sobald sich die Maus bewegt.
- ⌘E öffnet den Editor, für Screenshots und Aufnahmen, die du schon hast.

## Screenshots

| Startfenster | Editor |
|---|---|
| <img src="docs/start-window.jpg" alt="Startfenster mit Gerätekarten, Code für kabellos und Anleitung"> | <img src="docs/editor.jpg" alt="Editor rahmt einen Screenshot auf einem Verlauf in 16:9"> |

**Ergebnis:** ein gerahmter Screenshot auf einem Verlauf, direkt aus dem Spiegelfenster

<img src="docs/framed.jpg" width="800" alt="Gerahmter iPhone-Screenshot auf blauem Verlauf">

**Menüleiste statt Dock:** Geräte, AirPlay-Name und Code unter dem Symbol in der Menüleiste

<img src="docs/menu-bar.jpg" width="800" alt="Panel von MirrorAct unter seinem Symbol in der Menüleiste, mit drei Geräten, dem Code für kabellos und den Befehlen">

**iPhone Duo:** der Rahmen folgt dem Telefon, wenn es zu- oder aufgeklappt wird

| Zugeklappt | Aufgeklappt |
|---|---|
| <img src="docs/iphone-duo-closed.jpg" alt="iPhone Duo zugeklappt, gerahmt auf blauem Verlauf, mit dem Scharnier links"> | <img src="docs/iphone-duo-open.jpg" alt="iPhone Duo aufgeklappt, gerahmt auf blauem Verlauf"> |

**Übersetzen** (experimentell): ein Android-Telefon mit deutscher Einstellungen-App, auf Englisch gezeigt

<img src="docs/translate.jpg" width="800" alt="MirrorAct spiegelt ein Android-Telefon mit deutscher Einstellungen-App, die mit eingeschaltetem «Übersetzen» auf Englisch erscheint, neben Werkzeugleiste und Stil-Panel">

Die Bilder zeigen die englische Oberfläche.

## Funktionen

- **Kabel (USB):** Bildabgriff wie bei QuickTime (CoreMediaIO, AVFoundation). Geringste Verzögerung, mit Ton.
- **Kabellos:** eigener AirPlay-Empfänger für die Bildschirmsynchronisierung. VideoToolbox dekodiert ohne Puffer, Ton inklusive. Neben dem WLAN bietet er sich auch über AWDL an (Apples Direktfunk), damit es auch klappt, wenn der Router Bonjour nicht weiterleitet.
- **Android:** über USB-Debugging, per Kabel oder WLAN, mit dem Server von [scrcpy](https://github.com/Genymobile/scrcpy) auf dem Telefon: Video ohne Puffer dekodiert, Ton ab Android 11, Bedienen mit Maus, Trackpad und Tastatur, Zwischenablage in beide Richtungen; siehe [Android-Telefon bedienen](#android-telefon-bedienen).
- **iPhone und iPad bedienen** (optional, für Entwickler): Maus, Trackpad und Tastatur über einen Test-Agent auf dem Gerät (WebDriverAgent), per Kabel oder kabellos; siehe [iPhone oder iPad bedienen](#iphone-oder-ipad-bedienen).
- **Gerätrahmen** pro Modell gezeichnet: Notch, Dynamic Island, Home-Button, iPad, iPhone Duo zu- und aufgeklappt, Android mit Kameraloch (Lage und Eckenradius liest MirrorAct vom Telefon), hoch und quer. Sieben Rahmenfarben.
- **Fenster ohne Leiste:** nur das Gerät auf dem Schreibtisch. Fährt die Maus darüber, erscheint daneben eine Werkzeugleiste: Aufnahme, Foto, Ton, Oben, Vollbild, Stil, und mit eingeschalteten experimentellen Funktionen auch Text und Übersetzen. Ein Rechtsklick zeigt alle Funktionen.
- **Jede Grösse, jeder Ort:** Wer am Umriss des Geräts zieht, an einer Kante oder Ecke, macht das Fenster grösser oder kleiner wie jedes andere Fenster: Das Gerät behält seine Form, und die gegenüberliegende Seite oder Ecke bleibt, wo sie ist. Auch Auf- und Zuziehen mit zwei Fingern auf dem Trackpad, ⌘+ und ⌘− ändern die Grösse, von einem Viertel der Gerätegrösse in Punkten bis zum Dreifachen. Eine App, die Fenster in eine Hälfte oder ein Viertel des Bildschirms setzt, bekommt das grösste Gerät, das dort hineinpasst: Das Fenster ist so breit oder so hoch wie dieser Teil des Bildschirms, nicht beides. MirrorAct merkt sich Grösse und Ort des Fensters für jedes Gerät und öffnet es beim nächsten Mal dort; ein Fenster, das nie verschoben oder in der Grösse geändert wurde, wird an den Bildschirm angepasst und zentriert.
- **Menüleiste statt Dock** (optional): MirrorAct in der Menüleiste statt im Dock, mit Geräten, AirPlay-Name und Code in einem Panel; auf Wunsch mit Dock-Symbol, solange eines seiner Fenster offen ist.
- **Immer im Vordergrund** (⌘T): das Spiegelfenster schwebt über anderen Fenstern. Mit «Auch über Vollbild-Apps» (Einstellungen → Allgemein, Menü «Gerät» oder Rechtsklick) erscheint es auch auf jedem Schreibtisch und über anderen Apps im Vollbild; ein Klick darauf holt MirrorAct dann nicht mehr nach vorn.
- **Stil-Panel:** Grösse (lebensgross, pixelgenau, punktgenau, Bildschirm füllen), Rahmen an/aus, Rahmenfarbe, Hintergrund (transparent, Verläufe, Farbe, Bild), Abstand, Schatten, Format (1:1, 16:9, 9:16, 4:3).
- **Screenshots und Aufnahmen** mit oder ohne Rahmen und Hintergrund. Mit transparentem Hintergrund entstehen PNG bzw. HEVC mit Alpha für Keynote und Schnittprogramme, sonst H.264. Screenshots lassen sich direkt aus dem Fenster ziehen.
- **Text auf dem Bildschirm** (experimentell, aus, bis man unter Einstellungen → Allgemein «Experimentelle Funktionen» einschaltet): «Text» kopiert den Text auf dem Gerätebildschirm in die Zwischenablage (Apples Vision, auf dem Mac). «Übersetzen» zeigt den Bildschirm in einer anderen Sprache, an Ort und Stelle und auch beim Scrollen, ebenso in Screenshots, Aufnahmen und beim Präsentieren. Übersetzt wird auf dem Mac (Apples Translation-Framework) oder von einem Sprachmodell-Dienst mit eigenem API-Schlüssel (OpenAI, Anthropic, Google Gemini, Mistral, xAI, DeepSeek, Groq, OpenRouter, Azure OpenAI, Ollama, LM Studio oder jeder OpenAI-kompatible Server); siehe [Text kopieren und übersetzen](#text-kopieren-und-übersetzen).
- **Fernsteuerung (API und MCP)** (experimentell, aus, bis man unter Einstellungen → Allgemein «Experimentelle Funktionen» und unter Einstellungen → Fernsteuerung die API einschaltet): Programme und KI-Agenten wie Claude Code sehen und bedienen die gespiegelten Geräte – Screenshots, Tippen, Wischen, Scrollen, Schreiben, Tasten, den Text und die Bedienelemente auf dem Bildschirm, Aufnahmen – über eine REST-API oder als MCP-Server, mit einem Token, das man ihnen gibt; siehe [Fernsteuerung (API und MCP)](#fernsteuerung-api-und-mcp).
- **Präsentieren:** Gerät mittig auf dem Hintergrund, im Vollbild ohne Dock; die Menüleiste erscheint am oberen Rand. Beenden mit Esc, ⌃⌘F oder «Präsentation beenden» oben links.
- **Editor:** vorhandene Screenshots und Bildschirmaufnahmen nachträglich rahmen, Videos kürzen, zwei Screenshots als **Duo** (nebeneinander, versetzt, gekippt, perspektivisch).
- **Kurzbefehle:** «Screenshot einrahmen» (auch als Finder-Schnellaktion), «Screenshot vom iPhone», «Aufnahme starten oder beenden».

Die Oberfläche gibt es auf Englisch, Deutsch und vereinfachtem Chinesisch (übersetzt von [Yuge](https://github.com/yuge-hk)). Die Sprache lässt sich unter Einstellungen → Allgemein wählen (Systemsprache, English, Deutsch, 简体中文).

## Tastatur und Einstellungen

⌘R Aufnahme, ⌘S Screenshot, ⇧⌘C Screenshot kopieren, ⌘K Stil-Panel, ⌃⌘F Präsentieren,
⌘T immer im Vordergrund, ⌘1 lebensgross, ⌘2 pixelgenau, ⌘0 punktgenau, ⌘9 an Bildschirm anpassen,
⌘+ grösser, ⌘− kleiner, ⌘E Editor; mit eingeschalteten experimentellen Funktionen auch ⌥⌘T Text
kopieren und ⇧⌘T Übersetzen. Solange die Fernsteuerung an ist, schaltet Gerät → Fernsteuerung
beenden (auch im Kontextmenü) sie aus.

Einstellungen unter MirrorAct → Einstellungen (in der Menüleiste statt im Dock im Panel des
Symbols in der Menüleiste), das Log in `~/Library/Logs/MirrorAct.log`.

## Text kopieren und übersetzen

«Text» und «Übersetzen» sind experimentell: Sie werden noch erprobt, und dabei kann etwas schiefgehen
(siehe «Gut zu wissen» weiter unten). Sie bleiben verborgen, bis man unter Einstellungen → Allgemein
«Experimentelle Funktionen» einschaltet; dann erscheinen sie in der Werkzeugleiste, in den Menüs und
als Tab «Text» in den Einstellungen. Wird die Einstellung wieder ausgeschaltet, verschwinden sie, und
«Übersetzen» geht in jedem Fenster aus.

«Text» (⌥⌘T) kopiert den Text auf dem Gerätebildschirm in die Zwischenablage, einen Absatz pro
Zeile: den eigenen Text des Geräts, auch wenn «Übersetzen» an ist. «Übersetzen» (⇧⌘T) zeigt den
Bildschirm in einer anderen Sprache, bis man es wieder ausschaltet: Die Übersetzung wird über den
Text gezeichnet, in der Grösse des Textes, den sie ersetzt, bleibt beim Scrollen auf ihm und
erscheint auch in Screenshots, Aufnahmen und beim Präsentieren. Beide gibt es in der Werkzeugleiste
und, als «Text auf dem Bildschirm kopieren» und «Text auf dem Bildschirm übersetzen», im Kontextmenü
und im Menü «Gerät». Beide lassen die Statusleiste weg, auch im Querformat, und ein Zeichen wie «€»
oder «#», das weit vor seinem Text steht. Auf einem Android-Telefon lässt «Übersetzen» ausserdem die
Bildschirmtastatur, wie sie ist (ihre Tasten, die Leiste mit Vorschlägen darüber und die Reihe
darunter), während das, was man in ein Feld tippt, und die Seite über der Tastatur übersetzt
werden; «Text» kopiert auch, was die Tastatur zeigt. Unter Einstellungen → Text:

- **Übersetzen nach:** die Systemsprache oder eine andere aus der Liste. Gibt es eine Sprache in
  mehreren Formen, nennt die Liste die Region, etwa «Deutsch (Schweiz)» oder «Englisch
  (Vereinigtes Königreich)», und die gewählte Form gilt. Mit «Systemsprache» nimmt «Dieser Mac»
  eine Form der eigenen Sprache, in die er übersetzen kann, am liebsten eine, die schon auf dem Mac
  ist.
- **Übersetzen mit:** «Dieser Mac (Apple)» oder «Sprachmodell-Dienst (eigener API-Schlüssel)»,
  unten beschrieben.
- **Dieser Mac (Apple):** Apples Translation-Framework, auf dem Mac und kostenlos. Wird ein
  Sprachpaar zum ersten Mal gebraucht, zeigt macOS einen Dialog mit beiden Sprachen und je einem
  Knopf zum Laden: dort laden und den Dialog mit «Fertig» schliessen. Bis dahin sagt das
  Spiegelfenster, worauf es wartet, und das Übersetzen beginnt von selbst, sobald die Sprachen auf
  dem Mac sind; das Laden kann eine Minute oder länger dauern. Fehlen die Sprachen 20 Sekunden nach
  dem Schliessen noch, sagt das Spiegelfenster, dass sie «noch nicht auf diesem Mac» sind: Laden
  sie noch, abwarten, sonst «Übersetzen» aus- und wieder einschalten, damit die Frage wiederkommt.
  «Übersetzen» auszuschalten schliesst auch einen offenen Dialog von macOS, ausser ein anderes
  Spiegelfenster übersetzt dieselben Sprachen. macOS wird jeweils nur nach einem Sprachpaar
  gefragt, und nur, wenn ein guter Teil des Textes auf dem Bildschirm in der Sprache ist: Ein Name,
  eine Seriennummer oder ein einzelnes Wort allein bringt die Frage nie. Einzelne Wörter und kurze
  Beschriftungen geraten unter Umständen falsch oder seltsam oder lauten von Bildschirm zu
  Bildschirm anders («Airplane mode» auf dem einen, «Flight mode» auf dem anderen). Einige
  Sprachen und regionale Formen, in der Liste markiert, brauchen Apple Intelligence; MirrorAct
  sagt es, wenn sie aus ist oder dieser Mac sie nicht unterstützt. Braucht die Sprache, in die
  übersetzt wird, Apple Intelligence, geht «Übersetzen» aus; Text in einer Sprache, die sie
  braucht, bleibt stehen.
- **Sprachmodell-Dienst (eigener API-Schlüssel):** den Dienst wählen, den eigenen API-Schlüssel
  eintragen («Schlüssel holen» öffnet die Seite des Dienstes dafür) und ein Modell; «Testen»
  übersetzt damit «Hello». Fehlen Adresse, ein nötiger API-Schlüssel oder ein Modell, geht
  «Übersetzen» nicht an, und das Fenster sagt, was zuerst einzutragen ist. Der Dienst kann jede
  Anfrage in Rechnung stellen, und je mehr neuer Text ins Bild kommt, solange «Übersetzen» an ist,
  desto mehr kostet es. Adresse und Modell gelten, sobald man Return drückt oder das Feld verlässt;
  ein unter «Modelle» gewähltes Modell gilt sofort. «Sichern» oder Return sichert den
  API-Schlüssel im Schlüsselbund, ebenso ein gelungenes «Testen». Braucht das Modell länger als
  eine Minute für eine Antwort (fünf Minuten für einen Server unter einer Adresse auf dem Mac oder
  im eigenen Netzwerk), sagt MirrorAct das und sendet weniger Texte pro Anfrage. Meldet der Dienst
  Fehler oder ist er nicht erreichbar, versucht MirrorAct es nach 5, 10, 20 und 40 Sekunden wieder
  und dann jede Minute; das Spiegelfenster nennt den Fehler und, sobald die Wartezeit eine Minute
  beträgt, wann es wieder versucht wird. Sobald der Dienst wieder antwortet, wird der Bildschirm
  mit dem nächsten Versuch übersetzt, also bis zu einer Minute später, und «Übersetzen» aus- und
  wieder einschalten versucht es sofort. Eine Pause, um die der Dienst bittet (zu viele Anfragen),
  wird eingehalten, höchstens 15 Minuten. Antwortet das Modell in einer Form, die MirrorAct nicht
  brauchen kann, sagt das Fenster das und schlägt ein anderes Modell vor; «Übersetzen» bleibt an
  und versucht es nach denselben Wartezeiten wieder, zuerst mit einem einzelnen Text, bis das
  Modell richtig antwortet.
  «Übersetzen» geht aus, wenn der API-Schlüssel nicht angenommen wird oder dafür nicht verwendet
  werden darf, kein Guthaben mehr da ist, das Modell oder die Adresse falsch ist oder das Modell
  alles ablehnt, was es übersetzen soll.
- **Ein eigener Server** (Ollama, LM Studio oder Benutzerdefiniert): Einfaches `http://` geht für
  diesen Mac (`localhost`, `127.0.0.1`), für private IP-Adressen (`192.168.…`, `10.…`, `172.16.…`
  bis `172.31.…`), `.local`-Namen und Namen ohne Punkt; jede andere Adresse braucht `https://`.
  Eine Adresse ohne `http://` oder `https://` bekommt für diese `http://` und für jeden anderen
  Namen `https://`. Weiterleitungen folgt MirrorAct nicht, einzutragen ist also die Adresse, unter
  der der Server antwortet. Hat ein Server unter einer Adresse auf dem Mac oder im eigenen Netzwerk
  20 Sekunden lang nicht geantwortet, sagt es das Spiegelfenster («seit 20 s keine Antwort – lädt
  das Modell noch?»), bis die Antwort kommt. Nachdem das Modell einmal geantwortet hat, wartet das
  Spiegelfenster doppelt so lange wie die bisher langsamste Antwort, mindestens aber 20 Sekunden,
  bevor es das sagt. «Übersetzen» aus- und wieder einschalten sendet die Texte erneut.

**Was macOS fragt.** Mit «Dieser Mac» fragt macOS, bevor es ein Sprachpaar lädt; ein Paar braucht
einige hundert Megabyte auf dem Mac. Für einen Server auf einem anderen Computer im eigenen
Netzwerk fragt macOS, sofern es das noch nicht getan hat, ob MirrorAct sich mit Geräten im lokalen
Netzwerk verbinden darf; das erlauben, gleich oder später unter Systemeinstellungen → Datenschutz &
Sicherheit → Lokales Netzwerk. Fragt macOS, ob MirrorAct den API-Schlüssel im Schlüsselbund
verwenden darf, das erlauben; sonst bittet das Spiegelfenster, den Schlüssel erneut zu sichern.

«Text» und «Übersetzen» arbeiten Absatz für Absatz. Der Titel eines Listeneintrags und die graue
Zeile darunter (etwa in den Einstellungen) gelten als eigene Absätze: «Text» kopiert sie auf
getrennte Zeilen, «Übersetzen» übersetzt sie einzeln. Eine farbige Zeile, etwa ein Link oder eine
@-Erwähnung, bleibt Teil ihres Absatzes, ebenso ein farbiger Status unter einem Titel, etwa ein
grünes «Verbunden», ausser er steht weiter entfernt oder ist deutlich kleiner. Der Titel einer
Leiste und eine Zeile der Seite direkt darunter gelten als eigene Absätze, wenn die Leiste anders
getönt ist als die Seite.

**Gut zu wissen:**

- «Text» kopiert alles, was es liest; so kann das Symbol eines Listeneintrags als ein oder zwei
  verirrte Buchstaben mitkommen. «Übersetzen» lässt solche Symbole in Ruhe und damit auch ein
  kurzes Wort an ihrer Stelle, etwa einen Wochentag vor zwei Zeilen Öffnungszeiten oder die
  Initialen in einem Profilbild: Es bleibt unübersetzt. Ein kurzes Wort, das in einer eigenen
  Spalte neben seinem Text steht, etwa eine Menge vor einem Artikel, wird auf eine eigene Zeile
  kopiert und für sich übersetzt.
- Mit «Dieser Mac» bleibt ein einzelnes Wort in der Sprache des Geräts zwischen Text, der schon in
  der eigenen Sprache ist, unter Umständen stehen: Ein Wort allein verrät seine Sprache nicht.
- Ändert sich eine Zahl in einer Zeile oder einem Absatz, etwa ein Zähler oder eine Angabe zum
  Speicherplatz, verschwindet deren Übersetzung kurz, bis die Zeile oder der Absatz neu gelesen und
  übersetzt ist, statt die alte Zahl zu zeigen. Eine Zahl, die sich jede Sekunde ändert, etwa ein
  Countdown, ist darum nach jeder Änderung einen Moment lang unübersetzt zu sehen, und hält sie an,
  wird ihr letzter Wert übersetzt; eine, die sich öfter ändert, ist einen guten Teil der Zeit
  unübersetzt zu sehen. Mit einem Sprachmodell-Dienst wird jeder Wert, der gelesen wird, zum
  Übersetzen gesendet. Stehen in einer Zeile zwei Zahlen, die sich zu verschiedenen Zeiten ändern,
  oder steht eine Zahl direkt neben einem blinkenden Cursor, kann die Übersetzung nach einer
  Änderung bis zu etwa einer Sekunde lang die vorherige Zahl zeigen, ab und zu bei mehreren
  Änderungen nacheinander; ebenso eine Zahl, die sich auf einer Seite ändert, die eben seitwärts
  hereingeglitten ist. Bei einem unscharfen Bild oder in kleiner Schrift kann eine Ziffer, die sich
  in eine ähnlich aussehende ändert (15 in 18), die alte Übersetzung zwei oder drei Sekunden lang
  behalten. In einer Liste, deren Zeilen sich nur in einer Zahl unterscheiden, können Übersetzungen
  beim schnellen Scrollen verschwinden, oder die Übersetzung einer Zeile kann etwa eine Sekunde lang
  über einer Nachbarzeile liegen; sobald die Liste steht, stimmen sie wieder.
- Ist der Bildschirm zur Ruhe gekommen, wird er noch einige Male gelesen und dann nicht mehr, bis
  sich etwas auf ihm ändert; ein blinkender Cursor in einem Textfeld kostet einige wenige
  Lesedurchgänge und dann keine mehr. Was sich laufend ändert, lässt den Mac diesen Teil des
  Bildschirms weiter lesen: eine Uhr mit Sekunden etwa einmal in der Sekunde, ein Countdown, der
  jede Sekunde weiterzählt, ein- bis zweimal in der Sekunde, ein Fortschrittsbalken, der sich füllt,
  mehrmals in der Sekunde, und ein Cursor, der ein- und ausblendet, wie auf einem iPhone oder iPad,
  viele Male in der Minute.
- Text über einem laufenden Video, etwa Untertitel, wird nicht übersetzt, solange das Video läuft,
  und Text, der sich von selbst weiterbewegt, etwa ein Ticker oder ein Karussell, bleibt unter
  Umständen unübersetzt, solange er sich bewegt; ein Ticker, der nie anhält, hält den Mac
  beschäftigt (etwa einen halben Prozessorkern), solange er läuft.
- Text, der sich ändert, während sich der Bildschirm bewegt, bekommt seine neue Übersetzung,
  sobald der Bildschirm zur Ruhe kommt. Eine Zeile, die eine Leiste oder der Bildschirmrand
  abschneidet, wird übersetzt, sobald sie ganz zu sehen ist, oder, unter einer Leiste, die stehen
  bleibt, so weit sie zu sehen ist, sobald der Bildschirm ruht; «Text» lässt eine Zeile weg, die
  der obere oder untere Bildschirmrand abschneidet. Gleitet ein Blatt weg, kann eine Zeile, die
  darunter lag, unübersetzt bleiben, bis sich die Seite bewegt, ebenso der erste Absatz unter einer
  Titelleiste, nachdem die Seite über ihr oberes Ende hinaus gezogen wurde.
- Die Zeilen, die eine Bildschirmtastatur verdeckt hat, werden etwa eine Sekunde, nachdem sie weg
  ist, übersetzt; ab und zu bleiben ein oder zwei davon unübersetzt. Tippt man in ein Suchfeld, kann
  das Getippte unübersetzt bleiben, auch nachdem sich die Tastatur geschlossen hat, oder das Feld
  kann die Übersetzung dessen, was es vorher zeigte, neben den neuen Buchstaben behalten. Die
  Ziffern- und Zeichenseite einer Tastatur und eine schwebende Tastatur werden nicht als Tastatur
  erkannt, ihre Vorschläge können also übersetzt werden.
- Ab und zu bleibt ein Absatz nach schnellem Scrollen Zeile für Zeile oder in Stücken übersetzt, bis
  sich die Seite bewegt.
- Solange ein Seitenpanel oder eine Schublade einen Teil der Seite verdeckt, werden die Wortenden
  daneben unter Umständen als kleine Beschriftungen übersetzt, und eine Zeile, die zur Hälfte
  hinter einer Leiste liegt, kann in «Text» und «Übersetzen» als einige verstümmelte Buchstaben
  erscheinen.
- Eine Übersetzung, die nicht an den Platz ihres Textes passt, wird kleiner gesetzt, und eine, die
  auch dann nicht passt, endet mit Auslassungspunkten. Eine kurze Beschriftung kann auch etwas
  kleiner geraten als der Text daneben.
- In sehr kleiner Schrift, etwa bei einem Telefon, das in niedriger Auflösung gespiegelt wird, wird
  eine fette, eine in Grossbuchstaben oder eine arabische Zeile unter Umständen vom Rest ihres
  Absatzes getrennt: «Übersetzen» übersetzt sie für sich, «Text» kopiert sie auf eine eigene
  Zeile.
- Ab und zu bleibt auf einem ruhenden Bildschirm eine Zeile unübersetzt: nach manchen Wechseln auf
  einen anderen Bildschirm, etwa zur nächsten Seite der Einstellungen, die unterste Zeile direkt
  über dem unteren Rand oder eine andere Zeile und manchmal mehrere Zeilen; in einer Liste von
  Suchergebnissen, nachdem sich die Tastatur geschlossen hat, vor allem Zeilen, die sich beim Tippen
  geändert haben; und nachdem eine Liste mit Schwung gewischt oder schnell gescrollt wurde, eine
  Zeile an ihrem oberen oder unteren Rand, ein schwebender Knopf oder eine Beschriftung einer
  Tab-Leiste, von der unter Umständen nur ein schmaler Streifen Übersetzung über dem Wort zu sehen
  ist. Ein wenig Scrollen oder «Übersetzen» aus- und wieder einschalten lässt sie neu lesen und
  übersetzen.

Trennt sich das Gerät, geht «Übersetzen» aus und muss wieder eingeschaltet werden. Wechselt
MirrorAct ein Android-Fenster selbst auf die andere Verbindung (Kabel abgezogen bei bestehendem
WLAN oder umgekehrt, oder «WLAN statt Kabel verwenden»), geht «Übersetzen» wieder an, wenn das neue
Bild innert 10 Sekunden kommt, und bleibt sonst aus; das Fenster sagt, was davon gilt, und ein
Klick auf «Übersetzen» in dieser Zeit lässt es aus.

## Android-Telefon bedienen

Sobald ein Android-Telefon gespiegelt wird, bedient das Spiegelfenster es:

<p align="center"><img src="docs/android.jpg" width="800" alt="MirrorAct spiegelt ein Android-Telefon, mit Zurück, Home und Letzte Apps in der Werkzeugleiste"></p>

- Klick: tippen, Ziehen: wischen (der Finger folgt der Maus live)
- ⌘-Ziehen oder Ziehen am Rahmen verschiebt das Fenster, der Umriss des Rahmens ändert seine Grösse. Ohne Rahmen gehören die Kanten des Bildschirms dem Telefon, weil dort seine eigenen Gesten beginnen, und die Ecken ändern die Fenstergrösse.
- Trackpad oder Mausrad: scrollen, Mittelklick: Home
- Tippen geht ans Telefon, auch Umlaute und andere Zeichen; Esc ist Zurück, ⌘V fügt die Zwischenablage des Macs ein, auf dem Telefon kopierter Text landet in der Zwischenablage des Macs
- Zurück, Home und Letzte Apps in der Werkzeugleiste, in Reihenfolge und Aussehen der Navigationsleiste des Telefons (Samsung: Letzte Apps, Home, Zurück); Mitteilungen, Lautstärke, Bildschirm ein/aus und Drehen im Kontextmenü

Dauerhaft installiert wird nichts: Während der Spiegelung läuft der scrcpy-Server aus einer
temporären Datei auf dem Telefon und endet, wenn das Fenster geschlossen wird. Ton gibt es ab
Android 11; er spielt dann auf dem Mac statt auf dem Telefon. Apps, die ihre Inhalte schützen
(Banking, Streaming), bleiben schwarz.

## iPhone oder iPad bedienen

Optional, für Entwickler: Mit einem kleinen Test-Agent auf dem Gerät gibt MirrorAct Klicks, Ziehen,
Scrollen und Tippen an das iPhone oder iPad weiter. iOS erlaubt das nur für UI-Tests, deshalb geht
MirrorAct den Weg, auf dem Xcode Apps automatisiert:
[WebDriverAgent](https://github.com/appium/WebDriverAgent) (aus dem Appium-Projekt) läuft als
UI-Test auf dem Gerät und wird mit `xcodebuild` gestartet.

Dafür braucht es:

- Xcode in einer Version, die die iOS-Version des Geräts unterstützt
- ein Apple-Entwicklerteam (eine kostenlose Apple-ID geht auch, die Signatur läuft aber nach 7 Tagen ab)
- auf dem Gerät: **Entwicklermodus** (Einstellungen → Datenschutz & Sicherheit → Entwicklermodus; das Gerät startet neu) und danach unter Einstellungen → Entwickler die **UI-Automatisierung**

Dieses Repository klonen, `Config/Local.xcconfig.example` nach `Config/Local.xcconfig` kopieren und
die eigene Team-ID als `DEVELOPMENT_TEAM` eintragen. Dann den Agent einmal bauen (erneut nach einem
Wechsel von Team oder Xcode-Version). Das geht auch mit MirrorAct aus Homebrew; es braucht nur
Xcode, nicht die Pakete, mit denen MirrorAct selbst gebaut wird:

```bash
scripts/build-agent.sh
```

Er wird mit dem eigenen Team signiert und liegt dann in
`~/Library/Application Support/MirrorAct/Agent`. Ist das Gerät noch nicht im Team registriert, es
anschliessen und seine Kennung aus Xcode → Devices and Simulators mitgeben:
`scripts/build-agent.sh --device <UDID>`.

Die Bedienung startet von selbst, sobald das Gerät verbunden ist; der Agent braucht auf dem Gerät
einige Sekunden. Klappt das nicht, etwa weil das Gerät gesperrt ist, bleibt in der Werkzeugleiste
der Knopf **Bedienen**; ein Klick darauf (oder Gerät → Gerät bedienen, ⌥⌘C) prüft erneut und sagt,
was fehlt. Wer die Bedienung nur bei Bedarf will, schaltet unter MirrorAct → Einstellungen →
Allgemein «Bedienung beim Verbinden starten» aus; die Fernsteuerungs-API startet sie trotzdem,
sobald eines ihrer Werkzeuge sie braucht. Nach dem Ausschalten oder Schliessen des Fensters
läuft der Agent noch fünf Minuten auf dem Gerät weiter, damit die Bedienung sofort wieder da ist;
beim Beenden von MirrorAct wird er gestoppt. Endet eine kabellose Verbindung (auf dem Gerät, mit
**Trennen** oder durch Schliessen des Fensters), stoppt der Agent sofort. Danach:

- Klick: Tippen, Halten: langes Drücken, Ziehen: Wischen
- ⌘-Ziehen oder Ziehen am Rahmen verschiebt das Fenster, der Umriss des Rahmens ändert seine Grösse. Ohne Rahmen gehören die Kanten des Bildschirms dem Gerät, weil dort seine eigenen Gesten beginnen, und die Ecken ändern die Fenstergrösse.
- Trackpad oder Mausrad: Scrollen (den Schwung ergänzt iOS selbst)
- Tippen geht in das aktive Textfeld, ⌘V tippt den Text aus der Zwischenablage des Macs
- Home, App-Umschalter, Mitteilungszentrale, Lautstärke und Sperren in der Werkzeugleiste und im Kontextmenü

Das geht per Kabel und kabellos; MirrorAct erreicht den Agent über usbmuxd (wie Xcode) oder über das
lokale Netzwerk. Gesten werden beim Loslassen der Maustaste geschickt, der Finger folgt der Maus also
nicht live. Ein Gerät mit Code lässt sich so nicht entsperren. Die Ausgabe von `xcodebuild` steht in
`~/Library/Logs/MirrorAct-Agent.log`.

## Fernsteuerung (API und MCP)

Experimentell: Skripte, Werkzeuge und KI-Agenten wie Claude Code sehen und bedienen die gespiegelten
Geräte über HTTP, als REST-Aufrufe oder als Werkzeuge eines MCP-Servers. Beide bieten dieselben
Werkzeuge: Ein Agent kann ein Gerät öffnen, einen Screenshot machen, tippen, was er sieht, schreiben
und das Ergebnis prüfen, während man im Spiegelfenster zusieht.

<p align="center"><img src="docs/remote-settings.jpg" width="600" alt="Einstellungen → Fernsteuerung mit eingeschalteter Fernsteuerungs-API für diesen Mac, dem verdeckten Token und den Knöpfen, die die Einrichtung für Claude Code und curl kopieren"></p>

**Einschalten.** Unter Einstellungen → Allgemein «Experimentelle Funktionen» einschalten, dann unter
Einstellungen → Fernsteuerung «Fernsteuerung erlauben (API und MCP)». Die Zeile darunter sagt, wo
MirrorAct empfängt (Port 8790, wenn man ihn nicht ändert), oder warum nicht, etwa weil ein anderes
Programm den Port belegt. Beim ersten Mal erstellt MirrorAct ein Token: eine lange Zufallsfolge, die
mit `mirroract_` beginnt und nur im Schlüsselbund liegt. Jede Anfrage muss es als
`Authorization: Bearer <token>` mitschicken. «Anzeigen» zeigt es und «Kopieren» kopiert es; «Neues
Token …» ersetzt es, danach braucht jeder Client das neue. «Befehl kopieren» kopiert die Einrichtung
für Claude Code und «Beispiel kopieren» einen ersten curl-Aufruf, beide mit dem Token.

**Wer das Token hat, kann jedes gespiegelte Gerät bedienen**: tippen, schreiben, den Bildschirm
lesen und aufnehmen. Das Token geheim halten und ein neues erstellen, falls es nach aussen gelangt
ist. Ausschalten oder Gerät → Fernsteuerung beenden schliesst den Port sofort, und noch wartende Eingaben
werden nicht mehr ausgeführt.

**Nur dieser Mac oder das Netzwerk.** Standardmässig können sich nur Programme auf diesem Mac
verbinden (127.0.0.1 und ::1). Mit «Für andere Geräte im Netzwerk erreichbar» empfängt MirrorAct
auf allen Netzwerkschnittstellen, und andere Computer im eigenen Netzwerk, die das Token haben,
können sich verbinden; die Einstellungen nennen die Adressen. Die Verbindung ist einfaches HTTP,
das Token geht also unverschlüsselt durchs Netz: nur in einem Netzwerk verwenden, dem man vertraut.
macOS fragt womöglich, ob MirrorAct eingehende Verbindungen annehmen oder das lokale Netzwerk nutzen
darf; dafür erlauben.

**Von ausserhalb des eigenen Netzwerks** über einen Tunnel, der HTTPS hinzufügt, und «Für andere
Geräte im Netzwerk erreichbar» aus lassen:

- [Tailscale](https://tailscale.com): `tailscale serve --bg 8790` macht die API unter
  `https://<dein-mac>.<tailnet>.ts.net` für die eigenen Geräte im Tailnet erreichbar.
- [Cloudflare Tunnel](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/):
  `cloudflared tunnel --url http://127.0.0.1:8790` gibt eine öffentliche HTTPS-Adresse zum
  schnellen Ausprobieren; auf Dauer ein benannter Tunnel, am besten hinter Cloudflare Access. Im
  Internet trennt dann nur das Token Fremde von den eigenen Geräten.

Nie den Port am Router weiterleiten: Das Token ginge im Klartext durchs Internet. Hinter einem
Tunnel kommt jede Anfrage von 127.0.0.1, zehn Anfragen mit falschem Token innerhalb einer Minute,
von wem auch immer, sperren also für eine Minute jede Anfrage ohne das richtige Token; Clients mit
dem richtigen Token betrifft das nicht.

### Werkzeuge

`{device}` ist eine Kennung aus `list_devices` oder `current`, solange genau ein Gerät gespiegelt
wird (ein MCP-Client kann `device` dann weglassen).

| Werkzeug | REST | Was es tut |
|---|---|---|
| `list_devices` | `GET /v1/devices` | Die Geräte, die MirrorAct spiegelt oder öffnen kann: Kennung, Name, Plattform, Verbindung, Zustand, Bedienung, Bildschirmgrösse, Tasten |
| `open_device` | `POST /v1/devices/{device}/open` | Spiegelt ein per Kabel verbundenes iPhone oder iPad oder ein Android-Telefon und wartet, bis sein Bild da ist |
| `close_device` | `POST /v1/devices/{device}/close` | Schliesst das Spiegelfenster |
| `screenshot` | `GET /v1/devices/{device}/screenshot` | Der Bildschirm als JPEG (`format=png` für PNG, `size=full` in voller Auflösung, `deviceFrame=true` mit Rahmen und Hintergrund) |
| `tap` | `POST /v1/devices/{device}/tap` | Tippt bei `x`, `y` oder auf den sichtbaren `text`; ab `duration` 0,5 s ist es ein langes Drücken |
| `swipe` | `POST /v1/devices/{device}/swipe` | Bewegt einen Finger von `fromX`, `fromY` nach `toX`, `toY` in `duration` Sekunden |
| `scroll` | `POST /v1/devices/{device}/scroll` | Scrollt ruhig in Richtung `direction` (up, down, left, right) um `amount` des Bildschirms |
| `type_text` | `POST /v1/devices/{device}/type` | Schreibt `text` in das Feld mit dem Fokus; `submit` drückt danach Return |
| `press_key` | `POST /v1/devices/{device}/key` | Drückt return, backspace, delete oder tab, `count`-mal |
| `press_button` | `POST /v1/devices/{device}/button` | Home, Zurück, letzte Apps, Mitteilungen, Lautstärke, Ein/Aus oder Drehen, soweit das Gerät sie hat |
| `read_text` | `GET /v1/devices/{device}/text` | Der Text auf dem Bildschirm, Zeile für Zeile mit Position (Texterkennung auf dem Mac) |
| `ui_tree` | `GET /v1/devices/{device}/ui` | Die Elemente auf dem Bildschirm aus der Bedienungshilfen-Hierarchie: Typ, Beschriftung, Wert, Kennung, Position |
| `start_recording` | `POST /v1/devices/{device}/recording/start` | Startet eine Bildschirmaufnahme auf dem Mac, gerahmt wie in MirrorAct eingestellt |
| `stop_recording` | `POST /v1/devices/{device}/recording/stop` | Beendet sie und gibt den Pfad der Datei auf dem Schreibtisch des Macs zurück |

**Positionen** sind Pixel des Bildes, das `screenshot` standardmässig liefert, (0, 0) oben links;
es ist der Gerätebildschirm, verkleinert auf höchstens 1568 Pixel an der langen Seite und etwa
1,15 Megapixel, damit die Positionen eines Sprachmodells zum Bild passen, das es gesehen hat.
`list_devices` nennt die Grösse. Mit `normalized=true` sind Positionen stattdessen Anteile von 0
bis 1. Ein Screenshot, `read_text` und `ui_tree` warten, bis der Bildschirm das Ergebnis der
letzten Eingabe zeigt.

### REST

Argumente gehen in die Query, als Formular (`curl -d`) oder als JSON. Fehler kommen mit ihrem
HTTP-Status und `{"error": {"kind": …, "message": …}}`; `GET /v1` listet alle Routen.

```bash
TOKEN=mirroract_…   # aus Einstellungen → Fernsteuerung
API=http://127.0.0.1:8790/v1

curl -H "Authorization: Bearer $TOKEN" $API/devices
curl -H "Authorization: Bearer $TOKEN" -o screen.jpg $API/devices/current/screenshot
curl -H "Authorization: Bearer $TOKEN" -d x=200 -d y=640 $API/devices/current/tap
curl -H "Authorization: Bearer $TOKEN" -d text=Einstellungen $API/devices/current/tap
curl -H "Authorization: Bearer $TOKEN" --data-urlencode "text=Grüsse vom Mac" -d submit=true $API/devices/current/type
```

### MCP

Der MCP-Server liegt unter `http://127.0.0.1:8790/mcp` (Streamable HTTP, ohne Sitzungen). Claude
Code fügt ihn mit dem Befehl hinzu, den «Befehl kopieren» kopiert:

```bash
claude mcp add --transport http mirroract http://127.0.0.1:8790/mcp --header "Authorization: Bearer <token>"
```

Andere Clients, die Streamable HTTP sprechen, bekommen dieselbe Adresse und den Header
`Authorization: Bearer <token>`; MirrorAct bietet kein OAuth an, der Header gehört also in die
Konfiguration des Clients. Ein Client, der nur lokale Programme startet (stdio), erreicht den Server
über eine Brücke wie [mcp-remote](https://www.npmjs.com/package/mcp-remote), mit Adresse und Header.

### Gut zu wissen

- **iPhone und iPad** lassen sich über die API nur mit eingerichtetem Agent bedienen (siehe
  [iPhone oder iPad bedienen](#iphone-oder-ipad-bedienen)); Screenshots, `read_text` und
  `list_devices` gehen auch ohne. Die API startet die Bedienung selbst, sobald ein Werkzeug sie
  braucht, auch wenn «Bedienung beim Verbinden starten» aus ist; der erste Start kann bis zu einer
  Minute dauern. Schlägt er fehl, antwortet der Aufruf mit dem Grund, und das Spiegelfenster zeigt
  ihn als Hinweis, nicht als Dialog. `open_device` öffnet ein iPhone oder iPad am Kabel, sobald
  MirrorAct Zugriff auf Kamera und Mikrofon hat (das Gerät einmal selbst öffnen und beides erlauben); über AirPlay die
  Bildschirmsynchronisierung auf dem Gerät starten.
- **Android:** `type_text` schreibt reinen ASCII-Text direkt; anderen Text (Umlaute, Emoji, andere
  Schriften) über die Zwischenablage des Telefons, die er dabei ersetzt.
- **Im Spiegelfenster** zeigt ein kleines Schild «Fernsteuerung» zehn Sekunden lang, dass ein
  Programm das Gerät bedient hat. Ein über die API geöffnetes Gerät bekommt sein Fenster, ohne dass
  MirrorAct der App, in der man arbeitet, die Tastatur wegnimmt.
- Anfragen von Webseiten und Browsern (erkennbar an den Headern `Origin` und `Sec-Fetch-*`) werden
  abgewiesen, eine Seite im Browser erreicht die API also nicht. Nach zehn Anfragen ohne oder mit
  falschem Token innerhalb einer Minute bekommt diese Adresse eine Minute lang 429 auf jede Anfrage
  ohne das richtige Token; ein Client mit dem richtigen Token wird nie ausgesperrt.
- MirrorAct bedient höchstens 32 Verbindungen gleichzeitig, höchstens 8 davon von einem anderen
  Computer, und eine neue Verbindung muss ihre erste Anfrage innerhalb von 10 Sekunden senden. Ein
  Aufruf bricht ab, wenn sein Client die Verbindung schliesst, etwa nach einem eigenen Timeout.
- Aufnahmen landen auf dem Schreibtisch des Macs, wie mit ⌘R. Jeder Aufruf steht im Log
  (`~/Library/Logs/MirrorAct.log`), ohne das Token und ohne Text vom Bildschirm; abgewiesene Anfragen höchstens einmal pro
  Minute je Adresse und Grund.

## Datenschutz

MirrorAct arbeitet lokal und hat keine Telemetrie. Daten sendet es nur, wenn man für «Übersetzen»
einen Sprachmodell-Dienst wählt (siehe unten) oder ein Programm sie über die Fernsteuerungs-API
abfragt. Netzwerkzugriff gibt es nur für den AirPlay-Empfänger im lokalen Netzwerk und über AWDL,
für adb zu Android-Telefonen (per Kabel oder, bei WLAN, im lokalen Netzwerk), während ein iPhone
oder iPad bedient wird zum Agent auf diesem Gerät, zu diesem Dienst und, solange die Fernsteuerung
an ist, für die Programme, die sich mit ihr verbinden.

Die Texterkennung läuft auf dem Mac, und «Text» kopiert nur in die Zwischenablage. Auch
«Übersetzen» läuft standardmässig auf dem Mac («Dieser Mac»): Nichts vom Bildschirm verlässt ihn,
und die Sprachen lädt macOS von Apple, sobald man zustimmt. Nur wer unter Einstellungen → Text
einen Sprachmodell-Dienst wählt, sendet den auf dem Bildschirm erkannten Text an diesen Dienst –
den Text, nicht das Bild –, mit dem eigenen API-Schlüssel und nur, solange «Übersetzen» an ist;
beim Einschalten mit einem Dienst ausserhalb des eigenen Netzwerks sagt das Spiegelfenster, wohin
der Text geht. Was der Dienst damit tut, regeln seine Bedingungen. «Testen» sendet das Wort
«Hello», und «Liste laden» fragt den Dienst nach seinen Modellen. Ein eigener Server unter einer
Adresse auf dem Mac oder im eigenen Netzwerk (Ollama, LM Studio, Benutzerdefiniert) behält den Text
dort. Der API-Schlüssel bleibt im Schlüsselbund und geht nur an diesen Dienst, mit dessen Anfragen.

Die Fernsteuerung ist aus, bis man sie einschaltet. Dann antwortet MirrorAct Programmen auf dem Mac –
oder, wenn man es erlaubt, im eigenen Netzwerk –, die das Token mitschicken, und gibt ihnen, was sie
abfragen: die Geräteliste, Screenshots, den Text und die Bedienelemente auf dem Bildschirm und die
Pfade von Aufnahmen, die auf dem Mac bleiben. Von sich aus sendet MirrorAct nichts; was ein Client
mit dem Erhaltenen tut, liegt bei ihm, und ein KI-Agent gibt es an den Anbieter seines Modells
weiter. Das Token bleibt im Schlüsselbund.

## Rechtliches

MirrorAct steht in keiner Verbindung zu Apple Inc. iPhone, iPad, AirPlay und macOS sind Marken
von Apple Inc. Der kabellose Empfang nutzt die unabhängige AirPlay-Umsetzung des Projekts
[UxPlay](https://github.com/FDH2/UxPlay). Geschützte Inhalte (z. B. aus Streaming-Apps) sperrt
iOS; sie lassen sich nicht spiegeln.

Android ist eine Marke von Google LLC; MirrorAct steht in keiner Verbindung zu Google. Die
Android-Spiegelung nutzt den Server des Projekts [scrcpy](https://github.com/Genymobile/scrcpy)
von Genymobile.

## Rückmeldungen und Mitarbeit

Einen Fehler gefunden oder fehlt etwas? Dafür gibt es die [Issues](https://github.com/sopitz/MirrorAct/issues).
Wer MirrorAct selbst bauen oder daran mitarbeiten will – aus dem Quellcode bauen, Aufbau des Codes,
Branches und Releases –, findet alles in [CONTRIBUTING.de.md](CONTRIBUTING.de.md).

## Unterstützen

MirrorAct ist kostenlos. Wenn dir die App Zeit spart, kannst du mir [einen Kaffee spendieren](https://buymeacoffee.com/sopitz).

[![Buy me a coffee](https://img.shields.io/badge/Buy_me_a_coffee-FFDD00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/sopitz)

## Lizenz

GPL-3.0-or-later, siehe [LICENSE](LICENSE). Fremdkomponenten: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
