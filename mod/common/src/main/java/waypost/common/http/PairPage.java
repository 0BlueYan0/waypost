package waypost.common.http;

import io.nayuki.qrcodegen.QrCode;

/** The page a player opens from the game to add a phone. No scripts and nothing from elsewhere. */
final class PairPage {
    static final String CONTENT_SECURITY_POLICY = "default-src 'none'; style-src 'unsafe-inline'; "
            + "base-uri 'none'; form-action 'none'; frame-ancestors 'none'";
    /** Light modules around the code, which scanners need. */
    private static final int QUIET_ZONE = 4;

    private static final String STYLE = """
            :root{color-scheme:light dark;--page:#f4f4f2;--ink:#151515}
            @media (prefers-color-scheme: dark){:root{--page:#141414;--ink:#f1f1f1}}
            body{margin:0;background:var(--page);color:var(--ink);
            font-family:system-ui,sans-serif;text-align:center}
            main{max-width:22rem;margin:0 auto;padding:1.5rem 1rem;overflow-wrap:anywhere}
            h1{font-size:1.25rem}
            svg{display:block;width:100%;height:auto;border-radius:.5rem}
            .code{font:700 2rem ui-monospace,monospace;letter-spacing:.2em;padding-left:.2em}
            """;

    private PairPage() {}

    static String render(String serverName, String playerName, String code, String qrContent,
            boolean chinese) {
        String server = escape(plain(serverName));
        return page(chinese, server,
                "<h1>" + server + "</h1>\n"
                        + "<p>" + escape(playerName) + "</p>\n"
                        + svg(qrContent) + "\n"
                        + "<p class=\"code\">" + escape(code) + "</p>\n");
    }

    /** For links that were used, replaced, expired or never existed. */
    static String gone(boolean chinese) {
        String message = chinese ? "連結已失效" : "This link has expired";
        return page(chinese, message, "<h1>" + message + "</h1>\n");
    }

    private static String page(boolean chinese, String title, String content) {
        return "<!DOCTYPE html>\n"
                + "<html lang=\"" + (chinese ? "zh-Hant" : "en") + "\">\n"
                + "<head>\n"
                + "<meta charset=\"utf-8\">\n"
                + "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n"
                + "<title>" + title + "</title>\n"
                + "<style>\n" + STYLE + "</style>\n"
                + "</head>\n"
                + "<body>\n<main>\n" + content + "</main>\n</body>\n"
                + "</html>\n";
    }

    /** Always black on white, whatever the colors of the page. */
    private static String svg(String content) {
        QrCode qr = QrCode.encodeText(content, QrCode.Ecc.MEDIUM);
        int side = qr.size + 2 * QUIET_ZONE;
        StringBuilder path = new StringBuilder();
        for (int y = 0; y < qr.size; y++) {
            for (int x = 0; x < qr.size; x++) {
                if (qr.getModule(x, y)) {
                    path.append('M').append(x + QUIET_ZONE).append(' ').append(y + QUIET_ZONE)
                            .append("h1v1h-1z");
                }
            }
        }
        return "<svg viewBox=\"0 0 " + side + " " + side + "\" shape-rendering=\"crispEdges\" "
                + "role=\"img\" aria-label=\"QR code\">"
                + "<rect width=\"" + side + "\" height=\"" + side + "\" fill=\"#fff\"/>"
                + "<path fill=\"#000\" d=\"" + path + "\"/></svg>";
    }

    /** The server name comes from the MOTD, with formatting codes and possibly two lines. */
    private static String plain(String name) {
        return name.replaceAll("§.", "")
                .replaceAll("[\\p{Cc}\\s§]+", " ")
                .trim();
    }

    private static String escape(String text) {
        return text.replace("&", "&amp;")
                .replace("<", "&lt;")
                .replace(">", "&gt;")
                .replace("\"", "&quot;")
                .replace("'", "&#39;");
    }
}
