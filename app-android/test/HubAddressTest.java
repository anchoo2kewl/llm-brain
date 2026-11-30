import app.llmbrain.hub.mobile.HubAddress;
import app.llmbrain.hub.mobile.HubAddress.Answer;
import app.llmbrain.hub.mobile.HubAddress.Link;

import java.util.Arrays;
import java.util.Collections;
import java.util.List;

/** The same cases as the AllowList tests in app-mac and the link tests in app-ios. Run app-android/test.sh. */
public final class HubAddressTest {
    private static int failures = 0;

    private static void expect(boolean ok, String what) {
        if (!ok) {
            failures++;
            System.out.println("FAIL: " + what);
        }
    }

    private static final String ONE = "http://100.64.0.1:8787";
    private static final String TWO = "http://100.64.0.2:8787";
    private static final String THREE = "https://hub.tail1234.ts.net";

    private static boolean refusesList(String typed) {
        try {
            HubAddress.parseList(typed);
            return false;
        } catch (IllegalArgumentException e) {
            return true;
        }
    }

    private static void hubLists() {
        expect(HubAddress.parseList(ONE + ", " + THREE + "\n" + ONE + "/").equals(Arrays.asList(ONE, THREE)),
                "several addresses, no copies");
        expect(refusesList(ONE + " http://192.168.1.5"), "one refused address refuses the entry");
        expect(refusesList("  "), "an empty entry");
        List<List<String>> saved = HubAddress.adding(Arrays.asList(ONE), HubAddress.decodeHubs(""));
        saved = HubAddress.adding(Arrays.asList(TWO), saved);
        saved = HubAddress.adding(Arrays.asList(ONE, THREE), saved);
        expect(saved.equals(Arrays.asList(Arrays.asList(ONE, THREE), Arrays.asList(TWO))),
                "newest first; a hub replaces one that shares an address");
        expect(HubAddress.decodeHubs(HubAddress.encodeHubs(saved)).equals(saved), "save and load");
        expect(HubAddress.decodeHubs(ONE + "\n" + TWO).equals(Arrays.asList(Arrays.asList(ONE), Arrays.asList(TWO))),
                "a list saved by the first version still loads");
        expect(HubAddress.decodeHubs("http://example.com\nnot a url\n" + ONE + " http://192.168.1.5\n")
                .equals(Arrays.asList(Arrays.asList(ONE))), "a saved address must still pass the allow list");
    }

    private static void presets() {
        List<List<String>> saved = Arrays.asList(Arrays.asList(THREE), Arrays.asList("http://100.64.0.9:8787"));
        expect(HubAddress.preset(ONE + "/ " + THREE + "\r\n\n" + TWO + "\r\n", saved).equals(Arrays.asList(
                Arrays.asList(ONE, THREE), Arrays.asList(TWO), Arrays.asList("http://100.64.0.9:8787"))),
                "preset hubs go first and replace saved ones that share an address");
        expect(HubAddress.preset("http://192.168.1.5\n", saved) == null, "a preset must pass the allow list");
    }

    private static String chosen(List<Answer> answers, String expected, String current) {
        Answer got = HubAddress.choose(answers, ONE, expected, current);
        return got == null ? "" : got.address;
    }

    private static void routes() {
        Answer slow = new Answer(ONE, "studio", 500);
        Answer fast = new Answer(THREE, "studio", 100);
        Answer impostor = new Answer(TWO, "laptop", 10);
        expect(chosen(Arrays.asList(slow, fast, impostor), null, null).equals(THREE), "fastest of the same hub");
        expect(chosen(Arrays.asList(fast, impostor), null, null).equals(TWO),
                "with no node known and the first address down, the fastest decides, as on the Mac");
        expect(chosen(Arrays.asList(slow, fast), "studio", ONE).equals(ONE), "keep an address that answers");
        expect(chosen(Arrays.asList(fast, impostor), "studio", ONE).equals(THREE), "move when it fails");
        expect(chosen(Arrays.asList(impostor), "studio", ONE).isEmpty(), "never another hub");
        expect(chosen(Arrays.asList(impostor), "studio", TWO).isEmpty(), "not even when it is in use");
        expect(chosen(Arrays.asList(slow, impostor), null, TWO).equals(ONE),
                "with no node known, the first address decides, also against the one in use");
        expect(chosen(Collections.<Answer>emptyList(), null, null).isEmpty(), "no answer");
        expect(HubAddress.moved(ONE + "/terminals/3?q=a%20b#end", ONE, THREE).equals(THREE + "/terminals/3?q=a%20b#end"),
                "same page on the new address");
        expect(HubAddress.moved(null, ONE, THREE).equals(THREE + HubAddress.START), "no page yet");
        expect(HubAddress.moved("about:blank", ONE, THREE).equals(THREE + HubAddress.START), "blank page");
        expect(HubAddress.moved(ONE, ONE, THREE).equals(THREE + "/"), "no path");
        expect(HubAddress.moved("https://evil.example/x", ONE, THREE).equals(THREE + HubAddress.START), "an outside page");
    }

    public static void main(String[] args) {
        String[][] allowed = {
            {"http://127.0.0.1:8787", "http://127.0.0.1:8787"},
            {"http://127.0.0.1:8787/some/path?x=1#f", "http://127.0.0.1:8787"},
            {"https://hub.tail1234.ts.net", "https://hub.tail1234.ts.net"},
            {"https://hub.tail1234.ts.net:443/", "https://hub.tail1234.ts.net"},
            {"http://Mac.Tail1234.TS.NET:8787/", "http://mac.tail1234.ts.net:8787"},
            {"http://100.64.0.1:8787", "http://100.64.0.1:8787"},
            {"http://100.127.255.254:8787", "http://100.127.255.254:8787"},
            {"http://[::1]:8787", "http://[::1]:8787"},
            {"http://[fd7a:115c:a1e0::1]:8787", "http://[fd7a:115c:a1e0::1]:8787"},
            {"http://[0:0:0:0:0:0:0:1]:8787", "http://[::1]:8787"},
            {"http://[FD7A:115C:A1E0:0::1]:8787", "http://[fd7a:115c:a1e0::1]:8787"},
            // The longest run of zero groups is the one that becomes "::".
            {"http://[fd7a:115c:a1e0:0:1:0:0:1]", "http://[fd7a:115c:a1e0:0:1::1]"},
        };
        for (String[] c : allowed) {
            try {
                String got = HubAddress.validate(c[0]);
                expect(got.equals(c[1]), c[0] + " gave " + got);
            } catch (IllegalArgumentException e) {
                expect(false, c[0] + " was refused: " + e.getMessage());
            }
        }
        String[] refused = {"http://example.com", "http://192.168.1.10:8787", "http://10.0.0.5", "http://100.63.255.255",
            "http://100.128.0.1", "http://127.0.0.1.evil.com", "http://evil.com/.ts.net", "http://evilts.net",
            "http://ts.net", "http://.ts.net", "http://foo.ts.net.evil.com", "http://localhost:8787",
            "http://[2001:db8::1]", "http://user:pw@127.0.0.1:8787", "http://127.0.0.1@evil.com",
            "ftp://127.0.0.1", "file:///etc/passwd", "127.0.0.1:8787", "http://100.64.0.1:70000",
            "http://100.64.0.1\\@evil.com", "",
            "http://100.064.0.1", "http://100.077.0.1", "http://127.010.0.1", "http://0127.0.0.1"};
        for (String bad : refused) {
            try {
                expect(false, bad + " was allowed as " + HubAddress.validate(bad));
            } catch (IllegalArgumentException e) {
                // refused, as it must be
            }
        }
        String hub = "http://100.64.0.1:8787";
        Object[][] links = {
            {"http://100.64.0.1:8787/", Link.INSIDE},
            {"http://100.64.0.1:8787/search?q=a|b {c}", Link.INSIDE},
            {"about:blank", Link.INSIDE},
            {"http://100.64.0.1:8788/", Link.EXTERNAL},
            {"https://100.64.0.1:8787/", Link.EXTERNAL},
            {"http://100.64.0.2:8787/", Link.EXTERNAL},
            {"https://github.com/anchoo2kewl/llm-brain", Link.EXTERNAL},
            {"http://100.64.0.1:8787@evil.example/", Link.EXTERNAL},
            {"mailto:someone@example.com", Link.EXTERNAL},
            {"file:///etc/passwd", Link.BLOCK},
            {"javascript:alert(1)", Link.BLOCK},
            {"data:text/html,x", Link.BLOCK},
            {"intent://scan#Intent;end", Link.BLOCK},
        };
        for (Object[] c : links) {
            Link got = HubAddress.decide((String) c[0], hub);
            expect(got == c[1], c[0] + " should be " + c[1] + ", was " + got);
        }
        expect(HubAddress.blocksPage("https://evil.example/post", hub, true), "an outside page from a POST form");
        expect(!HubAddress.blocksPage(hub + "/chats/new", hub, true), "a hub page");
        expect(!HubAddress.blocksPage("about:blank", hub, true), "a blank page");
        expect(!HubAddress.blocksPage("https://evil.example/pixel", hub, false), "only full pages are checked here");
        hubLists();
        presets();
        routes();
        if (failures > 0) {
            System.exit(1);
        }
        System.out.println("app-android tests: ok");
    }
}
