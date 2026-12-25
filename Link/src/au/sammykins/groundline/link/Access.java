package au.sammykins.groundline.link;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;

/**
 * Makes DJI's own USB debugging answer, as root and to any computer, until the controller restarts. See docs/RC2-ROOT.md.
 *
 * Nothing is written to storage. The property is held in memory, so a restart without this app puts everything back.
 */
final class Access {
    private static final String COUNT = "ro.boot.dbg_cnt";

    /** Whether it worked. */
    static boolean turnOn() {
        // Android lets a property that starts with "ro." be set only once.
        if (!isSet()) run("setprop", COUNT, "1");
        if (!isSet()) return false;
        // adbd decides whether to ask for a key as it starts. USB drops for about a second.
        run("setprop", "ctl.restart", "adbd");
        return true;
    }

    private static boolean isSet() {
        try { return Integer.parseInt(run("getprop", COUNT)) >= 1; } catch (NumberFormatException e) { return false; }
    }

    /** The first line a command prints, or nothing. */
    private static String run(String... command) {
        try {
            Process process = new ProcessBuilder(command).redirectErrorStream(true).start();
            try (BufferedReader printed = new BufferedReader(new InputStreamReader(process.getInputStream()))) {
                String line = printed.readLine();
                process.waitFor();
                return line == null ? "" : line.trim();
            }
        } catch (IOException e) {
            return "";
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return "";
        }
    }
}
