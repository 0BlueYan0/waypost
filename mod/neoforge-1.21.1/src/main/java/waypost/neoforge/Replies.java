package waypost.neoforge;

import java.util.Locale;

/**
 * Answers to commands, in the language of the player's client. Written here instead of using
 * translation keys, which clients without the mod would show as they are.
 */
record Replies(boolean chinese) {
    static Replies in(String language) {
        return new Replies(
                language != null && language.toLowerCase(Locale.ROOT).startsWith("zh"));
    }

    private String say(String inChinese, String inEnglish) {
        return chinese ? inChinese : inEnglish;
    }

    String unavailable() {
        return say("Waypost 目前無法使用，請聯絡服主查看伺服器紀錄。",
                "Waypost is not running. Ask the server owner to check the server log.");
    }

    String cannotPair(String problem) {
        return say("還不能配對。請服主在 config/waypost.properties 把 public-url 設成 https:// 開頭的網址。",
                "Pairing is not set up: " + problem + " (config/waypost.properties).");
    }

    String pairLink() {
        return say("點下面的連結配對手機，5 分鐘內有效：",
                "Open this link to pair your phone. It works for 5 minutes:");
    }

    String failed() {
        return say("操作失敗，請聯絡服主查看伺服器紀錄。",
                "That did not work. Ask the server owner to check the server log.");
    }

    String noDevices() {
        return say("沒有配對的裝置。", "No paired devices.");
    }

    String devices() {
        return say("配對的裝置（撤銷：/waypost devices revoke <編號>）：",
                "Paired devices (to remove one: /waypost devices revoke <id>):");
    }

    String revoked() {
        return say("已撤銷。", "The device was removed.");
    }

    String notFound() {
        return say("找不到這個編號的裝置。", "You have no device with that id.");
    }

    String notSaved() {
        return say("這台裝置現在已經不能用，但寫檔失敗，伺服器重開後會回來。",
                "The device stops working now, but saving failed: it comes back after a restart.");
    }
}
