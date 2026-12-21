#!/usr/bin/env wren
import "std/shell" for Shell
import "os" for Process

var reset = "\x1b[0m"
var logInfo = Fn.new {|m| System.print("\x1b[0;34m[INFO] " + reset + m) }
var logOk = Fn.new {|m| System.print("\x1b[0;32m[OK] " + reset + m) }
var logWarn = Fn.new {|m| System.print("\x1b[1;33m[OSTRZEŻENIE] " + reset + m) }
var logError = Fn.new {|m| System.print("\x1b[0;31m[BŁĄD] " + reset + m) }

var quiet = Fn.new {|cmd| Shell.run(cmd + " > /dev/null 2>&1") }
var tmpname = Fn.new { Shell.rtrim(Shell.capture("mktemp /tmp/lua_XXXXXX")) }
var line = "-" * 50

// Kolory ANSI do formatowania wyjścia

// Funkcja pomocnicza do sprawdzania czy plik istnieje

// Funkcja do bezpiecznego wykonywania poleceń systemowych i pobierania ich statusu

// Funkcja do odczytu wyjścia z komendy

// 1. Pobieranie ścieżki do ISO
var isoPath = Process.arguments.count > 0 ? Process.arguments[0] : ""
if (isoPath == "") {
  System.write("Podaj ścieżkę do pliku ISO: ")
  isoPath = Shell.readLine() || ""
}

// Rozwinięcie tyldy (~) do katalogu domowego
if (isoPath.startsWith("~")) isoPath = Shell.env("HOME", "") + Shell.slice(isoPath, 1, isoPath.bytes.count)

if (!Shell.run("test -r " + Shell.quote(isoPath))) {
  logError.call("Plik '" + isoPath + "' nie istnieje lub brak do niego dostępu.")
  Process.exit(1)
}

logInfo.call("Rozpoczynam analizę obrazu: " + isoPath)
System.print(line)

// Rozwinięcie tyldy (~) jeśli występuje

// 2. Sprawdzanie wymaganych narzędzi
for (tool in ["xorriso", "unsquashfs"]) {
  if (!quiet.call("command -v " + tool)) {
    logError.call("Brak wymaganego narzędzia systemowego: " + tool)
    logInfo.call("Zainstaluj je komendą: sudo apt install xorriso squashfs-tools")
    Process.exit(1)
  }
}

// 2. Listowanie zawartości ISO
// 3. Pobieranie spisu plików wewnątrz ISO za pomocą xorriso (bez konieczności montowania rootem)
logInfo.call("Odczytywanie struktury plików wewnątrz ISO...")
var rawFiles = Shell.capture("xorriso -osirrax on -indev " + Shell.q(isoPath) + " -find / -type f 2>/dev/null")
if (rawFiles == "") {
  logError.call("Nie udało się odczytać zawartości pliku ISO przez xorriso.")
  Process.exit(1)
}

var files = {}
for (entry in rawFiles.replace("\r", "\n").split("\n")) {
  if (entry == "") continue
  var clean = entry
  if (clean.startsWith("'")) clean = Shell.slice(clean, 1, clean.bytes.count)
  if (clean.endsWith("'")) clean = Shell.slice(clean, 0, clean.bytes.count - 1)
  files[clean] = true
}
var anyPrefix = Fn.new {|prefixes| files.keys.any {|f| prefixes.any {|p| f.startsWith(p) } } }

var errors = 0
logInfo.call("Sprawdzanie obecności kluczowych komponentów Live Build...")

// Sprawdzanie SquashFS
// Indeksowanie plików w tablicy Lua

// Normalizacja ścieżek (usuniecie ewentualnego cudzysłowu lub prefiksów)

// 4. Analiza struktury Debian Live

// A. Sprawdzanie obrazu SquashFS
var squashfs = "/live/filesystem.squashfs"
if (files.containsKey(squashfs)) {
  logOk.call("Znaleziono główny system plików: " + squashfs)
  var temp = tmpname.call()
  var extract = "xorriso -osirrax on -indev " + Shell.q(isoPath) + " -extract " + Shell.q(squashfs) + " " +
                Shell.q(temp) + " 2>/dev/null"
  if (quiet.call(extract)) {
    if (quiet.call("unsquashfs -s " + temp)) {
      logOk.call("Nagłówek i nagłówki kompresji SquashFS są prawidłowe.")
    } else {
      logError.call("Obraz SquashFS jest uszkodzony!")
      errors = errors + 1
    }
    Shell.run("rm -f " + Shell.quote(temp))
  } else {
    logWarn.call("Nie udało się wyekstrahować SquashFS do weryfikacji nagłówków.")
  }
} else {
  logError.call("Brak pliku '/live/filesystem.squashfs'!")
  errors = errors + 1
}

// Sprawdzanie jądra i initrd
if (anyPrefix.call(["/live/vmlinuz"])) {
  logOk.call("Jądro Linux (vmlinuz) jest obecne w /live.")
} else {
  logError.call("Brak obrazu jądra (vmlinuz) w katalogu /live!")
  errors = errors + 1
}
if (anyPrefix.call(["/live/initrd"])) {
  logOk.call("Obraz RAM-dysku (initrd.img) jest obecny w /live.")
} else {
  logError.call("Brak obrazu initrd w katalogu /live!")
  errors = errors + 1
}

// Sprawdzanie bootloadera (ISOLINUX lub GRUB)
if (anyPrefix.call(["/isolinux/", "/boot/grub/", "/EFI/", "/boot/efi.img"])) {
  logOk.call("Wykryto struktury bootloadera (ISOLINUX / GRUB / EFI).")
} else {
  logError.call("Nie odnaleziono konfiguracji rozruchowej (isolinux/grub/EFI)!")
  errors = errors + 1
}

// 3. Weryfikacja wewnętrznych sum kontrolnych Live Build (md5sum.txt)
// Wypakowanie nagłówka SquashFS do pliku tymczasowego celem testu spójności

// B. Sprawdzanie Jądra i Initrd

// C. Weryfikacja Bootloadera (ISOLINUX / GRUB / EFI)

// D. Test sumy kontrolnej md5sum.txt (jeśli dostępna w ISO)
if (files.containsKey("/md5sum.txt")) {
  logInfo.call("Weryfikacja wewnętrznego pliku md5sum.txt...")
  var dir = tmpname.call() + "_dir"
  Shell.run("mkdir -p " + dir)
  if (quiet.call("xorriso -osirrax on -indev " + Shell.q(isoPath) + " -extract / " + Shell.q(dir) + " 2>/dev/null")) {
    if (quiet.call("cd " + Shell.q(dir) + " && md5sum -c md5sum.txt --quiet")) {
      logOk.call("Wszystkie pliki w ISO zgadzają się z md5sum.txt.")
    } else {
      logError.call("Wykryto niespójność plików na podstawie md5sum.txt!")
      errors = errors + 1
    }
  }
  Shell.run("rm -rf " + dir)
} else {
  logWarn.call("Brak pliku '/md5sum.txt' w ISO. Pomijanie weryfikacji sum kontrolnych.")
}

// 4. Podsumowanie i Test QEMU
System.print(line)
if (errors == 0) {
  logOk.call("Weryfikacja zakończona SUKCESEM. Obraz ISO jest poprawnie zbudowany!")
} else {
  logError.call("Znaleziono błędy podczas weryfikacji. Liczba problemów: %(errors)")
}

// 5. Podsumowanie

// 6. Opcjonalny test uruchomieniowy w QEMU
if (quiet.call("command -v qemu-system-x86_64")) {
  System.print(line)
  System.write("Czy chcesz uruchomić testowy rozruch ISO w QEMU? (t/N): ")
  var ans = Shell.readLine() || ""
  if (["t", "T", "y", "Y"].contains(ans)) {
    logInfo.call("Uruchamianie QEMU...")
    var iso = Shell.q(isoPath)
    Shell.run("qemu-system-x86_64 -m 2048 -cdrom %(iso) -boot d -enable-kvm 2>/dev/null || " +
           "qemu-system-x86_64 -m 2048 -cdrom %(iso) -boot d")
  }
}
