#!/usr/bin/env wren
import "std/shell" for Shell

var home = Shell.getenv("HOME")

var command = "podman run --rm -it \\\n" +
  "  --name debian-workspace \\\n" +
  "  --security-opt label=disable \\\n" +
  "  --volume \"%(home)\":\"%(home)\" \\\n" +
  "  --workdir \"%(home)\" \\\n" +
  "  docker.io/library/debian:testing \\\n" +
  "  bash\n"

Shell.system(command)
