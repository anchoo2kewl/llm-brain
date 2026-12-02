package app.llmbrain.hub.mobile

import java.util.Locale

/**
 * Frame times and scroll latency for More > Scroll speed, as the iPhone app's ScrollMeter (TerminalWire.swift).
 * All times are in seconds. No Android: test.sh tests it.
 */
internal class ScrollMeter {
    val frames = ArrayList<Double>()
    val latencies = ArrayList<Double>()

    fun frame(interval: Double) {
        add(interval, frames)
    }

    fun latency(seconds: Double) {
        add(seconds, latencies)
    }

    private fun add(value: Double, list: ArrayList<Double>) {
        list.add(value)
        if (list.size > LIMIT) {
            list.subList(0, list.size - LIMIT).clear()
        }
    }

    /** Frames that took longer than 1.5 frames of the screen's rate. */
    fun late(frameRate: Double): Int {
        return frames.count { it > 1.5 / frameRate }
    }

    /** One line: "frame p50 8.3 ms p95 9.1 ms p99 12.0 ms, 2 late of 240 · latency p50 41.0 ms p95 80.0 ms". */
    fun summary(frameRate: Double): String {
        val frame = "frame p50 ${ms(percentile(frames, 0.5))} p95 ${ms(percentile(frames, 0.95))} " +
            "p99 ${ms(percentile(frames, 0.99))}, ${late(frameRate)} late of ${frames.size}"
        val latency = "latency p50 ${ms(percentile(latencies, 0.5))} p95 ${ms(percentile(latencies, 0.95))}"
        return "$frame · $latency"
    }

    companion object {
        /** Kept small: the meter runs only while the person looks at it. */
        const val LIMIT = 600

        /** The value below which `part` (0..1) of the samples fall, null without samples. */
        fun percentile(samples: List<Double>, part: Double): Double? {
            if (samples.isEmpty()) {
                return null
            }
            val sorted = samples.sorted()
            return sorted[minOf(sorted.size - 1, Math.round((sorted.size - 1) * part).toInt())]
        }

        private fun ms(v: Double?): String {
            return if (v == null) "-" else String.format(Locale.ROOT, "%.1f ms", v * 1000)
        }
    }
}
