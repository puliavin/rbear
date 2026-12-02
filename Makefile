# RBear — build & install. On a new Mac:  make install && open /Applications/RBear.app
.PHONY: install app test deps clean

install: deps          ## build and install /Applications/RBear.app
	scripts/build-app.sh

app: deps              ## build .build/app/RBear.app without installing
	scripts/build-app.sh --no-install

test:                  ## run unit tests
	swift test

deps:                  ## check / install prerequisites (Xcode tools, Homebrew, mihomo)
	scripts/check-deps.sh

clean:
	rm -rf .build
