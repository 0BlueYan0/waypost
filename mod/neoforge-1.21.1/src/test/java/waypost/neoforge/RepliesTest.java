package waypost.neoforge;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import org.junit.jupiter.api.Test;

class RepliesTest {
    @Test
    void repliesInChineseForChineseClientsOnly() {
        assertTrue(Replies.in("zh_tw").noDevices().contains("裝置"));
        assertTrue(Replies.in("zh_cn").noDevices().contains("裝置"));
        assertTrue(Replies.in("en_us").noDevices().startsWith("No "));
        assertTrue(Replies.in(null).noDevices().startsWith("No "));
        assertFalse(Replies.in("ja_jp").unavailable().contains("Waypost 目前"));
    }
}
