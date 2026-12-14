# Zenda: the flag of India in the menu bar, waving with CPU and memory load.
# Every recipe is scripts/zenda-app.sh under another name.

set shell := ["bash", "-euo", "pipefail", "-c"]

app := justfile_directory() / "scripts/zenda-app.sh"

default:
    @just --list

# Build dist/Zenda.app, signed ad hoc
build:
    {{app}} build

# Build, run the self-test and print the load the app reads
test:
    {{app}} test

# Draw calm to strong waves on light and dark to a PNG
preview out="dist/preview.png":
    {{app}} preview {{out}}

# Draw docs/flag.png, the picture in the README
picture:
    {{app}} picture

# Open, close and reopen the flag window on screen; fail unless the flag moved both times
check-window:
    {{app}} check-window

# Build and start it from dist/, replacing the running copy
run:
    {{app}} run

# Build, copy to ~/Applications and start it
install:
    {{app}} install

# Quit it and remove it from ~/Applications
uninstall:
    {{app}} uninstall

# shellcheck over the script
lint:
    shellcheck -S style scripts/*.sh
