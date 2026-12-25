CC      ?= cc
CFLAGS  ?= -O2 -Wall -Wextra -std=gnu11
PREFIX  ?= $(HOME)/.local
DEPS_CFLAGS := $(shell pkg-config --cflags sdl2 gl)
DEPS_LIBS   := $(shell pkg-config --libs sdl2 gl)
SRC := src/main.c src/gfx.c src/map.c src/city.c src/actors.c src/game.c src/models.c

port-calder: $(SRC) src/audio.c src/audio.h
	$(CC) $(CFLAGS) $(DEPS_CFLAGS) -o $@ src/main.c src/audio.c $(DEPS_LIBS) -lm

run: port-calder
	./port-calder

install: port-calder
	install -Dm755 port-calder $(PREFIX)/bin/port-calder
	sed 's|@BIN@|$(PREFIX)/bin/port-calder|' port-calder.desktop.in > port-calder.desktop
	install -Dm644 port-calder.desktop $(PREFIX)/share/applications/port-calder.desktop
	rm -f port-calder.desktop
	mkdir -p $(PREFIX)/share/icons
	cp -r icons/hicolor $(PREFIX)/share/icons/

uninstall:
	rm -f $(PREFIX)/bin/port-calder $(PREFIX)/share/applications/port-calder.desktop
	rm -f $(PREFIX)/share/icons/hicolor/*/apps/port-calder.png $(PREFIX)/share/icons/hicolor/scalable/apps/port-calder.svg

clean:
	rm -f port-calder

.PHONY: run install uninstall clean
