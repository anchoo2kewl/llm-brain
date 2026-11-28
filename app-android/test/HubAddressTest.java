import app.llmbrain.hub.mobile.HubAddress;
import app.llmbrain.hub.mobile.HubAddress.Link;

/** The same cases as the AllowList tests in app-mac and the link tests in app-ios. Run app-android/test.sh. */
public final class HubAddressTest {
    private static int failures = 0;

    private static void expect(boolean ok, String what) {
        if (!ok) {
            failures++;
            System.out.println("FAIL: " + what);
        }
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
        expect(!HubAddress.blocksPage("https://evil.example/pixel", hub, false), "only full pages are checked here");
        if (failures > 0) {
            System.exit(1);
        }
        System.out.println("app-android tests: ok");
    }
}
