package net.wastu.binderclip;

import android.content.Context;
import android.os.Looper;
import android.os.Process;

/** Standalone app_process entry point. Never accept configuration or shell input from a peer. */
public final class TetherCommand {
    private TetherCommand() {}

    public static void main(String[] args) throws Exception {
        if (Process.myUid() != 1000 || args.length != 1) System.exit(2);
        if (!"profile".equals(args[0]) || BuildConfig.DEBUG) System.exit(2);
        Looper.prepareMainLooper();
        Class<?> thread = Class.forName("android.app.ActivityThread");
        Object runtime = thread.getMethod("systemMain").invoke(null);
        Context system = (Context) thread.getMethod("getSystemContext").invoke(runtime);
        Object wifi = system.getSystemService(Context.WIFI_SERVICE);
        Object config = wifi.getClass().getMethod("getSoftApConfiguration").invoke(wifi);
        String name = (String) config.getClass().getMethod("getSsid").invoke(config);
        String password = (String) config.getClass().getMethod("getPassphrase").invoke(config);
        if (name == null || name.isEmpty() || password == null || password.length() < 8) System.exit(6);
        java.util.Base64.Encoder encoder = java.util.Base64.getEncoder();
        System.out.print(encoder.encodeToString(name.getBytes(java.nio.charset.StandardCharsets.UTF_8))
                + ":" + encoder.encodeToString(password.getBytes(java.nio.charset.StandardCharsets.UTF_8)));
        System.out.flush();
    }
}
