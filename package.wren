import "wren-package" for WrenPackage, Dependency

class Package is WrenPackage {
  construct new() {}
  name { "hackeros-build" }
  dependencies {
    return [
      Dependency.new("std", "HEAD", "https://github.com/HackerOS-Linux-System/wren-std.git")
    ]
  }
}

Package.new().default()
