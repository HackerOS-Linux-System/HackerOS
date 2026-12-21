#!/usr/bin/env wren
import "std/shell" for Shell

var isoPath = "./HackerOS-V5.2.iso"

// Budujemy polecenie QEMU
var cmd = "qemu-system-x86_64 -m 4G -enable-kvm " +
    "-device qemu-xhci,id=xhci " +
    "-drive file=%(isoPath),format=raw,if=none,id=usbdisk " +
    "-device usb-storage,bus=xhci.0,drive=usbdisk,bootindex=0 " +
    "-snapshot -boot menu=on"

// Uruchamiamy komendę
System.print("Uruchamianie QEMU z obrazem: " + isoPath)
var code = Shell.system(cmd)

if (code == 0) {
  System.print("QEMU zostało zamknięte prawidłowo.")
} else {
  System.print("Błąd podczas uruchamiania QEMU (kod wyjścia: %(code))")
}
