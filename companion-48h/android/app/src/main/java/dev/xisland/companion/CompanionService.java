package dev.xisland.companion;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.Build;
import android.os.IBinder;

/**
 * 连接保活前台服务：页面进入 live/degraded 时拉起，回到 idle 就停。
 * 不做推流（推流在页面里的 WebRTC/信令），只保证进程不被随手回收、
 * 后台也能收到 Mac 的审批提醒。通知本身写得克制，不泄露配对信息。
 */
public class CompanionService extends Service {

    static final String ACTION_START = "dev.xisland.companion.session.START";
    static final String ACTION_STOP = "dev.xisland.companion.session.STOP";
    static final int NOTICE_ID = 2401;

    static void start(Context ctx) {
        Intent intent = new Intent(ctx, CompanionService.class).setAction(ACTION_START);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) ctx.startForegroundService(intent);
        else ctx.startService(intent);
    }

    static void stop(Context ctx) {
        ctx.startService(new Intent(ctx, CompanionService.class).setAction(ACTION_STOP));
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        String action = intent == null ? ACTION_START : intent.getAction();
        if (ACTION_STOP.equals(action)) {
            stopForeground(true);
            stopSelf();
            return START_NOT_STICKY;
        }
        Notification notice = buildNotice();
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTICE_ID, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC);
        } else {
            startForeground(NOTICE_ID, notice);
        }
        return START_STICKY;
    }

    private Notification buildNotice() {
        NativeBridge.ensureChannel(this);
        Intent open = new Intent(this, MainActivity.class);
        open.setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        int flags = PendingIntent.FLAG_UPDATE_CURRENT;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) flags |= PendingIntent.FLAG_IMMUTABLE;
        PendingIntent tap = PendingIntent.getActivity(this, 0, open, flags);

        Notification.Builder builder = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                ? new Notification.Builder(this, NativeBridge.CHANNEL_ID)
                : new Notification.Builder(this);
        return builder
                .setContentTitle("XIsland 保持连接")
                .setContentText("锁屏也能收到 Mac 的审批提醒")
                .setSmallIcon(R.drawable.ic_notification)
                .setContentIntent(tap)
                .setOngoing(true)
                .setShowWhen(false)
                .build();
    }

    @Override
    public IBinder onBind(Intent intent) { return null; }

    @Override
    public void onDestroy() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) stopForeground(STOP_FOREGROUND_REMOVE);
        else stopForeground(true);
        super.onDestroy();
    }
}
