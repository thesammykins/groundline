package au.sammykins.groundline.link;

import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.net.Uri;
import android.os.Bundle;
import android.provider.Settings;
import android.view.Gravity;
import android.view.View;
import android.widget.ImageButton;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

/** Whether access is on, the settings pages that matter, and the commands to copy. */
public final class Main extends Activity {
    private static final int BACK = 0xFF0B0D0C, TEXT = 0xFFF3F3F3, QUIET = 0xFFB9B9B9, LIT = 0xFFF2F2F2, UNLIT = 0xFF3A3B3A, PILL = 0xFF2B2D2C;

    private ImageButton power;
    private TextView state, meaning;
    private boolean isOn;

    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        power = new ImageButton(this);
        power.setImageResource(R.drawable.hill);
        power.setScaleType(ImageView.ScaleType.FIT_CENTER);
        power.setPadding(dp(25), dp(25), dp(25), dp(25));
        power.setContentDescription("Access");
        power.setOnClickListener(view -> turn(!isOn));
        state = text(23, TEXT);
        meaning = text(13, QUIET);

        LinearLayout left = new LinearLayout(this);
        left.setOrientation(LinearLayout.VERTICAL);
        left.addView(power, new LinearLayout.LayoutParams(dp(92), dp(92)));
        left.addView(state, under(12));
        left.addView(meaning, under(6));

        LinearLayout right = new LinearLayout(this);
        right.setOrientation(LinearLayout.VERTICAL);
        right.addView(page("About phone", new Intent(Settings.ACTION_DEVICE_INFO_SETTINGS)));
        // Developer options left open behind another app keeps nearly two of the controller's processor cores busy.
        right.addView(page("Developer options", new Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NO_HISTORY)));
        // The way to uninstall this. The RC 2's own Settings has no list of apps.
        right.addView(page("App info", new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", getPackageName(), null))));
        right.addView(command("Computer", "adb -d shell"));
        right.addView(command("OpenKatmai", "sh /sdcard/Download/restart.sh"));

        LinearLayout all = new LinearLayout(this);
        all.setGravity(Gravity.CENTER_VERTICAL);
        all.setPadding(dp(36), 0, dp(36), dp(24));
        all.setBackgroundColor(BACK);
        all.addView(left, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 5));
        LinearLayout.LayoutParams rest = new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 7);
        rest.leftMargin = dp(28);
        all.addView(right, rest);
        setContentView(all);
    }

    @Override protected void onResume() {
        super.onResume();
        // Opening it is all a new controller needs. After that it stays how the pilot left it.
        if (Access.isNew(this)) turn(true);
        else new Thread(() -> { boolean on = Access.isOn(); runOnUiThread(() -> show(on)); }).start();
    }

    private void turn(boolean on) {
        show(on);
        power.setEnabled(false);
        new Thread(() -> {
            boolean is = Access.turn(on, this);
            runOnUiThread(() -> {
                power.setEnabled(true);
                show(is);
                if (is != on) meaning.setText("This didn’t work on this controller.");
            });
        }).start();
    }

    private void show(boolean on) {
        isOn = on;
        power.setBackground(pressable(on ? LIT : UNLIT, 46));
        power.setImageTintList(ColorStateList.valueOf(on ? BACK : 0xFFC9C9C9));
        power.setStateDescription(on ? "On" : "Off");
        state.setText(on ? "On" : "Off");
        meaning.setText(on ? "Any computer you plug in can change this RC 2." : "Groundline can’t add missions.");
    }

    /** A row that opens one of Android's settings pages. */
    private View page(String name, Intent page) {
        LinearLayout row = row(name, 0);
        ImageView next = new ImageView(this);
        next.setImageResource(R.drawable.next);
        row.addView(next);
        row.setBackground(new RippleDrawable(ColorStateList.valueOf(0x33FFFFFF), null, new ColorDrawable(Color.WHITE)));
        row.setOnClickListener(view -> startActivity(page));
        return row;
    }

    /** A row with a command and a button that copies it. */
    private View command(String where, String command) {
        LinearLayout row = row(where, 92);
        TextView code = text(12, TEXT);
        code.setTypeface(Typeface.MONOSPACE);
        code.setText(command);
        row.addView(code, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
        TextView copy = text(13, TEXT);
        copy.setText("Copy");
        copy.setContentDescription("Copy " + command);
        copy.setGravity(Gravity.CENTER);
        copy.setMinWidth(dp(72));
        copy.setPadding(dp(14), dp(7), dp(14), dp(7));
        copy.setBackground(pressable(PILL, 99));
        copy.setOnClickListener(view -> {
            getSystemService(ClipboardManager.class).setPrimaryClip(ClipData.newPlainText(where, command));
            copy.setText("Copied");
            copy.postDelayed(() -> copy.setText("Copy"), 1500);
        });
        row.addView(copy);
        return row;
    }

    /** A row that starts with a name, as wide as given or as the space left. */
    private LinearLayout row(String name, int width) {
        LinearLayout row = new LinearLayout(this);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setMinimumHeight(dp(48));
        TextView label = text(14.5f, width == 0 ? TEXT : QUIET);
        label.setText(name);
        row.addView(label, new LinearLayout.LayoutParams(dp(width), LinearLayout.LayoutParams.WRAP_CONTENT, width == 0 ? 1 : 0));
        return row;
    }

    private TextView text(float size, int colour) {
        TextView text = new TextView(this);
        text.setTextSize(size);
        text.setTextColor(colour);
        return text;
    }

    private Drawable pressable(int colour, int radius) {
        GradientDrawable shape = new GradientDrawable();
        shape.setColor(colour);
        shape.setCornerRadius(dp(radius));
        return new RippleDrawable(ColorStateList.valueOf(Color.argb(60, 128, 128, 128)), shape, null);
    }

    private LinearLayout.LayoutParams under(int gap) {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        params.topMargin = dp(gap);
        return params;
    }

    private int dp(float size) { return Math.round(size * getResources().getDisplayMetrics().density); }
}
