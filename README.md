# Test Game: rooms

The rooms' server for Test Game's online play. Whoever opens a game gets a four-letter code, friends type it in, and the server introduces them to each other. From then on the games talk to each other directly over WebRTC, and the server sees nothing of what happens in the game.

It is one Godot script (GDScript) running in the official Godot build with no window, in a small container.

## What it does

- Opens rooms with a four-letter code that leaves out letters easy to mix up (no O, 0, I, 1, B, 8, S, 5, G, 6, Z, 2, L).
- Lets up to three friends into each room, besides whoever opened it.
- Passes the WebRTC offers, answers and candidates between each friend and the host, and only between them.
- Tells the friends when the host leaves, and the host when a friend leaves.
- Hands everyone the ICE servers: Cloudflare's STUN, and Cloudflare's TURN relay when it has a key (short-lived credentials, asked of Cloudflare for each room).

It keeps nothing on disk or in a database. Rooms live in memory and end when the host leaves.

## Running it

```sh
godot --headless --path . -s res://main.gd
```

| Variable | What for |
|---|---|
| `PORT` | The WebSocket's port (9080). |
| `TURN_KEY_ID` | The id of a Cloudflare TURN key (Realtime, TURN). Without it, STUN only. |
| `TURN_KEY_API_TOKEN` | That key's API token. |

With Docker:

```sh
docker build -t rooms .
docker run --rm --read-only --tmpfs /tmp -p 9080:9080 rooms
```

Godot needs a folder to write its user data in (here `/tmp`). Without one it crashes as it starts.

## Checking it is up

```sh
godot --headless --path . -s res://smoke.gd -- ws://127.0.0.1:9080
godot --headless --path . -s res://smoke.gd -- wss://jogo.beyouweb.com
```

It opens a room, has a friend join, and exits with 0. If something fails, it says at which step and exits with 1.

## The protocol

JSON messages over a WebSocket.

| Who sends | Message | Answer |
|---|---|---|
| host | `{"type": "host"}`, or `{"type": "host", "code": "HURK"}` to take its room back | `{"type": "room", "code", "id": 1, "ice"}` |
| friend | `{"type": "join", "code": "hurk"}` | `{"type": "joined", "code", "id", "ice"}`, and the host gets `{"type": "peer", "id"}` |
| either | `{"type": "offer" / "answer" / "candidate", "to", ...}` | reaches the other with `from` |

Errors: `{"type": "error", "reason": "no_room" / "full" / "taken" / "bad" / "busy"}`. Leaving: the friends get `{"type": "closed"}` when the host leaves, and the host gets `{"type": "left", "id"}` when a friend does.

A connection that hasn't opened or joined a room within 10 seconds is closed. So is one that tries a sixth code that doesn't exist.

## Where it runs

On beyou-server, through Flux from the be-infra repository (`apps/testgame`). This repository's CI builds the image, opens a room inside it with `smoke.gd` and publishes `ghcr.io/anddev741/testgame-rooms:latest`. Flux sees the new image and has it running within minutes.

The code starts out in the game's repository, where the game's tests run it inside the test itself. This repository gets a copy of that folder.
