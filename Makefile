# Makefile — build + install a fully optimized, stable local copy of the routing app,
# and run every offline test gate.
#
# WHY A PREBUILT BINARY IS "STABLE":
#   `loft --ship` compiles server/server.loft (plus its loft libraries) through
#   the host C compiler into ONE self-contained optimized native executable.
#   Once built, that binary runs machine code directly — it does NOT invoke a
#   compiler and does NOT re-resolve any loft library at runtime. So upstream
#   loft/library churn cannot break an already-installed copy; it can only ever
#   affect the next `make build`. That is exactly the insulation we want.
#
# LAYOUT (self-contained, because the server reads its client + writes its route/
# tile state relative to the launch dir):
#   $(APPDIR)/routing-server-bin   the optimized native server
#   $(APPDIR)/*.{html,css,js}, vendor/   the static client
#   $(APPDIR)/routes, scratch/tiles      writable state (survive uninstall)
#   $(BINDIR)/routing        start-if-needed + open primary browser
#   $(BINDIR)/routing-stop   stop the server
#
# COMMON USE:
#   make install     build optimized + install to ~/.local (no sudo)
#   routing          start (if needed) and open the browser
#   routing-stop     stop the server
#   make run / make stop   same, but straight from this repo (dev, no install)
#
# TEST GATES:
#   make test         everything OFFLINE: interpreter kernel suites + server harnesses
#   make test-native  the kernel suites again on the --native backend (slow, thorough)
#   make test-wasm    kernel geodesic parity on wasip2 via wasmtime
#   make test-client  the headless-Chromium harnesses (routes / elevation / two-tab sync)
#
# Defaults to the installed loft on PATH — it carries a stable, self-contained
# native runtime (/usr/local/share/loft/deps), so --native builds don't depend on
# the ../loft dev tree's in-progress target/deps. Override with LOFT_BIN=... to test
# an unreleased build, e.g. LOFT_BIN=$(CURDIR)/../loft/target/release/loft.

LOFT   ?= $(or $(LOFT_BIN),$(shell command -v loft))
PORT   ?= 18080
PREFIX ?= $(HOME)/.local
APPDIR := $(PREFIX)/lib/routing
BINDIR := $(PREFIX)/bin
URL    := http://127.0.0.1:$(PORT)/

KERNEL_TESTS = geodesic corridor gpx import loop matcher profiles roundtrip elevation

.PHONY: help build check check-rustc install uninstall run stop clean \
        test test-native test-wasm test-map print-kernel-tests

help:
	@echo "routing — targets:"
	@echo "  make check-rustc verify loft can compile native code with your C compiler"
	@echo "  make build      compile the optimized native server -> dist/routing-server-bin"
	@echo "  make install    build + install a stable copy to $(PREFIX) (no sudo)"
	@echo "  make uninstall  remove the installed copy (keeps saved routes)"
	@echo "  make run        build + start from this repo and open the browser (dev)"
	@echo "  make stop       stop a repo-local server"
	@echo "  make clean      remove dist/ and the native build cache"
	@echo ""
	@echo "test gates:"
	@echo "  make test        offline: interpreter kernel suites + server harnesses"
	@echo "  make test-native the kernel suites on the --native backend (slow, thorough)"
	@echo "  make test-wasm   wasip2 parity via wasmtime: kernel geodesic + full matcher (app_kernel)"
	@echo "  make test-map    headless-Chromium: the base-map app + the @PLN105 bridge (steps 9-10)"
	@echo ""
	@echo "after 'make install' (ensure $(BINDIR) is on PATH):"
	@echo "  routing         start (if not already up) + open primary browser"
	@echo "  routing-stop    stop the server"
	@echo ""
	@echo "vars: LOFT=$(LOFT)  PORT=$(PORT)  PREFIX=$(PREFIX)"

# --- C compiler <-> loft native check -------------------------------------------
# `loft --native` / `loft --ship` compiles generated C through the ambient C
# compiler (`$LOFT_CC`, `$CC`, else `cc`, reported on line 2 of `loft --version`).
# A trivial native compile-and-run is the authoritative probe. (`check-rustc`
# keeps its historical target name so callers and CI scripts do not break.)
check-rustc:
	@[ -x "$(LOFT)" ] || { echo "ERROR: loft not found at $(LOFT) (set LOFT=/path/to/loft)"; exit 1; }
	@probe="$$(mktemp -d)"; printf 'fn main() { println("ok") }\n' > "$$probe/p.loft"; \
	 if LOFT_TIMEOUT=120 "$(LOFT)" --native "$$probe/p.loft" >"$$probe/log" 2>&1; then \
	   rm -rf "$$probe"; \
	 else \
	   cc_bin="$${LOFT_CC:-$${CC:-cc}}"; \
	   have="$$($$cc_bin --version 2>/dev/null | head -1)"; \
	   echo "ERROR: loft ($(LOFT)) cannot build native code with your C compiler ($$cc_bin)."; \
	   echo "  your cc    : $${have:-not found}"; \
	   echo "  loft       : $$("$(LOFT)" --version 2>/dev/null | tr '\n' ' ')"; \
	   echo ""; \
	   echo "  --- native probe output ---"; sed 's/^/  /' "$$probe/log"; \
	   rm -rf "$$probe"; exit 1; \
	 fi

# Lightweight presence check for the test gates that don't need the native probe.
check:
	@[ -x "$(LOFT)" ] || { echo "ERROR: loft not found at $(LOFT) (set LOFT=/path/to/loft or LOFT_BIN=...)"; exit 1; }
	@cc_bin="$${LOFT_CC:-$${CC:-cc}}"; \
	 command -v "$$cc_bin" >/dev/null 2>&1 || { echo "ERROR: C compiler '$$cc_bin' not found — install gcc or clang (or set CC=...)"; exit 1; }

# --- build the optimized binary -------------------------------------------------
# `--ship --out dist` compiles the server (optimized, native libraries linked in)
# into `dist/server` WITHOUT running it, so nothing binds the port.
build: check-rustc
	@mkdir -p dist
	@echo "==> compiling optimized native server (loft --ship)…"
	@LOFT_NO_CACHE=1 "$(LOFT)" --ship --out dist server/server.loft --lib lib
	@[ -x dist/server ] || { echo "ERROR: no compiled binary at dist/server"; exit 1; }
	@mv -f dist/server dist/routing-server-bin
	@{ echo "built  : $$(date '+%Y-%m-%d %H:%M:%S')"; \
	   "$(LOFT)" --version | sed -e '1s/^/loft   : /' -e '2s/^native: /cc     : /'; } > dist/VERSION
	@echo "==> dist/routing-server-bin ready"; sed 's/^/    /' dist/VERSION

# --- install a stable local copy ------------------------------------------------
install: build
	@echo "==> installing to $(APPDIR)"
	@mkdir -p "$(APPDIR)/vendor" "$(APPDIR)/routes" "$(APPDIR)/scratch/tiles" "$(BINDIR)"
	@install -m 755 dist/routing-server-bin "$(APPDIR)/routing-server-bin"
	@install -m 644 dist/VERSION "$(APPDIR)/VERSION"
	@install -m 644 index.html styles.css *.js "$(APPDIR)/"
	@cp -R vendor/. "$(APPDIR)/vendor/"
	@sed -e 's#@APPDIR@#$(APPDIR)#g' -e 's#@PORT@#$(PORT)#g' tools/routing.in      > "$(BINDIR)/routing"
	@sed -e 's#@APPDIR@#$(APPDIR)#g' -e 's#@PORT@#$(PORT)#g' tools/routing-stop.in > "$(BINDIR)/routing-stop"
	@chmod 755 "$(BINDIR)/routing" "$(BINDIR)/routing-stop"
	@echo "==> smoke test (installed binary serves installed client)…"
	@pids="$$(lsof -ti tcp:$(PORT) -sTCP:LISTEN 2>/dev/null)"; [ -n "$$pids" ] && kill $$pids 2>/dev/null || true; \
	 cd "$(APPDIR)" && ( nohup ./routing-server-bin >routing.log 2>&1 & echo $$! >routing.pid ); \
	 ok=0; for _ in $$(seq 1 40); do \
	   curl -fsS -m3 "$(URL)" 2>/dev/null | grep -q "<!DOCTYPE html>" && { ok=1; break; }; sleep 0.5; done; \
	 pid="$$(cat "$(APPDIR)/routing.pid" 2>/dev/null)"; [ -n "$$pid" ] && kill "$$pid" 2>/dev/null || true; \
	 rm -f "$(APPDIR)/routing.pid"; \
	 [ "$$ok" = 1 ] || { echo "   SMOKE FAILED — see $(APPDIR)/routing.log"; exit 1; }
	@echo "   smoke OK"
	@echo ""
	@echo "installed. ensure $(BINDIR) is on your PATH, then:"
	@echo "  routing        start + open browser"
	@echo "  routing-stop   stop"

uninstall:
	@"$(BINDIR)/routing-stop" 2>/dev/null || true
	@rm -f "$(BINDIR)/routing" "$(BINDIR)/routing-stop"
	@rm -f "$(APPDIR)"/*.html "$(APPDIR)"/*.css "$(APPDIR)"/*.js \
	       "$(APPDIR)/routing-server-bin" "$(APPDIR)/VERSION" "$(APPDIR)/routing.log"
	@rm -rf "$(APPDIR)/vendor" "$(APPDIR)/scratch"
	@echo "note: saved routes kept at $(APPDIR)/routes"
	@rmdir "$(APPDIR)" 2>/dev/null || true
	@echo "uninstalled from $(PREFIX)"

# --- repo-local start/stop (dev; no install) ------------------------------------
run: build
	@if curl -fsS -o /dev/null -m1 "$(URL)" 2>/dev/null; then \
	   echo "routing: already running at $(URL)"; \
	 else \
	   echo "routing: starting from repo…"; mkdir -p scratch; \
	   ( nohup dist/routing-server-bin >scratch/routing.log 2>&1 & echo $$! >scratch/routing.pid ); \
	   for _ in $$(seq 1 60); do curl -fsS -o /dev/null -m1 "$(URL)" 2>/dev/null && break; sleep 0.5; done; \
	   curl -fsS -o /dev/null -m1 "$(URL)" 2>/dev/null || { echo "failed; see scratch/routing.log"; tail -20 scratch/routing.log; exit 1; }; \
	   echo "routing: up at $(URL)"; \
	 fi; \
	 open "$(URL)" 2>/dev/null || xdg-open "$(URL)" >/dev/null 2>&1 || echo "open $(URL)"

stop:
	@pid="$$(cat scratch/routing.pid 2>/dev/null || true)"; \
	 if [ -n "$$pid" ] && kill "$$pid" 2>/dev/null; then echo "routing: stopped (pid $$pid)"; fi; \
	 rm -f scratch/routing.pid; \
	 pids="$$(lsof -ti tcp:$(PORT) -sTCP:LISTEN 2>/dev/null)"; \
	 if [ -n "$$pids" ] && kill $$pids 2>/dev/null; then echo "routing: freed port $(PORT)"; fi; \
	 true

clean:
	@rm -rf dist server/.loft/cache
	@echo "cleaned dist/ and native build cache"

# --- test gates -----------------------------------------------------------------
# The shell harnesses honor LOFT_BIN; pass ours through so an overridden LOFT wins.
# The gates themselves live in tools/gates.offline — ONE list, read here and by tools/ci_gates.sh.
# This target stops at the first failure (what you want while iterating); CI runs them all and
# reports a table per gate (what you want from a build you are not watching).
test: check
	@mkdir -p scratch scratch/tiles
	@LOFT_BIN="$(LOFT)" KERNEL_TESTS="$(KERNEL_TESTS)" bash -c '\
	  while IFS="$$(printf "\t")" read -r name cmd; do \
	    case "$$name" in ""|\#*) continue ;; esac; \
	    [ -n "$$cmd" ] || continue; \
	    bash -c "$$cmd" || { echo "  FAIL: gate $$name"; exit 1; }; \
	  done < tools/gates.offline'
	@echo "  ALL OFFLINE GATES PASS"

# The seam that lets tools/gates.offline name the kernel suite without copying its list.
print-kernel-tests:
	@echo $(KERNEL_TESTS)

test-native: check-rustc
	@for t in $(KERNEL_TESTS); do \
	    "$(LOFT)" --tests lib/routing_kernel/tests/$$t.loft --lib lib --native || exit 1; \
	done
	@echo "  NATIVE KERNEL SUITE PASSES"
	@./tools/tile_border_gate.sh
	@./tools/access_gate.sh
	@./tools/index_fresh_gate.sh
	@./tools/paged_gate.sh
	@./tools/gen_stream_gate.sh
	@./tools/base_stream_gate.sh
	@./tools/base_recipe_gate.sh
	@./tools/conservation_gate.sh
	@./tools/network_gate.sh
	@./tools/name_gate.sh
	@./tools/cross_block_gate.sh
	@./tools/block_overlap_gate.sh
	@./tools/height_gate.sh
	@./tools/loft_bug_gate.sh
	@./tools/bind_order_gate.sh
	@out="$$($(LOFT) --native --lib lib tools/corridor_scale_probe.loft browser/stores/enschede.roads.store 500)"; \
	  echo "$$out" | grep -E '^stores|^identity|^invariance|^#C'; \
	  echo "$$out" | grep -q '^#C ALL PASS' \
	    || { echo "  FAIL: the corridor read scales with the STORE again (PLAN-SCALE C1a)"; exit 1; }

test-wasm: check
	@LOFT_BIN="$(LOFT)" ./tools/kernel_headless_test.sh
	@LOFT_BIN="$(LOFT)" ./tools/app_headless_test.sh

# The standalone store app (PLAN-BUILD): projection invariant + headless-Chromium view/match over _site,
# then the @PLN105 binary-bridge gates (PLAN-PERF §0 steps 9-10): loft hands JS a live handle to the
# layout store, and JS reads a tile out of it identically to loft.
#
# The bridge probes live HERE, in a standing gate, deliberately. Every instrument bug found on
# 2026-07-22 was a probe that no gate ran: it was written once, silently invalidated by a later step,
# and believed for two months. A probe outside a gate is a comment.
# NOTE these are local-only — CI has no chromium, so it runs neither this target nor the bridge gates.
test-map:
	@./tools/browser_leak_gate.sh
	@./tools/map_render_gate.sh
	@./tools/network_zoom_gate.sh
	@./tools/expose_probe.sh
	@./tools/deliver_probe.sh
	@./tools/paged_http_gate.sh
	@./tools/base_paged_gate.sh
	@./tools/cross_block_browser_gate.sh
	@./tools/cors_host_gate.sh
	@./tools/overview_gate.sh
	@./tools/nl_live_gate.sh
	@./tools/crossorigin_paged_gate.sh
	@./tools/offline_pack_gate.sh
