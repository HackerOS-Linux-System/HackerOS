#!/usr/bin/env wren
import "std/shell" for Shell
import "os" for Process
import "random" for Random

var REPO = "HackerOS-Linux-System/HackerOS"
var API_BASE = "https://api.github.com/repos/" + REPO
var WORKDIR = Shell.env("HOME", "/tmp") + "/.cache/hackeros-test"
var STATE = { "token": Shell.getenv("GITHUB_TOKEN") }
var RANDOM = Random.new()

// ── pomocnicze ──
var capture = Fn.new {|cmd| Shell.capture(cmd + " 2>&1") }
var run = Fn.new {|cmd| Shell.run(cmd) }
var hasCmd = Fn.new {|cmd| Shell.trim(capture.call("command -v " + cmd)) != "" }
var ask = Fn.new {|prompt|
  System.write(prompt)
  return Shell.readLine() || ""
}
var askYesNo = Fn.new {|prompt, defaultNo|
  var ans = Shell.lower(ask.call(prompt + (defaultNo ? " [t/N]: " : " [T/n]: ")))
  if (defaultNo) return ["t", "tak", "y", "yes"].contains(ans)
  return !["n", "nie", "no"].contains(ans)
}
var info = Fn.new {|m| System.print("[INFO]  " + m) }
var warn = Fn.new {|m| System.print("[UWAGA] " + m) }
var die = Fn.new {|m| Shell.die("[BŁĄD]  " + m + "\n") }
var mkdirp = Fn.new {|path| capture.call("mkdir -p " + Shell.q(path)) }

// ── wersja / wzorzec artefaktów ──
var args = Process.allArguments
var scriptPath = args.count > 1 ? args[1] : ""
var parts = scriptPath.split("/")

var SCRIPT_DIR = parts.count > 1 ? parts[0...-1].join("/") : "."
var CONFIG_HK_PATH = SCRIPT_DIR + "/config.hk"

var isVersionChar = Fn.new {|c| "0123456789.".contains(c) }

// pierwsze "version => X.Y" w pliku
var readVersion = Fn.new {
  var content = Shell.read(CONFIG_HK_PATH)
  if (content == null) return null
  var chunks = content.split("version")
  for (i in 1...chunks.count) {
    var rest = chunks[i].trimStart(" \t\n\r\x0b\x0c")
    if (!rest.startsWith("=>")) continue
    rest = Shell.slice(rest, 2, rest.bytes.count).trimStart(" \t\n\r\x0b\x0c")
    var ver = ""
    for (c in rest) {
      if (!isVersionChar.call(c)) break
      ver = ver + c
    }
    if (ver != "") return ver
  }
  return null
}
var CURRENT_VERSION = readVersion.call()

// "hackeros-v<wersja>-" (bez wykrytej wersji: dowolna z cyfr i kropek)
var matchesHint = Fn.new {|name|
  if (CURRENT_VERSION != null) return name.contains("hackeros-v" + CURRENT_VERSION + "-")
  var chunks = name.split("hackeros-v")
  for (i in 1...chunks.count) {
    var n = 0
    for (c in chunks[i]) {
      if (!isVersionChar.call(c)) {
        if (n > 0 && c == "-") return true
        break
      }
      n = n + 1
    }
  }
  return false
}

var checkDependencies = Fn.new {
  var missing = ["curl", "jq", "unzip", "tar", "find"].where {|c| !hasCmd.call(c) }.toList
  if (missing.count > 0) {
    die.call("Brakuje wymaganych narzędzi: " + missing.join(", ") + ". Zainstaluj je i uruchom skrypt ponownie.")
  }
}

// ── GitHub API ──
var curlHeaders = Fn.new {
  var h = "-H \"Accept: application/vnd.github+json\" -H \"X-GitHub-Api-Version: 2022-11-28\""
  if (STATE["token"] != null) h = h + " -H \"Authorization: Bearer " + STATE["token"] + "\""
  return h
}

// czy pole "message" w JSON mówi o braku autoryzacji / limicie
var messageNeedsAuth = Fn.new {|body|
  var chunks = body.split("\"message\"")
  for (i in 1...chunks.count) {
    var rest = chunks[i].trimStart(" \t\n\r\x0b\x0c")
    if (!rest.startsWith(":")) continue
    rest = Shell.slice(rest, 1, rest.bytes.count).trimStart(" \t\n\r\x0b\x0c")
    if (!rest.startsWith("\"")) continue
    var fields = rest.split("\"")
    if (fields.count < 3) continue
    var msg = fields[1]
    if (msg.contains("Rate limit") || msg.contains("rate limit")) return true
    if (["Bad credentials", "bad credentials", "Requires authentication", "requires authentication"].contains(msg)) {
      return true
    }
  }
  return false
}

var apiGet = Fn.new {|url|
  var request = Fn.new {
    var out = capture.call("curl -s -w \"\\n\%{http_code}\" " + curlHeaders.call() + " \"" + url + "\"")
    var lines = Shell.rtrim(out).split("\n")
    var code = lines[-1]
    var numeric = code != "" && code.bytes.all {|b| b >= 48 && b <= 57 }
    if (lines.count > 1 && numeric) return [lines[0...-1].join("\n"), code]
    return [out, ""]
  }
  var res = request.call()
  var needsAuth = res[1] == "401" || res[1] == "403" || messageNeedsAuth.call(res[0])
  if (needsAuth && STATE["token"] == null) {
    warn.call("GitHub API zgłosił potrzebę uwierzytelnienia (limit zapytań lub brak dostępu).")
    var t = ask.call("Podaj token GitHub (Personal Access Token), aby kontynuować: ")
    if (t == "") die.call("Bez tokenu nie można kontynuować - GitHub API odrzuca żądania.")
    STATE["token"] = t
    info.call("Ponawiam żądanie z podanym tokenem...")
    res = request.call()
    if (res[1] == "401" || res[1] == "403") {
      die.call("Podany token nie działa (GitHub zwrócił błąd autoryzacji). Sprawdź jego uprawnienia i spróbuj ponownie.")
    }
  }
  return res[0]
}

var latestRunId = Fn.new {
  info.call("Pobieranie listy ostatnich uruchomień workflow...")
  var out = apiGet.call(API_BASE + "/actions/runs?per_page=20")
  var cmd = "echo " + Shell.q(out) +
      " | jq -r '.workflow_runs | map(select(.status==\"completed\" and .conclusion==\"success\")) | .[0].id // empty'"
  var id = Shell.rtrim(capture.call(cmd))
  if (id == "") die.call("Nie znaleziono żadnego zakończonego sukcesem uruchomienia workflow w " + REPO)
  return id
}

var getArtifacts = Fn.new {|runId|
  info.call("Pobieranie listy artefaktów dla uruchomienia #" + runId + "...")
  var out = apiGet.call(API_BASE + "/actions/runs/" + runId + "/artifacts?per_page=100")
  var cmd = "echo " + Shell.q(out) + """ | jq -r '.artifacts[] | "\(.id)\t\(.name)\t\(.size_in_bytes)\t\(.archive_download_url)"'"""
  var list = []
  for (line in capture.call(cmd).replace("\r", "\n").split("\n")) {
    var f = line.split("\t")
    if (f.count < 4) continue
    var id = Num.fromString(f[0])
    var size = Num.fromString(f[2])
    if (id != null && size != null) list.add({ "id": f[0], "name": f[1], "size": size, "url": f[3..-1].join("\t") })
  }
  return list
}

var humanSize = Fn.new {|bytes|
  var units = ["B", "KB", "MB", "GB"]
  var i = 0
  var v = bytes
  while (v > 1024 && i < units.count - 1) {
    v = v / 1024
    i = i + 1
  }
  var cents = (v * 100).round
  var frac = (cents % 100).toString
  if (frac.count < 2) frac = "0" + frac
  return "%((cents / 100).floor).%(frac) %(units[i])"
}

// numer z listy (1..n); bez wejścia (EOF) kończy zamiast pętlić w nieskończoność
var pickNumber = Fn.new {|list, prompt|
  while (true) {
    System.write(prompt)
    var ans = Shell.readLine()
    if (ans == null) die.call("Brak danych na wejściu.")
    var n = Num.fromString(Shell.trim(ans))
    if (n != null && n.isInteger && n >= 1 && n <= list.count) return list[n - 1]
  }
}

var chooseArtifact = Fn.new {|matches|
  if (matches.count == 0) {
    var hint = CURRENT_VERSION != null ? "HackerOS-V" + CURRENT_VERSION + "-<edycja>" : "HackerOS-V<wersja>-<edycja>"
    die.call("Nie znaleziono żadnego artefaktu pasującego do \"" + hint + "\" w najnowszym uruchomieniu.")
  } else if (matches.count == 1) {
    info.call("Znaleziono jeden pasujący artefakt: " + matches[0]["name"])
    return matches[0]
  }
  System.print("\nZnaleziono kilka pasujących artefaktów:")
  for (i in 0...matches.count) {
    System.print("  [%(i + 1)] %(matches[i]["name"]) (%(humanSize.call(matches[i]["size"])))")
  }
  return pickNumber.call(matches, "\nKtóry pobrać? Podaj numer: ")
}

// ── pobieranie ──
var containerName = Fn.new {|prefix|
  return "%(prefix)-%(Shell.trim(Shell.capture("date +\%s")))-%(RANDOM.int(1000, 10000))"
}
var removeContainer = Fn.new {|name|
  info.call("Usuwam kontener podman: " + name)
  capture.call("podman rm -f \"" + name + "\" >/dev/null 2>&1")
}
var curlAuth = Fn.new { STATE["token"] != null ? "-H \"Authorization: Bearer " + STATE["token"] + "\"" : "" }
var ariaAuth = Fn.new { STATE["token"] != null ? "--header=\"Authorization: Bearer " + STATE["token"] + "\"" : "" }

var downloadViaContainer = Fn.new {|artifact, zipName|
  var name = containerName.call("hackeros-dl")
  info.call("Pobieranie w kontenerze podman (aria2c)...")
  var inner = "apk add --no-cache aria2 >/dev/null 2>&1 || " +
      "(apt-get update -qq && apt-get install -y -qq aria2 >/dev/null 2>&1) || " +
      "(dnf install -y -q aria2 >/dev/null 2>&1); " +
      "aria2c -x16 -s16 -k1M " + ariaAuth.call() + " --header=\"Accept: application/vnd.github+json\" " +
      "-d /work -o \"%(zipName)\" \"%(artifact["url"])\""
  //-------------------------------------------------------------------
  // Pomocnicze funkcje
  //-------------------------------------------------------------------

  // Uruchamia polecenie "na żywo" (np. QEMU), zwraca kod wyjścia
  var ok = run.call("podman run --name %(name) -v \"%(WORKDIR)\":/work:Z docker.io/library/alpine:latest sh -c " + Shell.q(inner))
  removeContainer.call(name)
  return ok
}

//-------------------------------------------------------------------
// Wykrywanie wersji / wzorzec dopasowania artefaktów
//-------------------------------------------------------------------
//
// Dawniej wersja i edycja były zaszyte na sztywno w kodzie
// ("hackeros-v4.9-official"), więc skrypt przestawał działać przy
// każdym podbiciu wersji i nie dało się nim przetestować żadnej innej
// edycji niż "official". Teraz:
//
//   1. Skrypt PRÓBUJE wykryć bieżącą wersję z config.hk leżącego w tym
//      samym repo (obok test.wren) - to ten sam plik, z którego wersję
//      czyta workflow CI.
//   2. Niezależnie od tego, czy się to uda, dopasowywana jest KAŻDA
//      edycja (official/gaming/xfce/gnome/NVIDIA/blue/hwde/atomic/...),
//      a wybór spośród dopasowanych artefaktów i tak należy do
//      użytkownika (patrz choose_artifact niżej - jeśli jest ich
//      kilka, pokazuje listę do wyboru numerem).
//   3. Jeśli nie uda się odczytać wersji z config.hk (np. skrypt
//      uruchomiono poza repo), skrypt nie poddaje się - po prostu
//      pokazuje WSZYSTKIE dostępne artefakty HackerOS-V*-* z
//      najnowszego builda, niezależnie od wersji.

// Katalog, w którym leży ten skrypt (żeby config.hk znaleźć niezależnie
// od tego, z jakiego katalogu roboczego skrypt zostanie uruchomiony).

// Znaki specjalne wzorców Lua trzeba poprzedzić "%", żeby np. kropka w
// numerze wersji ("4.9") nie została potraktowana jako "dowolny znak".

// Czyta "version => X.Y" z sekcji [metadata] pliku config.hk. Zwraca
// nil (zamiast przerywać działanie), jeśli plik nie istnieje albo nie
// udało się rozpoznać wersji - to celowo NIE jest błąd krytyczny.

// Wzorzec (lowercase, Lua) do dopasowania nazw artefaktów. Dopasowuje
// KAŻDĄ edycję ("-<cokolwiek>" na końcu), a wersję tylko wtedy, gdy
// udało się ją wykryć - inaczej dopasuje dowolną wersję.

//-------------------------------------------------------------------
// Sprawdzenie zależności
//-------------------------------------------------------------------

//-------------------------------------------------------------------
// Zapytania do GitHub API
//-------------------------------------------------------------------

// Wykonuje żądanie GET do GitHub API. Jeśli odpowiedź wskazuje, że
// potrzebny jest token (przekroczony limit zapytań, brak autoryzacji,
// wymagane uwierzytelnienie) a token nie jest jeszcze ustawiony,
// PYTA UŻYTKOWNIKA O TOKEN W TRAKCIE DZIAŁANIA i automatycznie ponawia
// żądanie. Zwraca treść odpowiedzi (JSON jako string).

// Znajduje ID najnowszego zakończonego sukcesem workflow run

// Pobiera listę artefaktów dla danego run_id, zwraca tabelę
// { {id=, name=, size=, url=}, ... }

//-------------------------------------------------------------------
// Pobieranie
//-------------------------------------------------------------------

// Generuje unikalną nazwę kontenera dla danego etapu (download/qemu)

// Usuwa (jeśli istnieje) kontener podman o podanej nazwie

// Buduje fragment nagłówka autoryzacji dla curl/aria2c - pomijany,
// jeśli TOKEN nie jest (jeszcze) ustawiony.

// Pobieranie za pomocą aria2c uruchomionego wewnątrz kontenera podman
// (używane gdy aria2c nie jest zainstalowany lokalnie, a użytkownik
// zgodził się na pobieranie w kontenerze). Kontener jest usuwany zaraz
// po zakończeniu pobierania. Zwraca true/false (nie przerywa programu).

// Sprawdza, czy plik jest poprawnym, niepustym archiwum zip
var isValidZip = Fn.new {|path|
  return capture.call("test -s \"%(path)\" && unzip -tq \"%(path)\" >/dev/null 2>&1 && echo VALID").contains("VALID")
}

// Pobiera artefakt. Skrypt NIE wymaga tokenu z góry - próbuje pobrać
// bez niego, a dopiero gdy wykryje, że pobieranie się nie powiodło
// (co GitHub sygnalizuje właśnie wtedy, gdy token jest wymagany),
// PYTA O TOKEN W TRAKCIE DZIAŁANIA i automatycznie ponawia próbę.
var downloadArtifact = Fn.new {|artifact|
  mkdirp.call(WORKDIR)
  var zipName = artifact["id"] + ".zip"
  var zipPath = WORKDIR + "/" + zipName
  info.call("Pobieranie artefaktu: " + artifact["name"] + " (" + humanSize.call(artifact["size"]) + ")")

  // Metodę pobierania wybieramy raz, niezależnie od tego, czy token
  // będzie potrzebny.
  var method = "curl"
  if (hasCmd.call("aria2c")) {
    method = "aria2c_local"
    info.call("Używam lokalnego aria2c (pobieranie wieloczęściowe, szybsze).")
  } else {
    warn.call("aria2c nie jest zainstalowany lokalnie.")
    var useContainer = askYesNo.call("Czy pobrać w kontenerze podman z zainstalowanym aria2c (szybciej niż curl)?", true)
    if (useContainer && hasCmd.call("podman")) {
      method = "aria2c_container"
    } else if (useContainer) {
      warn.call("Nie znaleziono podman - przechodzę na curl lokalnie.")
    }
  }

  var attempt = Fn.new {
    Shell.run("rm -f " + Shell.quote(zipPath))
    if (method == "aria2c_local") {
      return run.call("aria2c -x16 -s16 -k1M " + ariaAuth.call() + " --header=\"Accept: application/vnd.github+json\" " +
          "-o \"%(zipName)\" -d \"%(WORKDIR)\" \"%(artifact["url"])\"")
    } else if (method == "aria2c_container") {
      return downloadViaContainer.call(artifact, zipName)
    }
    return run.call("curl -sL " + curlAuth.call() + " -H \"Accept: application/vnd.github+json\" " +
        "-o \"%(zipPath)\" \"%(artifact["url"])\"")
  }

  attempt.call()
  if (!isValidZip.call(zipPath) && STATE["token"] == null) {
    warn.call("Pobrany plik jest nieprawidłowy - GitHub wymaga tokenu do pobrania artefaktów Actions.")
    var t = ask.call("Podaj token GitHub (Personal Access Token z uprawnieniem 'actions:read'): ")
    if (t == "") die.call("Bez tokenu nie można pobrać artefaktu.")
    STATE["token"] = t
    info.call("Ponawiam pobieranie z podanym tokenem...")
    attempt.call()
  }
  if (!isValidZip.call(zipPath)) die.call("Pobieranie nie powiodło się - sprawdź token, uprawnienia i połączenie sieciowe.")
  info.call("Pobieranie zakończone: " + zipPath)
  return zipPath
}

// ── rozpakowywanie ──
//-------------------------------------------------------------------
// Rozpakowywanie (rekurencyjne, aż do znalezienia .iso)
//-------------------------------------------------------------------
var extractArchive = Fn.new {|path, dest|
  mkdirp.call(dest)
  var l = Shell.lower(path)
  var stem = Fn.new { Shell.slice(Shell.basename(path), 0, Shell.basename(path).bytes.count - 3) }
  var cmd = null
  if (l.endsWith(".zip")) {
    cmd = "unzip -o -q \"%(path)\" -d \"%(dest)\""
  } else if (l.endsWith(".tar.gz") || l.endsWith(".tgz")) {
    cmd = "tar -xzf \"%(path)\" -C \"%(dest)\""
  } else if (l.endsWith(".tar.xz") || l.endsWith(".txz")) {
    cmd = "tar -xJf \"%(path)\" -C \"%(dest)\""
  } else if (l.endsWith(".tar.bz2")) {
    cmd = "tar -xjf \"%(path)\" -C \"%(dest)\""
  } else if (l.endsWith(".tar")) {
    cmd = "tar -xf \"%(path)\" -C \"%(dest)\""
  } else if (l.endsWith(".gz")) {
    cmd = "gzip -dk \"%(path)\" -c > \"%(dest)/%(stem.call())\""
  } else if (l.endsWith(".xz")) {
    cmd = "xz -dk \"%(path)\" -c > \"%(dest)/%(stem.call())\""
  } else if (l.endsWith(".7z")) {
    if (!hasCmd.call("7z")) die.call("Znaleziono archiwum .7z, ale narzędzie 7z nie jest zainstalowane.")
    cmd = "7z x -o\"%(dest)\" -y \"%(path)\" >/dev/null"
  } else {
    return null
  }
  if (!run.call(cmd)) die.call("Rozpakowywanie nie powiodło się: " + path)
  return dest
}

var findFiles = Fn.new {|dir, pattern|
  var out = capture.call("find \"%(dir)\" -type f -iname \"%(pattern)\"")
  return out.replace("\r", "\n").split("\n").where {|l| l != "" }.toList
}

// Rozpakowuje wielopoziomowo, aż znajdzie plik(i) .iso, zwraca listę ścieżek do ISO
var unpackUntilIso = Fn.new {|zipPath|
  var dir = WORKDIR + "/extracted"
  mkdirp.call(dir)
  info.call("Rozpakowywanie artefaktu...")
  extractArchive.call(zipPath, dir)

  var exts = ["*.zip", "*.tar.gz", "*.tgz", "*.tar.xz", "*.txz", "*.tar.bz2", "*.tar", "*.gz", "*.xz", "*.7z"]
  for (level in 1..5) {
    var isos = findFiles.call(dir, "*.iso")
    if (isos.count > 0) return isos
    var found = false
    for (ext in exts) {
      for (f in findFiles.call(dir, ext)) {
        found = true
        info.call("Znaleziono zagnieżdżone archiwum: " + f + " - rozpakowuję...")
        extractArchive.call(f, dir)
      }
    }
    if (!found) break
  }
  var isos = findFiles.call(dir, "*.iso")
  if (isos.count == 0) die.call("Nie znaleziono pliku .iso po rozpakowaniu artefaktu.")
  return isos
}

var chooseIso = Fn.new {|isos|
  if (isos.count == 1) return isos[0]
  System.print("\nZnaleziono kilka plików ISO:")
  for (i in 0...isos.count) System.print("  [%(i + 1)] %(isos[i])")
  return pickNumber.call(isos, "\nKtóry uruchomić? Podaj numer: ")
}

// ── QEMU ──
var hasKvm = Fn.new { capture.call("test -e /dev/kvm && echo ok").contains("ok") }

// Pętla: dopóki nie ma iso, próbuj rozpakować kolejne znalezione archiwa

//-------------------------------------------------------------------
// Uruchamianie QEMU
//-------------------------------------------------------------------

// Uruchamia QEMU wewnątrz kontenera podman (jedyne wspierane narzędzie
// kontenerowe - świadomie NIE używamy docker). Kontener otrzymuje nazwę
// i jest jawnie usuwany zaraz po zakończeniu działania QEMU.
var runQemuInContainer = Fn.new {|iso|
  if (!hasCmd.call("podman")) {
    die.call("Nie znaleziono podman - nie mogę utworzyć kontenera z QEMU (obsługiwany jest wyłącznie podman).")
  }
  var name = containerName.call("hackeros-qemu")
  info.call("Tworzę kontener podman '" + name + "' z QEMU...")
  var p = iso.split("/")
  var isoName = p[-1]
  var isoDir = p[0...-1].join("/")
  var kvm = ""
  if (hasKvm.call()) {
    kvm = "--device /dev/kvm"
  } else {
    warn.call("Brak /dev/kvm na hoście - w kontenerze QEMU zadziała bez akceleracji sprzętowej.")
  }
  var inner = "dnf install -y qemu-kvm >/dev/null 2>&1 || " +
      "(apt-get update -qq && apt-get install -y -qq qemu-system-x86 >/dev/null 2>&1); " +
      "qemu-system-x86_64 -m 4096 -cdrom /iso/" + isoName + " -boot d -display gtk"
  var ok = run.call("podman run --name %(name) -it %(kvm) -v \"%(isoDir)\":/iso:Z docker.io/library/fedora:latest bash -c " + Shell.q(inner))
  // Kontener usuwany jawnie po zakończeniu pracy QEMU (niezależnie od wyniku)
  removeContainer.call(name)
  return ok
}

var launchIso = Fn.new {|iso|
  if (hasCmd.call("qemu-system-x86_64")) {
    info.call("Uruchamiam QEMU lokalnie: " + iso)
    var kvm = ""
    if (hasKvm.call()) {
      kvm = "-enable-kvm"
    } else {
      warn.call("Brak /dev/kvm - emulacja będzie wolniejsza (bez akceleracji sprzętowej).")
    }
    return run.call("qemu-system-x86_64 -m 4096 %(kvm) -cdrom \"%(iso)\" -boot d -vga virtio -display gtk")
  }
  warn.call("QEMU (qemu-system-x86_64) nie jest zainstalowane w systemie.")
  if (!askYesNo.call("Czy mam automatycznie utworzyć kontener, zainstalować w nim QEMU i uruchomić obraz?", true)) {
    die.call("Zainstaluj QEMU ręcznie (np. 'sudo pacman -S qemu-full' lub 'sudo apt install qemu-system-x86') i uruchom skrypt ponownie.")
  }
  return runQemuInContainer.call(iso)
}

// ── główny przebieg ──
checkDependencies.call()
mkdirp.call(WORKDIR)

if (CURRENT_VERSION != null) {
  info.call("Wykryto bieżącą wersję z " + CONFIG_HK_PATH + ": " + CURRENT_VERSION +
            " - szukam artefaktów tej wersji (dowolna edycja).")
} else {
  warn.call("Nie udało się odczytać wersji z " + CONFIG_HK_PATH +
            " - pokażę wszystkie dostępne artefakty HackerOS (dowolna wersja/edycja).")
}

var runId = latestRunId.call()
var matches = getArtifacts.call(runId).where {|a| matchesHint.call(Shell.lower(a["name"])) }.toList
var artifact = chooseArtifact.call(matches)

var zipPath = downloadArtifact.call(artifact)
var isoPath = chooseIso.call(unpackUntilIso.call(zipPath))

System.print("")
info.call("Uruchamianie obrazu: " + isoPath)
if (!launchIso.call(isoPath)) warn.call("QEMU zakończyło pracę z błędem (lub zostało przerwane).")

info.call("Sprzątanie plików tymczasowych...")
Shell.run("rm -f " + Shell.quote(isoPath))
Shell.run("rm -f " + Shell.quote(zipPath))
capture.call("rm -rf \"%(WORKDIR)/extracted\"")
info.call("Gotowe. Usunięto pobrany obraz ISO i pliki tymczasowe.")



//-------------------------------------------------------------------
// Sprzątanie
//-------------------------------------------------------------------

//-------------------------------------------------------------------
// Główny przebieg programu
//-------------------------------------------------------------------
