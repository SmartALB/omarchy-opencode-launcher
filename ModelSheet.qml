import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Modell-Picker. Kennt keine Prozesse: er meldet die Auswahl nach oben und
// das Panel schreibt sie. Ein Picker, der selbst startet, waere eine zweite
// Stelle mit eigenen Grenzen.
//
// Fix Runde 1 (C1): der Picker lag bisher als durchsichtiges Item ohne
// eigenen Hintergrund ueber der Projektliste -- ein Klick neben eine
// Modellzeile traf die Projektzeile darunter und startete opencode, waehrend
// der Picker noch offen war. Jetzt traegt der Picker (a) einen blickdichten
// Hintergrund in derselben Farbe wie jedes andere Popup dieser Shell und
// (b) eine MouseArea, die JEDEN Klick auf sich selbst abfaengt -- auch auf
// die leere Flaeche zwischen zwei Zeilen. Reihenfolge zaehlt: Hintergrund
// und Abfang-MouseArea stehen als ERSTE Kinder (unterste Ebene), Suchfeld,
// Liste und Fusszeile stehen DANACH (oben) und bekommen ihre eigenen Klicks
// weiterhin zuerst -- nichts hinter diesem Item ist mehr erreichbar,
// solange es sichtbar ist.
//
// Fix Runde 1 (C2): das Panel gab dem Picker frueher nie eigenen
// Tastatur-Fokus. Ein QML-Tastendruck laeuft vom fokussierten Item die
// Elternkette hoch, NIE zu einem Geschwister-Item -- solange also der
// Picker (ein Geschwister von Panel.qmls "keyCatcher") keinen eigenen Fokus
// haelt, landen alle Tasten weiter beim keyCatcher, der "m" auf ein ANDERES
// Projekt umlegen konnte, waehrend der Picker noch fuer das alte offen war.
// "onVisibleChanged" holt sich deshalb beim Oeffnen aktiv den Fokus auf das
// Suchfeld -- ab dann verlaesst kein Tastendruck mehr dieses Item nach
// oben in Richtung des Panels, bis der Picker wieder schliesst.
Item {
  id: sheet
  visible: false
  anchors.fill: parent

  property var models: []
  property bool stale: false
  property string errorCode: ""
  property string actionError: ""
  property bool loading: false
  property bool busy: false
  property string filter: ""
  property int cursor: 0
  property color fg: Commons.Color.foreground
  property string fontFam: Style.font.family
  // G7 (Gruppierung nach Anbieter): das Panel setzt diese Eigenschaft beim
  // Oeffnen auf das fuer das aktuelle Projekt gemerkte Modell (leer, wenn
  // keines gemerkt ist). Der Picker kannte den aktuellen Stand bisher gar
  // nicht -- ohne ihn koennte "genau die Gruppe mit dem gemerkten Modell
  // aufklappen" nicht entschieden werden.
  property string currentModel: ""
  property bool pickerInitialized: false
  property bool defaultFocused: false

  signal picked(string id)
  signal cleared()
  signal closed()
  signal starToggled(string id)

  readonly property var shown: {
    var f = String(sheet.filter).toLowerCase()
    if (f === "") return sheet.models
    return sheet.models.filter(function (m) {
      return String(m.id).toLowerCase().indexOf(f) !== -1
    })
  }

  // G7: welche Anbieter-Gruppen gerade aufgeklappt sind, als einfaches
  // Objekt provider -> true. Ein Objekt statt eines Arrays, weil das
  // Nachschlagen "ist dieser Anbieter aufgeklappt" so ein einzelner
  // Property-Zugriff bleibt, nicht ein Array-Scan pro Kopfzeile.
  property var expandedProviders: Object.create(null)

  function toggleHeader(provider) {
    var next = Object.create(null)
    for (var k in sheet.expandedProviders) next[k] = sheet.expandedProviders[k]
    next[provider] = !next[provider]
    sheet.expandedProviders = next
  }

  // G8 (Untergruppen): welche Untergruppen gerade aufgeklappt sind. Der
  // Schluessel ist "anbieter/untergruppe" -- ein einzelnes flaches Objekt
  // statt eines verschachtelten (anbieter -> untergruppe -> bool), aus
  // demselben Grund wie oben bei expandedProviders: ein Nachschlagen bleibt
  // ein einzelner Property-Zugriff. Anbieternamen und Untergruppennamen
  // enthalten selbst nie "/" (beide sind bereits abgetrennte ID-Segmente
  // bzw. ein Namensteil vor dem ersten Bindestrich), der Schluessel ist
  // also nie mehrdeutig.
  property var expandedSubgroups: Object.create(null)

  function toggleSubgroup(provider, subgroup) {
    var key = provider + "/" + subgroup
    var next = Object.create(null)
    for (var k in sheet.expandedSubgroups) next[k] = sheet.expandedSubgroups[k]
    next[key] = !next[key]
    sheet.expandedSubgroups = next
  }

  // G10 (Favoriten-Gruppe): ob die Favoriten-Kopfzeile gerade aufgeklappt
  // ist -- ein einzelnes Bool statt eines Objekts wie bei den beiden
  // Eigenschaften oben, weil es hoechstens EINE Favoriten-Gruppe je Picker
  // gibt (kein Schluessel noetig). Eigene Funktion statt einer Wieder-
  // verwendung von toggleHeader(): die Favoriten-Gruppe ist kein Anbieter
  // und hat keinen Anbieternamen, den toggleHeader() als Schluessel
  // braeuchte -- ein erfundener Platzhalter-Schluessel waere eine zweite,
  // versteckte Bedeutung fuer "provider" und koennte (theoretisch) mit
  // einem echten Anbieternamen kollidieren.
  property bool expandedFavourites: false

  function toggleFavourites() {
    sheet.expandedFavourites = !sheet.expandedFavourites
  }

  // G7: die Gruppierung als benannte Funktion (wie shortPath() in
  // Panel.qml), damit eine Textregel in test/qml.test.sh sich daran
  // festhalten kann. Reine Arithmetik ohne Datei-IO, wie shortPath():
  //
  // - Gruppenreihenfolge = Reihenfolge des ERSTEN Auftretens jedes
  //   Anbieters in "models". "models" traegt bereits die von opencode
  //   gelieferte Reihenfolge (bin/omarchy-opencode-models sortiert bewusst
  //   NUR nach "starred", siehe Kommentar dort -- ein zweites Kriterium
  //   wuerde genau diese Reihenfolge zerstoeren). Diese Funktion fuegt
  //   KEINE zweite Sortierung ueber die Gruppen hinweg hinzu: sie merkt
  //   sich nur, in welcher Reihenfolge neue Anbieter zum ersten Mal
  //   auftauchen.
  // - Innerhalb einer Gruppe kommen die markierten (starred) Modelle
  //   zuerst -- eine stabile Zweiteilung (erst alle markierten in ihrer
  //   bisherigen Reihenfolge, dann alle unmarkierten in ihrer bisherigen
  //   Reihenfolge), kein zusaetzliches Sortierkriterium. Das gilt
  //   unabhaengig davon, ob die Liste schon global vorsortiert ankommt --
  //   die Funktion verlaesst sich nicht auf eine Eigenschaft ihres
  //   Aufrufers.
  // - Eine Kopfzeile je Gruppe ({kind:"header", provider, count,
  //   expanded}), gefolgt von den Modellzeilen ({kind:"model", model:m})
  //   NUR wenn die Gruppe aufgeklappt ist.
  //
  // G8 (dritte Ebene, Untergruppen je Anbieter): Signatur bleibt
  // "buildGroupedRows(models, expanded)" -- wie von der bestehenden
  // Textregel test_gruppierungsfunktion_definiert_und_von_liste_aufgerufen
  // verlangt --, "expanded" traegt jetzt zwei Zustaende statt einem:
  // { providers: {...}, subgroups: {...} }. Jede Zeile bekommt zusaetzlich
  // "indent" (0 = Anbieter-Kopfzeile, 1 = Untergruppen-Kopfzeile, ein
  // Einzelgaenger-Modell oder -- falls der Anbieter gar nicht unterteilt
  // wird -- jedes seiner Modelle, 2 = ein Modell INNERHALB einer echten
  // Untergruppe). Genau drei Ebenen, nie vier: eine Untergruppe bekommt
  // hier keine eigene Unter-Unterteilung.
  //
  // Name der Untergruppe je Modell:
  // - ID mit drei Segmenten ("anbieter/hersteller/modell", real z.B.
  //   "lmstudio/google/gemma-4-12b") -> das MITTLERE Segment (Hersteller).
  // - ID mit zwei Segmenten ("anbieter/modell", real z.B.
  //   "opencode/claude-opus-4-5") -> der Modellname bis zum ERSTEN
  //   Bindestrich ("claude"). Eine Heuristik, bewusst als solche in Kauf
  //   genommen (siehe Auftrag) -- kein Anspruch, jeden Herstellernamen
  //   exakt zu treffen.
  //
  // Die Schwelle (der eigentlich risikoreiche Teil dieser Aenderung): ein
  // Anbieter wird NUR unterteilt, wenn dabei MINDESTENS ZWEI Untergruppen
  // mit je MINDESTENS ZWEI Mitgliedern entstehen. "openai" liefert bei
  // dieser Maschine fuer jede seiner 13 IDs dieselbe Untergruppe ("gpt") --
  // eine einzige Gruppe trennt nichts, "openai" bleibt flach, exakt wie vor
  // dieser Aenderung. Untergruppen mit nur einem Mitglied ("Einzelgaenger")
  // werden nie zu eigenen Kopfzeilen -- sie erscheinen flach NACH allen
  // echten Untergruppen desselben Anbieters, auf der Einrueckung der
  // Untergruppen-Kopfzeilen (indent: 1), ohne eigene Kopfzeile. Das gilt
  // auch dann, wenn der Anbieter unterteilt wird: nur Gruppen mit >=2
  // Mitgliedern bekommen eine Kopfzeile, alles andere faellt in die
  // Einzelgaenger-Liste.
  //
  // Die Schwellen-Entscheidung lebt AUSSCHLIESSLICH hier (nicht als
  // Kopie irgendwo in einem Binding) -- jede andere Stelle, die wissen
  // muss, ob ein Anbieter unterteilt ist (siehe onVisibleChanged unten),
  // fragt buildGroupedRows() selbst statt die Arithmetik nachzubauen.
  //
  // G10 (Favoriten-Gruppe, Change 2): eine zusaetzliche Kopfzeile
  // ("\u2605 Favourites", Stern-Glyph als \u-Escape wie ueberall in
  // dieser Datei) landet als ALLERERSTE Zeile im Ergebnis, noch vor der
  // ersten Anbieter-Kopfzeile -- unabhaengig davon, welcher Anbieter nach
  // Erstauftreten zuerst kaeme. Sie existiert nur, wenn "models" (die
  // VOLLE, ungefilterte Liste -- dieselbe Eingabe wie fuer die Anbieter-
  // Buckets oben) mindestens ein markiertes Modell enthaelt.
  //
  // Bewusst VOR den Anbieter-Buckets gebaut, aus derselben "models"-Liste,
  // NICHT aus "buckets"/"order": ein markiertes Modell bleibt dadurch
  // zusaetzlich in seinem Anbieter-Bucket stehen (siehe die Schleife
  // weiter unten, die "models" nicht veraendert) -- die Anbieter-Anzahl
  // ("bucket.length" in der Kopfzeile) zaehlt weiterhin JEDES Modell genau
  // einmal, unabhaengig von Sternen. Ein markiertes Modell erscheint damit
  // ABSICHTLICH zweimal in "rows": einmal hier (volle ID, headerSegments:
  // 0 -- keine Kopfzeile ueber dieser Gruppe nennt einen Anbieter oder
  // Hersteller) und einmal unten in seiner Anbieter-/Untergruppen-Zeile
  // (gekuerzt wie jede andere Zeile dort). "*" auf JEDER der beiden Zeilen
  // ruft sheet.starToggled(model.id) -- dieselbe ID -- auf; welche der
  // beiden Zeilen der Cursor beim OEFFNEN des Pickers erhaelt, regelt
  // onVisibleChanged weiter unten bewusst (siehe dortiger Kommentar).
  //
  // Keine dritte Ebene hier (siehe Auftrag: "es waere selbstbezueglich") --
  // die Favoriten-Gruppe bekommt nie eine Untergruppen-Schwelle, nie einen
  // "indent: 2".
  function buildGroupedRows(models, expanded) {
    var order = []
    var buckets = Object.create(null)
    for (var i = 0; i < models.length; i++) {
      var m = models[i]
      if (!buckets[m.provider]) { buckets[m.provider] = []; order.push(m.provider) }
      buckets[m.provider].push(m)
    }
    var rows = []

    var favourites = models.filter(function (x) { return x.starred })
    if (favourites.length > 0) {
      var favOpen = !!(expanded && expanded.favourites)
      rows.push({ kind: "header", favourites: true, count: favourites.length, expanded: favOpen, indent: 0 })
      if (favOpen) {
        for (var f = 0; f < favourites.length; f++) {
          // headerSegments: 0 -- keine Kopfzeile ueber dieser Zeile nennt
          // auch nur ein Segment der ID, "Favourites" sagt nichts ueber
          // einen Anbieter aus. modelDisplayText() schneidet also nichts
          // ab, die volle ID bleibt stehen (z.B. "lmstudio/google/gemma-
          // 4-12b").
          rows.push({ kind: "model", model: favourites[f], indent: 1, headerSegments: 0, favourites: true })
        }
      }
    }

    for (var g = 0; g < order.length; g++) {
      var provider = order[g]
      var bucket = buckets[provider]
      var isOpen = !!(expanded && expanded.providers && expanded.providers[provider])
      rows.push({ kind: "header", provider: provider, count: bucket.length, expanded: isOpen, indent: 0 })
      if (!isOpen) continue

      // Untergruppen-Namen je Modell bestimmen, in Reihenfolge des ersten
      // Auftretens innerhalb DIESES Anbieters -- dieselbe Erstauftreten-
      // Regel wie fuer die Anbieter-Reihenfolge oben, nur eine Ebene
      // tiefer.
      var subOrder = []
      var subBuckets = Object.create(null)
      for (var si = 0; si < bucket.length; si++) {
        var mm = bucket[si]
        var segs = String(mm.id).split("/")
        var subname
        if (segs.length >= 3) {
          subname = segs[1]
        } else {
          var last = segs[segs.length - 1]
          var dash = last.indexOf("-")
          subname = dash === -1 ? last : last.substring(0, dash)
        }
        if (!subBuckets[subname]) { subBuckets[subname] = []; subOrder.push(subname) }
        subBuckets[subname].push(mm)
      }

      // Die Schwelle selbst: zaehlen, wie viele Untergruppen ueberhaupt
      // mindestens zwei Mitglieder haben -- erst ab zwei solchen Gruppen
      // lohnt sich eine Unterteilung.
      var qualifying = 0
      for (var qi = 0; qi < subOrder.length; qi++) {
        if (subBuckets[subOrder[qi]].length >= 2) qualifying++
      }
      var subdivided = qualifying >= 2

      if (!subdivided) {
        var starredFirst = bucket.filter(function (x) { return x.starred })
          .concat(bucket.filter(function (x) { return !x.starred }))
        for (var j = 0; j < starredFirst.length; j++) {
          // G9: der Anbieter bleibt unterteilungsfrei -- die Kopfzeile
          // darueber nennt nur den Anbieter (Segment 0), headerSegments
          // bleibt also bei 1.
          rows.push({ kind: "model", model: starredFirst[j], indent: 1, headerSegments: 1 })
        }
        continue
      }

      var singletons = []
      for (var sg = 0; sg < subOrder.length; sg++) {
        var subname2 = subOrder[sg]
        var subBucket = subBuckets[subname2]
        if (subBucket.length < 2) { singletons.push(subBucket[0]); continue }
        var subKey = provider + "/" + subname2
        var isSubOpen = !!(expanded && expanded.subgroups && expanded.subgroups[subKey])
        rows.push({ kind: "header", provider: provider, subgroup: subname2, count: subBucket.length, expanded: isSubOpen, indent: 1 })
        if (isSubOpen) {
          var subStarredFirst = subBucket.filter(function (x) { return x.starred })
            .concat(subBucket.filter(function (x) { return !x.starred }))
          for (var k = 0; k < subStarredFirst.length; k++) {
            // G9: headerSegments je Mitglied, nicht je Untergruppe --
            // dieselbe Kriterium wie oben bei der Namensfindung (segs.length
            // >= 3): nur wenn DIESE ID selbst drei Segmente hat, nannte die
            // Kopfzeile darueber ein echtes mittleres Pfadsegment (Anbieter
            // UND Hersteller, also 2). Kam der Untergruppenname stattdessen
            // aus der Namensheuristik (zweisegmentige ID), nennt die
            // Kopfzeile keinen echten Pfadteil -- nur der Anbieter (0) zaehlt
            // als Segment, headerSegments bleibt 1. Das ist Entscheidung 1
            // aus dem Auftrag: die Heuristik-Kopfzeile frisst NIE in den
            // Modellnamen hinein.
            var memberSegs = String(subStarredFirst[k].id).split("/")
            var memberHeaderSegments = memberSegs.length >= 3 ? 2 : 1
            rows.push({ kind: "model", model: subStarredFirst[k], indent: 2, headerSegments: memberHeaderSegments })
          }
        }
      }
      // Einzelgaenger: NACH allen Untergruppen-Kopfzeilen (und ihren evtl.
      // aufgeklappten Modellen) dieses Anbieters, flach, ohne eigene
      // Kopfzeile, auf derselben Einrueckung wie eine Untergruppen-
      // Kopfzeile (indent: 1).
      for (var t = 0; t < singletons.length; t++) {
        // G9: ein Einzelgaenger hat KEINE eigene Kopfzeile -- die einzige
        // Kopfzeile darueber ist die des Anbieters. headerSegments bleibt
        // deshalb 1, unabhaengig davon, ob seine ID zwei oder drei Segmente
        // hat. Das ist Entscheidung 2 aus dem Auftrag: der Herstellerteil
        // (bei einer dreisegmentigen ID) bleibt sichtbar, weil ihn keine
        // Kopfzeile schon genannt hat.
        rows.push({ kind: "model", model: singletons[t], indent: 1, headerSegments: 1 })
      }
    }
    return rows
  }

  // G9 (Anzeige-Kuerzung): jede Modellzeile soll nur noch zeigen, was die
  // Kopfzeilen DARUEBER nicht schon sagen -- als benannte Funktion (wie
  // buildGroupedRows() oben und shortPath() in Panel.qml), damit eine
  // Textregel in test/qml.test.sh sich daran festhalten kann.
  //
  // Zwei Faelle:
  // - Suchmodus (sheet.grouped === false): keine einzige Kopfzeile ist
  //   sichtbar, also bleibt die volle ID stehen -- unveraendert wie vor
  //   dieser Aenderung. Das Filtern selbst (sheet.shown) laeuft weiterhin
  //   gegen die volle ID, unabhaengig davon, was hier angezeigt wird.
  // - Gruppierte Ansicht: row.headerSegments traegt bereits (aus
  //   buildGroupedRows() heraus, siehe dort) die Anzahl der fuehrenden
  //   ID-Segmente, die eine Kopfzeile ueber dieser Zeile schon nennt --
  //   diese Funktion baut das nicht nach, sie schneidet nur genau so viele
  //   Segmente vorne ab. Eine Kopfzeile, die den Anbieter zeigt, liefert
  //   headerSegments: 1 (Ergebnis: "hersteller/modell" oder "modell");
  //   eine echte Untergruppen-Kopfzeile aus dem mittleren Segment liefert
  //   headerSegments: 2 (Ergebnis: nur noch "modell").
  function modelDisplayText(row) {
    if (!sheet.grouped) return row.model.id
    var segs = String(row.model.id).split("/")
    return segs.slice(row.headerSegments).join("/")
  }

  // G7: solange gesucht wird, verschwinden Kopfzeilen und Einrueckung --
  // der Picker verhaelt sich dann exakt wie vorher (flache Liste,
  // Freitext-Eingabe bei keinem Treffer). "grouped" haelt fest, WELCHER der
  // beiden Faelle gerade gilt; die Delegate-Einrueckung und der
  // Kopfzeilen-Klick fragen beide danach statt "filter" doppelt zu pruefen.
  readonly property bool grouped: sheet.filter === ""

  // Die Zeilen, die die Liste tatsaechlich zeichnet: im Suchmodus die
  // gefilterten Modelle ohne Kopfzeilen, sonst die gruppierten Zeilen aus
  // buildGroupedRows(). Der Tastatur-Cursor zeigt in DIESE Liste (nicht
  // mehr direkt in "shown"), weil er jetzt auch auf Kopfzeilen stehen kann.
  readonly property var visibleRows: sheet.grouped
    ? sheet.buildGroupedRows(sheet.models, { providers: sheet.expandedProviders, subgroups: sheet.expandedSubgroups, favourites: sheet.expandedFavourites })
    : sheet.shown.map(function (m) { return { kind: "model", model: m } })

  // Die Cursor-Position darf nie ausserhalb der aktuell sichtbaren Zeilen
  // stehen. Bleibt bewusst ein reines Kuerzen auf die neue Laenge (kein
  // Repositionieren): eine Kopfzeile, die gerade zuklappt, veraendert nie
  // ihren eigenen Index (nur was DANACH stand, verschwindet) -- Enter auf
  // einer Kopfzeile trifft also nach dem Zuklappen wieder dieselbe
  // Kopfzeile. Nur ein Wechsel des Suchtextes (springt zwischen flacher und
  // gruppierter Ansicht) kann den Cursor auf eine voellig andere Zeile
  // legen -- genau das galt schon vor der Gruppierung fuer "shown".
  onVisibleRowsChanged: sheet.cursor = Math.max(0, Math.min(sheet.cursor, sheet.visibleRows.length - 1))

  // W1: eine Meldung, die den tatsaechlichen Grund nennt, statt "Liste aus
  // dem Zwischenspeicher" zu behaupten, wo gar kein Zwischenspeicher
  // existiert. bin/omarchy-opencode-models setzt "error" IMMER zusammen mit
  // "models: []" -- ein Fehlercode und eine gleichzeitig nutzbare
  // Modell-Liste schliessen sich also gegenseitig aus.
  //
  // Ruling 47: alle Zeichenketten, die ein Benutzer liest, sind englisch;
  // die Kommentare bleiben deutsch. Grund ist die Konsistenz mit dem
  // veroeffentlichten Schwesterwidget smartalb.vpn und mit dem Publikum
  // des Marktplatzes.
  readonly property string statusText: {
    if (sheet.loading) return "Loading models..."
    if (sheet.busy) return "Saving..."
    if (sheet.actionError !== "") return sheet.actionError
    if (sheet.errorCode === "opencode-missing") return "opencode is not installed or not executable"
    if (sheet.errorCode === "models-unavailable") return "opencode was unreachable, and there is no cached list"
    if (sheet.errorCode === "models-too-large") return "The model list was too large, and there is no usable cached list"
    if (sheet.errorCode === "cache-too-large") return "The cached model list has grown too large"
    // C4: bislang meldete das Skript auch fuer einen bloss UNLESBAREN
    // Zwischenspeicher "cache-too-large" -- eine 13 Byte grosse Datei mit
    // chmod 000 kam als "zu gross" an. Der eigene Code braucht seinen
    // eigenen Satz.
    if (sheet.errorCode === "cache-unreadable") return "The cached model list cannot be read (check its permissions)"
    if (sheet.errorCode === "cache-not-a-file") return "The model cache path is not a regular file (a symlink, perhaps)"
    if (sheet.errorCode === "cache-invalid") return "The cached model list is damaged and must be refreshed"
    if (sheet.errorCode !== "") return "Model list not readable"
    if (sheet.stale) return "List from the cache -- opencode was unreachable"
    if (sheet.models.length === 0) return "No models found"
    return ""
  }

  function initializePicker(resetSearch) {
    if (resetSearch) {
      sheet.filter = ""
      search.text = ""
    }
    sheet.defaultFocused = false
      // G7: genau die Gruppe mit dem gemerkten Modell klappt auf, alle
      // anderen bleiben zu -- ohne gemerktes Modell bleibt ALLES zu (leeres
      // Objekt). Das Modell selbst wird ueber die ID in "models" gesucht,
      // nicht blind uebernommen: ein "currentModel", das gar nicht (mehr)
      // in der Liste steht (z.B. ein per Freitext gesetztes, dem Katalog
      // unbekanntes), darf keine Gruppe aufklappen, die es gar nicht gibt.
      var expanded = Object.create(null)
      var expandedSub = Object.create(null)
      var found = null
      if (sheet.currentModel !== "") {
        for (var i = 0; i < sheet.models.length; i++) {
          if (sheet.models[i].id === sheet.currentModel) { found = sheet.models[i]; break }
        }
        if (found) {
          expanded[found.provider] = true
          // G8: welche Untergruppe (falls ueberhaupt eine) zusaetzlich
          // aufklappen muss, wird NICHT hier nachgerechnet -- das waere
          // eine zweite Kopie der Schwellen-/Namens-Arithmetik aus
          // buildGroupedRows(). Stattdessen fragen wir die Funktion
          // selbst: erst mit nur dem Anbieter aufgeklappt (probe) -- ist
          // das gemerkte Modell darin schon als "model"-Zeile sichtbar,
          // ist es entweder ein Einzelgaenger oder der Anbieter bleibt
          // ohnehin flach, keine Untergruppe noetig. Ist es NICHT
          // sichtbar, steht es hinter einer zugeklappten Untergruppen-
          // Kopfzeile -- wir probieren jede Kopfzeile einzeln durch, bis
          // das Modell auftaucht.
          var probe = sheet.buildGroupedRows(sheet.models, { providers: expanded, subgroups: Object.create(null) })
          var visible = false
          for (var p = 0; p < probe.length; p++) {
            if (probe[p].kind === "model" && probe[p].model.id === sheet.currentModel) { visible = true; break }
          }
          if (!visible) {
            for (var h = 0; h < probe.length; h++) {
              var hdr = probe[h]
              if (hdr.kind !== "header" || hdr.subgroup === undefined) continue
              var tryKey = found.provider + "/" + hdr.subgroup
              var trySub = Object.create(null)
              trySub[tryKey] = true
              var probe2 = sheet.buildGroupedRows(sheet.models, { providers: expanded, subgroups: trySub })
              var hit = false
              for (var p2 = 0; p2 < probe2.length; p2++) {
                if (probe2[p2].kind === "model" && probe2[p2].model.id === sheet.currentModel) { hit = true; break }
              }
              if (hit) { expandedSub[tryKey] = true; break }
            }
          }
        }
      }
      sheet.expandedProviders = expanded
      sheet.expandedSubgroups = expandedSub
      // G10: die Favoriten-Gruppe klappt beim Oeffnen IMMER auf, wenn sie
      // ueberhaupt existiert (mindestens ein markiertes Modell) -- eine
      // zugeklappte Abkuerzung waere keine. Unabhaengig von "currentModel":
      // ein zugeklapptes Favoriten-Kaestchen soll nicht erst auffallen,
      // wenn zufaellig kein Modell gemerkt ist.
      var hasStar = false
      for (var si = 0; si < sheet.models.length; si++) {
        if (sheet.models[si].starred) { hasStar = true; break }
      }
      sheet.expandedFavourites = hasStar
      // Cursor auf die Zeile des gemerkten Modells in der jetzt (durch die
      // Zeile darueber) neu berechneten "visibleRows" -- oder auf die erste
      // Zeile (Kopfzeile), wenn nichts gemerkt oder nichts gefunden wurde.
      //
      // G10: "!rows[j].favourites" haelt die bestehende Zusage ("die
      // Gruppe/Untergruppe mit dem gemerkten Modell klappt auf, Cursor
      // darauf") woertlich aufrecht, auch wenn das gemerkte Modell
      // ZUSAETZLICH markiert ist und deshalb jetzt ZWEIMAL in "rows"
      // steht (einmal in Favourites, einmal in seiner Anbietergruppe) --
      // ohne diese Bedingung faende die Schleife die FRUEHERE der beiden
      // Zeilen (Favourites steht immer zuerst) und der Cursor laendete
      // dort statt, wie bisher, in der (oben extra dafuer aufgeklappten)
      // Anbietergruppe.
      var rows = sheet.visibleRows
      var pos = 0
      if (found) {
        for (var j = 0; j < rows.length; j++) {
          if (rows[j].kind === "model" && !rows[j].favourites && rows[j].model.id === sheet.currentModel) { pos = j; break }
        }
      }
      sheet.cursor = pos
      sheet.pickerInitialized = true
  }

  onVisibleChanged: {
    if (sheet.visible) {
      sheet.pickerInitialized = false
      sheet.initializePicker(true)
      if (sheet.loading) sheet.pickerInitialized = false
      // Qt.callLater: der Fokus darf erst NACH dem aktuellen Tastendruck
      // (der den Picker ueberhaupt erst geoeffnet hat) wechseln.
      Qt.callLater(function () { if (sheet.visible) search.forceActiveFocus() })
    } else {
      sheet.pickerInitialized = false
      sheet.defaultFocused = false
    }
  }

  // Beim ersten Oeffnen ist die Modellliste oft noch unterwegs. Sobald die
  // asynchrone Antwort eintrifft, muss dieselbe Initialisierung wie beim
  // Oeffnen erneut laufen: aktuelle Gruppe, Favoriten und Cursor duerfen
  // nicht auf dem anfangs leeren Array beruhen.
  onModelsChanged: {
    if (sheet.visible && !sheet.pickerInitialized && sheet.models.length > 0)
      sheet.initializePicker(false)
  }
  onLoadingChanged: {
    if (sheet.visible && !sheet.loading && !sheet.pickerInitialized)
      sheet.initializePicker(false)
  }

  Rectangle {
    anchors.fill: parent
    radius: Style.cornerRadius
    color: Commons.Color.popups.background
  }

  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.AllButtons
    hoverEnabled: true
  }

  Item {
    id: col
    anchors.fill: parent
    anchors.margins: Style.spacing.sm

    Column {
      id: header
      anchors.top: parent.top
      anchors.left: parent.left
      anchors.right: parent.right
      spacing: Style.space(4)

      TextField {
        id: search
        width: parent.width
        placeholderText: "Search models"
        foreground: sheet.fg
        onTextChanged: {
          sheet.filter = text
          sheet.defaultFocused = false
        }

        Keys.onEscapePressed: sheet.closed()
        // G1: ein getippter Text, der zu keiner Zeile passt, tat bisher
        // gar nichts (Enter waehlte immer shown[0]). Jetzt gilt: gibt es
        // eine Trefferliste, waehlt Enter die aktuell markierte Zeile
        // darin; gibt es KEINE Treffer, geht der getippte Text roh an den
        // Store -- der lehnt eine syntaktisch ungueltige ID mit Exit 4 ab,
        // und genau diese Meldung erscheint dann im Panel. Keine
        // Vorab-Pruefung hier: das waere eine zweite Stelle mit eigenen
        // Regeln fuer dieselbe Frage.
        // G7: Enter wirkt jetzt auf die sichtbare Zeile ("visibleRows"),
        // nicht mehr direkt auf "shown" -- eine Zeile kann jetzt auch eine
        // Kopfzeile sein. Im Suchmodus (grouped === false) enthaelt
        // "visibleRows" nie Kopfzeilen, das Verhalten bleibt dort also
        // BYTEGLEICH zu vorher: Enter waehlt die markierte Zeile, oder,
        // ohne Treffer, geht der getippte Text roh an den Store (siehe G1
        // weiter unten).
        // G8: eine Kopfzeile ist jetzt entweder eine Anbieter-Kopfzeile
        // (row.subgroup ist undefined -> toggleHeader) oder eine
        // Untergruppen-Kopfzeile (row.subgroup gesetzt -> toggleSubgroup).
        // G10: oder die Favoriten-Kopfzeile (row.favourites gesetzt ->
        // toggleFavourites) -- sie traegt weder provider noch subgroup,
        // die Pruefung muss deshalb VOR der subgroup-Pruefung stehen.
        Keys.onReturnPressed: {
          if (sheet.defaultFocused) {
            sheet.cleared()
          } else if (sheet.visibleRows.length > 0) {
            var i = Math.max(0, Math.min(sheet.cursor, sheet.visibleRows.length - 1))
            var row = sheet.visibleRows[i]
            if (row.kind === "header") {
              if (row.favourites) sheet.toggleFavourites()
              else if (row.subgroup !== undefined) sheet.toggleSubgroup(row.provider, row.subgroup)
              else sheet.toggleHeader(row.provider)
            } else sheet.picked(row.model.id)
          } else if (search.text.trim() !== "") {
            sheet.picked(search.text.trim())
          }
        }
        // G2/G7: Pfeiltasten verschieben die Auswahl ueber die sichtbaren
        // Zeilen (Kopfzeilen plus die Modelle aufgeklappter Gruppen, oder
        // im Suchmodus die flache Trefferliste); "*" schaltet den Stern der
        // markierten Zeile um, wenn sie ein Modell ist -- auf einer
        // Kopfzeile tut "*" nichts. Der Fokus bleibt dabei die ganze Zeit
        // im Suchfeld -- kein zweiter Fokus-Ort, um den man sich kuemmern
        // muesste (siehe C2 oben). "*" kommt in keiner gueltigen Modell-ID
        // vor (siehe valid_model_id in bin/_common.sh), geht also nie als
        // Zeichen fuer den Filter verloren.
        Keys.onPressed: function (e) {
          if (e.key === Qt.Key_Down) {
            if (sheet.defaultFocused) {
              // Schon auf der letzten, festen Default-Zeile.
            } else if (sheet.visibleRows.length === 0 || sheet.cursor >= sheet.visibleRows.length - 1) {
              sheet.defaultFocused = true
            } else {
              sheet.cursor++
            }
            e.accepted = true
          } else if (e.key === Qt.Key_Up) {
            if (sheet.defaultFocused) {
              sheet.defaultFocused = false
              sheet.cursor = Math.max(0, sheet.visibleRows.length - 1)
            } else {
              sheet.cursor = Math.max(sheet.cursor - 1, 0)
            }
            e.accepted = true
          } else if (e.text === "*" && sheet.visibleRows.length > 0) {
            var row = sheet.visibleRows[Math.max(0, Math.min(sheet.cursor, sheet.visibleRows.length - 1))]
            if (row && row.kind === "model") sheet.starToggled(row.model.id)
            e.accepted = true
          }
        }
      }

      Text {
        textFormat: Text.PlainText
        width: parent.width
        visible: sheet.statusText !== ""
        text: sheet.statusText
        color: sheet.fg
        font.family: sheet.fontFam
        font.pixelSize: Style.font.caption
        opacity: 0.75
        wrapMode: Text.WordWrap
      }

      // C2: Keys.onReturnPressed oben nimmt einen frei getippten Text als
      // Modell-ID, sobald die Trefferliste leer ist -- Spezifikation 5
      // versprach den Hinweis darauf ausdruecklich, und keine Stelle nannte
      // ihn. Genau die gleiche Bedingung wie dort ("shown.length === 0"),
      // damit der Hinweis erscheint, wenn er zutrifft: bei leerer oder
      // fehlerhafter Liste ebenso wie bei einer Sucheingabe ohne Treffer.
      Text {
        textFormat: Text.PlainText
        width: parent.width
        visible: !sheet.loading && sheet.errorCode === "" && sheet.shown.length === 0
        text: "You can also type a full model id (provider/model) and press Enter."
        color: sheet.fg
        font.family: sheet.fontFam
        font.pixelSize: Style.font.caption
        opacity: 0.75
        wrapMode: Text.WordWrap
      }
    }

    // Quality: die Zeilenliste war frueher "parent.height - search.height -
    // 8" auf einer Column mit anchors.fill -- die letzte Zeile lag dadurch
    // ausserhalb des sichtbaren Bereichs. Jetzt haengt die Liste fest
    // zwischen dem Kopf (Suchfeld + Statuszeile) und der Fusszeile
    // (defaultRow), unabhaengig davon, wie hoch beide gerade sind.
    ListView {
      id: list
      anchors.top: header.bottom
      anchors.topMargin: Style.space(4)
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: defaultRow.top
      anchors.bottomMargin: Style.space(4)
      clip: true
      model: sheet.visibleRows
      currentIndex: sheet.defaultFocused ? -1 : sheet.cursor

      // G7: eine Zeile ist jetzt entweder eine Kopfzeile (kind === "header")
      // oder eine Modellzeile (kind === "model", das eigentliche Modell
      // steht in modelData.model). Beide teilen sich Rahmen, Markierung und
      // Klickflaeche; die beiden Text-/Knopf-Elemente darunter blenden sich
      // je nach Zeilenart gegenseitig aus. Jede Stelle, die auf ein Modell
      // zugreift, fragt zuerst "row.isHeader" ab (Kurzschlussauswertung) --
      // eine Kopfzeile hat kein ".model", ein ungeschuetzter Zugriff wuerde
      // dort einen TypeError werfen.
      delegate: Rectangle {
        id: row
        required property var modelData
        required property int index
        readonly property bool isHeader: modelData.kind === "header"
        width: ListView.view.width
        height: Style.spacing.popupRowHeight
        radius: Style.cornerRadius
        color: index === sheet.cursor
          ? Style.selectedFill
          : (rowMouse.containsMouse && !sheet.busy ? Style.hoverFill : "transparent")
        opacity: sheet.busy ? 0.6 : 1.0

        // Kopfzeile: Chevron (auf-/zugeklappt) + Name + Anzahl in Klammern,
        // z.B. "opencode (64)" (Anbieter, indent 0), "google (10)"
        // (Untergruppe, indent 1, um eine Ebene eingerueckt) oder "\u2605
        // Favourites (2)" (Favoriten-Gruppe, indent 0, siehe G10). Chevron
        // und Stern als \u-Escape, wie jede Glyphe in diesem Projekt (keine
        // Nicht-ASCII-Bytes in QML). Zahlenwerte-in-Klammern (Change 1):
        // "opencode (64)" statt "opencode 64" -- rein darstellerisch,
        // aendert weder buildGroupedRows() noch irgendeine Zaehlung.
        // Die Favoriten-Kopfzeile (modelData.favourites) zeigt Stern +
        // "Favourites" statt eines Anbieter-/Untergruppennamens --
        // modelData.provider ist fuer diese Zeile gar nicht gesetzt (siehe
        // buildGroupedRows()), modelData.favourites entscheidet.
        Text {
          textFormat: Text.PlainText
          visible: row.isHeader
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          anchors.leftMargin: Style.spacing.sm + Style.space(12) * modelData.indent
          anchors.rightMargin: Style.spacing.sm
          text: row.isHeader
            ? (modelData.expanded ? "\u25be " : "\u25b8 ")
              + (modelData.favourites ? "\u2605 Favourites"
                 : (modelData.subgroup !== undefined ? modelData.subgroup : modelData.provider))
              + " (" + modelData.count + ")"
            : ""
          color: sheet.fg
          font.family: sheet.fontFam
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
        }

        // Modellzeile: wie vor der Gruppierung, zusaetzlich eingerueckt,
        // solange ueberhaupt gruppiert angezeigt wird ("sheet.grouped") --
        // im Suchmodus gibt es keine Kopfzeilen, also auch keine Einrueckung
        // (Spezifikation: Suche zeigt die flache Liste exakt wie vorher).
        // G8: "modelData.indent" traegt jetzt 1 (direkt unter dem Anbieter,
        // ein Einzelgaenger, oder der Anbieter bleibt unterteilungsfrei)
        // oder 2 (innerhalb einer echten Untergruppe) -- die Einrueckung
        // waechst mit der tatsaechlichen Tiefe statt einer festen Stufe.
        // G9: der TEXT der Zeile laeuft jetzt durch sheet.modelDisplayText()
        // statt die volle ID direkt zu zeigen -- sie kuerzt genau das weg,
        // was die Kopfzeile(n) darueber schon sagen (siehe dort). Die Suche
        // selbst ("sheet.shown", weiter oben) bleibt davon unberuehrt: sie
        // filtert weiterhin gegen die volle ID, unabhaengig davon, was hier
        // angezeigt wird.
        Text {
          textFormat: Text.PlainText
          visible: !row.isHeader
          anchors.left: parent.left
          anchors.right: starButton.left
          anchors.verticalCenter: parent.verticalCenter
          anchors.leftMargin: Style.spacing.sm + (sheet.grouped ? Style.space(12) * modelData.indent : 0)
          anchors.rightMargin: Style.spacing.xs
          text: row.isHeader ? "" : sheet.modelDisplayText(modelData)
          color: sheet.fg
          font.family: sheet.fontFam
          font.pixelSize: Style.font.body
          elide: Text.ElideMiddle
        }

        // G2: bislang zeichnete der Picker nur den gefuellten Stern
        // (\u2605), ohne dass irgendeine Stelle "store star|unstar"
        // ueberhaupt aufgerufen haette. z:1 haelt den Knopf ueber der
        // Zeilen-MouseArea, damit ein Klick auf den Stern nicht stattdessen
        // die Zeile auswaehlt. G7: auf einer Kopfzeile gibt es keinen
        // Stern-Knopf -- "*" auf einer Kopfzeile tut laut Spezifikation
        // nichts.
        PanelActionButton {
          id: starButton
          visible: !row.isHeader
          z: 1
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          anchors.rightMargin: Style.spacing.xs
          size: Style.space(22)
          iconText: !row.isHeader && modelData.model.starred ? "\u2605" : "\u2606"
          tooltipText: !row.isHeader && modelData.model.starred ? "Remove star" : "Add star"
          foreground: sheet.fg
          fontFamily: sheet.fontFam
          enabled: !sheet.busy && !row.isHeader
          onClicked: { if (!row.isHeader) sheet.starToggled(modelData.model.id) }
        }

        MouseArea {
          id: rowMouse
          z: 0
          anchors.fill: parent
          hoverEnabled: !sheet.busy
          enabled: !sheet.busy
          cursorShape: Qt.PointingHandCursor
          onClicked: {
            sheet.defaultFocused = false
            sheet.cursor = index
            if (row.isHeader) {
              // G10: siehe Keys.onReturnPressed oben -- dieselbe Reihenfolge
              // (Favoriten vor Untergruppe vor Anbieter), aus demselben
              // Grund.
              if (modelData.favourites) sheet.toggleFavourites()
              else if (modelData.subgroup !== undefined) sheet.toggleSubgroup(modelData.provider, modelData.subgroup)
              else sheet.toggleHeader(modelData.provider)
            } else sheet.picked(modelData.model.id)
          }
        }
      }
    }

    // Quality: fest am unteren Rand von "col" verankert -- bleibt dadurch
    // immer erreichbar, unabhaengig davon wie viele Modelle die Liste
    // gerade zeigt (frueher: bei einem einzigen Projekt/Modell war die
    // gesamte Sheet-Hoehe nur ein paar Pixel hoch, siehe minHeight unten
    // und der zugehoerige Kommentar in Panel.qml).
    Rectangle {
      id: defaultRow
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      height: Style.spacing.popupRowHeight
      radius: Style.cornerRadius
      color: sheet.defaultFocused
        ? Style.selectedFill
        : (defaultMouse.containsMouse && !sheet.busy ? Style.hoverFill : "transparent")
      opacity: sheet.busy ? 0.6 : 1.0

      Text {
        textFormat: Text.PlainText
        anchors.centerIn: parent
        text: "Use opencode's own default"
        color: sheet.fg
        font.family: sheet.fontFam
        font.pixelSize: Style.font.body
      }

      MouseArea {
        id: defaultMouse
        anchors.fill: parent
        hoverEnabled: !sheet.busy
        enabled: !sheet.busy
        cursorShape: Qt.PointingHandCursor
        onClicked: {
          sheet.defaultFocused = true
          sheet.cleared()
        }
      }
    }
  }

  // Panel.qml braucht eine Mindesthoehe fuer den Picker, die NICHT von der
  // Projektliste abhaengt (siehe dortiger Kommentar bei "contentHeight").
  readonly property int minHeight: Style.space(320)
}
