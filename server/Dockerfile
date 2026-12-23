# Trimtime team server. Pure Go, no CGO.
FROM golang:1.27-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/trimtime-server .

FROM alpine:3.22
RUN apk add --no-cache ca-certificates sqlite tzdata
COPY --from=build /out/trimtime-server /usr/local/bin/trimtime-server
COPY backup.sh /usr/local/bin/backup.sh
RUN chmod +x /usr/local/bin/backup.sh
VOLUME /data
EXPOSE 8092 8093
CMD ["trimtime-server"]
