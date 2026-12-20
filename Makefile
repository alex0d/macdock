.PHONY: build bootstrap test clean

build:
	swift build
	mkdir -p bin
	cp "$$(swift build --show-bin-path)/macdock" bin/macdock
	codesign --force --sign - --entitlements macdock.entitlements bin/macdock

bootstrap:
	python3 scripts/bootstrap.py

test:
	swift test
	python3 -m unittest discover -s scripts -p 'test_*.py'

clean:
	swift package clean
	rm -f bin/macdock
