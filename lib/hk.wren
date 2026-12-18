import "os" for Process
import "io" for File, Stdin, Stdout, Stderr

// Wymaga zwyklego wren-console (patrz tools/wren/install-wren.sh) - bez zadnych lat.
// Process.exec nie daje powloki, stdin ani kodu 128+sygnal, wiec robi to ta klasa.
class Hk {
  // powloka dostaje stdin wrena (/proc/<pid>/fd/0), bo exec() zamyka dziecku stdin;
  // libuv zwraca 0 gdy dziecko zginelo od sygnalu, wiec dodatkowa powloka daje 128+n
  static shell_(cmd) {
    return "if (: </proc/%(Process.pid)/fd/0) 2>/dev/null; then exec </proc/%(Process.pid)/fd/0; fi\n" + cmd
  }
  // odpowiednik os.execute: zwraca kod wyjscia
  static system(cmd) {
    Stdout.flush()
    // zewnetrzna powloka przezyje sygnal wewnetrznej i zamieni go w 128+n
    return Process.exec("/bin/sh", ["-c", "/bin/sh -c \"$1\"\nexit $?", "sh", shell_(cmd)])
  }
  // odpowiednik io.popen(cmd):read("*a")
  static capture(cmd) {
    var dir = "/tmp/.hk-cap-%(Process.pid)"
    if (system("mkdir -m 700 " + quote(dir)) != 0) die("Błąd: nie można utworzyć katalogu tymczasowego " + dir + "\n")
    system("(\n" + cmd + "\n) > " + quote(dir + "/out"))
    var out = File.exists(dir + "/out") ? File.read(dir + "/out") : ""
    system("rm -rf " + quote(dir))
    return out
  }
  // odpowiednik os.getenv: String albo null
  static getenv(name) {
    var out = capture("if [ \"${%(name)+x}\" ]; then printf 'x\%s' \"$%(name)\"; fi")
    return out == "" ? null : slice(out, 1, out.bytes.count)
  }
  static exit(code) {
    Stdout.flush()
    Process.exit(code)
  }
  static eprint(text) {
    Stdout.flush()
    Stderr.write(text)
  }
  // odpowiednik io.read("*l"): String albo null (EOF)
  static readLine() {
    Stdout.flush()
    var fiber = Fiber.new { Stdin.readLine() }
    var line = fiber.try()
    return fiber.error == null ? line : null
  }
  // wypisuje bez nowej linii i od razu pokazuje (pytania do uzytkownika)
  static prompt(text) {
    System.write(text)
    Stdout.flush()
  }

  static run(cmd) { system(cmd) == 0 }
  static err(text) { eprint(text) }
  static die(text) {
    eprint(text)
    exit(1)
  }
  static env(name, fallback) { getenv(name) == null ? fallback : getenv(name) }

  static quote(s) { "'" + s.toString.replace("'", "'\\''") + "'" }

  // odpowiednik string.format("\%q", s) z Lua
  static q(s) {
    var out = ["\""]
    var bytes = s.bytes.toList
    var i = 0
    var start = 0
    while (i < bytes.count) {
      var b = bytes[i]
      var rep = null
      if (b == 34 || b == 92 || b == 10) {
        rep = "\\" + String.fromByte(b)
      } else if (b < 32 || b == 127) {
        var digit = i + 1 < bytes.count && bytes[i + 1] >= 48 && bytes[i + 1] <= 57
        var num = b.toString
        if (digit) {
          while (num.count < 3) num = "0" + num
        }
        rep = "\\" + num
      }
      if (rep != null) {
        out.add(slice(s, start, i))
        out.add(rep)
        start = i + 1
      }
      i = i + 1
    }
    out.add(slice(s, start, bytes.count))
    out.add("\"")
    return out.join("")
  }

  // wycinek po BAJTACH [from, to)
  static slice(s, from, to) {
    var out = []
    for (i in from...to) out.add(String.fromByte(s.bytes[i]))
    return out.join("")
  }

  static isSpace(b) { b == 32 || (b >= 9 && b <= 13) }

  static rtrim(s) {
    var n = s.bytes.count
    while (n > 0 && isSpace(s.bytes[n - 1])) n = n - 1
    return n == s.bytes.count ? s : slice(s, 0, n)
  }

  static trim(s) { s.trim(" \t\n\r\x0b\x0c") }

  static lower(s) {
    var out = []
    for (b in s.bytes) out.add(String.fromByte(b >= 65 && b <= 90 ? b + 32 : b))
    return out.join("")
  }

  // odpowiednik file:lines() / gmatch linii
  static lines(s) {
    var l = s.split("\n")
    if (l.count > 0 && l[-1] == "") l.removeAt(-1)
    return l
  }

  static basename(path) { path.split("/")[-1] }

  // odczyt calego pliku; null gdy nie mozna
  static read(path) {
    var fiber = Fiber.new { File.read(path) }
    var content = fiber.try()
    return fiber.error == null ? content : null
  }

  // zapis; false gdy nie mozna
  static write(path, content) {
    if (!File.exists(path)) system(": > " + quote(path))
    var fiber = Fiber.new {
      File.create(path) {|f| f.writeBytes(content) }
    }
    fiber.try()
    return fiber.error == null
  }

  // ── sh(): wypisz "+ polecenie", uruchom, przerwij przy bledzie ──
  static sh(cmd) { shWith(cmd, false, "Błąd", "Ostrzeżenie", "polecenie nie powiodło się", "kontynuuję") }
  static sh(cmd, allowFail) { shWith(cmd, allowFail, "Błąd", "Ostrzeżenie", "polecenie nie powiodło się", "kontynuuję") }
  // wariant bez polskich znakow (atomic / container / cybersecurity-default)
  static shA(cmd) { shWith(cmd, false, "Blad", "Ostrzezenie", "polecenie nie powiodlo sie", "kontynuuje") }
  static shA(cmd, allowFail) { shWith(cmd, allowFail, "Blad", "Ostrzezenie", "polecenie nie powiodlo sie", "kontynuuje") }

  static shWith(cmd, allowFail, error, warning, what, cont) {
    System.write("+ " + cmd + "\n")
    if (run(cmd)) return true
    if (allowFail) {
      err("%(warning): %(what) (%(cont)): %(cmd)\n")
      return false
    }
    die("%(error): %(what): %(cmd)\n")
  }

  static exists(path) { run("test -e " + quote(path)) }
  static isdir(path) { run("test -d " + quote(path)) }

  // wspolna koncowka wiekszosci edycji live-build
  static lbBuild() { lbBuild("forky", " --security false") }
  static lbBuild(dist, security) {
    sh("sudo lb clean --purge")
    sh("lb config --distribution %(dist) --architectures amd64 " +
       "--apt-options \"--allow-unauthenticated --yes\" --firmware-chroot true" + security +
       " --debootstrap-options \"--include=gnupg\"")
    sh("sudo lb build")
  }

  static forkyLink { "sudo ln -sf /usr/share/debootstrap/scripts/sid /usr/share/debootstrap/scripts/forky" }

  // ── wspolne kroki edycji budowanych przez hackeros-builder ──

  // wstawia token do "-> token => ..." w config.hk (albo dopisuje sekcje [auth])
  static setToken(path, token) {
    var parts = read(path).split("->")
    var out = parts[0]
    var count = 0
    var spaces = " \t\n\r\x0b\x0c"
    for (i in 1...parts.count) {
      var seg = parts[i]
      var a = seg.trimStart(spaces)
      var replaced = false
      if (a.startsWith("token")) {
        var b = Hk.slice(a, 5, a.bytes.count).trimStart(spaces)
        if (b.startsWith("=>")) {
          var rest = Hk.slice(b, 2, b.bytes.count)
          var nl = rest.indexOf("\n")
          var tail = nl < 0 ? "" : Hk.slice(rest, nl, rest.bytes.count)
          seg = Hk.slice(seg, 0, seg.bytes.count - rest.bytes.count) + " " + token + tail
          replaced = true
        }
      }
      if (replaced) count = count + 1
      out = out + "->" + seg
    }
    if (count == 0) {
      err("Ostrzezenie: nie znaleziono linii '-> token =>' w " + path + " - dopisuje sekcje [auth].\n")
      out = out + "\n[auth]\n-> token => " + token + "\n"
    }
    write(path, out)
  }

  static moveBranding() {
    var dir = "config/includes.chroot_after_packages/etc/calamares"
    var src = dir + "/branding/debian"
    if (exists(src)) {
      shA("mkdir -p config/installer-branding", true)
      shA("cp -f " + quote(src + "/debian-logo.png") + " config/installer-branding/", true)
      shA("cp -f " + quote(src + "/welcome.png") + " config/installer-branding/", true)
    } else {
      err("Ostrzezenie: brak " + src + " -- instalator dostanie wygenerowany branding.\n")
    }
    if (exists(dir)) {
      shA("rm -rf " + quote(dir))
      System.write("Usunieto katalog: " + dir + "\n")
    }
  }

  static buildTarget() {
    var t = env("HACKEROS_BUILD_TARGET", "")
    if (t == "") t = "all"
    if (t != "all" && t != "cloud" && t != "iso") {
      die("Blad: HACKEROS_BUILD_TARGET=" + t + " nie jest prawidlowe (oczekiwano: all / cloud / iso).\n")
    }
    return t
  }

  static hasBuilder { run("command -v hackeros-builder >/dev/null 2>&1") }
}
