package app.llmbrain.hub.mobile;

import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.Proxy;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;

/** Asks each address of a hub, at the same time, which node it is. Do not call it on the main thread. */
final class HubProbe {
    private static final int TIMEOUT_MILLIS = 4000;
    private static final int MAX_REPLY = 256 * 1024;

    private HubProbe() {}

    static List<HubAddress.Answer> ask(List<String> addresses) {
        List<Callable<HubAddress.Answer>> calls = new ArrayList<>();
        for (String address : addresses) {
            calls.add(() -> one(address));
        }
        List<HubAddress.Answer> out = new ArrayList<>();
        ExecutorService pool = Executors.newFixedThreadPool(calls.size());
        try {
            // The limit also ends a slow name lookup, which the connection timeouts do not cover.
            for (Future<HubAddress.Answer> done : pool.invokeAll(calls, TIMEOUT_MILLIS + 1000, TimeUnit.MILLISECONDS)) {
                if (!done.isCancelled()) {
                    try {
                        out.add(done.get());
                    } catch (ExecutionException e) {
                        // This address does not answer.
                    }
                }
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        } finally {
            pool.shutdownNow();
        }
        return out;
    }

    private static HubAddress.Answer one(String address) throws IOException, JSONException {
        long start = System.nanoTime();
        HttpURLConnection call =
                (HttpURLConnection) new URL(address + "/api/cluster/nodes").openConnection(Proxy.NO_PROXY);
        try {
            call.setConnectTimeout(TIMEOUT_MILLIS);
            call.setReadTimeout(TIMEOUT_MILLIS);
            // A redirect must not send the question to another host.
            call.setInstanceFollowRedirects(false);
            call.setUseCaches(false);
            call.setRequestProperty("Accept", "application/json");
            if (call.getResponseCode() != 200) {
                throw new IOException("HTTP " + call.getResponseCode());
            }
            ByteArrayOutputStream body = new ByteArrayOutputStream();
            try (InputStream in = call.getInputStream()) {
                byte[] part = new byte[8192];
                for (int n = in.read(part); n >= 0; n = in.read(part)) {
                    body.write(part, 0, n);
                    if (body.size() > MAX_REPLY) {
                        throw new IOException("The reply is too large.");
                    }
                }
            }
            Object name = new JSONObject(new String(body.toByteArray(), StandardCharsets.UTF_8))
                    .getJSONObject("self").opt("node");
            // getString would turn a JSON null into the text "null".
            if (!(name instanceof String) || ((String) name).isEmpty()) {
                throw new IOException("No node name.");
            }
            return new HubAddress.Answer(address, (String) name, (System.nanoTime() - start) / 1_000_000);
        } finally {
            call.disconnect();
        }
    }
}
