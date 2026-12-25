# Waypost

[繁體中文](README.zh-TW.md)

See what is happening on your modded Minecraft server from your phone, and talk to the people on it. Waypost is a mod for the server and an app for the phone. You host it yourself, and players do not need to install anything in their game.

> **NOT AN OFFICIAL MINECRAFT PRODUCT. NOT APPROVED BY OR ASSOCIATED WITH MOJANG OR MICROSOFT.**

Waypost is in development and has no release yet.

## Planned for the first release

- A timeline of joins, deaths, advancements and chat
- Public chat and `/msg` between the phone and the game
- NeoForge 1.21.1 servers and iPhones with iOS 18 or later

Forge 1.18.2, Forge 1.20.1, Fabric 1.20.1 and Android come later.

## Player heads

The app downloads the heads of players from [MCHeads](https://mc-heads.net), a third-party website. The website sees the IP address of the phone and which skins are asked for. It does not get player names, UUIDs or the address of your server.

## Building

The mod needs Java 17 or later to start Gradle. Gradle downloads the Java 21 it compiles with.

```sh
./gradlew build
```

[`protocol/`](protocol/README.md) describes how the app and the mod talk to each other.

## License

[MIT](LICENSE)
