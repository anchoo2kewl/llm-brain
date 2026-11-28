package app.llmbrain.hub.mobile;

import java.net.InetAddress;
import java.net.URI;
import java.net.URISyntaxException;
import java.net.UnknownHostException;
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
