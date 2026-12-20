# LocalSend Signaling Server

A signaling server for LocalSend. Using Rust and WebSockets.

## Configuration

Environment variables:

| Variable                       | Default   | Description                                                            |
|--------------------------------|-----------|------------------------------------------------------------------------|
| `SERVER_IP`                    | `0.0.0.0` | Address to bind to.                                                    |
| `SERVER_PORT`                  | `3000`    | Port to bind to.                                                       |
| `TRUSTED_PROXIES`              | loopback  | Reverse proxies whose `X-Forwarded-For` header is believed, see below. |
| `MAX_CONNECTIONS_PER_IP`       | `10`      | Concurrent connections per client address (IPv6: per /64).             |
| `MAX_REQUESTS_PER_IP_PER_HOUR` | `1000`    | Requests per client address per hour.                                  |

## Running behind a reverse proxy

Clients are grouped into rooms by their IP address, so the server needs the real client address.
Behind a reverse proxy, every connection comes from the proxy, and the client address is only available in the `X-Forwarded-For` header.

That header can be set by anyone, so it is only read when the connection comes from a trusted proxy.
The client address is the rightmost entry that is not a trusted proxy, so the proxy must append the address it received the request from (nginx: `proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;`) or overwrite the header with it.

By default, only loopback (`127.0.0.1`, `::1`) is trusted. This covers a proxy on the same host; set `SERVER_IP=127.0.0.1` there as well, so that the server cannot be reached around the proxy.

A proxy in another container or on another host connects from a different address and must be listed in `TRUSTED_PROXIES` (comma-separated IPs or CIDR ranges, replaces the default):

```
TRUSTED_PROXIES=127.0.0.1,::1,172.18.0.5
```

Otherwise, all clients share the proxy's address and end up in a single room.

Set `TRUSTED_PROXIES=` (empty) to trust nobody. Do this if something on the same host forwards raw TCP connections to the server (e.g. an SSH tunnel): such clients arrive from loopback with a header they control.
