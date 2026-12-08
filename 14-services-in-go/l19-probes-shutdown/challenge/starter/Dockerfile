# Build stage: the full Go toolchain, pinned. Dependencies are vendored, so
# the build needs no network and no module download layer.
FROM golang:1.27.4 AS build
WORKDIR /src
COPY go.mod go.sum ./
COPY vendor/ vendor/
COPY . .
# CGO_ENABLED=0: a static binary that needs no libc in the runtime image.
RUN CGO_ENABLED=0 go build -mod=vendor -trimpath -ldflags="-s -w" -o /out/web ./cmd/web

# Runtime stage: no shell, no package manager, no toolchain.
FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /out/web /web
# Numeric, so Kubernetes' runAsNonRoot can check it without a passwd lookup.
USER 65532:65532
EXPOSE 4000
ENTRYPOINT ["/web"]
