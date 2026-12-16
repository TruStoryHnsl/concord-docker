# Single-container deployment

Concord normally ships as a multi-service Docker Compose stack (Matrix
homeserver + concord-api + LiveKit + coturn + Caddy edge). The **single-image**
edition packs that entire control plane into one container so an operator can
stand up a full instance with a single `docker run`. It is the fastest path from
zero to a working self-hosted Concord.

> The single image bundles every component a small-to-medium instance needs.
> For large deployments that want to scale services independently, keep using
> the multi-service Compose stack.

## Build the image

There is no published image yet; build it from this checkout (repo root is
the build context):

```sh
docker build -f infra/single/Dockerfile -t concord-single:local .
```

## Quick start (one-liner)

```sh
docker run -d --name concord \
  --network host \
  -v concord-data:/data \
  -e CONCORD_DOMAIN=chat.example.com \
  -e TURN_SECRET="$(openssl rand -hex 32)" \
  concord-single:local
```

`--network host` is the recommended mode: the container binds the host's
interfaces directly, so WebRTC media (LiveKit + coturn) negotiates real host
ports with no NAT-hairpin surprises. `CONCORD_DOMAIN` is the only strictly
required variable; everything else has a working default or is auto-generated
into the data volume on first boot.

State lives entirely under `/data` (Matrix database, media store, Caddy certs,
generated secrets). Back up the `concord-data` volume and you have backed up the
whole instance.

## Compose-wrapper alternative

If you prefer Compose semantics (named project, `up -d`/`down`, `.env` file) but
still want the single image, use the bundled wrapper:

```sh
cp infra/single/.env.single.example infra/single/.env.single
# edit infra/single/.env.single — set CONCORD_DOMAIN at minimum
docker compose -f infra/single/docker-compose.single.yml up -d
```

The wrapper runs the exact same image; it just sources the env file and names
the volume for you. Functionally identical to the one-liner above.

## Environment variables

All variables are read on container start. Anything left unset either falls back
to a documented default or is generated once and persisted into `/data`.

| Variable | Required | Default / behaviour | Purpose |
|---|---|---|---|
| `CONCORD_DOMAIN` | **yes** | — | Public hostname of the instance (e.g. `chat.example.com`). Drives the Matrix server name, Caddy site address, and client base URL. |
| `TURN_SECRET` | recommended | generated into `/data` if unset | Shared secret for coturn TURN authentication. Generate with `openssl rand -hex 32`. |
| `CONDUWUIT_REGISTRATION_TOKEN` | optional | generated into `/data` if unset | Registration token required to create accounts on the embedded homeserver. Hand this to people you invite. |
| `LIVEKIT_API_KEY` | optional | generated into `/data` if unset | LiveKit API key for the embedded voice/video SFU. |
| `LIVEKIT_API_SECRET` | optional | generated into `/data` if unset | LiveKit API secret paired with the key above. |
| `TLS_MODE` | optional | `letsencrypt_http01` | Certificate strategy. One of `letsencrypt_http01`, `letsencrypt_dns01_cloudflare`, `internal_longlived`. |
| `ACME_EMAIL` | for ACME modes | — | Contact email for Let's Encrypt. Required by both `letsencrypt_*` modes. |
| `CLOUDFLARE_API_TOKEN` | for DNS-01 | — | Cloudflare API token (`Zone:Read` + `DNS:Edit`, scoped to your zone). Required only by `TLS_MODE=letsencrypt_dns01_cloudflare`. |
| `CONCORD_PUBLIC_INGRESS` | optional | unset (off) | Set to `1` to front all external traffic through a single `:443` via the bundled sslh demuxer (see below). |
| `PUBLIC_BASE_URL` | optional | derived from `CONCORD_DOMAIN` | Override the client-facing base URL when the public origin differs from the internal domain (e.g. behind a reverse proxy or CDN). |
| `ADMIN_USER_IDS` | optional | empty | Comma-separated list of Matrix user IDs (`@alice:chat.example.com`) granted instance-admin privileges. |

### TLS mode summary

- `letsencrypt_http01` (default) — public ACME via HTTP-01. Needs port 80
  reachable from the internet. Requires `ACME_EMAIL`.
- `letsencrypt_dns01_cloudflare` — public ACME via DNS-01 against Cloudflare.
  No inbound port 80 needed. Requires `ACME_EMAIL` + `CLOUDFLARE_API_TOKEN`.
- `internal_longlived` — Caddy self-signed CA with a ~9-year leaf. LAN /
  Tailscale-only instances with no public DNS. No ACME contact needed.


## Port-publish fallback (without `--network host`)

`--network host` is unavailable on Docker Desktop (macOS/Windows) and some
locked-down hosts. In that case drop `--network host` and publish each port
explicitly. The media ports MUST be published as-is — WebRTC advertises real
port numbers, so remapping them breaks audio/video.

```sh
docker run -d --name concord \
  -p 443:443 \
  -p 3478:3478/udp -p 3478:3478/tcp \
  -p 5349:5349 \
  -p 50000-50100:50000-50100/udp \
  -p 49152-49252:49152-49252/udp \
  -v concord-data:/data \
  -e CONCORD_DOMAIN=chat.example.com \
  -e TURN_SECRET="$(openssl rand -hex 32)" \
  concord-single:local
```

| Port(s) | Proto | Service |
|---|---|---|
| `443` | tcp | HTTPS web edge (Caddy) + (with `CONCORD_PUBLIC_INGRESS=1`) sslh-muxed Matrix/TURN |
| `3478` | udp + tcp | STUN/TURN (coturn) |
| `5349` | tcp | TURN over TLS (coturn) |
| `50000-50100` | udp | coturn relay media range |
| `49152-49252` | udp | LiveKit RTP/RTCP media range |

If port 80 is also reachable and you use `letsencrypt_http01`, publish
`-p 80:80` as well so the ACME HTTP-01 challenge can complete.

## Single-`:443` ingress (`CONCORD_PUBLIC_INGRESS=1`)

Some networks only permit a single inbound TCP port. Set
`CONCORD_PUBLIC_INGRESS=1` and the container fronts everything behind one
`:443` listener using the bundled **sslh** protocol demuxer: it inspects each
incoming connection and routes HTTPS to Caddy and Matrix federation / TURN-TLS
to their respective backends, all on the same port. With this enabled you only
need to expose `:443` externally (plus the UDP media ranges for WebRTC, which
have no TCP-multiplexed equivalent).

```sh
docker run -d --name concord \
  --network host \
  -v concord-data:/data \
  -e CONCORD_DOMAIN=chat.example.com \
  -e CONCORD_PUBLIC_INGRESS=1 \
  -e TURN_SECRET="$(openssl rand -hex 32)" \
  concord-single:local
```

UDP media (the `50000-50100/udp` and `49152-49252/udp` ranges) is unaffected by
sslh — those still need to reach the host directly. In direct mode (default)
Caddy owns `:443`; with `CONCORD_PUBLIC_INGRESS=1` Caddy steps aside to `:8443`
and sslh takes `:443`. Override explicitly with `CADDY_HTTPS_PORT` /
`CADDY_HTTP_PORT` if needed.

## Voice & video (verify it — it's the core feature)

Voice and video are the point of Concord; a green `/api/health` is **not** proof
they work. Media is WebRTC: LiveKit handles signaling/SFU, coturn relays for
peers behind NAT.

The one setting that most often breaks media: **LiveKit must advertise an ICE
candidate IP the client can actually route to.** By default it STUN-discovers
the host's public IP (right for a port-forwarded public deploy). If clients reach
this host by a *different* address (e.g. a Tailscale/VPN-only origin), set:

```sh
-e LIVEKIT_RTC_NODE_IP=100.x.y.z      # the address clients dial this host at
-e TURN_EXTERNAL_IP=100.x.y.z         # coturn relay address advertised to peers
```

Verify with a real media test (two participants publish + subscribe audio and
video; asserts non-zero received bitrate):

```sh
infra/single/voice-smoke.sh wss://chat.example.com/livekit/
# internal-CA / dev origin:
infra/single/voice-smoke.sh wss://dev.example.com/livekit/ --ca /path/to/root.crt
```

A passing run shows each subscriber receiving `audio` and `video` tracks at a
non-zero bitrate with `0` errors. Anything else means voice is broken — treat it
as a release blocker.

## Migrating an existing multi-service deployment

If you already run the multi-service Compose stack and want to consolidate onto
the single image, the migration script copies your existing `./data` tree into
the single-image volume layout:

```sh
scripts/migrate-to-single.sh ./data concord-data
```

It takes the source data directory (your current stack's `./data`) and the
target Docker volume name (`concord-data`), relocating Matrix state, media, and
secrets into the structure the single image expects. Stop the old stack before
running it, then start the single container against the populated
`concord-data` volume.
