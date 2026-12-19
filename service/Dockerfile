# syntax=docker/dockerfile:1
# Build on the runner's native platform and cross-compile: fast multi-arch images (amd64 for CI
# runners and x86 laptops, arm64 for Apple silicon) without emulation.
FROM --platform=$BUILDPLATFORM golang:1.27-alpine@sha256:8a75a689dd0c842764e6df05ff6d8a06fd2c2824f3668352f747bef28e6b39fa AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod go mod download
COPY . .
ARG TARGETOS TARGETARCH
ARG VERSION=dev
ARG REVISION=unknown
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build \
    CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH \
    go build -trimpath -ldflags "-s -w -X main.version=${VERSION} -X main.revision=${REVISION}" \
    -o /out/orders-api ./cmd/orders-api

# Distroless static: no shell, no package manager; runs as uid 65532 (nonroot).
FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5
COPY --from=build /out/orders-api /orders-api
USER 65532:65532
EXPOSE 8080 9090
ENTRYPOINT ["/orders-api"]
CMD ["serve"]
