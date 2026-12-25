package au.sammykins.groundline.link;

import android.app.Activity;
import android.os.Bundle;
import android.view.Gravity;
import android.widget.TextView;

public final class Main extends Activity {
    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        TextView text = new TextView(this);
        text.setGravity(Gravity.CENTER);
        text.setTextSize(24);
        setContentView(text);
        new Thread(() -> {
            boolean works = Access.turnOn();
            runOnUiThread(() -> text.setText(works ? "Ready. Go back to the Mac." : "This didn’t work on this controller."));
        }).start();
    }
}
