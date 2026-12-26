# Waypost

[繁體中文](README.zh-TW.md)

See what is happening on your modded Minecraft server from your phone, and talk to the people on it. Waypost is a mod for the server and an app for the phone. You host it yourself, and players do not need to install anything in their game.

> **NOT AN OFFICIAL MINECRAFT PRODUCT. NOT APPROVED BY OR ASSOCIATED WITH MOJANG OR MICROSOFT.**

Waypost is in development and has no release yet.

## Planned for the first release

- A timeline of joins, deaths, advancements and chat
- Public chat and `/msg` between the phone and the game
- The BlueMap of the server, with the players on it
- Notifications through [Bark](https://bark.day.app) while the app is closed
- A demo that works without a server
- NeoForge 1.21.1 servers and iPhones with iOS 18 or later

Forge 1.18.2, Forge 1.20.1, Fabric 1.20.1 and Android come later.

## Player heads

The app downloads the heads of players from [MCHeads](https://mc-heads.net), a third-party website. The website sees the IP address of the phone and which skins are asked for. It does not get player names, UUIDs or the address of your server.

## Map

Install [BlueMap](https://bluemap.bluecolored.de) on the server and accept its download in `config/bluemap/core.conf`. Waypost finds it at `http://127.0.0.1:8100`. If BlueMap uses another port, set `bluemap-url` in `config/waypost.properties`. Leave it empty (`bluemap-url=`) to turn the map off.

BlueMap has no login of its own. Set this in `config/bluemap/webserver.conf`, so that the map can only be opened through Waypost:

```conf
ip: "127.0.0.1"
```

Opening the map and zooming in once downloads about 10 to 13 MB.

## Notifications

[Bark](https://bark.day.app) is a free app that shows notifications sent to its own address. In Waypost, open the notifications with the bell in the room to the right of the living room, and follow the steps there.

- Notifications are not end-to-end encrypted. Whoever runs the Bark server can read all of it: the name of your server, the names and UUIDs of players, and the text, including private messages. By default that is the public server `api.day.app`.
- Bark downloads the head shown on a notification from MCHeads, which sees the IP address of the phone.
- Your own Bark server works too. It needs an `https://` address on the public internet and cannot be in a subfolder: `https://bark.example.com/<key>` works, `https://example.com/bark/<key>` does not. The address must not lead to an IP address of the Minecraft server itself.
- To stop notifications without the app, run `/waypost devices` in the game and revoke the phone with `/waypost devices revoke <id>`, or reset the key in Bark.

## Building

The mod needs Java 17 or later to start Gradle. Gradle downloads the Java 21 it compiles with.

```sh
./gradlew build
```

[`protocol/`](protocol/README.md) describes how the app and the mod talk to each other.

## License

[MIT](LICENSE)
