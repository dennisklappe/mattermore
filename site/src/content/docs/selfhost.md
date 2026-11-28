---
title: "Self-host from scratch"
description: "A complete Docker Compose stack running the Mattermore server image and PostgreSQL, with group calls and no 250 user limit from the first boot."
order: 3
---

This page runs the Mattermore server image, our build of Mattermost itself.
That is what lifts the 250 user limit, single sign-on and guest accounts, as
well as the call features. The official `mattermost/mattermost-team-edition`
image does not: the user limit is enforced in the server, so no plugin can
remove it.

If your current server runs Mattermost v10 on MySQL, see
[Migrate from MySQL](/migrate-from-mysql) first: the Mattermore image only
runs on PostgreSQL.

If you already run official Mattermost and only want group calls, the
[install guide](/install) covers that with a plugin upload. It leaves the user
limit in place.

## What you need

- A Linux host with Docker and the Compose plugin
- A domain pointing at it, if you want TLS
- Ports open: UDP 7882 and TCP 7881 (call media), and a TLS address for LiveKit signalling (see LiveKit below)

## 1. Create the stack

Make a directory and save this as `compose.yaml`:

```yaml
services:
  postgres:
    image: postgres:15-alpine
    restart: unless-stopped
    environment:
      POSTGRES_USER: mmuser
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?set POSTGRES_PASSWORD in .env}
      POSTGRES_DB: mattermost
    volumes:
      - postgres:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U mmuser -d mattermost"]
      interval: 10s
      timeout: 5s
      retries: 5

  mattermost:
    image: ghcr.io/dennisklappe/mattermore:latest
    restart: unless-stopped
    depends_on:
      postgres:
        condition: service_healthy
    environment:
      MM_SQLSETTINGS_DRIVERNAME: postgres
      MM_SQLSETTINGS_DATASOURCE: >-
        postgres://mmuser:${POSTGRES_PASSWORD}@postgres:5432/mattermost?sslmode=disable&connect_timeout=10
      MM_SERVICESETTINGS_SITEURL: ${SITE_URL:?set SITE_URL in .env}

      # Group calls in every channel.
      MM_CALLS_GROUP_CALLS_ALLOWED: "true"
    ports:
      - "8065:8065"
    volumes:
      - mm-config:/mattermost/config
      - mm-data:/mattermost/data
      - mm-logs:/mattermost/logs
      - mm-plugins:/mattermost/plugins
      - mm-client-plugins:/mattermost/client/plugins

  # Calls 2 media server. Without it the plugin loads but calls cannot start.
  livekit:
    image: livekit/livekit-server:v1.13.10
    restart: unless-stopped
    environment:
      LIVEKIT_CONFIG: |
        port: 7880
        rtc:
          tcp_port: 7881
          udp_port: 7882
          use_external_ip: true
        keys:
          mattermore: ${LIVEKIT_API_SECRET:?set LIVEKIT_API_SECRET in .env, 32+ characters}
        webhook:
          api_key: mattermore
          urls:
            - http://mattermost:8065/plugins/com.mattermost.calls/livekit-webhook
    ports:
      - "7880:7880"
      - "7881:7881"
      - "7882:7882/udp"

volumes:
  postgres:
  mm-config:
  mm-data:
  mm-logs:
  mm-plugins:
  mm-client-plugins:
```

Then a `.env` beside it:

```
POSTGRES_PASSWORD=use-a-long-random-string-here
SITE_URL=https://chat.example.com
LIVEKIT_API_SECRET=another-long-random-string-of-32-or-more-characters
```

`SITE_URL` must match the address people actually type. Calls will not connect
if it is wrong, and it is the single most common cause of a broken setup.

## 2. Start it

```
docker compose up -d
```

Open `SITE_URL` and create the first account. That account becomes the system
administrator.

## LiveKit

Calls 2 (the version Mattermore ships since 1002.0.16) does not carry its own
media server any more: it needs LiveKit, which the stack above starts. Tell the
plugin about it once, in **System Console › Plugins › Calls**:

- **LiveKit URL**: the address browsers use, `wss://livekit.example.com`.
  Browsers refuse plain `ws://` from an https page, so put a TLS proxy in front
  of port 7880 for this name, with WebSocket upgrades allowed.
- **LiveKit private URL**: `ws://livekit:7880`, how the server reaches it.
- **API key**: `mattermore`
- **API secret**: the `LIVEKIT_API_SECRET` from your `.env`

Until you do, the plugin loads but no call can start. That is by design, and CI
proves both halves: it starts the image with no LiveKit and checks that, then
adds one and checks a three person call connects.

## 3. Nothing to install

The image already contains the Mattermore server and the Mattermore calls
plugin. There is no plugin to upload. To confirm you are running it, open
**System Console › Plugins › Calls**: it reports itself as
**Calls (Mattermore)**.

## 4. Check it works

1. Open a channel that is not a direct message
2. The call button appears in the channel header
3. Start a call and have two colleagues join

Three participants is the test that matters. Two would work on stock Mattermost
as well.

## Putting it behind TLS

Mattermost serves plain HTTP on 8065. Terminate TLS in front of it, and make
sure WebSocket upgrades pass through. A minimal Caddy config:

```
chat.example.com {
    reverse_proxy localhost:8065
}
```

Calls media does not go through the reverse proxy: it flows between the
browser and LiveKit on UDP 7882 (TCP 7881 as a fallback), so those ports must
reach the host without translation.

## Firewall

```
sudo ufw allow 443/tcp
sudo ufw allow 7882/udp
sudo ufw allow 7881/tcp
```

If calls join and then drop after a few seconds, it is almost always 7882/7881.

## Backups

Two things matter, and one of them is easy to forget:

```
docker compose exec postgres pg_dump -U mmuser mattermost | gzip > mattermost-$(date +%F).sql.gz
docker run --rm -v mm-data:/data -v "$PWD:/backup" alpine tar czf /backup/mm-data-$(date +%F).tar.gz /data
```

The database holds your messages. The data volume holds uploaded files. A
backup of one without the other restores to a broken server.

## Upgrading

```
docker compose pull
docker compose up -d
```

This pulls the newest Mattermore image, which carries the server and the calls
plugin together, so there is nothing else to update.

## Troubleshooting

**Call button missing in channels.** The environment variable is not reaching
the server. Check inside the container, not from your own shell:

```
docker compose exec mattermost env | grep MM_CALLS
```

**The call button does nothing, or no call starts.** The LiveKit URL, key or
secret is missing in System Console › Plugins › Calls, or the wss address is
unreachable. See the LiveKit section.

**Calls connect then drop.** Ports 7882/7881, or a `SITE_URL` that does not match the
address people use.
