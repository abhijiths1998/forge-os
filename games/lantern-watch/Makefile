CC      ?= cc
CFLAGS  ?= -O2 -Wall -Wextra -std=gnu11
SDL_CFLAGS := $(shell pkg-config --cflags sdl2)
SDL_LIBS   := $(shell pkg-config --libs sdl2)

lantern-watch: src/main.c ../common/arcade.h ../common/pad.h ../common/font.h
	$(CC) $(CFLAGS) $(SDL_CFLAGS) -o $@ $< $(SDL_LIBS) -lm

run: lantern-watch
	./lantern-watch

clean:
	rm -f lantern-watch

.PHONY: run clean
