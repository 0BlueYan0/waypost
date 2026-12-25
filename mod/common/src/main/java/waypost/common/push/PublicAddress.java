package waypost.common.push;

import java.net.InetAddress;
import java.net.NetworkInterface;
import java.net.SocketException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Enumeration;
import java.util.List;
import java.util.concurrent.Callable;
import java.util.function.Predicate;

/**
 * Which addresses notifications may go to. Players choose the address, so without this they could
 * make the server send requests into its own network.
 */
final class PublicAddress {
    private PublicAddress() {}

    /**
     * The check of every connection: a public address which is not of this machine. Its own
     * addresses would reach services that the firewall in front of it keeps from others.
     *
     * @param own the addresses of this machine, read anew at every call. Nothing is allowed while
     *            they cannot be read
     */
    static Predicate<InetAddress> guard(Callable<List<InetAddress>> own) {
        return address -> {
            if (!isPublic(address)) {
                return false;
            }
            try {
                List<InetAddress> mine = own.call();
                // There is at least the loopback address, so an empty list was not read.
                return mine != null && !mine.isEmpty() && !isOwn(address, mine);
            } catch (Exception e) {
                return false;
            }
        };
    }

    /** Of all network cards of this machine. */
    static List<InetAddress> ownAddresses() throws SocketException {
        List<InetAddress> addresses = new ArrayList<>();
        Enumeration<NetworkInterface> cards = NetworkInterface.getNetworkInterfaces();
        if (cards != null) {
            add(cards, addresses);
        }
        return addresses;
    }

    private static void add(Enumeration<NetworkInterface> cards, List<InetAddress> to) {
        for (NetworkInterface card : Collections.list(cards)) {
            to.addAll(Collections.list(card.getInetAddresses()));
            add(card.getSubInterfaces(), to);
        }
    }

    /**
     * Also true for an IPv6 address in a {@code /64} of this machine, which is the network of its
     * card, with the other devices at home on it.
     */
    private static boolean isOwn(InetAddress address, List<InetAddress> own) {
        byte[] target = address.getAddress();
        byte[] inside = target.length == 16 ? embedded(target) : null;
        for (InetAddress mine : own) {
            byte[] bytes = mine.getAddress();
            if (Arrays.equals(bytes, target) || Arrays.equals(bytes, inside)) {
                return true;
            }
            if (bytes.length == 16 && target.length == 16 && !mine.isLoopbackAddress()
                    && !mine.isLinkLocalAddress() && Arrays.equals(bytes, 0, 8, target, 0, 8)) {
                return true;
            }
        }
        return false;
    }

    /** False for {@code null}, which is what a name that does not resolve has. */
    static boolean isPublic(InetAddress address) {
        if (address == null || address.isAnyLocalAddress() || address.isLoopbackAddress()
                || address.isLinkLocalAddress() || address.isSiteLocalAddress()
                || address.isMulticastAddress()) {
            return false;
        }
        byte[] bytes = address.getAddress();
        return bytes.length == 4 ? isPublic4(bytes) : isPublic6(bytes);
    }

    private static boolean isPublic4(byte[] bytes) {
        int first = bytes[0] & 0xff;
        int second = bytes[1] & 0xff;
        int third = bytes[2] & 0xff;
        return !(first == 0 || first == 10 || first == 127
                || first == 100 && (second & 0xc0) == 64
                || first == 169 && second == 254
                || first == 172 && (second & 0xf0) == 16
                || first == 192 && second == 168
                || first == 192 && second == 0 && third == 0
                || first == 198 && (second & 0xfe) == 18
                // Multicast, reserved and broadcast.
                || first >= 224);
    }

    private static boolean isPublic6(byte[] bytes) {
        // Unique local addresses.
        if ((bytes[0] & 0xfe) == 0xfc) {
            return false;
        }
        // 64:ff9b:1::/48 is for the translators of one network.
        if (startsWith(bytes, 0x00, 0x64, 0xff, 0x9b) && !isZero(bytes, 4, 12)) {
            return false;
        }
        byte[] inside = embedded(bytes);
        return inside == null || isPublic4(inside);
    }

    /** The IPv4 address that an IPv6 address stands for, or {@code null}. */
    private static byte[] embedded(byte[] bytes) {
        // IPv4-mapped, the old IPv4-compatible form, and ::ffff:0:0:0/96 of translators.
        if (isZero(bytes, 0, 10) && (isZero(bytes, 10, 12) || isOnes(bytes, 10))
                || isZero(bytes, 0, 8) && isOnes(bytes, 8) && isZero(bytes, 10, 12)
                || startsWith(bytes, 0x00, 0x64, 0xff, 0x9b) && isZero(bytes, 4, 12)) {
            return Arrays.copyOfRange(bytes, 12, 16);
        }
        // 6to4.
        return startsWith(bytes, 0x20, 0x02) ? Arrays.copyOfRange(bytes, 2, 6) : null;
    }

    private static boolean isOnes(byte[] bytes, int at) {
        return (bytes[at] & 0xff) == 0xff && (bytes[at + 1] & 0xff) == 0xff;
    }

    private static boolean isZero(byte[] bytes, int from, int to) {
        return Arrays.equals(Arrays.copyOfRange(bytes, from, to), new byte[to - from]);
    }

    private static boolean startsWith(byte[] bytes, int... prefix) {
        for (int i = 0; i < prefix.length; i++) {
            if ((bytes[i] & 0xff) != prefix[i]) {
                return false;
            }
        }
        return true;
    }
}
