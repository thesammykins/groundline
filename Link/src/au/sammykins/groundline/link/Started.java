package au.sammykins.groundline.link;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/** Turns access on each time the controller starts. Android only calls this once the app has been opened. */
public final class Started extends BroadcastReceiver {
    @Override public void onReceive(Context context, Intent intent) {
        if (!Intent.ACTION_BOOT_COMPLETED.equals(intent.getAction())) return;
        PendingResult result = goAsync();
        new Thread(() -> {
            try { Access.turnOn(); } finally { result.finish(); }
        }).start();
    }
}
