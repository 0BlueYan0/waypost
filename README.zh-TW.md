# Waypost

[English](README.md)

用手機看模組包 Minecraft 伺服器剛才發生了什麼事，並跟裡面的人對話。Waypost 由伺服器模組與手機 App 組成，由你自己架設，玩家的遊戲不用另外安裝任何東西。

> **NOT AN OFFICIAL MINECRAFT PRODUCT. NOT APPROVED BY OR ASSOCIATED WITH MOJANG OR MICROSOFT.**
>
> 這不是 Minecraft 官方產品，未經 Mojang 或 Microsoft 核准，也與他們沒有關聯。

Waypost 還在開發，目前沒有可以下載的版本。

## 第一版預計有的功能

- 上線、死亡、成就與聊天的時間軸
- 手機與遊戲之間的公開聊天與 `/msg`
- 支援 NeoForge 1.21.1 伺服器與 iOS 18 以上的 iPhone

Forge 1.18.2、Forge 1.20.1、Fabric 1.20.1 與 Android 之後再加。

## 玩家頭像

App 從第三方網站 [MCHeads](https://mc-heads.net) 下載玩家的頭像。這個網站看得到手機的 IP 位址與查了哪些外觀，不會收到玩家名稱、UUID 或你的伺服器網址。

## 建置

啟動 Gradle 需要 Java 17 以上，編譯用的 Java 21 由 Gradle 下載。

```sh
./gradlew build
```

App 與模組之間的通訊格式寫在 [`protocol/`](protocol/README.md)。

## 授權

[MIT](LICENSE)
