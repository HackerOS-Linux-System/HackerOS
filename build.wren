#!/usr/bin/env wren
import "std/shell" for Shell
import "std/hk" for Hk, HkError
import "os" for Process
import "io" for File

// =====================================================================
// FUNKCJE POMOCNICZE
// =====================================================================

// Wykonuje polecenie powłoki. Przerywa działanie skryptu w razie błędu,
// chyba że allow_fail == true (wtedy zwraca false i tylko ostrzega).
var sh = Fn.new {|cmd| Shell.sh(cmd) }
var say = Fn.new {|text| System.write(text + "\n") }
var heading = Fn.new {|text| say.call("\n=== " + text + " ===") }
var capture = Fn.new {|cmd| Shell.rtrim(Shell.capture(cmd)) }
var mkdirp = Fn.new {|path| Shell.sh("mkdir -p " + Shell.quote(path)) }
var rmrf = Fn.new {|path| Shell.sh("rm -rf " + Shell.quote(path)) }
var download = Fn.new {|url, dest| Shell.sh("curl -fL -o " + Shell.quote(dest) + " " + Shell.quote(url)) }
var chmodx = Fn.new {|path| Shell.sh("chmod +x " + Shell.quote(path)) }
var chmodxIfExists = Fn.new {|path|
  if (Shell.exists(path)) {
    chmodx.call(path)
  } else {
    Shell.err("Ostrzeżenie: plik nie istnieje, pomijam chmod: " + path + "\n")
  }
}
var clone = Fn.new {|url, dest|
  rmrf.call(dest)
  sh.call("git clone --depth 1 " + Shell.quote(url) + " " + Shell.quote(dest))
}

// ── manifest wersji (packages/manifest.hk) ──

// =====================================================================
// WERSJE APLIKACJI (packages/manifest.hk)
// =====================================================================

// Wersje narzędzi/binarek NIE są już zaszyte na sztywno w build.wren -
// są jedynym źródłem prawdy w packages/manifest.hk, w sekcji [tools],
// w tym samym formacie co packages.hk/config.hk:
//
//   [tools]
//   -> "Nazwa z odstępami" => vX.Y
//   -> nazwa_bez_odstepow  => vX.Y
//
// Dzięki temu podbicie wersji dowolnego narzędzia to edycja JEDNEGO
// pliku (packages/manifest.hk), bez dotykania build.wren.
var MANIFEST_PATH = "packages/manifest.hk"

// Parsowanie robi parser .hk z biblioteki standardowej (std/hk) - ten sam, co czyta
// config.hk i packages.hk w reszcie systemu, z numerami linii w komunikatach błędów.
var parseManifest = Fn.new {|path|
  var content = Shell.read(path)
  if (content == null) Shell.die("Błąd: nie znaleziono pliku manifestu wersji: " + path + "\n")
  var parsing = Fiber.new { Hk.parse(content) }
  var cfg = parsing.try()
  if (parsing.error != null) {
    var e = parsing.error
    Shell.die("Błąd: " + path + ": " + (e is HkError ? e.render(content) : e.toString) + "\n")
  }
  var tools = {}
  if (cfg.has("tools")) {
    // wersje to zwykle "vX.Y" (tekst), ale ".toString" toleruje też gołe liczby
    for (name in cfg.keys("tools")) {
      var value = cfg.get(["tools", name])
      if (value is Map || value is List) {
        Shell.die("Błąd: " + path + ": wpis '" + name + "' w [tools] musi mieć postać '-> nazwa => wersja'\n")
      }
      tools[name] = value.toString
    }
  }
  return tools
}

var MANIFEST_TOOLS = parseManifest.call(MANIFEST_PATH)

// Parsuje sekcję [tools] z packages/manifest.hk do zwykłej tabeli
// { ["nazwa narzędzia"] = "wersja", ... }. Obsługuje zarówno klucze
// w cudzysłowie ("Hacker Term"), jak i gołe (hacker, hnm, ...).

// UWAGA: klucz gołego (bez cudzysłowu) wpisu to PO PROSTU "cokolwiek
// bez spacji" (%S+), NIE tylko [%w_%-]+ jak poprzednio -- realne
// nazwy narzędzi w tym ekosystemie zawierają znaki spoza
// litery/cyfry/podkreślnika/myślnika (np. "H#"), więc węższa klasa
// znaków po cichu GUBIŁA takie wpisy (linia nie pasowała do ŻADNEGO
// z dwóch wzorców i była pomijana bez ostrzeżenia -- potem
// manifest_version() wywalał się "brak wpisu", mimo że linia W
// PLIKU realnie istniała).

// Lista WSZYSTKICH wpisów, które build.wren obsługuje -- dokładnie te, które
// są w packages/manifest.hk i tylko one. Walidacja działa w obie strony:
//   * wpis w manifeście, którego build.wren nie zna  -> błąd (nowy wpis
//     trzeba najpierw obsłużyć w build.wren, żeby nie został po cichu
//     zignorowany),
//   * wpis znany build.wren, a nieobecny w manifeście -> błąd (żeby build.wren
//     nie czytał ani nie pobierał niczego, czego manifest nie definiuje).
var KNOWN_MANIFEST_ENTRIES = [
  // Zwraca wersję narzędzia z manifestu albo przerywa build z jasnym
  // komunikatem, jeśli brakuje wpisu (lepiej wywalić się od razu na
  // starcie, niż pobrać/skopiować coś z pustą/nil wersją w środku builda).

  // Kategoria: HackerOS-Apps
  "HackerOS Store", "Hacker Launcher", "Proton Manager", "Hacker Term",
  "HackerOS Welcome", "hacker", "hnm", "Hacker Lang", "hpm", "chker",
  // Kategoria: /usr/bin

  // Kategoria: HackerOS-Games
  "getit", "HackerOS Steam", "hsh", "ngt", "hedit", "HackerOS Games",
  // Kategoria: gaming-cli (edycja --gaming)
  // Kategoria: hammer (edycja --atomic, oraz --container -- patrz
  // step_container_pre_build)

  // Narzędzia dodatkowe tylko dla --container (czytane tu, bo manifest jest
  // walidowany w całości na starcie -- wszystkie wpisy muszą istnieć zawsze).
  "gaming-cli", "hammer", "HackerScript", "H#", "bit", "HackerOS Builder",
  // Hacker Mode (tylko edycja --gaming, patrz step_download_hacker_mode).
  "Hacker Mode", "HWDE"
]

var validateManifest = Fn.new {
  var failed = false
  for (name in KNOWN_MANIFEST_ENTRIES) {
    if (!MANIFEST_TOOLS.containsKey(name)) {
      Shell.err("Błąd: build.wren oczekuje wpisu \"" + name + "\" w sekcji [tools] pliku " + MANIFEST_PATH + "\n")
      failed = true
    }
  }
  for (name in MANIFEST_TOOLS.keys) {
    if (!KNOWN_MANIFEST_ENTRIES.contains(name)) {
      Shell.err("Błąd: wpis \"" + name + "\" z " + MANIFEST_PATH + " nie jest obsługiwany przez build.wren " +
             "(dodaj jego obsługę i wpis w KNOWN_MANIFEST_ENTRIES)\n")
      failed = true
    }
  }
  if (failed) Process.exit(1)
}
validateManifest.call()

var V = MANIFEST_TOOLS

// ── sciezki ──
// HWDE (tylko edycja --hwde, patrz step_hwde_pre_build). Wersja z
// manifestu zawiera już prefiks "v" (np. v0.2) i jest też nazwą tagu
// wydania w repo HWDE: .../releases/download/<VER_HWDE>/hwde

// =====================================================================
// ŚCIEŻKI DOCELOWE
// =====================================================================
var TARGET_SHARE = "config/includes.chroot_after_packages/usr/share"
var TARGET_APPS = TARGET_SHARE + "/HackerOS/Scripts/HackerOS-Apps"
var TARGET_BIN = "config/includes.chroot_after_packages/usr/bin"
var REPO_TMP = "/tmp/HackerOS-Updates"
var APPLICATIONS_DIR = TARGET_SHARE + "/applications"
var STEAM_BIN_DIR = TARGET_SHARE + "/HackerOS/Scripts/Steam/bin"
var GAMES_DIR = TARGET_SHARE + "/HackerOS/Scripts/HackerOS-Games"
var ETC_SKEL = "config/includes.chroot_after_packages/etc/skel"
var HACKEROS_SKEL = ETC_SKEL + "/.hackeros"
var HACKER_SKEL_DIR = HACKEROS_SKEL + "/hacker"
var HNM_SKEL_DIR = HACKEROS_SKEL + "/hnm"
var USR_LIB = "config/includes.chroot_after_packages/usr/lib"
var USR_LOCAL_BIN = "config/includes.chroot_after_packages/usr/local/bin"
var USR_LIBEXEC = "config/includes.chroot_after_packages/usr/libexec"
var ETC_HAMMER_DIR = "config/includes.chroot_after_packages/etc/hammer"
var PACKAGES_CHROOT = "config/packages.chroot"
var LANG_TMP = "/tmp/Hacker-Lang"
var HAMMER_TMP = "/tmp/HackerOS-Hammer"
var CONFIG_DIR = "config"
var GAMING_HELPERS_SRC = "helpers/gaming"
// Edycja --hwde: helpery, repo źródłowe i katalogi tymczasowe.
var HWDE_HELPERS_SRC = "helpers/HWDE"
var HWDE_REPO_URL = "https://github.com/HackerOS-Linux-System/HWDE.git"
var HWDE_RELEASES_URL = "https://github.com/HackerOS-Linux-System/HWDE/releases/download"
var HWDE_TMP = "/tmp/HWDE"
var HWDE_TOOLS_TMP = "/tmp/HWDE-tools"
var HWDE_TOOLS_BIN = HWDE_TOOLS_TMP + "/bin"
var PACKAGE_LISTS_DIR = "config/package-lists"
// Nasza własna grafika (marka HackerOS), podmieniana na miejscu domyślnego
// tła bootloadera live-build (patrz step_apply_boot_splash niżej).
var OUR_SPLASH = "packages/splash.svg"
// Katalog, w którym live-build trzyma szablony bootloaderów po
// zainstalowaniu pakietu (patrz: dpkg -L live-build | grep bootloaders).
var LB_BOOTLOADERS_DIR = "/usr/share/live/build/bootloaders"
// Główny, wspólny plik źródłowy tła (isolinux/syslinux + grub-pc/grub-efi
// korzystają z niego podczas konwersji do właściwych formatów przy "lb build").
var SYSTEM_SPLASH = LB_BOOTLOADERS_DIR + "/splash.svg"
var GH = "https://github.com/HackerOS-Linux-System/"

// ── edycje (server = placeholder) ──
// =====================================================================
// DEFINICJE EDYCJI (FLAG WIERSZA POLECEŃ)
// =====================================================================
// Każda edycja to jedna flaga --nazwa.
//
// Pola:
//   build_script - skrypt Lua uruchamiany na końcu zamiast domyślnego
//                   build/build-hackeros (jeśli nie podano, używany jest
//                   domyślny skrypt).
//   placeholder  - jeśli true, edycja nie ma jeszcze własnej logiki i
//                   zachowuje się jak build domyślny (z informacją w logu).
//   pre_build    - nazwa dodatkowego kroku (funkcji) wykonywanego po
//                   wszystkich standardowych krokach, a przed
//                   uruchomieniem skryptu budującego. Klucz odnosi się do
//                   wpisu w tabeli EDITION_PRE_BUILD zdefiniowanej niżej.
var EDITIONS = [
  "gaming", "blue", "hydra", "lts", "gnome", "xfce", "atomic", "nvidia",
  "cybersecurity", "cybersecurity-default", "container", "hwde", "server"
]

var printHelp = Fn.new {
  System.write("""
Użycie: wren build.wren [FLAGA]

Bez flagi - standardowy build HackerOS (official).

Dostępne flagi edycji (można podać tylko jedną naraz):
  --gaming                 Edycja gamingowa (helpers/gaming, gaming-cli,
                            build/build-hackeros-gaming, bez HackerOS-Steam)
  --blue                    Edycja Blue (build/build-hackeros-blue)
  --hydra                    Edycja Hydra (helpers/hydra, build/build-hackeros-hydra)
  --lts                      Edycja LTS (helpers/lts, build/build-hackeros-lts)
  --gnome                    Edycja GNOME (helpers/gnome)
  --xfce                     Edycja XFCE (helpers/xfce, build/build-hackeros-xfce)
  --atomic                   Edycja Atomic (Hammer zamiast HackerOS-Store, helpers/atomic,
                              ISO budowane przez hackeros-builder zamiast live-build)
  --nvidia                   Dodatek NVIDIA (helpers/NVIDIA)
  --cybersecurity            Edycja Cybersecurity (branch cybersecurity,
                              build/build-hackeros-cybersecurity)
  --cybersecurity-default    Edycja Cybersecurity Default (branch cybersecurity,
                              build/build-hackeros-cybersecurity-default)
  --container                 Kontener roboczy HackerOS-Builder (helpers/container,
                              build/build-hackeros-container, budowany przez
                              "hackeros-builder build container" zamiast live-build/ISO)
  --hwde                     Edycja HWDE (jak official, ale zamiast KDE Plasma środowisko
                              HWDE na labwc; helpers/HWDE, build/build-hackeros-hwde)
  --server                   Edycja Server (helpers/server) - PLACEHOLDER,
                              obecnie zachowuje się jak build domyślny
  --help                     Wyświetla tę pomoc

Opcje dodatkowe (nie są edycjami):
  --from-source              TYLKO z --hwde: zamiast pobierać gotową binarkę hwde
                              z wydania, klonuje repo HWDE, pobiera bit i hackerc
                              (wersje z packages/manifest.hk) i buduje przez
                              "bit build --release". Odpowiednik: HWDE_FROM_SOURCE=1.
                              HWDE_REF=<branch|tag> wybiera, co sklonować (domyślnie
                              domyślny branch repo HWDE).
""" + "\n\n")
}

// Edycje cybersecurity / cybersecurity-default nie są budowane na
// branchu "official" - ich skrypty budujące (build-hackeros-cybersecurity*)
// żyją na branchu "cybersecurity", stąd workflow CI dla tych edycji
// checkoutuje osobny branch (patrz .github/workflows/build.yml).

// Edycja HWDE: identyczna jak official, ale zamiast KDE Plasma ma
// środowisko HWDE (HackerOS Wayland Desktop Environment) na labwc.
// HWDE można dostarczyć na dwa sposoby (patrz step_hwde_pre_build):
//   domyślnie     - gotowa binarka z wydania GitHub (wersja z manifest.hk),
//   --from-source - klon repo HWDE + bit build --release.

// Edycja Server: na razie placeholder (bez własnego build_script ani
// pre_build) - katalog helpers/server istnieje już w repo (patrz
// helpers/server/package-lists/live.list.chroot), ale dedykowana
// logika (własny build/build-hackeros-server, kopiowanie
// helpers/server do config/ itd.) zostanie dodana w przyszłości.
// Do tego czasu --server zachowuje się jak build domyślny (z
// ostrzeżeniem w logu - patrz step_run_build).

// Opcje dodatkowe (nie-edycje). Na razie tylko from_source dla --hwde.
var OPTIONS = { "from_source": false }

// Parsuje argumenty wiersza poleceń i zwraca nazwę wybranej edycji
// (lub nil, jeśli nie podano żadnej flagi).
var parseFlag = Fn.new {|argv|
  var selected = null
  for (a in argv) {
    var flag = a.startsWith("--") && a.bytes.count > 2 ? Shell.slice(a, 2, a.bytes.count) : null
    if (flag == "help") {
      printHelp.call()
      Process.exit(0)
    } else if (flag == "from-source") {
      OPTIONS["from_source"] = true
    } else if (flag != null) {
      if (!EDITIONS.contains(flag)) {
        Shell.err("Błąd: nieznana flaga: --" + flag + "\n")
        printHelp.call()
        Process.exit(1)
      }
      if (selected != null) {
        Shell.die("Błąd: można podać tylko jedną flagę edycji naraz (już wybrano --" +
               selected + ", otrzymano --" + flag + ")\n")
      }
      selected = flag
    } else {
      Shell.err("Ostrzeżenie: nieznany argument, ignoruję: " + a + "\n")
    }
  }
  if (OPTIONS["from_source"] && selected != "hwde") {
    Shell.die("Błąd: --from-source ma sens wyłącznie razem z --hwde\n")
  }
  return selected
}

// pobiera z wydania GitHub i nadaje +x
var fetch = Fn.new {|repo, ver, asset, dest|
  download.call(GH + repo + "/releases/download/" + ver + "/" + asset, dest)
  chmodx.call(dest)
}

// =====================================================================
// KROK 1: KLONOWANIE HackerOS-Updates I KOPIOWANIE ZAWARTOŚCI
// =====================================================================
var cloneUpdatesRepo = Fn.new {
  heading.call("Klonowanie HackerOS-Updates")
  clone.call(GH + "HackerOS-Updates.git", REPO_TMP)
  mkdirp.call(TARGET_SHARE)
  mkdirp.call(TARGET_APPS)
  mkdirp.call(TARGET_BIN)

  heading.call("Kopiowanie tapet (wallpaper-updates/wallpapers) i katalogu HackerOS")
  var wallpapers = REPO_TMP + "/wallpaper-updates/wallpapers"
  if (Shell.isdir(wallpapers)) {
    // Kopiujemy cały katalog "wallpapers" (a nie tylko jego zawartość),
    // żeby w TARGET_SHARE powstał podkatalog usr/share/wallpapers.
    sh.call("cp -r " + Shell.quote(wallpapers) + " " + Shell.quote(TARGET_SHARE))
  } else {
    say.call("Ostrzeżenie: Nie znaleziono katalogu " + wallpapers)
  }
  if (Shell.isdir(REPO_TMP + "/HackerOS")) {
    sh.call("cp -r " + Shell.quote(REPO_TMP + "/HackerOS") + " " + Shell.quote(TARGET_SHARE))
  }
}

// =====================================================================
// KROK 2: POBIERANIE APLIKACJI DO HackerOS-Apps
// =====================================================================
var downloadApps = Fn.new {
  heading.call("Pobieranie aplikacji do HackerOS-Apps")
  var apps = [
    ["HackerOS-Store", "HackerOS-Store", V["HackerOS Store"]],
    ["Hacker_Launcher", "Hacker_Launcher", V["Hacker Launcher"]],
    ["proton-manager", "Proton-Manager", V["Proton Manager"]],
    ["Hacker-Term", "Hacker-Term", V["Hacker Term"]],
    ["HackerOS-Welcome", "HackerOS-Welcome", V["HackerOS Welcome"]]
  ]
  for (a in apps) fetch.call(a[1], a[2], a[0], TARGET_APPS + "/" + a[0])
}


// =====================================================================
// KROK 3: POBIERANIE NARZĘDZI SYSTEMOWYCH DO /usr/bin
// =====================================================================

// W trybie --gaming pomijamy pobieranie hackeros-steam (zastępowanego
// przez narzędzia gaming-cli).
var downloadBinTools = Fn.new {|edition|
  heading.call("Pobieranie narzędzi systemowych do /usr/bin")
  var tools = [
    ["hacker", "Hacker-CLI-Tool", V["hacker"]],
    ["hnm", "HackerOS-Nix-Manager", V["hnm"]],
    ["hl", "Hacker-Lang", V["Hacker Lang"]],
    ["hpm", "HackerOS-Package-Manager", V["hpm"]],
    ["chker", "chker", V["chker"]],
    ["getit", "getit", V["getit"]],
    ["hackeros-steam", "HackerOS-Steam", V["HackerOS Steam"]],
    ["hsh", "hsh", V["hsh"]],
    ["ngt", "ngt", V["ngt"]],
    ["hedit", "hedit", V["hedit"]]
  ]
  for (t in tools) {
    if (edition == "gaming" && t[0] == "hackeros-steam") {
      say.call("Tryb --gaming: pomijam pobieranie " + t[0])
    } else {
      fetch.call(t[1], t[2], t[0], TARGET_BIN + "/" + t[0])
    }
  }
}

// =====================================================================
// KROK 4: ROZPAKOWYWANIE ARCHIWÓW
// =====================================================================
var extractArchives = Fn.new {
  heading.call("Rozpakowywanie archiwów")
  // Archiwum leży bezpośrednio w etc/skel/oh-my-zsh.tar.gz (NIE w
  // podkatalogu .config/) i już zawiera w sobie katalog ".oh-my-zsh/"
  // jako wpis najwyższego poziomu - wystarczy więc rozpakować je od
  // razu do ETC_SKEL, żeby powstało config/.../etc/skel/.oh-my-zsh/.
  for (pair in [[ETC_SKEL + "/oh-my-zsh.tar.gz", ETC_SKEL], [TARGET_SHARE + "/icons.tar.gz", TARGET_SHARE]]) {
    if (Shell.exists(pair[0])) {
      sh.call("tar -xzf " + Shell.quote(pair[0]) + " -C " + Shell.quote(pair[1]))
      sh.call("rm " + Shell.quote(pair[0]))
    } else {
      say.call("Ostrzeżenie: Nie znaleziono archiwum " + pair[0])
    }
  }
}

var copyDesktopFiles = Fn.new {
  heading.call("Kopiowanie plików .desktop do usr/share/applications")
  var src = REPO_TMP + "/desktop-files"
  if (Shell.isdir(src)) {
    mkdirp.call(APPLICATIONS_DIR)
    Shell.sh("cp " + src + "/*.desktop " + Shell.quote(APPLICATIONS_DIR) + " 2>/dev/null || true", true)
  } else {
    say.call("Ostrzeżenie: Nie znaleziono katalogu " + src)
  }
  heading.call("Usuwanie niechcianych plików .desktop z usr/share/applications")
  for (name in ["hdev.desktop", "HackerOS-Studio.desktop", "HackerOS-System-Monitor.desktop"]) {
    var path = APPLICATIONS_DIR + "/" + name
    if (Shell.exists(path)) {
      sh.call("rm -f " + Shell.quote(path))
    } else {
      say.call("Ostrzeżenie: Nie znaleziono pliku do usunięcia: " + path)
    }
  }
}

// =====================================================================
// KROK 5: KOPIOWANIE PLIKÓW .desktop
// =====================================================================

// Pliki .desktop, które trafiają razem z resztą do APPLICATIONS_DIR, ale
// mają zostać z niego usunięte (np. bo odpowiadające im aplikacje nie są
// (jeszcze) częścią tego builda).

// =====================================================================
// KROK 6: SPRZĄTANIE KATALOGU TYMCZASOWEGO HackerOS-Updates
// =====================================================================
var cleanupUpdatesRepo = Fn.new {
  heading.call("Czyszczenie katalogu tymczasowego HackerOS-Updates")
  rmrf.call(REPO_TMP)
}

// =====================================================================
// KROK 7: POBIERANIE NAJNOWSZEJ WERSJI VIVALDI
// =====================================================================
var downloadVivaldi = Fn.new {|edition|
  if (edition == "cybersecurity" || edition == "cybersecurity-default") {
    heading.call("Tryb --" + edition + ": pomijam pobieranie przeglądarki Vivaldi")
    return
  }
  heading.call("Sprawdzanie najnowszej wersji Vivaldi w internecie")
  var base = "https://vivaldi.com/download/vivaldi-stable_amd64.deb"
  var url = capture.call("curl -sIL -o /dev/null -w \"\%{url_effective}\" " + Shell.quote(base))
  var name = Shell.basename(url)
  if (name == "") Shell.die("Błąd: nie udało się ustalić nazwy pliku Vivaldi z adresu: " + url + "\n")
  var target = PACKAGES_CHROOT + "/" + name

  say.call("Najnowszy adres URL: " + url)
  say.call("Docelowy plik: " + target)

  if (Shell.exists(target)) {
    say.call("Plik " + name + " już istnieje w " + PACKAGES_CHROOT + ". Jest aktualny.")
    return
  }
  if (Shell.isdir(PACKAGES_CHROOT)) {
    Shell.sh("find " + Shell.quote(PACKAGES_CHROOT) + " -type f -name 'vivaldi-stable*.deb' ! -name " +
          Shell.quote(name) + " -delete", true)
  }
  mkdirp.call(PACKAGES_CHROOT)
  say.call("Pobieranie najnowszej wersji Vivaldi...")
  download.call(url, target)
  say.call("Gotowe! Plik .deb został zapisany w: " + target)
}

var downloadHackerTools = Fn.new {
  heading.call("Pobieranie narzędzi Hacker-CLI-Tool do .hackeros/hacker")
  mkdirp.call(HACKER_SKEL_DIR)
  var names = ["apt-frontend", "hacker-docs", "hacker-help", "hacker-repair", "hacker-select",
               "HackerOS-Updater", "update-system"]
  for (n in names) fetch.call("Hacker-CLI-Tool", V["hacker"], n, HACKER_SKEL_DIR + "/" + n)
}


// =====================================================================
// KROK 8: NARZĘDZIA Hacker-CLI-Tool DO ~/.hackeros/hacker
// =====================================================================

// =====================================================================
// KROK 9: BINARKI STEAM (gui, tui)
// =====================================================================

// W trybie --gaming pomijamy Steam całkowicie (zastępowanego przez
// narzędzia gaming-cli).
var downloadSteamBin = Fn.new {|edition|
  if (edition == "gaming") {
    heading.call("Tryb --gaming: pomijam pobieranie binarek Steam (gui, tui)")
    return
  }
  heading.call("Pobieranie binarek Steam (gui, tui)")
  mkdirp.call(STEAM_BIN_DIR)
  for (n in ["gui", "tui"]) fetch.call("HackerOS-Steam", V["HackerOS Steam"], n, STEAM_BIN_DIR + "/" + n)
}

// =====================================================================
// KROK 10: BINARKI HackerOS-Games
// =====================================================================
var downloadGames = Fn.new {
  heading.call("Pobieranie binarek HackerOS-Games")
  mkdirp.call(GAMES_DIR)
  var files = ["bark-squadron", "bit-jump.love", "cosmonaut.love", "HackerOS-Games", "starblaster", "the-racer"]
  for (n in files) fetch.call("HackerOS-Games", V["HackerOS Games"], n, GAMES_DIR + "/" + n)
}

// =====================================================================
// KROK 11: KLON Hacker-Lang -> main-libs
// =====================================================================
var hackerLang = Fn.new {
  heading.call("Klonowanie Hacker-Lang i instalacja main-libs")
  clone.call(GH + "Hacker-Lang.git", LANG_TMP)
  var target = USR_LIB + "/HackerOS/Hacker-Lang"
  mkdirp.call(target)
  if (Shell.isdir(LANG_TMP + "/main-libs")) {
    sh.call("cp -r " + Shell.quote(LANG_TMP + "/main-libs") + "/. " + Shell.quote(target))
  } else {
    say.call("Ostrzeżenie: Nie znaleziono katalogu main-libs w Hacker-Lang")
  }
  rmrf.call(LANG_TMP)
}

// =====================================================================
// KROK 12: .hackeros/hnm -> version.hacker
// =====================================================================
var hnmSkel = Fn.new {
  heading.call("Tworzenie .hackeros/hnm i pobieranie version.hacker")
  mkdirp.call(HNM_SKEL_DIR)
  // Uwaga: adres podany jako link do widoku pliku na GitHubie ("blob") nie zwraca
  // surowej zawartości pliku, dlatego pobieramy z raw.githubusercontent.com.
  download.call("https://raw.githubusercontent.com/HackerOS-Linux-System/HackerOS-Nix-Manager/main/version.hacker",
                HNM_SKEL_DIR + "/version.hacker")
}

// =====================================================================
// KROK 13: (usunięty) - build.wren nigdzie nie tworzy venv Pythona
// =====================================================================
// Wcześniej ten krok tworzył ~/.hackeros/venv (python3.13 -m venv + pip).
// Python został porzucony w projektach HackerOS, więc build nie tworzy
// żadnego venv-a ani nie uruchamia pip/python3.13. Zostaje tylko katalog
// szkieletu .hackeros (używany przez kroki hacker-lang / hnm).

// =====================================================================
// KROK 14: CHMOD DLA WYBRANYCH PLIKÓW STATYCZNYCH
// =====================================================================
var chmodStaticFiles = Fn.new {
  heading.call("Nadawanie uprawnień wykonywalnych wybranym plikom")
  chmodxIfExists.call(USR_LIBEXEC + "/hackeros-motd")
  chmodxIfExists.call(USR_LOCAL_BIN + "/podhome")
  chmodxIfExists.call(USR_LOCAL_BIN + "/podtemp")
}


// =====================================================================
// FUNKCJA POMOCNICZA: KOPIOWANIE KATALOGU helpers/<edycja> DO config/
// =====================================================================

// Kopiuje całą zawartość podanego katalogu helperów do config/.
// use_sudo == true -> polecenie jest poprzedzone "sudo" (zgodnie z
// wymaganiami niektórych edycji).
var copyHelperDir = Fn.new {|src, useSudo|
  heading.call("Kopiowanie " + src + " do config/")
  if (Shell.isdir(src)) {
    mkdirp.call(CONFIG_DIR)
    sh.call((useSudo ? "sudo " : "") + "cp -r " + Shell.quote(src) + "/. " + Shell.quote(CONFIG_DIR))
  } else {
    say.call("Ostrzeżenie: Nie znaleziono katalogu " + src)
  }
}

var gamingExtras = Fn.new {
  heading.call("Tryb --gaming: kopiowanie helpers/gaming do config/")
  copyHelperDir.call(GAMING_HELPERS_SRC, false)

  heading.call("Tryb --gaming: pobieranie binarek gaming-cli do /usr/bin")
  mkdirp.call(TARGET_BIN)
  for (n in ["gamescope-manager", "gaming", "gaming-cli"]) {
    fetch.call("gaming-cli", V["gaming-cli"], n, TARGET_BIN + "/" + n)
  }

  heading.call("Tryb --gaming: pobieranie Hacker Mode")
  var sessions = TARGET_SHARE + "/wayland-sessions"
  mkdirp.call(TARGET_BIN)
  mkdirp.call(sessions)
  mkdirp.call(APPLICATIONS_DIR)
  fetch.call("Hacker-Mode", V["Hacker Mode"], "Hacker-Mode", TARGET_BIN + "/Hacker-Mode")

  var raw = "https://raw.githubusercontent.com/HackerOS-Linux-System/Hacker-Mode/main/scripts/"
  for (pair in [["hacker-mode.desktop", sessions + "/hacker-mode.desktop"],
                ["hacker-mode-wrapper.desktop", APPLICATIONS_DIR + "/hacker-mode-wrapper.desktop"]]) {
    download.call(raw + pair[0], pair[1])
    sh.call("chmod 644 " + Shell.quote(pair[1]))
  }
  var script = TARGET_BIN + "/hacker-mode-session"
  download.call(raw + "hacker-mode-session", script)
  chmodx.call(script)
}

var simplePreBuild = Fn.new {|edition, dir, useSudo|
  heading.call("Tryb --" + edition + ": dodatkowe operacje")
  copyHelperDir.call(dir, useSudo)
}

// =====================================================================
// KROK 15 (TYLKO --gaming): KOPIOWANIE helpers/gaming/* DO config/
// =====================================================================

// =====================================================================
// KROK 16 (TYLKO --gaming): BINARKI gaming-cli DO /usr/bin
// =====================================================================

// =====================================================================
// KROK 17 (TYLKO --gaming): HACKER MODE
// =====================================================================

// Pobiera binarkę Hacker-Mode oraz pliki sesji z repo Hacker-Mode:
//   binarka  -> /usr/bin/Hacker-Mode
//   scripts/hacker-mode.desktop          -> /usr/share/wayland-sessions/
//   scripts/hacker-mode-wrapper.desktop  -> /usr/share/applications/
//   scripts/hacker-mode-session          -> /usr/bin/ (wykonywalny)
// Wersja z packages/manifest.hk ("Hacker Mode", z prefiksem "v").
// Pliki ze scripts/ pobierane z raw.githubusercontent.com (adres "blob"
// zwraca stronę HTML, nie zawartość pliku).

// =====================================================================
// DODATKOWE KROKI PRE-BUILD DLA POSZCZEGÓLNYCH EDYCJI
// =====================================================================

// --hydra: kopiowanie helpers/hydra do config/ (bez sudo)

// --lts: kopiowanie helpers/lts do config/ (sudo cp -r)

// --gnome: kopiowanie helpers/gnome do config/ (sudo cp -r)

// --xfce: kopiowanie helpers/xfce do config/ (sudo cp -r)

// --nvidia: kopiowanie helpers/NVIDIA do config/ (bez sudo)

// --atomic: klonowanie hammer i przeniesienie repo-HackerOS do /etc/hammer

// --atomic: instalacja samego Hammer (bez Hammer Store), repo-HackerOS w
// /etc/hammer, helpers/atomic. HackerOS-Store.desktop ZOSTAJE (klasyczny
// branding Store) - edycja atomic używa silnika Hammer "pod spodem", ale
// nie pokazuje osobnej aplikacji/ikony "Hammer Store".
var atomicPreBuild = Fn.new {
  heading.call("Tryb --atomic: dodatkowe operacje")
  // Binarka hammer (BEZ hammer-store - edycja atomic nie ma osobnej
  // aplikacji Hammer Store, tylko klasyczny HackerOS-Store).
  mkdirp.call(TARGET_BIN)
  fetch.call("hammer", V["hammer"], "hammer", TARGET_BIN + "/hammer")

  heading.call("Tryb --atomic: klonowanie hammer i przenoszenie repo-HackerOS do /etc/hammer")
  clone.call(GH + "hammer.git", HAMMER_TMP)
  var src = HAMMER_TMP + "/repo-HackerOS"
  if (Shell.isdir(src)) {
    mkdirp.call(ETC_HAMMER_DIR)
    sh.call("mv " + Shell.quote(src) + " " + Shell.quote(ETC_HAMMER_DIR + "/repo-HackerOS"))
  } else {
    say.call("Ostrzeżenie: Nie znaleziono katalogu " + src + " w sklonowanym repo hammer")
  }
  rmrf.call(HAMMER_TMP)

  // repo-HackerOS z klonu hammer -> /etc/hammer

  // helpers/atomic -> config/
  copyHelperDir.call("helpers/atomic", false)
}

// ── container ──

// =====================================================================
// --container: KONTENER ROBOCZY HackerOS-Builder
// =====================================================================
// W odróżnieniu od --atomic (obraz OCI atomowy + ISO instalacyjne),
// --container przygotowuje strukturę config/ dla "hackeros-builder build
// container" -- zwykły kontener roboczy (podman/docker), bez hammer, bez
// ISO, bez usuwania apt/apt-get z rootfs (patrz ProjectTypeContainer w
// repo HackerOS-Builder, internal/config/config.go). main() już wykonuje
// dla TEJ edycji dokładnie te same kroki bazowe co dla official (klon
// HackerOS-Updates, HackerOS-Apps, narzędzia /usr/bin, gry, Hacker-Lang,
// ... ) -- ta funkcja dokłada WYŁĄCZNIE to, co jest
// specyficzne dla kontenera.

// Ścieżka pliku źródłowego z listą pakietów kontenera -- ZWYKŁY, płaski
// plik (jedna nazwa pakietu na linię, komentarze "#" dozwolone), NIE w
// formacie *.list.chroot. Dostarczany osobno (poza tym repo w chwili
// pisania tego kodu) -- patrz KROK "lista pakietów" niżej, który go
// konwertuje do formatu jakiego oczekuje hackeros-builder.
var CONTAINER_SRC = "helpers/container/package-lists"
var CONTAINER_DST = PACKAGE_LISTS_DIR + "/99-container.list.chroot"

var containerPreBuild = Fn.new {
  heading.call("Tryb --container: dodatkowe operacje")

  heading.call("Konwersja " + CONTAINER_SRC + " -> " + CONTAINER_DST)
  if (!Shell.exists(CONTAINER_SRC)) {
    Shell.die("Błąd: nie znaleziono " + CONTAINER_SRC + " -- edycja --container " +
           "wymaga tego pliku (lista pakietów apt do zainstalowania w kontenerze, " +
           "jedna nazwa na linię, linie zaczynające się od '#' są ignorowane).\n")
  }
  mkdirp.call(PACKAGE_LISTS_DIR)
  sh.call("cp " + Shell.quote(CONTAINER_SRC) + " " + Shell.quote(CONTAINER_DST))
  sh.call("rm -f " + Shell.quote(CONTAINER_SRC))

  var removals = [
    [PACKAGE_LISTS_DIR + "/live.list.chroot", "rm -f ", "Usunięto (tylko dla --container): "],
    ["config/includes.chroot_after_packages/etc/calamares", "rm -rf ", "Usunięto katalog: "],
    ["config/hooks/normal/user-setup.hook.chroot", "rm -f ", "Usunięto (tylko dla --container, brak pakietu sudo): "],
    // Usuwa config/package-lists/live.list.chroot, cały katalog
    // includes.chroot_after_packages/etc/calamares ORAZ hooki
    // hooks/normal/user-setup.hook.chroot i
    // hooks/live/plymouth-spinner-theme.hook.chroot -- wszystkie cztery są
    // elementami PEŁNEGO środowiska graficznego (live-build/atomic),
    // kompletnie nieodpowiednimi dla zwykłego, headless kontenera roboczego.
    //
    // Dlaczego CAŁY live.list.chroot, nie tylko wpisy calamares (jak robi to
    // build/build-hackeros-atomic dla edycji --atomic): live.list.chroot to
    // lista pakietów PEŁNEGO środowiska graficznego (plasma-desktop, sddm,
    // dolphin, kate, ...) przygotowana pod live-build/atomic -- kompletnie
    // nieodpowiednia dla zwykłego, headless kontenera roboczego. Jedynym
    // źródłem prawdy o pakietach kontenera ma być
    // CONTAINER_PACKAGE_LIST_DST (skopiowany z helpers/container/package-lists
    // w step_container_package_list) -- hackeros-builder scala WSZYSTKIE
    // pliki *.list.chroot w config/package-lists/ bezwarunkowo (patrz
    // internal/liveparse/project.go w repo hackeros-builder), więc
    // live.list.chroot musi zniknąć z tego katalogu PRZED wywołaniem
    // hackeros-buildera, inaczej te ~50 pakietów środowiska graficznego
    // trafiłoby do kontenera obok właściwej listy.
    //
    // Usunięcie samego pliku (repo jest i tak świeżym checkoutem w CI, więc
    // nic globalnie nie psuje) jest prostsze i solidniejsze niż filtrowanie
    // linii, i przy okazji całkowicie eliminuje potrzebę osobnego wykluczania
    // "calamares"/"calamares-settings-debian" z tej listy -- nie ma jej już
    // wcale.
    //
    // Katalog includes.chroot_after_packages/etc/calamares usuwamy mimo to,
    // jako dodatkowe zabezpieczenie (np. gdyby package-list kontenera
    // kiedyś przypadkiem dodał "calamares") -- ten katalog JEST kopiowany do
    // rootfs kontenera w całości przez hackeros-builder (krok "copy
    // includes.chroot_after_packages" w internal/rootfs/builder.go, ten sam
    // mechanizm dla KAŻDEGO build targetu -- cloud/iso/container), więc
    // usunięcie etc/calamares TUTAJ, PRZED wywołaniem hackeros-buildera, jest
    // równoznaczne z "skopiuj etc/ do /etc poza katalogiem calamares".
    //
    // hooks/normal/user-setup.hook.chroot (POPRAWKA BŁĘDU): ten hook tworzy
    // konto "user" z hasłem i dopisuje mu bezhasłowe sudo do
    // /etc/sudoers.d/live-user -- sensowne dla live-ISO/atomic z pełnym
    // środowiskiem graficznym, ale kontener NIE ma nawet pakietu "sudo" na
    // swojej (minimalnej) liście pakietów, więc katalog /etc/sudoers.d/ w
    // ogóle nie istnieje w chroocie i hook wywala się na
    // "echo ... > /etc/sudoers.d/live-user: No such file or directory",
    // przerywając cały build (hooki mają "set -e"). Usuwamy go tu z tego
    // samego powodu co live.list.chroot/calamares wyżej -- hackeros-builder
    // wykonuje WSZYSTKIE hooki z config/hooks/ bezwarunkowo, więc musi
    // zniknąć PRZED wywołaniem hackeros-buildera.

    // hooks/live/plymouth-spinner-theme.hook.chroot (POPRAWKA BŁĘDU): ten
    // hook konfiguruje motyw ekranu rozruchowego (splash) Plymouth --
    // wymaga pakietów "plymouth"/"plymouth-themes" z
    // config/package-lists/live.list.chroot. Ten plik jest już usuwany
    // wyżej dla --container (kontener nie ma bootloadera/initramfs w
    // rozumieniu ekranu startowego), więc "plymouth" nigdy nie jest
    // zainstalowany i hook wywala się na braku polecenia
    // "plymouth-set-default-theme", przerywając cały build. Usuwamy go z
    // tego samego powodu co user-setup.hook.chroot wyżej.
    ["config/hooks/live/plymouth-spinner-theme.hook.chroot", "rm -f ", "Usunięto (tylko dla --container, brak pakietu plymouth): "]
  ]
  for (r in removals) {
    if (Shell.exists(r[0])) {
      // Konwertuje CONTAINER_PACKAGE_LIST_SRC (płaski plik) na
      // CONTAINER_PACKAGE_LIST_DST (*.list.chroot) -- hackeros-builder scala
      // WSZYSTKIE pliki *.list.chroot w config/package-lists/ (patrz
      // internal/liveparse/project.go w repo hackeros-builder), więc wystarczy
      // skopiować zawartość pod nazwą kończącą się na ".list.chroot"; nie trzeba
      // nic parsować ani scalać ręcznie w Lua.

      // POPRAWKA BŁĘDU: CONTAINER_PACKAGE_LIST_SRC nazywa się DOKŁADNIE tak
      // samo jak PACKAGE_LISTS_DIR bez prefiksu "config/" (obydwa to
      // "package-lists") -- to zwykły PLIK, ale PACKAGE_LISTS_DIR to
      // KATALOG live-build/hackeros-buildera. Skoro jego zawartość jest już
      // bezpiecznie skopiowana wyżej do CONTAINER_PACKAGE_LIST_DST, sam plik
      // źródłowy nie jest już nigdzie potrzebny -- usuwamy go TUTAJ, PRZED
      // wywołaniem copy_helper_dir("helpers/container", false) w
      // step_container_pre_build(). W przeciwnym razie "cp -r
      // helpers/container/. config/" próbowałoby nadpisać KATALOG
      // config/package-lists tym PLIKIEM i wywalało się z
      // "cp: cannot overwrite directory ... with non-directory".
      sh.call(r[1] + Shell.quote(r[0]))
      say.call(r[2] + r[0])
    }
  }

  heading.call("Tryb --container: pobieranie dodatkowych narzędzi deweloperskich do /usr/bin")
  mkdirp.call(TARGET_BIN)
  var extra = [
    ["hackerc", "hackerc", "HackerScript", V["HackerScript"]],
    ["hsharp", "h#", "H-Sharp", V["H#"]],
    ["bit", "bit", "bit", V["bit"]],
    ["hackeros-builder", "hackeros-builder", "HackerOS-Builder", V["HackerOS Builder"]],
    ["hammer", "hammer", "hammer", V["hammer"]]
  ]
  for (t in extra) fetch.call(t[2], t[3], t[0], TARGET_BIN + "/" + t[1])

  // Pobiera do TARGET_BIN (config/includes.chroot_after_packages/usr/bin)
  // binarki DODATKOWE, instalowane WYŁĄCZNIE w kontenerze -- NIE trafiają do
  // żadnej innej edycji. Ten katalog jest kopiowany przez hackeros-builder
  // 1:1 do rootfs/usr/ (patrz komentarz przy remove_calamares_from_config
  // wyżej) -- stąd "kopiowanie do /usr/" opisane w wymaganiach dzieje się
  // automatycznie, bez dodatkowego kodu tutaj.

  // Pola: asset = nazwa pliku w release na GitHubie,
  //       dest  = nazwa pliku docelowego w /usr/bin (może się różnić).
  // Wersje pochodzą z manifestu (zawierają już prefiks "v", np. v0.1.0,
  // więc NIE dokładamy drugiego "v" do URL-a).

  // HackerScript: tylko binarka hackerc.

  // H#: pobierane jako "hsharp", ale instalowane jako /usr/bin/h#.

  // bit: https://github.com/HackerOS-Linux-System/bit/releases/download/<ver>/bit

  // hammer jest też pobierany dla --atomic (step_atomic_pre_build), ale
  // to ODDZIELNE miejsce w drzewie -- kontener dostaje własną kopię.

  // --container: lista pakietów, usunięcie Calamares, dodatkowe binarki,
  // helpers/container -> config/. Wszystkie inne narzędzia (HackerOS-Apps,
  // /usr/bin, gry, Hacker-Lang, ...) są już pobrane przez
  // main() PRZED wywołaniem tej funkcji -- dokładnie te same kroki co dla
  // official, więc nie są tu powtarzane.

  // helpers/container -> config/ (np. config.hk z [project] -> type =>
  // container; patrz plik dostarczony razem z tą zmianą). Analogicznie
  // do copy_helper_dir("helpers/atomic", false).
  copyHelperDir.call("helpers/container", false)
}

// ── HWDE ──
var hwdeFromSource = Fn.new {
  if (OPTIONS["from_source"]) return true
  var env = Shell.lower(Shell.env("HWDE_FROM_SOURCE", ""))
  return env == "1" || env == "true" || env == "yes"
}

var hwdeClone = Fn.new {|ref|
  // =====================================================================
  // --hwde: EDYCJA Z ŚRODOWISKIEM HWDE (labwc) ZAMIAST KDE PLASMA
  // =====================================================================
  // Edycja HWDE wykonuje WSZYSTKIE kroki bazowe official (klon
  // HackerOS-Updates, HackerOS-Apps, narzędzia /usr/bin, gry, Hacker-Lang,
  // ... ) -- robi to main() przed wywołaniem funkcji niżej.
  // step_hwde_pre_build dokłada tylko to, co specyficzne dla HWDE:
  //   1. helpers/HWDE -> config/ (lista pakietów z labwc + konfiguracja SDDM),
  //   2. usunięcie z listy pakietów official składników KDE Plasma,
  //   3. binarka /usr/bin/hwde (z wydania ALBO zbudowana ze źródeł),
  //   4. pliki sesji/motywu/przykłady/dokumentacja HWDE.

  // Czy HWDE ma być budowane ze źródeł: flaga --from-source albo zmienna
  // środowiskowa HWDE_FROM_SOURCE=1/true/yes (wygodne w CI).

  // Klonuje repo HWDE do HWDE_TMP. ref (branch/tag) jest opcjonalny.

  // Instaluje jeden plik z klonu HWDE do drzewa config/. required == true
  // -> brak pliku przerywa build (bez sesji HWDE ISO byłoby bezużyteczne).

  // Odpowiednik data/scripts/install.hl z repo HWDE, ale zamiast / celem jest
  // drzewo config/includes.chroot_after_packages (trafia do rootfs ISO).
  // Binarkę hwde instaluje osobna funkcja (zależnie od trybu).

  // Tryb domyślny: gotowa binarka z wydania GitHub.
  //   https://github.com/HackerOS-Linux-System/HWDE/releases/download/<wersja z manifest.hk>/hwde

  // Tryb --from-source: klon repo HWDE, pobranie bit i hackerc (wersje z
  // manifest.hk), a następnie samo "bit build --release" w sklonowanym repo.
  // Wymaga zainstalowanego Rusta (>= 1.86 wg README HWDE) i bibliotek
  // systemowych potrzebnych bibliotece gui -- przygotowuje je workflow CI.

  // 1. narzędzia: bit i hackerc (HackerScript) z wydań, wg manifest.hk
  rmrf.call(HWDE_TMP)
  var cmd = "git clone --depth 1 "
  if (ref != null && ref != "") cmd = cmd + "--branch " + Shell.quote(ref) + " "
  // 2. klon repo HWDE (HWDE_REF pozwala przypiąć branch/tag)

  // 3. właśnie to: uruchamiamy po prostu bit (hackerc jest w PATH, bo bit
  // wywołuje go przy kompilacji)
  sh.call(cmd + Shell.quote(HWDE_REPO_URL) + " " + Shell.quote(HWDE_TMP))
}

var hwdeInstall = Fn.new {|rel, dst, mode, required|
  var src = HWDE_TMP + "/" + rel
  if (!Shell.exists(src)) {
    if (required) Shell.die("Błąd: w repo HWDE brakuje wymaganego pliku: " + rel + "\n")
    say.call("Ostrzeżenie: w repo HWDE brak pliku " + rel + " - pomijam")
    return
  }
  sh.call("install -D -m " + mode + " " + Shell.quote(src) + " " + Shell.quote(dst))
}

var hwdeSupportFiles = Fn.new {
  heading.call("HWDE: pliki sesji, motyw, przykłady i dokumentacja")
  hwdeInstall.call("session/hwde-session", TARGET_BIN + "/hwde-session", "755", true)
  hwdeInstall.call("session/hwde.desktop", TARGET_SHARE + "/wayland-sessions/hwde.desktop", "644", true)
  hwdeInstall.call("session/hwde-settings.desktop", APPLICATIONS_DIR + "/hwde-settings.desktop", "644", false)
  hwdeInstall.call("data/themes/HWDE/openbox-3/themerc", TARGET_SHARE + "/themes/HWDE/openbox-3/themerc", "644", false)
  for (n in ["hwde.conf", "custom.css", "rc-extra.xml"]) {
    hwdeInstall.call("examples/" + n, TARGET_SHARE + "/hwde/examples/" + n, "644", false)
  }
  hwdeInstall.call("data/scripts/remove.hl", TARGET_SHARE + "/hwde/scripts/remove.hl", "755", false)
  hwdeInstall.call("LICENSE", TARGET_SHARE + "/licenses/hwde/LICENSE", "644", false)
  var docs = ["README.md", "docs/CONFIG.md", "docs/CUSTOMIZATION.md", "docs/ARCHITECTURE.md", "docs/WALLPAPERS.md"]
  for (doc in docs) hwdeInstall.call(doc, TARGET_SHARE + "/doc/hwde/" + Shell.basename(doc), "644", false)
}

var hwdeReleaseBinary = Fn.new {
  heading.call("HWDE: pobieranie binarki z wydania " + V["HWDE"])
  mkdirp.call(TARGET_BIN)
  var dest = TARGET_BIN + "/hwde"
  download.call(HWDE_RELEASES_URL + "/" + V["HWDE"] + "/hwde", dest)
  chmodx.call(dest)
}

var hwdeBuild = Fn.new {
  heading.call("HWDE: budowanie ze źródeł (bit " + V["bit"] + ", hackerc " + V["HackerScript"] + ")")
  rmrf.call(HWDE_TOOLS_TMP)
  mkdirp.call(HWDE_TOOLS_BIN)
  fetch.call("bit", V["bit"], "bit", HWDE_TOOLS_BIN + "/bit")
  fetch.call("HackerScript", V["HackerScript"], "hackerc", HWDE_TOOLS_BIN + "/hackerc")
  if (!Shell.run("command -v cargo >/dev/null 2>&1")) {
    say.call("Ostrzeżenie: nie znaleziono cargo w PATH - bit build --release wymaga Rusta (>= 1.86).")
  }
  hwdeClone.call(Shell.getenv("HWDE_REF"))
  sh.call("cd " + Shell.quote(HWDE_TMP) + " && env PATH=" + Shell.quote(HWDE_TOOLS_BIN) + ":\"$PATH\" bit build --release")

  // 4. wynik: ./hwde (README HWDE); na wszelki wypadek szukamy też głębiej
  var built = HWDE_TMP + "/hwde"
  if (!Shell.exists(built)) {
    built = capture.call("find " + Shell.quote(HWDE_TMP) + " -type f -name hwde -perm -u+x " +
        "-not -path '*/.git/*' -not -path '*/data/*' -not -path '*/session/*' 2>/dev/null | head -n 1")
  }
  if (built == "" || !Shell.exists(built)) {
    Shell.die("Błąd: bit build --release nie wytworzył binarki hwde w " + HWDE_TMP + "\n")
  }
  mkdirp.call(TARGET_BIN)
  sh.call("install -m 755 " + Shell.quote(built) + " " + Shell.quote(TARGET_BIN + "/hwde"))
}

var KDE_PREFIXES = ["plasma-", "kde-plasma", "kwin"]
var KDE_EXACT = [
  "plasma", "kde-standard", "kde-full", "kscreen", "powerdevil", "kdeplasma-addons", "kinfocenter",
  "systemsettings", "bluedevil", "kde-config-sddm", "xdg-desktop-portal-kde", "khotkeys",
  "ksystemstats", "kactivitymanagerd", "kmenuedit", "milou", "drkonqi"
]

var isKdeShell = Fn.new {|name|
  if (name == "plasma-integration") return false
  return KDE_EXACT.contains(name) || KDE_PREFIXES.any {|p| name.startsWith(p) }
}

var hwdeRemoveKde = Fn.new {
  heading.call("HWDE: usuwanie składników KDE Plasma z listy pakietów official")
  var path = PACKAGE_LISTS_DIR + "/live.list.chroot"
  var content = Shell.read(path)
  if (content == null) {
    say.call("Ostrzeżenie: nie znaleziono " + path + " - nie ma z czego usuwać pakietów KDE (pomijam)")
    return
  }
  var kept = []
  var removed = []
  for (line in Shell.lines(content)) {
    var hash = line.indexOf("#")
    var code = Shell.trim(hash < 0 ? line : Shell.slice(line, 0, hash))
    for (ws in ["\t", "\r", "\x0b", "\x0c"]) code = code.replace(ws, " ")
    // Usuwa z config/package-lists/live.list.chroot (lista pakietów official)
    // składniki KDE Plasma, żeby HWDE był jedynym środowiskiem graficznym.
    // ZOSTAJĄ: sddm (menedżer logowania - sesja HWDE jest zwykłą sesją
    // Wayland), aplikacje KDE (dolphin, kate, konsole, ...) i
    // plasma-integration (motyw platformy Qt dla aplikacji). Zmień tabele
    // niżej, jeśli ma być inaczej.

    // nazwa pakietu = pierwszy token linii bez komentarza
    var name = code.split(" ")[0]
    if (name != "" && isKdeShell.call(name)) {
      removed.add(name)
    } else {
      kept.add(line)
    }
  }
  if (!Shell.write(path, kept.join("\n") + "\n")) Shell.die("Błąd: nie można zapisać: " + path + "\n")
  say.call("Usunięto z " + path + " (" + removed.count.toString + "): " +
           (removed.count > 0 ? removed.join(", ") : "(nic)"))
}

var hwdePatchSddm = Fn.new {
  heading.call("HWDE: podmiana sesji Plasma -> HWDE w konfiguracji SDDM")
  var etc = "config/includes.chroot_after_packages/etc"
  var targets = []
  if (Shell.exists(etc + "/sddm.conf")) targets.add(etc + "/sddm.conf")
  if (Shell.isdir(etc + "/sddm.conf.d")) {
    var found = Shell.capture("find " + Shell.quote(etc + "/sddm.conf.d") + " -type f -name '*.conf' 2>/dev/null")
    targets.addAll(Shell.lines(found))
  }
  if (targets.count == 0) {
    say.call("Brak plików konfiguracyjnych SDDM w " + etc + " - nic do podmiany")
    return
  }
  for (path in targets) {
    // Jeśli official ma w configu SDDM autologin/sesję na Plasmę, podmieniamy
    // ją na sesję HWDE (hwde.desktop). Dotyczy tylko linii Session=...plasma...

    // zwykłe -E (bez wieloznaczności \s) - plik jest tekstem INI
    Shell.sh("sed -i -E 's/^([[:space:]]*Session[[:space:]]*=).*plasma.*$/\\1hwde.desktop/I' " + Shell.quote(path), true)
  }
}

var hwdePreBuild = Fn.new {
  heading.call("Tryb --hwde: dodatkowe operacje")
  var fromSource = hwdeFromSource.call()
  say.call("HWDE " + V["HWDE"] + " - tryb: " +
           (fromSource ? "BUDOWANIE ZE ŹRÓDEŁ (bit build --release)" : "binarka z wydania GitHub"))

  // 1. helpers/HWDE -> config/ (bez sudo: dalsze kroki zapisują do tych
  // samych katalogów jako zwykły użytkownik)
  copyHelperDir.call(HWDE_HELPERS_SRC, false)
  // hooki z helpers/HWDE/hooks muszą być wykonywalne (cp -r nie zawsze
  // zachowuje bit x, np. po rozpakowaniu z .zip). Hook 9990-hwde-no-lxqt
  // usuwa sesję LXQt (wciągniętą przez lxqt-policykit) i ustawia labwc
  // jako jej WM - bez tego może wyskoczyć "Welcome to LXQt".
  Shell.sh("find config/hooks -type f -name '*.hook.*' -exec chmod +x {} +", true)

  hwdeRemoveKde.call()
  hwdePatchSddm.call()

  if (fromSource) {
    hwdeBuild.call()
  } else {
    hwdeReleaseBinary.call()
    hwdeClone.call(V["HWDE"])
  }
  hwdeSupportFiles.call()

  rmrf.call(HWDE_TMP)
  rmrf.call(HWDE_TOOLS_TMP)
}

var preBuild = Fn.new {|edition|
  if (edition == "hydra") simplePreBuild.call("hydra", "helpers/hydra", false)
  if (edition == "lts") simplePreBuild.call("lts", "helpers/lts", true)
  if (edition == "gnome") simplePreBuild.call("gnome", "helpers/gnome", true)
  if (edition == "xfce") simplePreBuild.call("xfce", "helpers/xfce", true)
  if (edition == "nvidia") simplePreBuild.call("nvidia", "helpers/NVIDIA", false)
  if (edition == "atomic") atomicPreBuild.call()
  if (edition == "container") containerPreBuild.call()
  if (edition == "hwde") hwdePreBuild.call()
}

// Edycje cybersecurity uruchamiaja w chroocie install.wren (hooki), wiec interpreter
// musi trafic do obrazu. W repozytoriach Debiana nie ma paczki wren.
var installWrenIntoImage = Fn.new {
  heading.call("Kopiowanie interpretera Wren do obrazu (/usr/local/bin/wren)")
  var wren = capture.call("command -v wren")
  if (wren == "") Shell.die("Błąd: nie znaleziono 'wren' w PATH - zainstaluj: hpm install wren (albo packaging/wren/scripts/build-wren.sh)\n")
  sh.call("install -D -m 755 " + Shell.quote(wren) + " " + Shell.quote(USR_LOCAL_BIN + "/wren"))
}


// 2. KDE Plasma precz, SDDM na sesję HWDE

// 3. binarka hwde + repo ze wspierającymi plikami

// pliki sesji muszą pochodzić z TEGO SAMEGO wydania co binarka

// 4. pliki sesji, motyw, przykłady, dokumentacja

// Tabela dowiązująca klucz pre_build z EDITIONS do konkretnej funkcji.

// =====================================================================
// KROK 16.5: PODMIANA TŁA BOOTLOADERA (splash.svg) NA GRAFIKĘ HackerOS
// =====================================================================

// Podmienia domyślny plik splash.svg zaszyty w plikach systemowych
// pakietu live-build (/usr/share/live/build/bootloaders/splash.svg) na
// własną grafikę HackerOS (packages/splash.svg).
//
// Skąd bierze się domyślne tło: pakiet live-build trzyma jeden wspólny
// plik źródłowy splash.svg, z którego w trakcie etapu "lb binary" są
// generowane tła w odpowiednich formatach/rozdzielczościach osobno dla
// każdego bootloadera (isolinux/syslinux oraz grub-pc/grub-efi). Dzięki
// temu wystarczy podmienić ten JEDEN plik źródłowy .svg - nie trzeba nic
// ręcznie przeliczać ani przerabiać na PNG/LSS w konkretnych rozdzielczościach.
//
// Co ZOSTAJE bez zmian: wpisy tekstowe menu ("Live (amd64)" / "Live
// (amd64 failsafe)" / "Utilities"), obsługa klawiszy ENTER/TAB itd. - to
// wszystko żyje w osobnych plikach szablonów (menu.cfg / stdmenu.cfg /
// live.cfg.in) i nie jest tu ruszane. Zmienia się WYŁĄCZNIE grafika tła.
//
// Musi się wykonać PO instalacji live-build (patrz krok "Instalacja
// live-build" w workflow CI), ale PRZED uruchomieniem właściwego builda
// (step_run_build), bo to on odpala "lb build", które faktycznie
// konwertuje splash.svg na tła dla poszczególnych bootloaderów.
var applyBootSplash = Fn.new {
  heading.call("Podmiana tła bootloadera (splash.svg) na grafikę HackerOS")
  if (!Shell.exists(OUR_SPLASH)) {
    Shell.die("Błąd: nie znaleziono " + OUR_SPLASH + " w repozytorium - pomijam podmianę tła bootloadera.\n")
  }
  if (!Shell.isdir(LB_BOOTLOADERS_DIR)) {
    say.call("Ostrzeżenie: katalog " + LB_BOOTLOADERS_DIR + " nie istnieje " +
             "(live-build nie jest jeszcze zainstalowany na tym etapie?) - pomijam podmianę tła bootloadera.")
    return
  }
  if (Shell.exists(SYSTEM_SPLASH)) {
    sh.call("sudo cp -f " + Shell.quote(OUR_SPLASH) + " " + Shell.quote(SYSTEM_SPLASH))
    say.call("Podmieniono " + SYSTEM_SPLASH + " na " + OUR_SPLASH)
  } else {
    say.call("Ostrzeżenie: nie znaleziono " + SYSTEM_SPLASH + " w tej wersji live-build - sprawdzam dodatkowe lokalizacje.")
  }

  var findFiles = Fn.new {|name|
    return Shell.lines(Shell.capture("find " + Shell.quote(LB_BOOTLOADERS_DIR) +
        " -mindepth 2 -type f -name '" + name + "' 2>/dev/null"))
  }
  for (path in findFiles.call("splash.svg")) {
    say.call("Znaleziono dodatkowy plik tła bootloadera (svg): " + path + " - podmieniam")
    sh.call("sudo cp -f " + Shell.quote(OUR_SPLASH) + " " + Shell.quote(path))
  }
  for (path in findFiles.call("splash.png")) {
    say.call("Znaleziono dodatkowy plik tła bootloadera (png): " + path)
    var convert = null
    if (Shell.run("command -v rsvg-convert >/dev/null 2>&1")) {
      convert = "rsvg-convert " + Shell.quote(OUR_SPLASH) + " -o /tmp/hackeros-splash.png"
    } else if (Shell.run("command -v convert >/dev/null 2>&1")) {
      convert = "convert " + Shell.quote(OUR_SPLASH) + " /tmp/hackeros-splash.png"
    }
    if (convert != null) {
      Shell.sh(convert, true)
      Shell.sh("sudo cp -f /tmp/hackeros-splash.png " + Shell.quote(path), true)
    } else {
      say.call("Ostrzeżenie: brak rsvg-convert/convert - nie mogę przekonwertować " + OUR_SPLASH +
               " do PNG, pomijam " + path)
    }
  }
  say.call("Podmiana tła bootloadera zakończona.")
}


// Główny plik używany przez live-build do generowania teł dla
// isolinux/syslinux oraz grub-pc/grub-efi.

// Zabezpieczenie na wypadek innej wersji live-build, która trzyma
// dodatkowe/osobne pliki tła per-bootloader (np. w podkatalogach
// grub-pc/, grub-efi/, isolinux/, syslinux/, syslinux_common/).
//
// Pliki *.svg podmieniamy 1:1 (to zwykła grafika wektorowa - taka
// sama jak nasza). Pliki *.png NIE są nadpisywane surową zawartością
// SVG (to zepsułoby plik) - próbujemy je realnie przekonwertować
// narzędziem rsvg-convert/convert, jeśli jest dostępne; jeśli nie,
// tylko ostrzegamy i zostawiamy oryginał bez zmian.

// =====================================================================
// KROK 17: URUCHOMIENIE SKRYPTU BUDUJĄCEGO SYSTEM
// =====================================================================

// Wybiera skrypt budujący zależnie od edycji: dla edycji w pełni
// obsługiwanych (np. gaming, blue, hydra, lts, xfce) używa
// build_script z EDITIONS; dla edycji placeholder (jeszcze nieobsłużonych)
// i dla builda domyślnego używa build/build-hackeros.
var runBuild = Fn.new {|edition|
  var script = "build/build-hackeros"
  if (edition == "server") {
    say.call("Uwaga: flaga --" + edition + " jest obecnie placeholderem - dedykowana logika zostanie " +
             "dodana w przyszłości. Uruchamiam standardowy build-hackeros.")
  } else if (edition != null) {
    script = "build/build-hackeros-" + edition
  }
  heading.call("Wszystkie operacje plikowe zakończone. Uruchamianie " + script)
  if (!Shell.exists(script)) Shell.die("Błąd: Skrypt " + script + " nie istnieje!\n")
  chmodx.call(script)
  sh.call("wren " + Shell.quote(script))
}

var edition = parseFlag.call(Process.arguments)

say.call("=== Rozpoczynanie przygotowania struktury systemu HackerOS" +
         (edition != null ? " (edycja: --" + edition + ")" : "") + " ===")

cloneUpdatesRepo.call()
downloadApps.call()
downloadBinTools.call(edition)
extractArchives.call()
copyDesktopFiles.call()
cleanupUpdatesRepo.call()
downloadVivaldi.call(edition)
downloadHackerTools.call()
downloadSteamBin.call(edition)
downloadGames.call()
hackerLang.call()
hnmSkel.call()
mkdirp.call(HACKEROS_SKEL)
chmodStaticFiles.call()

if (edition == "gaming") gamingExtras.call()

preBuild.call(edition)

if (edition == "cybersecurity" || edition == "cybersecurity-default") installWrenIntoImage.call()

// Od teraz build/build-hackeros* to skrypty Lua, nie bash - uruchamiamy je
// jawnie przez interpreter lua5.5 (shebang w pliku i tak na to wskazuje,
// ale jawne wywołanie jest pewniejsze niezależnie od uprawnień/PATH).

// =====================================================================
// GŁÓWNA FUNKCJA
// =====================================================================

// --container nigdy nie ma zainstalowanego live-build/GRUB/isolinux
// (to zwykły rootfs roboczy, bez bootloadera w ogóle) -- ten krok już
// i tak bezpiecznie pomija się sam (patrz brak LB_BOOTLOADERS_DIR
// wyżej), ale skoro wiemy to z góry dla tej konkretnej edycji, nie ma
// sensu go w ogóle uruchamiać/wypisywać dla niej.
if (edition != "container") applyBootSplash.call()

runBuild.call(edition)
