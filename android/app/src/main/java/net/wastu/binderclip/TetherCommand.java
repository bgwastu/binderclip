package net.wastu.binderclip;

import android.content.Context;
import android.os.Looper;
import android.os.Process;
import java.lang.reflect.Proxy;
import java.util.concurrent.Executor;

/** Standalone app_process entry point. Never accept configuration or shell input from a peer. */
public final class TetherCommand {
    private TetherCommand() {}

    public static void main(String[] args) throws Exception {
        if (Process.myUid() != 2000 || args.length != 1) System.exit(2);
        Looper.prepareMainLooper();
        Class<?> thread = Class.forName("android.app.ActivityThread");
        Object runtime = thread.getMethod("systemMain").invoke(null);
        Context system = (Context) thread.getMethod("getSystemContext").invoke(runtime);
        Context shell = system.createPackageContext("com.android.shell", 0);
        Object manager = shell.getSystemService(Context.TETHERING_SERVICE);
        if (manager == null) System.exit(3);

        // TetheringManager exists since Android 11, but its request API was hidden before API 36.
        Class<?> builder = Class.forName("android.net.TetheringManager$TetheringRequest$Builder");
        Class<?> request = Class.forName("android.net.TetheringManager$TetheringRequest");
        Class<?> callback = Class.forName("android.net.TetheringManager$StartTetheringCallback");
        Object wifi = builder.getMethod("build").invoke(builder.getConstructor(int.class).newInstance(0));
        java.lang.reflect.Method start = manager.getClass().getMethod("startTethering", request, Executor.class, callback);
        Object listener = Proxy.newProxyInstance(callback.getClassLoader(), new Class<?>[]{callback}, (p, method, a) -> {
            switch (method.getName()) {
                case "onTetheringStarted": System.exit(0); break;
                case "onTetheringFailed": System.exit(4); break;
                case "hashCode": return System.identityHashCode(p);
                case "equals": return p == a[0];
                case "toString": return "BinderClipTether";
            }
            return null;
        });
        if ("check".equals(args[0])) System.exit(0);
        if (!"start".equals(args[0]) || BuildConfig.DEBUG) System.exit(2);
        new android.os.Handler(Looper.getMainLooper()).postDelayed(() -> System.exit(5), 12000);
        start.invoke(manager, wifi, (Executor) Runnable::run, listener);
        Looper.loop();
    }
}
