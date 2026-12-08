#!/usr/bin/env bash
# Regenerates gen/ from proto/. You don't need to run this: the generated code is committed,
# so the module builds without protoc. It's here so you can see how gen/ was made, and to
# run it yourself after installing the pinned tools:
#   protoc 36.2          https://github.com/protocolbuffers/protobuf/releases
#   go install google.golang.org/protobuf/cmd/protoc-gen-go@v1.36.11
#   go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@v1.6.2
# (buf users: `buf generate` with the same two plugins does the same job.)
set -euo pipefail
cd "$(dirname "$0")"
protoc -I proto \
    --go_out=gen --go_opt=paths=source_relative \
    --go-grpc_out=gen --go-grpc_opt=paths=source_relative \
    proto/pricing/v1/pricing.proto proto/catalog/v1/catalog.proto
