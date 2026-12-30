CC ?= cc
CFLAGS ?= -O2
CFLAGS += -std=c99 -Wall -Wextra -Wpedantic

git-add-all-safe: git-add-all-safe.c
	$(CC) $(CPPFLAGS) $(CFLAGS) $$(pkg-config --cflags libgit2) -o $@ $< $(LDFLAGS) $$(pkg-config --libs libgit2)

test: git-add-all-safe
	./test.sh

clean:
	rm -f git-add-all-safe

.PHONY: test clean
