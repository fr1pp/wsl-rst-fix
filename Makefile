# SPDX-License-Identifier: GPL-2.0-only
PREFIX ?= /usr/local
LIBDIR ?= $(PREFIX)/lib/wsl-rst-fix
UNITDIR ?= $(PREFIX)/lib/systemd/system

CLANG ?= clang
BPF_CFLAGS ?= -O2 -Wall -Wextra
# clang doesn't search the host's architecture-specific directory for this target.
BPF_INCLUDES ?= $(shell $(CLANG) -v -E - </dev/null 2>&1 | \
	sed -n '/<...> search starts here:/,/End of search list./{ s| \(/.*\)|-idirafter \1|p }')

all: wsl-rst-fix.bpf.o

%.bpf.o: %.bpf.c
	$(CLANG) $(BPF_CFLAGS) $(BPF_INCLUDES) -target bpf -c $< -o $@

install: all
	install -Dm644 wsl-rst-fix.bpf.o $(DESTDIR)$(LIBDIR)/wsl-rst-fix.bpf.o
	install -d $(DESTDIR)$(UNITDIR)
	sed 's|@LIBDIR@|$(LIBDIR)|' wsl-rst-fix.service.in >$(DESTDIR)$(UNITDIR)/wsl-rst-fix.service

uninstall:
	rm -f $(DESTDIR)$(LIBDIR)/wsl-rst-fix.bpf.o $(DESTDIR)$(UNITDIR)/wsl-rst-fix.service
	-rmdir $(DESTDIR)$(LIBDIR)

check: wsl-rst-fix.bpf.o tests/damage.bpf.o
	tests/test.sh

clean:
	rm -f wsl-rst-fix.bpf.o tests/damage.bpf.o

.PHONY: all install uninstall check clean
