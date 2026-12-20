.PHONY: help install update build test dmg uninstall clean

## make            list these targets: nothing runs until you name one
help:
	@sed -n 's/^## //p' Makefile

## make install    build Bluezone, check that it can drive this Mac's fans, and install it (asks for your password)
##                 SWITCH=1 to replace Bluezone installed from a release
install:
	@scripts/install.sh

## make update     install the newest version now, rather than at the next check (asks for your password)
update:
	@scripts/update.sh

## make build      build build/Bluezone.app only, nothing installed (DEBUG=1 for a debug build)
build:
	@scripts/build.sh

## make test       run the unit tests
test:
	@scripts/test.sh

## make dmg        build a release: build/release/Bluezone-<version>.dmg, SHA256SUMS and its signature
dmg:
	@scripts/release.sh

## make uninstall  remove Bluezone, everything it stored (sniffler's history too) and then this clone, after asking
uninstall:
	@scripts/uninstall.sh

## make clean      remove build products
clean:
	@rm -rf build .build
