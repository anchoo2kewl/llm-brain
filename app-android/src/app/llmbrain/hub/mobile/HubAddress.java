package app.llmbrain.hub.mobile;

import java.net.InetAddress;
import java.net.URI;
import java.net.URISyntaxException;
import java.net.UnknownHostException;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Where the app may talk to, and what it does with a link. The same rules as HubURL.swift in app-mac and
 * LinkPolicy.swift in app-ios. This file has no Android code, so a plain JDK can test it.
 */
public final class HubAddress {
    public static final String DENY_HINT =
            "The hub must stay on loopback or the tailnet: use 127.0.0.1, a 100.64.0.0/10 address or a *.ts.net name.";

    public enum Link { INSIDE, EXTERNAL, BLOCK }

    // Scheme and authority only. The path of a web view link can hold characters that java.net.URI refuses.
    private static final Pattern ORIGIN_PART = Pattern.compile("^([A-Za-z][A-Za-z0-9+.-]*://[^/?#]*)");
    private static final Pattern IPV4 = Pattern.compile("^(\\d{1,3})\\.(\\d{1,3})\\.(\\d{1,3})\\.(\\d{1,3})$");

    private HubAddress() {}

    /** Check a hub URL and return its origin, for example {@code http://127.0.0.1:8787}. */
    public static String validate(String input) {
        Matcher part = ORIGIN_PART.matcher(input.trim());
        if (!part.find()) {
            throw new IllegalArgumentException("Enter a full URL, for example http://127.0.0.1:8787");
        }
        URI uri;
        try {
            uri = new URI(part.group(1));
        } catch (URISyntaxException e) {
            throw new IllegalArgumentException("Not a valid URL.");
        }
        String scheme = uri.getScheme().toLowerCase(Locale.ROOT);
        if (!scheme.equals("http") && !scheme.equals("https")) {
            throw new IllegalArgumentException("Only http and https hub URLs are allowed.");
        }
        if (uri.getRawUserInfo() != null) {
            throw new IllegalArgumentException("A hub URL must not contain a user name or password.");
        }
        String host = uri.getHost();
        if (host == null || host.isEmpty()) {
            throw new IllegalArgumentException("The URL has no host.");
        }
        if (!hostAllowed(host)) {
            throw new IllegalArgumentException("Host " + host + " is not allowed. " + DENY_HINT);
        }
        int port = uri.getPort();
        if (port == 0 || port > 65535) {
            throw new IllegalArgumentException("Not a valid port.");
        }
        host = host.toLowerCase(Locale.ROOT);
        while (host.endsWith(".")) {
            host = host.substring(0, host.length() - 1);
        }
        if (host.contains(":")) {
            host = "[" + canonicalIpv6(host) + "]";
        }
        int defaultPort = scheme.equals("https") ? 443 : 80;
        return scheme + "://" + host + (port == -1 || port == defaultPort ? "" : ":" + port);
    }

    /** The addresses of one hub as a person types them (spaces, commas or new lines). All must be permitted. */
    public static List<String> parseList(String typed) {
        List<String> out = new ArrayList<>();
        for (String raw : typed.split("[\\s,]+")) {
            if (!raw.isEmpty()) {
                String origin = validate(raw);
                if (!out.contains(origin)) {
                    out.add(origin);
                }
            }
        }
        if (out.isEmpty()) {
            throw new IllegalArgumentException("Enter a full URL, for example http://127.0.0.1:8787");
        }
        return out;
    }

    /** The saved hubs: one hub on each line, its addresses with spaces between them. The first one names the hub. */
    public static List<List<String>> decodeHubs(String saved) {
        List<List<String>> out = new ArrayList<>();
        for (String line : saved.split("\n")) {
            List<String> hub = new ArrayList<>();
            for (String address : line.split(" ")) {
                try {
                    if (validate(address).equals(address)) {
                        hub.add(address);
                    }
                } catch (IllegalArgumentException e) {
                    // A saved address must still pass the allow list.
                }
            }
            if (!hub.isEmpty()) {
                out.add(hub);
            }
        }
        return out;
    }

    public static String encodeHubs(List<List<String>> hubs) {
        List<String> lines = new ArrayList<>();
        for (List<String> hub : hubs) {
            lines.add(String.join(" ", hub));
        }
        return String.join("\n", lines);
    }

    /** The new hub goes first. It replaces each saved hub that has one of its addresses. */
    public static List<List<String>> adding(List<String> hub, List<List<String>> hubs) {
        List<List<String>> out = new ArrayList<>();
        out.add(hub);
        for (List<String> other : hubs) {
            if (Collections.disjoint(other, hub)) {
                out.add(other);
            }
        }
        return out;
    }

    /**
     * The saved hubs plus the hubs of a hubs.txt file in a local build. A line is read like typed addresses; a
     * line with a refused address is left out. Null when the file has no permitted line.
     */
    public static List<List<String>> preset(String file, List<List<String>> saved) {
        List<List<String>> added = new ArrayList<>();
        for (String line : file.split("\\R")) {
            try {
                added.add(parseList(line));
            } catch (IllegalArgumentException e) {
                // An empty line, or an address that is not permitted.
            }
        }
        if (added.isEmpty()) {
            return null;
        }
        List<List<String>> out = saved;
        for (int i = added.size() - 1; i >= 0; i--) {
            out = adding(added.get(i), out);
        }
        return out;
    }

    /** One address that answered, and the node name it gave. */
    public static final class Answer {
        public final String address;
        public final String node;
        public final long millis;

        public Answer(String address, String node, long millis) {
            this.address = address;
            this.node = node;
            this.millis = millis;
        }
    }

    /**
     * The address to use, or null. A switch loads the page again, so {@code current} stays while it answers as the
     * same hub. Else the fastest answer from the expected node. With no node known yet, the first address's answer
     * decides, else the fastest's: an address that answers as another node is never used. The same rule as
     * RoutePick.swift and HubRoute.choose in app-ios.
     */
    public static Answer choose(List<Answer> answers, String first, String expected, String current) {
        String want = expected;
        if (want == null) {
            Answer decides = null;
            for (Answer a : answers) {
                if (a.address.equals(first)) {
                    decides = a;
                    break;
                }
                if (decides == null || a.millis < decides.millis) {
                    decides = a;
                }
            }
            if (decides == null) {
                return null;
            }
            want = decides.node;
        }
        Answer best = null;
        for (Answer a : answers) {
            if (a.node.equals(want) && a.address.equals(current)) {
                return a;
            }
            if (a.node.equals(want) && (best == null || a.millis < best.millis)) {
                best = a;
            }
        }
        return best;
    }

    /** The first page of a hub: the CLI view (sessions and terminals), not the hub's home page. */
    public static final String START = "/workspace";

    /** The same page on another address of the hub, else its first page. */
    public static String moved(String page, String from, String to) {
        if (page != null && page.startsWith("http") && decide(page, from) == Link.INSIDE) {
            Matcher part = ORIGIN_PART.matcher(page);
            if (part.find()) {
                String rest = page.substring(part.end());
                return to + (rest.startsWith("/") ? rest : "/" + rest);
            }
        }
        return to + START;
    }

    /** Loopback, Tailscale CGNAT (100.64.0.0/10), Tailscale IPv6 (fd7a:115c:a1e0::/48) and *.ts.net. */
    static boolean hostAllowed(String rawHost) {
        String host = rawHost.replace("[", "").replace("]", "").toLowerCase(Locale.ROOT);
        Matcher v4 = IPV4.matcher(host);
        if (v4.matches()) {
            int[] b = new int[4];
            for (int i = 0; i < 4; i++) {
                String octet = v4.group(i + 1);
                b[i] = Integer.parseInt(octet);
                // A leading zero is refused: a web view reads "064" as octal 52, which is another host.
                if (b[i] > 255 || (octet.length() > 1 && octet.startsWith("0"))) {
                    return false;
                }
            }
            return b[0] == 127 || (b[0] == 100 && (b[1] & 0xC0) == 64);
        }
        if (host.contains(":")) {
            // Only IPv6 literal characters, so getByName never asks DNS.
            if (!host.matches("[0-9a-f:.]+")) {
                return false;
            }
            byte[] a;
            try {
                a = InetAddress.getByName(host).getAddress();
            } catch (UnknownHostException e) {
                return false;
            }
            if (a.length != 16) {
                return false;
            }
            boolean loopback = a[15] == 1;
            for (int i = 0; i < 15; i++) {
                loopback &= a[i] == 0;
            }
            int[] tailscale = {0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0};
            boolean tailnet = true;
            for (int i = 0; i < tailscale.length; i++) {
                tailnet &= (a[i] & 0xff) == tailscale[i];
            }
            return loopback || tailnet;
        }
        while (host.endsWith(".")) {
            host = host.substring(0, host.length() - 1);
        }
        return host.matches("[a-z0-9.-]+") && host.length() > ".ts.net".length() && host.endsWith(".ts.net")
                && !host.startsWith(".") && !host.contains("..");
    }

    /** The short form that web views use: lower case, and "::" for the first longest run of two or more zero groups. */
    private static String canonicalIpv6(String host) {
        byte[] a;
        try {
            a = InetAddress.getByName(host.replace("[", "").replace("]", "")).getAddress();
        } catch (UnknownHostException e) {
            throw new IllegalArgumentException("Not a valid URL.");
        }
        int[] group = new int[8];
        for (int i = 0; i < 8; i++) {
            group[i] = ((a[2 * i] & 0xff) << 8) | (a[2 * i + 1] & 0xff);
        }
        int start = -1;
        int length = 1;
        for (int i = 0; i < 8; i++) {
            int end = i;
            while (end < 8 && group[end] == 0) {
                end++;
            }
            if (end - i > length) {
                start = i;
                length = end - i;
            }
        }
        StringBuilder out = new StringBuilder();
        for (int i = 0; i < 8; i++) {
            if (i == start) {
                out.append("::");
                i += length - 1;
                continue;
            }
            if (out.length() > 0 && out.charAt(out.length() - 1) != ':') {
                out.append(':');
            }
            out.append(Integer.toHexString(group[i]));
        }
        return out.toString();
    }

    /**
     * True for a full page that must not load. Android does not ask shouldOverrideUrlLoading about a form that
     * uses POST, so the app also checks each page request.
     */
    public static boolean blocksPage(String url, String hub, boolean mainFrame) {
        return mainFrame && decide(url, hub) != Link.INSIDE;
    }

    /** What the web view does with a link. {@code hub} is an origin from {@link #validate}. */
    public static Link decide(String url, String hub) {
        int colon = url.indexOf(':');
        String scheme = colon < 0 ? "" : url.substring(0, colon).toLowerCase(Locale.ROOT);
        switch (scheme) {
            case "http":
            case "https":
                try {
                    return validate(url).equals(hub) ? Link.INSIDE : Link.EXTERNAL;
                } catch (IllegalArgumentException e) {
                    return Link.EXTERNAL;
                }
            case "about":
                return Link.INSIDE;
            case "mailto":
            case "tel":
                return Link.EXTERNAL;
            default:
                return Link.BLOCK;
        }
    }
}
