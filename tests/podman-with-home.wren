#!/usr/bin/env wren
import "../lib/hk" for Hk

var home = Hk.getenv("HOME")

var command = "podman run --rm -it \\\n" +
  "  --name debian-workspace \\\n" +
  "  --security-opt label=disable \\\n" +
  "  --volume \"%(home)\":\"%(home)\" \\\n" +
  "  --workdir \"%(home)\" \\\n" +
  "  docker.io/library/debian:testing \\\n" +
  "  bash\n"

Hk.system(command)
