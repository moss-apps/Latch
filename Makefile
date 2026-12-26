## Embedded PocketBase sidecar build.
##
## `make pb` cross-compiles the locker-pb wrapper for android/arm64 with the
## pure-Go modernc sqlite backend (CGO disabled — no NDK), strips symbols, and
## places the binary into jniLibs so Android extracts it at install time.
## The lib*.so naming is what makes PackageManager copy it into nativeLibraryDir.

PB_MODULE  := pocketbase
PB_PKG     := ./cmd/locker-pb
LDFLAGS    := -s -w
JNI_DIR    := android/app/src/main/jniLibs
## arm64-v8a only for v1 (open decision 2). Add armeabi-v7a / x86_64 if needed.
ABIS       := arm64-v8a
## Resolve lazily: unrelated targets must not trigger a Go toolchain download.
PB_VERSION = $(shell cd $(PB_MODULE) && go list -m -f '{{.Version}}' github.com/pocketbase/pocketbase)

GOOS       := android
GOARCH     := arm64
CGO        := 0

.PHONY: pb pb-linux pb-types clean

pb:
	@set -e; for abi in $(ABIS); do \
		case $$abi in \
			arm64-v8a)   goarch=arm64 ;; \
			armeabi-v7a) goarch=arm ;; \
			x86_64)      goarch=amd64 ;; \
			*) echo "unknown abi: $$abi" >&2; exit 1 ;; \
		esac; \
		out="$(CURDIR)/$(JNI_DIR)/$$abi/libpocketbase.so"; \
		echo ">> building $$abi ($$goarch)"; \
		python3 scripts/pocketbase_artifact.py build "$$out" --arch "$$goarch"; \
	done

.PHONY: pb-verify android-release-aab packaging-test
pb-verify:
	python3 scripts/pocketbase_artifact.py verify $(JNI_DIR)/arm64-v8a/libpocketbase.so

## Build only. No adb, install, app launch, or desktop executable replacement.
android-release-aab: pb legal-sync
	flutter build appbundle --release --target-platform android-arm64 --no-pub
	python3 scripts/pocketbase_artifact.py verify build/app/outputs/bundle/release/app-release.aab

packaging-test:
	python3 -m unittest discover -s scripts -p 'test_*.py'

## Local native build for quick desktop verification of the wrapper/migrations.
pb-linux:
	cd $(PB_MODULE) && CGO_ENABLED=0 go build -o $(CURDIR)/locker-pb $(PB_PKG)

## Vendor the canonical JS editor types so the `/// <reference>` in each
## migration resolves. Regenerable, gitignored — run after a PB version bump.
pb-types:
	@mkdir -p $(PB_MODULE)/pb_data
	@cp "$$(go env GOMODCACHE)/github.com/pocketbase/pocketbase@$(PB_VERSION)/plugins/jsvm/internal/types/generated/types.d.ts" \
		$(PB_MODULE)/pb_data/types.d.ts
	@echo "-> $(PB_MODULE)/pb_data/types.d.ts ($(PB_VERSION))"

clean:
	rm -rf $(JNI_DIR)/arm64-v8a/libpocketbase.so locker-pb

## Desktop backup companion (P6.2, docs/desktop_backup.md).
## latchd receives as-stored vault payloads into latch-backup/.
LATCHD_MODULE := latchd
LATCHD_BIN    := latchd/latchd
## Release version: the app-version tag at HEAD (e.g. 0.x.y-beta.z or
## 1.x.y[-rc.z], same as mobile), else "dev". Exact match so dirty
## checkouts never stamp.
LATCHD_VERSION ?= $(shell v=$$(git describe --tags --exact-match --match '[0-9]*' 2>/dev/null); echo $${v:-dev})

.PHONY: latchd-test latchd-web latchd-release latchd-installer legal-sync clean-latchd

## Sync the canonical legal texts into the embedded legaldocs/ dir the
## latchd binary ships (go:embed). A mismatch fails the webui Go tests.
legal-sync:
	@mkdir -p $(LATCHD_MODULE)/internal/webui/legaldocs
	@cp legal/eula.md legal/terms.md legal/privacy.md $(LATCHD_MODULE)/internal/webui/legaldocs/
	@cp legal/privacy.md assets/privacy_policy.md

latchd: legal-sync $(shell find $(LATCHD_MODULE) -name '*.go' -o -path '*internal/webui/web/*' -type f)
	cd $(LATCHD_MODULE) && CGO_ENABLED=0 go build -trimpath -o $(CURDIR)/$(LATCHD_BIN) ./cmd/latchd
	@echo "-> $(LATCHD_BIN)"

latchd-test:
	cd $(LATCHD_MODULE) && go test ./...

## Rebuild the latchd web UI from web-src/ into internal/webui/web/.
## The dist is committed, so this needs Node and is only for UI work.
latchd-web:
	cd $(LATCHD_MODULE)/web-src && npm install && npm run build

## Cross-build release artifacts into dist/ — the same set the
## release-latchd.yml workflow attaches on app-version tags. Run at a tag.
latchd-release: legal-sync
	@set -e; mkdir -p dist; \
	for target in linux/amd64 linux/arm64 windows/amd64; do \
		os=$${target%/*}; arch=$${target#*/}; ext=; \
		if [ "$$os" = windows ]; then ext=.exe; fi; \
		echo ">> building $$os/$$arch"; \
		(cd $(LATCHD_MODULE) && CGO_ENABLED=0 GOOS=$$os GOARCH=$$arch \
			go build -trimpath -ldflags "-s -w -X main.version=$(LATCHD_VERSION)" \
			-o $(CURDIR)/dist/latchd-$$os-$$arch$$ext ./cmd/latchd); \
	done; \
	cd dist && sha256sum latchd-* > SHA256SUMS; \
	echo "-> dist/ (latchd $(LATCHD_VERSION))"

## Windows installer (Inno Setup): regenerates the EULA text from legal/
## then compiles latchd/windows-setup/latch.iss. Needs iscc — on Windows
## (`choco install innosetup`); CI builds this in release-latchd.yml.
## Expects dist/latchd-windows-amd64.exe from `make latchd-release`.
latchd-installer:
	python3 $(LATCHD_MODULE)/windows-setup/build-license.py
	iscc $(LATCHD_MODULE)/windows-setup/latch.iss /DMyAppVersion=$(LATCHD_VERSION)
	cd dist && sha256sum Latch-Setup-* >> SHA256SUMS; \
	echo "-> dist/ (Latch Setup $(LATCHD_VERSION))"

clean-latchd:
	rm -f $(LATCHD_BIN)
