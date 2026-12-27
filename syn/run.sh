#!/bin/sh
# Synthesis and layout with nothing but Docker on the computer: Linux, macOS, WSL.  Windows: run.cmd
#
#   ./run.sh docker              build the image vg-pnr, once
#   ./run.sh selftest            a small unit through all tools
#   ./run.sh all                 everything.  The other targets and the variables are those of the Makefile:
#   ./run.sh pnr-top PERIOD=2.2
#   ./run.sh openram             make the SRAM macros of lib/ again (they are in the repository)
#
# DOCKER_OPTS   more options for "docker run", such as  "--memory 12g --cpus 6 --name vg"
# DOCKER        another program instead of docker
set -eu
cd "$(dirname "$0")"
here=$(pwd)
docker=${DOCKER:-docker}
case $(uname -s) in
  Linux)
    # The results belong to the user instead of root, and SELinux lets the container read the folders.  Docker
    # without root (rootless) does the first by itself, and so does Docker Desktop on macOS and Windows.
    owner="--security-opt label=disable"
    case $($docker info -f '{{.SecurityOptions}}') in *rootless*) ;; *) owner="$owner --user $(id -u):$(id -g)" ;; esac ;;
  MINGW* | MSYS* | CYGWIN*) echo "on Windows use run.cmd, in the command prompt or in PowerShell"; exit 1 ;;
  *) owner="" ;;
esac

run() {   # image, command
  mkdir -p build lib      # else Docker makes them, for root
  # shellcheck disable=SC2086
  $docker run --rm --init --network none $owner ${DOCKER_OPTS:-} -e HOME=/tmp -e USER=vg \
    -v "$here:/syn" -v "$here/../rtl:/rtl:ro" -v "$here/ram:/ram:ro" -v "$here/scripts:/scripts:ro" \
    -v "$here/build:/build" -v "$here/lib:/sram" "$@"
}

case ${1:-} in
  "") sed -n '2,/^set/s/^# \{0,1\}//p' run.sh ;;
  docker) $docker build --target pnr -t vg-pnr docker ;;
  openram)
    $docker build --target openram -t vg-openram docker
    run vg-openram sh -c 'mkdir -p /build/openram; JOBS=3 OUT=/build/openram sh /ram/gen.sh'
    run vg-pnr make ram-views ;;
  *) run vg-pnr make "$@" ;;
esac
