#!/usr/bin/env wren
import "os" for Process

var home = Process.env("HOME")

var command = "podman run --rm -it \\\n" +
  "  --name debian-workspace \\\n" +
  "  --security-opt label=disable \\\n" +
  "  --volume \"%(home)\":\"%(home)\" \\\n" +
  "  --workdir \"%(home)\" \\\n" +
  "  docker.io/library/debian:testing \\\n" +
  "  bash\n"

Process.system(command)
