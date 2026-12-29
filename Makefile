.PHONY: build debug test run package install
build:
	bash scripts/build-app.sh release
debug:
	bash scripts/build-app.sh debug
test:
	bash scripts/test.sh
run: build
	open dist/Paste2.app
package:
	bash scripts/package-app.sh
install:
	bash scripts/install-app.sh
