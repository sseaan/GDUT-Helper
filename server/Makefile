VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo dev)
LDFLAGS := -s -w -X main.version=$(VERSION)
GOFLAGS := -trimpath

.PHONY: build test lint fmt vet build-arm64 build-amd64 clean

build:
	go build $(GOFLAGS) -ldflags "$(LDFLAGS)" -o bin/dotd ./cmd/dotd

build-amd64:
	CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build $(GOFLAGS) -ldflags "$(LDFLAGS)" -o bin/dotd-linux-amd64 ./cmd/dotd

build-arm64:
	CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build $(GOFLAGS) -ldflags "$(LDFLAGS)" -o bin/dotd-linux-arm64 ./cmd/dotd

test:
	go test ./...

lint: vet
vet:
	go vet ./...

fmt:
	gofmt -w .

clean:
	rm -rf bin
