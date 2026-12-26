package au.sammykins.groundline.link;

import android.Manifest;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.os.SystemClock;
import android.provider.Settings;
import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;

/**
 * Makes DJI's own USB debugging answer, as root and to any computer. See docs/RC2-ROOT.md.
 *
 * `isOn` and `turn` wait for the controller, so call them off the main thread.
 */
final class Access {
    private static final String COUNT = "ro.boot.dbg_cnt", OFFERED = "sys.usb.config";

    /** Whether any computer that is plugged in gets root. Waits for a change under way, because adbd stops and starts during one. */
    static synchronized boolean isOn() { return isUnlocked() && get("init.svc.adbd").equals("running"); }

    /** Whether the pilot has never turned it on or off here. */
    static boolean isNew(Context context) { return !choice(context).contains("on"); }

    /** Whether it should come on when the controller starts. The controller itself forgets. */
    static boolean isWanted(Context context) { return choice(context).getBoolean("on", true); }

    /** Turns it on or off, and gives whether it now is. USB drops for about a second. */
    static synchronized boolean turn(boolean on, Context context) {
        choice(context).edit().putBoolean("on", on).commit();
        // Android makes this app's shared folder here, which is how Groundline knows it is installed.
        context.getExternalFilesDir(null);
        if (isOn() == on) return on;
        // Android lets a property that starts with "ro." be set only once, and keeps it until the controller restarts.
        if (on && !isUnlocked()) run("setprop", COUNT, "1");
        if (on && !isUnlocked()) return false;

        boolean isAllowed = context.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED;
        boolean isDebuggingOn = Settings.Global.getInt(context.getContentResolver(), Settings.Global.ADB_ENABLED, 0) == 1;
        if (isAllowed && isDebuggingOn != on) {
            // Android then starts or stops adbd, and keeps it that way when USB changes.
            Settings.Global.putInt(context.getContentResolver(), Settings.Global.ADB_ENABLED, on ? 1 : 0);
        } else if (on && get(OFFERED).contains("adb")) {
            // adbd decides whether to ask for a key as it starts.
            run("setprop", "ctl.restart", "adbd");
        } else {
            offer(on ? "mtp,bulk,adb" : "mtp");
        }
        // USB resets as this changes, and adbd can start for a few milliseconds, stop for half a second, then start for good.
        int held = 0;
        for (int i = 0; i < 60 && held < 5; i++) {
            SystemClock.sleep(100);
            held = isOn() == on ? held + 1 : 0;
        }
        return held == 5 ? on : !on;
    }

    /** Changes what the controller offers over USB. Only "none" stops adbd, so it goes first. */
    private static void offer(String functions) {
        run("setprop", OFFERED, "none");
        for (int i = 0; i < 30 && !get("sys.usb.state").equals("none"); i++) SystemClock.sleep(100);
        run("setprop", OFFERED, functions);
    }

    private static SharedPreferences choice(Context context) { return context.getSharedPreferences("access", Context.MODE_PRIVATE); }

    private static boolean isUnlocked() {
        try { return Integer.parseInt(get(COUNT)) >= 1; } catch (NumberFormatException e) { return false; }
    }

    private static String get(String property) { return run("getprop", property); }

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
