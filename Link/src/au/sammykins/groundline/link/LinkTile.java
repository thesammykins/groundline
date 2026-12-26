package au.sammykins.groundline.link;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.service.quicksettings.Tile;
import android.service.quicksettings.TileService;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Turns access on and off from the pull-down panel.
 *
 * Android 11 keeps only three added tiles connected, and with more in the panel it drops the one that changed last. A tap on a dropped
 * tile waits until Android next shares out the connections. That can take seconds, or not happen until the panel is opened again. Any
 * update from a tile makes it share them out, and a tile with a tap waiting goes first. So while this one is dropped it keeps sending
 * its update.
 */
public final class LinkTile extends TileService {
    private static final long ASK_EVERY = 250, ASK_FOR = 60_000;

    private static final Handler main = new Handler(Looper.getMainLooper());
    /** One at a time, so what is shown last is what happened last. */
    private static final ExecutorService work = Executors.newSingleThreadExecutor();
    /** Android takes updates to this while the tile is dropped too. */
    private static Tile tile;
    /** When the tile was dropped with the panel open, or 0. */
    private static long dropped;

    private boolean isListening, isLate;
    private long started;

    @Override public void onStartListening() {
        // Nobody has been asking for a while, so a tap from then could still be waiting. See onClick.
        isLate = dropped != 0 && SystemClock.uptimeMillis() - dropped > ASK_FOR;
        dropped = 0;
        started = SystemClock.uptimeMillis();
        isListening = true;
        tile = getQsTile();
        work.execute(() -> show(Access.isOn()));
    }

    @Override public void onStopListening() { isListening = false; }

    @Override public void onDestroy() {
        // Android says when the panel closes, but not when it drops the tile.
        if (isListening && tile != null) {
            dropped = SystemClock.uptimeMillis();
            main.removeCallbacks(ask);
            ask.run();
        }
        super.onDestroy();
    }

    @Override public void onClick() {
        // An old tap arrives with the connection. Root shouldn't come on because the panel opened.
        if (isLate && SystemClock.uptimeMillis() - started < 100) return;
        if (isLocked()) unlockAndRun(this::flip); else flip();
    }

    private void flip() {
        Context context = getApplicationContext();
        work.execute(() -> {
            boolean on = !Access.isOn();
            show(on);
            show(Access.turn(on, context));
        });
    }

    /** Only sends a change, because each update puts the tile last in line for a connection. */
    private static void show(boolean on) {
        main.post(() -> {
            int state = on ? Tile.STATE_ACTIVE : Tile.STATE_INACTIVE;
            if (tile == null || tile.getState() == state) return;
            tile.setState(state);
            tile.updateTile();
        });
    }

    private static final Runnable ask = new Runnable() {
        @Override public void run() {
            if (dropped == 0 || SystemClock.uptimeMillis() - dropped > ASK_FOR) return;
            tile.updateTile();
            main.postDelayed(this, ASK_EVERY);
        }
    };
}
