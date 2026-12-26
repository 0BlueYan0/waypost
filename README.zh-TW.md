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
- 伺服器的 BlueMap 地圖與玩家位置
- App 關著時用 [Bark](https://bark.day.app) 收通知
- 沒有伺服器也能看的示範
- 支援 NeoForge 1.21.1 伺服器與 iOS 18 以上的 iPhone

Forge 1.18.2、Forge 1.20.1、Fabric 1.20.1 與 Android 之後再加。

## 玩家頭像

App 從第三方網站 [MCHeads](https://mc-heads.net) 下載玩家的頭像。這個網站看得到手機的 IP 位址與查了哪些外觀，不會收到玩家名稱、UUID 或你的伺服器網址。

## 地圖

在伺服器安裝 [BlueMap](https://bluemap.bluecolored.de)，並在 `config/bluemap/core.conf` 同意它下載檔案。Waypost 預設從 `http://127.0.0.1:8100` 讀地圖。BlueMap 用別的埠時，改 `config/waypost.properties` 的 `bluemap-url`。留空（`bluemap-url=`）就關掉地圖。

BlueMap 沒有登入功能。在 `config/bluemap/webserver.conf` 設定下面這一行，地圖就只能從 Waypost 打開：

```conf
ip: "127.0.0.1"
```

打開地圖並靠近一次大約下載 10 到 13 MB。

## 通知

[Bark](https://bark.day.app) 是免費的 App，會顯示送到它專屬網址的通知。在 Waypost 裡點客廳右邊那個房間的鈴鐺，照畫面上的步驟設定。

- 通知沒有端對端加密。架設 Bark 伺服器的人看得到全部內容，包含你的伺服器名稱、玩家名稱與 UUID、訊息文字與私訊。預設是公用伺服器 `api.day.app`。
- 通知上的頭像由 Bark 從 MCHeads 下載，這個網站看得到手機的 IP 位址。
- 也可以用自己架的 Bark。它要有公開網路上的 `https://` 網址，而且不能放在子路徑，`https://bark.example.com/<金鑰>` 可以，`https://example.com/bark/<金鑰>` 不行。網址也不能指向 Minecraft 伺服器自己的 IP 位址。
- 不用 App 也能停掉通知。在遊戲裡用 `/waypost devices` 找到那支手機，再用 `/waypost devices revoke <id>` 撤銷，或是在 Bark 重設金鑰。

## 建置

啟動 Gradle 需要 Java 17 以上，編譯用的 Java 21 由 Gradle 下載。

```sh
./gradlew build
```

App 與模組之間的通訊格式寫在 [`protocol/`](protocol/README.md)。

## 授權

[MIT](LICENSE)
