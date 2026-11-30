#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/lib/harness.sh"
MODELS="$DIR/../bin/omarchy-opencode-models"
cachefile() { printf '%s/omarchy/smartalb.opencode/models.json' "$XDG_CACHE_HOME"; }

# Ein opencode-Doppelgaenger, der eine feste Liste ausgibt.
stub_opencode() {
  make_stub opencode "printf '%s\n' openai/gpt-5-codex lmstudio/openai/gpt-oss-20b"
  export OPENCODE_BIN="$SANDBOX/stub/opencode"
}

test_liste_kommt_von_opencode_und_ist_gueltiges_json() {
  stub_opencode
  out="$("$MODELS" list --json)"
  assert_eq "$(printf '%s' "$out" | jq -r '.source')" "opencode"
  assert_eq "$(printf '%s' "$out" | jq -r '.stale')" "false"
  assert_eq "$(printf '%s' "$out" | jq -r '.models | length')" "2"
  assert_eq "$(printf '%s' "$out" | jq -r '.models[1].provider')" "lmstudio"
  assert_eq "$(printf '%s' "$out" | jq -r '.models[1].label')" "gpt-oss-20b"
}

test_frischer_cache_ruft_opencode_nicht_erneut() {
  stub_opencode
  "$MODELS" list --json >/dev/null
  assert_eq "$(stub_calls opencode)" "1"
  "$MODELS" list --json >/dev/null
  assert_eq "$(stub_calls opencode)" "1"
}

test_refresh_erzwingt_den_aufruf() {
  stub_opencode
  "$MODELS" list --json >/dev/null
  "$MODELS" list --json --refresh >/dev/null
  assert_eq "$(stub_calls opencode)" "2"
}

test_abgelaufener_cache_wird_neu_geholt() {
  stub_opencode
  "$MODELS" list --json >/dev/null
  touch -d '48 hours ago' "$(cachefile)"
  "$MODELS" list --json >/dev/null
  assert_eq "$(stub_calls opencode)" "2"
}

test_timeout_liefert_den_cache_mit_stale_markierung() {
  stub_opencode
  "$MODELS" list --json >/dev/null
  make_stub opencode 'sleep 30'
  # "OC_MODELS_TIMEOUT=1 out=$(...)" (wie im Brief woertlich notiert) sind
  # zwei blosse Zuweisungswoerter ohne Kommandowort in derselben simple
  # command -- bash exportiert die erste Zuweisung dann NICHT in die
  # Umgebung des in der Kommandosubstitution aufgerufenen externen
  # Programms. Belegt mit /tmp/showenv.sh: seen=[UNSET] bei "VAR=1
  # out=$(prog)", seen=[1] erst bei "out=$(VAR=1 prog)". Der Test waere mit
  # der Brief-Schreibweise trotzdem gruen -- er haette nur zufaellig den
  # eingebauten Standard von 5s statt der beabsichtigten 1s getroffen.
  # Daher die Praefix-Zuweisung direkt vor das Kommandowort gesetzt.
  out="$(OC_MODELS_TIMEOUT=1 "$MODELS" list --json --refresh)"
  assert_eq "$(printf '%s' "$out" | jq -r '.source')" "cache"
  assert_eq "$(printf '%s' "$out" | jq -r '.stale')" "true"
  assert_eq "$(printf '%s' "$out" | jq -r '.models | length')" "2"
}

# Controller Ruling 4: der Test oben wird auch dann gruen, wenn "timeout"
# aus dem Skript entfernt wird -- der Doppelgaenger schlaeft 30s, das
# Skript wartet die vollen 30s ab, exit 0 mit leerer Ausgabe, und der
# leere-Ausgabe-Pfad liefert ebenfalls den Cache mit stale=true. Der Test
# beweist also nichts ueber die Frist. Diese Messung hier prueft die
# Wanduhrzeit: bei OC_MODELS_TIMEOUT=1 muss der Aufruf weit unter 5s
# zurueckkommen, nicht erst nach 30s.
#
# Status und Ausgabe werden in derselben Anweisung wie der Aufruf
# eingefangen (rc=$? direkt nach der Zuweisung), nicht ueber ein
# ungeprueftes "set -e" in der umgebenden Subshell: run_tests fuehrt jeden
# Test als "( set -e; ...; "$fn" )" innerhalb eines "if"-Bedingungstests
# aus, und Bash setzt die errexit-Wirkung fuer alles, was Teil einer
# if/while/until-Bedingung ist, ausser Kraft -- auch innerhalb einer
# Subshell, die selbst "set -e" setzt. Ein bloss dastehender fehlschlagender
# Befehl (ohne anschliessende Pruefung) wuerde den Test deshalb NICHT rot
# machen, selbst wenn "$MODELS" gar nicht existiert. Beleg:
# "if ( set -e; false; echo NACH ); then echo OK; else echo FAIL; fi"
# gibt "NACH" und "OK" aus, nicht "FAIL". Daher hier explizit rc und Inhalt
# pruefen statt sich auf implizites set -e zu verlassen.
test_haengendes_opencode_wird_nach_der_frist_abgebrochen() {
  stub_opencode
  "$MODELS" list --json >/dev/null
  make_stub opencode 'sleep 30'
  local start end elapsed rc out
  start="$(date +%s)"
  out="$(OC_MODELS_TIMEOUT=1 "$MODELS" list --json --refresh)"; rc=$?
  end="$(date +%s)"
  elapsed="$((end - start))"
  assert_status "$rc" "0"
  assert_eq "$(printf '%s' "$out" | jq -r '.source')" "cache"
  assert_eq "$(printf '%s' "$out" | jq -r '.stale')" "true"
  [ "$elapsed" -lt 5 ] || fail "erwartet: unter 5s" "erhalten: ${elapsed}s"
}

# C12: hiess bis zum Abschluss-Review
# "test_ohne_cache_und_ohne_opencode_ist_die_quelle_none" -- irrefuehrend:
# opencode IST hier vorhanden und ausfuehrbar, es scheitert nur. "Fehlt
# ganz" ist ein anderer Fall mit einem anderen Fehlercode
# (opencode-missing) und hat seinen eigenen Test darunter.
test_ohne_cache_und_mit_scheiterndem_opencode_ist_die_quelle_none() {
  make_stub opencode 'exit 1'
  export OPENCODE_BIN="$SANDBOX/stub/opencode"
  out="$("$MODELS" list --json)"
  assert_eq "$(printf '%s' "$out" | jq -r '.source')" "none"
  assert_eq "$(printf '%s' "$out" | jq -r '.models | length')" "0"
}

# C1 (Abschluss-Review): ein einziger schlechter "opencode models"-Lauf
# (Erstlauf-Banner, kein Provider konfiguriert) schrieb bisher einen LEEREN
# Katalog in den Zwischenspeicher und markierte ihn damit als frisch -- der
# Picker blieb dann fuer catalogRefreshHours leer, obwohl der naechste
# Aufruf funktioniert haette. Drei Zusicherungen: das leere Ergebnis geht
# fuer DIESEN Aufruf hinaus, der bestehende Zwischenspeicher bleibt
# byte-identisch UND behaelt seine mtime (sonst waere er neu "frisch",
# selbst bei gleichem Inhalt), und der naechste Aufruf liefert wieder die
# alten Modelle statt der Leere.
test_leerer_katalog_vergiftet_den_zwischenspeicher_nicht() {
  stub_opencode
  "$MODELS" list --json >/dev/null
  local before_content before_mtime
  before_content="$(cat "$(cachefile)")"
  before_mtime="$(stat -c %Y "$(cachefile)")"
  touch -d '1 hour ago' "$(cachefile)"
  before_mtime="$(stat -c %Y "$(cachefile)")"

  # opencode antwortet jetzt mit einem Banner statt einer Liste: Exit 0,
  # Ausgabe vorhanden, aber keine einzige gueltige Modell-ID darin.
  make_stub opencode 'printf "%s\n" "opencode 1.18.25" "No providers configured."'
  out="$(OC_REFRESH_HOURS=24 "$MODELS" list --json --refresh)"
  assert_eq "$(printf '%s' "$out" | jq -r '.models | length')" "0"
  assert_eq "$(printf '%s' "$out" | jq -r '.source')" "opencode"

  assert_eq "$(cat "$(cachefile)")" "$before_content"
  assert_eq "$(stat -c %Y "$(cachefile)")" "$before_mtime"

  # Und der naechste Aufruf ohne --refresh serviert wieder die echten
  # Modelle aus dem unberuehrten Zwischenspeicher.
  out="$("$MODELS" list --json)"
  assert_eq "$(printf '%s' "$out" | jq -r '.models | length')" "2"
}

# C4 (Abschluss-Review): read_capped meldet 8 fuer "zu gross" und 1 fuer
# "nicht lesbar". Beides kam bisher als "cache-too-large" an -- gemessen an
# einer 13 Byte grossen Datei mit chmod 000. "Berechtigung reparieren" und
# "Platz schaffen" sind verschiedene Handlungen.
test_unlesbarer_zwischenspeicher_meldet_nicht_zu_gross() {
  stub_opencode
  "$MODELS" list --json >/dev/null
  # Klein genug, dass "zu gross" ausgeschlossen ist, und unlesbar gemacht.
  printf '%s' '{"models":[]}' > "$(cachefile)"
  chmod 000 "$(cachefile)"
  # Ohne --refresh, damit der Lesepfad des frischen Zwischenspeichers
  # getroffen wird -- genau die Stelle, die den Code vergab.
  out="$("$MODELS" list --json)"
  chmod 600 "$(cachefile)"
  assert_eq "$(printf '%s' "$out" | jq -r '.error')" "cache-unreadable"
}

test_fehlendes_opencode_meldet_sich_im_json() {
  export OPENCODE_BIN="$SANDBOX/gibtsnicht"
  out="$("$MODELS" list --json)"
  assert_eq "$(printf '%s' "$out" | jq -r '.error')" "opencode-missing"
}

test_ausgabe_ueber_der_bytegrenze_wird_abgelehnt() {
  make_stub opencode 'head -c 1048577 /dev/zero | tr "\0" "a"'
  export OPENCODE_BIN="$SANDBOX/stub/opencode"
  out="$("$MODELS" list --json)"
  assert_eq "$(printf '%s' "$out" | jq -r '.error')" "models-too-large"
}

test_mehr_als_2000_ids_werden_gekappt() {
  make_stub opencode 'for i in $(seq 1 2500); do printf "p/m%s\n" "$i"; done'
  export OPENCODE_BIN="$SANDBOX/stub/opencode"
  out="$("$MODELS" list --json)"
  assert_eq "$(printf '%s' "$out" | jq -r '.models | length')" "2000"
  assert_eq "$(printf '%s' "$out" | jq -r '.capped')" "true"

  # Der gekappte Katalog mit exakt MAX_MODELS wurde gerade vom Skript
  # selbst gespeichert. Der naechste Aufruf muss ihn als gueltigen Cache
  # wieder ausliefern; damit ist auch die inklusive Grenze (<= statt <)
  # verhaltensmaessig festgeschrieben.
  out="$("$MODELS" list --json)"
  assert_eq "$(stub_calls opencode)" "1"
  assert_eq "$(printf '%s' "$out" | jq -r '.source')" "cache"
  assert_eq "$(printf '%s' "$out" | jq -r '.models | length')" "2000"
  assert_eq "$(printf '%s' "$out" | jq -r '.capped')" "true"
  assert_eq "$(printf '%s' "$out" | jq -r 'has("error")')" "false"
}

test_kaputte_zeilen_werden_verworfen_nicht_uebernommen() {
  make_stub opencode 'printf "%s\n" "openai/gut" "keinschraegstrich" "" "p/$(id)"'
  export OPENCODE_BIN="$SANDBOX/stub/opencode"
  out="$("$MODELS" list --json)"
  assert_eq "$(printf '%s' "$out" | jq -r '.models | length')" "1"
  assert_eq "$(printf '%s' "$out" | jq -r '.models[0].id')" "openai/gut"
}

test_sterne_stehen_oben_und_sind_markiert() {
  stub_opencode
  "$DIR/../bin/omarchy-opencode-store" star lmstudio/openai/gpt-oss-20b >/dev/null
  out="$("$MODELS" list --json)"
  assert_eq "$(printf '%s' "$out" | jq -r '.models[0].id')" "lmstudio/openai/gpt-oss-20b"
  assert_eq "$(printf '%s' "$out" | jq -r '.models[0].starred')" "true"
}

test_cache_ueberlagert_sterne_ohne_provider_neu_zu_fragen() {
  stub_opencode
  "$MODELS" list --json >/dev/null
  assert_eq "$(stub_calls opencode)" "1"

  "$DIR/../bin/omarchy-opencode-store" star lmstudio/openai/gpt-oss-20b >/dev/null
  out="$("$MODELS" list --json)"

  assert_eq "$(stub_calls opencode)" "1"
  assert_eq "$(printf '%s' "$out" | jq -r '.models[0].id')" "lmstudio/openai/gpt-oss-20b"
  assert_eq "$(printf '%s' "$out" | jq -r '.models[0].starred')" "true"
}

test_kaputter_cache_wird_nicht_als_katalog_ausgegeben() {
  mkdir -p "$(dirname "$(cachefile)")"
  printf '%s' '{"models":"not-an-array"}' > "$(cachefile)"
  out="$("$MODELS" list --json)"
  assert_eq "$(printf '%s' "$out" | jq -r '.error')" "cache-invalid"
  assert_eq "$(printf '%s' "$out" | jq -r '.models | length')" "0"
}

test_cache_mit_ungueltiger_modell_id_wird_abgelehnt() {
  mkdir -p "$(dirname "$(cachefile)")"
  printf '%s' '{"capped":false,"models":[{"id":"constructor"}]}' > "$(cachefile)"
  out="$("$MODELS" list --json)"
  assert_eq "$(printf '%s' "$out" | jq -r '.error')" "cache-invalid"
  assert_not_contains "$out" '"id":"constructor"'
}

test_cache_mit_mehr_als_2000_modellen_wird_abgelehnt() {
  mkdir -p "$(dirname "$(cachefile)")"
  jq -nc '{capped:true,models:[range(0;2001)|{id:("p/m"+tostring)}]}' \
    > "$(cachefile)"
  out="$("$MODELS" list --json)"
  assert_eq "$(printf '%s' "$out" | jq -r '.error')" "cache-invalid"
  assert_eq "$(printf '%s' "$out" | jq -r '.models | length')" "0"
}

test_cache_id_mit_zeilenumbruch_wird_nicht_in_zwei_ids_umgedeutet() {
  mkdir -p "$(dirname "$(cachefile)")"
  printf '%s' '{"capped":false,"models":[{"id":"good/one\ngood/two"}]}' > "$(cachefile)"
  out="$("$MODELS" list --json)"
  assert_eq "$(printf '%s' "$out" | jq -r '.error')" "cache-invalid"
  assert_eq "$(printf '%s' "$out" | jq -r '.models | length')" "0"
}

# Ruling 19: dieselbe Datei-Art-Pruefung wie bei omarchy-opencode-store fuer
# seine Zustandsdatei -- ein Symlink am Cache-Pfad wuerde "[ -f "$CACHE" ]"
# (das Symlinks folgt) und damit cache_fresh() bestehen, und read_capped
# wuerde lesen, wohin er auch zeigt. Das Ziel enthaelt hier absichtlich ein
# ECHTES, gueltiges Modell ("real/model") -- ein Lesefehler waere sonst
# nicht von einer erfolgreich verweigerten Pruefung zu unterscheiden. Nur
# wenn die Pruefung wirklich vor dem Lesen greift, bleibt "real/model"
# unsichtbar; ein bloss fehlschlagender Lesezugriff haette stattdessen zu
# "models-unavailable" oder aehnlichem gefuehrt, nicht zu "cache-not-a-file".
test_symlink_als_cache_wird_nicht_gefolgt() {
  mkdir -p "$(dirname "$(cachefile)")"
  target="$SANDBOX/echtes_ziel.json"
  printf '%s' '{"generatedAt":"2020-01-01T00:00:00Z","stale":false,"source":"cache","capped":false,"models":[{"id":"real/model","provider":"real","label":"model","starred":false}]}' > "$target"
  ln -s "$target" "$(cachefile)"
  out="$("$MODELS" list --json)"
  assert_eq "$(printf '%s' "$out" | jq -r '.source')" "none"
  assert_eq "$(printf '%s' "$out" | jq -r '.error')" "cache-not-a-file"
  assert_not_contains "$out" "real/model"
}

# Ruling 19, Schreibseite: derselbe Symlink darf auch beim Schreiben nicht
# ersetzt werden -- "mv -f tmp $CACHE" wuerde ihn sonst stillschweigend
# durch eine neue Datei ersetzen. "--refresh" umgeht den Lesepfad oben
# vollstaendig (refresh=true ueberspringt den ersten "if"-Zweig) und ruft
# echt ab, damit dieser Test wirklich den Schreibpfad trifft, nicht den
# Lesepfad von eben.
test_symlink_als_cache_wird_bei_refresh_nicht_ueberschrieben() {
  stub_opencode
  mkdir -p "$(dirname "$(cachefile)")"
  target="$SANDBOX/irgendein_ziel.json"
  printf '%s' 'kein gueltiges json, aber das ist hier egal' > "$target"
  ln -s "$target" "$(cachefile)"
  out="$("$MODELS" list --json --refresh)"
  assert_eq "$(printf '%s' "$out" | jq -r '.source')" "opencode"
  [ -L "$(cachefile)" ] || fail "der Symlink wurde ersetzt statt erhalten zu bleiben"
  assert_eq "$(readlink "$(cachefile)")" "$target"
}

# Ruling 20: "-k 5" fehlte bisher -- ein Kindprozess, der SIGTERM
# ignoriert, liefe trotz "timeout" unbegrenzt weiter, und das Versprechen
# "die Bar blockiert nie" stuende auf seiner Kulanz. Ein Doppelgaenger, der
# SIGTERM ignoriert, waere in einer Testsuite selbst fragil (Timing,
# Signal-Handling je nach System) -- deshalb hier bewusst eine
# Struktur-Pruefung statt einer Zeitmessung: ein Protokoll-Doppelgaenger
# fuer "timeout" (ueber TIMEOUT_BIN, nicht ueber den PATH -- das Skript
# ruft timeout absolut auf) zeichnet seinen Aufruf auf und reicht ihn an
# den echten timeout weiter, damit der eigentliche Aufruf trotzdem
# funktioniert. Ehrlich in dem Sinn, dass sie genau das behauptet, was sie
# zeigt: die Form des Aufrufs, nicht sein Verhalten unter einem
# hartnaeckigen Kindprozess.
test_timeout_aufruf_traegt_minus_k_5() {
  stub_opencode
  make_stub timeout 'exec /usr/bin/timeout "$@"'
  export TIMEOUT_BIN="$SANDBOX/stub/timeout"
  "$MODELS" list --json --refresh >/dev/null
  assert_contains "$(stub_log timeout)" "-k 5"
}

run_tests
