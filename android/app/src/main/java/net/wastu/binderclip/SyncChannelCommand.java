package net.wastu.binderclip;

import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.os.IBinder;
import android.os.Process;

/** Applies the requested default only to this build's own ongoing sync channel. */
public final class SyncChannelCommand {
    private SyncChannelCommand() {}

    public static void main(String[] args) throws Exception {
        if (BuildConfig.DEBUG || Process.myUid() != 1000 || args.length != 1) System.exit(2);
        int uid = Integer.parseInt(args[0]);
        String pkg = BuildConfig.APPLICATION_ID;
        IBinder binder = (IBinder) Class.forName("android.os.ServiceManager")
                .getMethod("getService", String.class).invoke(null, "notification");
        Class<?> api = Class.forName("android.app.INotificationManager");
        Object manager = Class.forName("android.app.INotificationManager$Stub")
                .getMethod("asInterface", IBinder.class).invoke(null, binder);
        NotificationChannel channel = (NotificationChannel) api.getMethod("getNotificationChannelForPackage",
                String.class, int.class, String.class, String.class, boolean.class)
                .invoke(manager, pkg, uid, "binderclip_sync", null, false);
        if (channel == null) System.exit(3);
        if (channel.getImportance() != NotificationManager.IMPORTANCE_LOW || channel.hasUserSetImportance()
                || (int) NotificationChannel.class.getMethod("getUserLockedFields").invoke(channel) != 0) return;
        channel.setImportance(NotificationManager.IMPORTANCE_NONE);
        api.getMethod("updateNotificationChannelForPackage", String.class, int.class, NotificationChannel.class)
                .invoke(manager, pkg, uid, channel);
    }
}
