# 多阶段构建：产出单文件静态二进制，运行镜像里没有 shell 和包管理器。
FROM golang:1.23-bookworm AS build

WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download

COPY . .
ARG VERSION=dev
RUN CGO_ENABLED=0 GOOS=linux go build -trimpath \
    -ldflags "-s -w -X main.version=${VERSION}" \
    -o /out/dotd ./cmd/dotd

FROM gcr.io/distroless/static-debian12:nonroot

WORKDIR /app
COPY --from=build /out/dotd /app/dotd

# 配置、假期表与密钥都从宿主机挂载；
# 时区数据已编译进二进制（time/tzdata），无需额外安装。
ENTRYPOINT ["/app/dotd"]
CMD ["-config", "/app/config.yaml", "run"]
