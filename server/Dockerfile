# Trimtime team server. Pure Go, no CGO.
FROM golang:1.27-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/trimtime-server .

FROM alpine:3.22
RUN apk add --no-cache ca-certificates
COPY --from=build /out/trimtime-server /usr/local/bin/trimtime-server
VOLUME /data
EXPOSE 8092 8093
CMD ["trimtime-server"]
