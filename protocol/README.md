# Waypost protocol, version 1

How the phone apps talk to the server mod. `samples/` has one file for every message. The tests of the mod and of each app read those files, so a change here has to keep all of them working.

## Requests

Everything is JSON in UTF-8 over HTTPS. Paths start with `/api/v1`, except the pairing page. They come after the public address, which may have a path of its own: `https://a.example/x` becomes `https://a.example/x/api/v1/status`. Every request except pairing and `/map/` needs `Authorization: Bearer <token>`.

| Method and path | Request | Response |
|---|---|---|
| `GET /pair/{link}` | | HTML page with a QR code and the pairing code |
| `POST /api/v1/pair` | `pair-request` | `200` `pair-response` |
| `GET /api/v1/status` | | `200` `status-response` |
| `GET /api/v1/events?before=<seq>&limit=<1..200>` | | `200` `events-response`, newest first |
| `GET /api/v1/stream?after=<seq>` | | `200` `text/event-stream`, see `stream.txt` |
| `GET /api/v1/skins` | optional `If-None-Match` header | `200` `skins-response` with an `ETag` header, or `304` |
| `GET /api/v1/map` | | `200` `map-response` |
| `POST /api/v1/map/session` | | `200` `map-session-response` |
| `GET /map/...` | the cookie `waypost_map` | the web map, see below |
| `GET /api/v1/quests?lang=<language>` | optional `If-None-Match` header | `200` `quests-response` with an `ETag` header, or `304` |
| `GET /api/v1/quests/chapter/<id>?lang=<language>` | optional `If-None-Match` header | `200` `quest-chapter-response` with an `ETag` header, or `304` |
| `GET /api/v1/quests/state?lang=<language>` | optional `If-None-Match` header | `200` `quest-state-response` with an `ETag` header, or `304` |
| `POST /api/v1/quests/icons` | `quest-icons-request` | `200` `quest-icons-response` |
| `GET /api/v1/push` | | `200` `push-response` or `push-off-response` |
| `PUT /api/v1/push` | `push-request` | `204` |
| `POST /api/v1/push/test` | `push-test-request` | `204` once the notification service took it |
| `DELETE /api/v1/push` | | `204`, also when there was nothing to turn off |
| `POST /api/v1/chat` | `chat-request` | `202` |
| `POST /api/v1/msg` | `msg-request`, `to` is a player name | `202` |
| `DELETE /api/v1/device` | | `204`, the token stops working |
| `POST /api/v1/device/revoke` | `device-revoke-request` | `204`, also when no device has that token |

- `before` returns events with a `seq` lower than the given one. Without it, the response starts at the newest event and includes it.
- `limit` defaults to 50. A value outside 1 to 200 is a `bad_request`.
- `after` returns events with a `seq` higher than the given one. It defaults to 0, which sends everything the server still has. An app that connects for the first time should load `events` first and pass the highest `seq` it got.
- `deviceName` is required and has 1 to 64 characters, otherwise the answer is `bad_request`. The server cleans it like a message before checking the length.
- A `msg` to your own name is a `bad_request`.
- A player whose name has since been taken by another player gets a `bad_request` for `chat` and `msg` until they join the game again. Their other requests work as usual.

`server.id` is a UUID the server creates on its first start and then keeps, so apps can recognize a server after its name or address changes. `server.name` is for display. `online` lists the players in the game right now, not people using the app.

A device keeps its token, and its notifications, until it is revoked. Apps therefore send `DELETE /api/v1/device` for a token they replace or drop, and try again later if that fails. When the address of the server has changed since, they can revoke the old token with the new one: `device/revoke` takes the SHA-256 of the old token in lowercase hex. The token itself must not be sent there, because the new address could be another machine that only claims the same `server.id`.

The QR code contains `waypost://pair?u=<public address>&c=<code>`, with the address percent-encoded. A code has 8 characters from `23456789ABCDEFGHJKMNPQRSTUVWXYZ`, works once and expires after 5 minutes. Case, spaces and hyphens in a typed code are ignored.

## Events

| Field | Meaning |
|---|---|
| `seq` | Increases with every event. Gaps are normal: private messages between other players use numbers too |
| `time` | Milliseconds since 1970 |
| `type` | See below |
| `player` | Who it is about, `{uuid, name}` |
| `to` | Receiver of a `msg` |
| `text` | What to show. Game text is in English |
| `key`, `args` | Minecraft translation key of `text` and its arguments, for apps that translate it |
| `source` | `game` or `app` |

| `type` | Fields besides `seq`, `time` and `type` |
|---|---|
| `join`, `leave` | `player` |
| `death` | `player`, `text`, `key`, `args` |
| `advancement` | `player`, `text` (the title), and if the title is translatable `key` and `args` |
| `quest` | `player`, `text` (the title). Without `player` if the server cannot tell who finished it. A quest that the game can hide from somebody is not told |
| `chat` | `player`, `text`, `source` |
| `msg` | `player`, `to`, `text`, `source` |
| `server_start`, `server_stop` | |

Fields without a value are left out, including `args` when there are no arguments. Readers must ignore fields and event types they do not know.

A `msg` is only ever sent to its sender and its receiver.

Messages sent from the app come back as events like any other, so apps should not add their own copy. The server removes line breaks, other control characters and `§` from them first, then checks the length. A message with nothing left but spaces is a `bad_request`.

## Skins

`skins` maps the `uuid` of a player to the hash of their skin: the last part of `http://textures.minecraft.net/texture/<hash>`. A hash has 56 to 64 characters from `0-9a-f`, because leading zeros are left out. Apps must check that before they use it in an address.

It covers the 500 players seen most recently, including those who are offline. Players without skin data are not in it, which is usually everyone on a server in offline mode.

The `ETag` changes only when the content does, also over a restart of the server. Send it back in `If-None-Match`: an unchanged list is answered with `304` and no body.

A `404` `not_found` means that the mod is too old to know skins. Apps then go without them.

## Map

The map is the website of BlueMap on the same server, which the mod passes on under `/map/`. BlueMap itself has no login, so it should only listen on `127.0.0.1`.

`maps` lists the maps in the order of BlueMap, with the names its owner gave them. `players` has everyone BlueMap shows, `map` is the map they are on. A player who is online but not in it is hidden, or in a world without a map. BlueMap does not say which.

`/map/` takes a cookie instead of the token, because a web page cannot add the token to everything it loads. `map/session` makes one. Set it as `waypost_map` for the host of the public address, with the path `/map/` after the path of that address, `Secure`, `HttpOnly` and `SameSite=Strict`. It lasts `maxAge` seconds and opens nothing but the map. Without a valid cookie the answer is `401`: ask for another one. Only `GET` and `HEAD` are answered.

A `404` with `no_map`, or with `not_found` from a mod that is too old, means that there is no map.

## Quests

The quests of FTB Quests, for one player and in one language, `zh-Hant` or `en`. The answers never have anything the player cannot see in the game: a quest that is still secret is in none of them, not even in `needs`. All of it is only for reading.

`quests` is the whole book, enough to draw every chapter. Groups, chapters and quests are in the order of the game. A chapter without a `group` comes before all groups. Chapters the game does not list for the player are left out, and so are groups without a chapter.

| Field of a quest | Meaning |
|---|---|
| `title` | Left out if the quest has none |
| `x`, `y`, `size` | The centre and the diameter, in the units of the game. `y` grows downwards |
| `shape` | `circle`, `square`, `rsquare`, `diamond`, `pentagon`, `hexagon`, `octagon`, `gear`, `heart` or `none`. Draw one you do not know as a circle |
| `needs` | The quests that come before it, which can be in another chapter. Can be empty for a quest that cannot be started yet, when what is missing is secret |
| `enough` | How many of `needs` it takes. Left out if it takes all of them, or as many as are left without the secret ones. Only for showing: `quests/state` says what can be started, and some quests only need the ones before them to be started |
| `lines` | Those of `needs` to draw a line to. Left out if it is all of them |
| `icon` | A picture to ask `quests/icons` for. Left out if there is none |

`links` are places where a chapter shows a quest of another chapter again. They do not count for its progress.

`quests/chapter/<id>` has what the quests of a chapter say. `tasks` are in the order of the game, with a `type` of `item`, `kill`, `go` (somewhere), `goal` (an advancement), `check` (ticked by the player) or `other`, and the `max` to reach. `rewards` have a `type` of `item`, `xp`, `levels`, `random`, `choice` or `other`. Both can have a `title`, an `icon` and, for rewards, a `count`. Treat a `type` you do not know as `other`. `repeat` and `optional` are left out if false. `hidden` is `text` if the game does not show the text yet, and `all` if it shows only the title.

`text` is a list of paragraphs. One is either `{"divider": true}` or has `runs` of text `t` with the same style: `b` bold, `i` italic, and `c` one of the 16 color names of Minecraft, such as `gold` or `dark_red`.

`quests/state` is how far the team of the player is. `half` has quests with some progress, with the progress of each of their tasks in the order of `tasks`. With `locked` something before it is still missing. `unclaimed` are those of `done` with a reward this player has not taken yet, which differs between the players of a team. Every quest of the book that is in none of the lists cannot be started yet.

`book` is a tag that changes whenever `quests` or any chapter would be answered differently for this player, also when only a `hidden` changes. It is not an `ETag`. Remember the one you had before you asked for the book and the chapters, and ask for them again, with their own `ETag`s, when it differs.

`quests/icons` takes at most 64 names and answers with PNG files in Base64. Names it does not know are left out. A name always stands for the same picture, so keep them. A picture is square.

A `404` with `no_quests`, or with `not_found` from a mod that is too old, means that there are no quests. A `404` with `no_chapter` only means that this chapter is gone or hidden by now: ask for the book again. While the server still reads them the answer is a `503` with a `Retry-After` header.

## Notifications

The settings belong to one device. `methods` are the ways this server can send, and apps ignore those they do not know. `kinds` are the switches of the table below that this server knows. A mod too old for `kinds` knows all but `quest`. `method` is the one in use. Only `bark` exists so far, with the address of the phone at Bark as `url`: `https://`, a host and the key. Whatever follows the key is cut off. What the Bark app copies can be a whole `curl` command, so apps take the address out of it. In the example with JSON the path is `/push`, and the key is the `device_key`. The mod does not connect to private addresses.

`state` is `off`, `on`, or `failed` when Bark no longer knows the key. The settings are kept then, and nothing is sent until a `PUT` brings a `url`, which may be the same one.

`PUT` replaces all of the settings. Without `url` the stored one stays, which is a `bad_request` if there is none. The first `PUT` turns notifications on, so apps send a test before it. The test uses the stored `url` if it has none of its own, and changes nothing.

| Field | Sends when |
|---|---|
| `msg` | somebody sends the player a `/msg` |
| `mention` | the name of the player is in the public chat of somebody else |
| `follow` | one of `followed` joins, at most 50 players |
| `death`, `advancement`, `quest` | anybody dies, earns an advancement or finishes a quest. `quest` is off if it is left out, and an event without `player` sends nothing |

Nothing is sent while the player is in the game. `language` is `zh-Hant` or `en`. The text of the message is part of the notification, so the notification service can read it.

Tapping a notification opens `waypost://chat?s=<server id>&p=<uuid of the other player>` or `waypost://feed?s=<server id>`. Any web page can make such a link, so apps may only show something for it, never send.

## Game text

`game-text.zh-Hant.json` has Traditional Chinese for common deaths, mobs and advancements, by translation key. Mobs are by their English name. The mod uses it for notifications and the apps for the timeline.

## Stream

The server first sends the stored events after `after`, then new ones as they happen. Each event is one `data:` line holding the whole JSON object. A `: ping` comment arrives every 15 seconds. To resume, reconnect with the `seq` of the last event received.

Before every connection, including reconnects, fetch the newest page of `events` and check that the server still has the same history. After a backup was restored it does not, and the app has to discard its cache and reload as on a first connection. That is the case when:

- the page is not empty and its highest `seq` is lower than the last `seq` the app remembers, or
- the event under that last `seq` now has another `time` or `type`, or is missing although older ones are there.

If all of the page is newer than the last `seq`, ask for that one event with `before=<last seq + 1>&limit=1`. An answer with a lower `seq` means that it is missing. An empty answer, to either question, means nothing: events expire, and the cache stays.

An app that is far behind can replace its cache with the newest page and start the stream after that page's highest `seq`. It can load older events with `before` instead of catching up on every event.

The server closes the stream within 15 seconds after the device is revoked, or the player is banned or taken off the whitelist. Reconnecting then returns 401 or 403.

## Errors

The body is `{"error": "<code>"}`.

| Status | Code | Meaning |
|---|---|---|
| 400 | `bad_request` | Missing or invalid input |
| 400 | `bad_url` | Not an address of Bark |
| 401 | `unauthorized` | No token, or it was revoked. Pair again |
| 403 | `not_allowed` | The player is banned or not on the whitelist |
| 404 | `unknown_player` | Nobody with that name is online or has paired |
| 404 | `no_map` | BlueMap is not there or does not answer |
| 404 | `no_quests` | FTB Quests is not there |
| 404 | `no_chapter` | No such chapter of quests |
| 404 | `not_found` | No such path |
| 405 | `method_not_allowed` | The path does not take that method |
| 410 | `code_expired` | The pairing code is wrong, used or expired |
| 413 | `too_long` | The message is longer than 256 characters, or the request is larger than 16 KB |
| 429 | `rate_limited` | Too many requests, or 64 streams are already open |
| 500 | `internal` | The server failed. Its log says why |
| 502 | `push_failed` | The notification service refused the test or could not be reached |
| 503 | | Too many requests for the map, or the quests are not read yet. Without a body. Ask again later |

Lengths are counted in UTF-16 code units, like Minecraft does: `length()` in Java and Kotlin, `utf16.count` in Swift.

Each device can send 5 messages in 10 seconds and 5 test notifications in a minute. The whole server accepts 10 failed pairing attempts a minute.

A `429` from one of these limits has a `Retry-After` header: the whole number of seconds, at least 1, until that limit has room for one more. A `429` without it, such as for too many open streams or pairings at once, means that the time is not known.
