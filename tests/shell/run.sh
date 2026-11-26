#!/bin/sh
# Tests the extension in real headless GNOME Shells. Usage: tests/shell/run.sh [46 47 48 49 50 51]
cd "$(dirname "$0")/../.." || exit 1
status=0
for version in ${@:-46 47 48 49 50 51}; do
    case $version in
    46) base=ubuntu:24.04 ;;
    47) base=fedora:41 ;;
    48) base=fedora:42 ;;
    49) base=fedora:43 ;;
    50) base=fedora:44 ;;
    51) base=fedora:45 ;;
    *) echo "unknown version $version"; exit 2 ;;
    esac
    docker build -q --build-arg BASE=$base -t dynamic-island-shell:$version tests/shell >/dev/null || exit 1
    echo "=== GNOME $version"
    docker run --rm --init -v "$PWD:/ext:ro" dynamic-island-shell:$version \
        timeout 240 bash /ext/tests/shell/inside.sh 2>/dev/null || status=1
done
exit $status
