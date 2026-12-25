package waypost.common.push;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.net.InetAddress;
import java.net.SocketException;
import java.net.UnknownHostException;
import java.util.ArrayList;
import java.util.List;
import java.util.function.Predicate;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

class PublicAddressTest {
    @ParameterizedTest
    @ValueSource(strings = {
        "0.0.0.0", "0.1.2.3", "10.0.0.1", "100.64.0.1", "100.127.255.254", "127.0.0.1",
        "127.255.255.254", "169.254.169.254", "172.16.0.1", "172.31.255.255", "192.0.0.8",
        "192.168.1.1", "198.18.0.1", "198.19.255.255", "224.0.0.1", "239.1.1.1", "240.0.0.1",
        "255.255.255.255", "::", "::1", "::ffff:127.0.0.1", "::ffff:10.0.0.1", "::127.0.0.1",
        "fc00::1", "fd12:3456::1", "fe80::1", "fec0::1", "ff02::1",
        "64:ff9b::7f00:1", "64:ff9b::a00:1", "64:ff9b:1::808:808", "2002:7f00:1::1",
        "2002:c0a8:101::1", "::ffff:0:127.0.0.1", "::ffff:0:10.0.0.1",
    })
    void internalAddressesAreRefused(String address) throws UnknownHostException {
        assertFalse(PublicAddress.isPublic(InetAddress.getByName(address)));
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "8.8.8.8", "100.63.255.255", "100.128.0.1", "172.32.0.1", "192.0.1.1", "198.17.0.1",
        "198.20.0.1", "223.255.255.254", "2606:4700::1111", "64:ff9b::808:808",
        "2002:808:808::1",
    })
    void publicAddressesAreAllowed(String address) throws UnknownHostException {
        assertTrue(PublicAddress.isPublic(InetAddress.getByName(address)));
    }

    private static InetAddress address(String text) throws UnknownHostException {
        return InetAddress.getByName(text);
    }

    private static Predicate<InetAddress> guard(String... own) throws UnknownHostException {
        List<InetAddress> addresses = new ArrayList<>();
        for (String text : own) {
            addresses.add(address(text));
        }
        return PublicAddress.guard(() -> addresses);
    }

    /** A rented server has its public address on its own network card. */
    @ParameterizedTest
    @ValueSource(strings = {
        "203.0.114.7", "::ffff:0:203.0.114.7", "64:ff9b::203.0.114.7", "2002:cb00:7207::1",
        "2606:4700:10::1", "2606:4700:10:0:aaaa:bbbb:cccc:dddd",
    })
    void theAddressesOfThisMachineAreRefused(String target) throws UnknownHostException {
        Predicate<InetAddress> guard =
                guard("127.0.0.1", "::1", "203.0.114.7", "2606:4700:10::1");
        assertFalse(guard.test(address(target)));
    }

    @ParameterizedTest
    @ValueSource(strings = {"203.0.114.8", "2606:4700:10:1::1", "8.8.8.8"})
    void otherAddressesStayAllowed(String target) throws UnknownHostException {
        Predicate<InetAddress> guard =
                guard("127.0.0.1", "::1", "203.0.114.7", "2606:4700:10::1");
        assertTrue(guard.test(address(target)));
    }

    @Test
    void nothingIsAllowedWithoutTheListOfOwnAddresses() throws UnknownHostException {
        InetAddress public1 = address("8.8.8.8");
        assertFalse(PublicAddress.guard(List::of).test(public1));
        assertFalse(PublicAddress.guard(() -> null).test(public1));
        assertFalse(PublicAddress.guard(() -> {
            throw new SocketException("no list");
        }).test(public1));
    }

    @Test
    void theListIsReadAtEveryConnection() throws UnknownHostException {
        List<InetAddress> own = new ArrayList<>(List.of(address("127.0.0.1")));
        Predicate<InetAddress> guard = PublicAddress.guard(() -> own);
        assertTrue(guard.test(address("203.0.114.7")));
        own.add(address("203.0.114.7"));
        assertFalse(guard.test(address("203.0.114.7")));
    }

    @Test
    void theRealListHasTheLoopbackAddress() throws Exception {
        assertTrue(PublicAddress.ownAddresses().contains(address("127.0.0.1")));
    }

    @Test
    void aNameThatDoesNotResolveIsRefused() {
        assertFalse(PublicAddress.isPublic(null));
    }
}
