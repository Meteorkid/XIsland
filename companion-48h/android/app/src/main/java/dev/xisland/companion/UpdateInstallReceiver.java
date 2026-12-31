package dev.xisland.companion;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInstaller;

/**
 * 接收 PackageInstaller 会话提交结果：
 * - STATUS_PENDING_USER_ACTION：拉起系统确认框（ColorOS 等 ROM 常会进入此分支）；
 * - STATUS_SUCCESS / STATUS_FAILURE*：回调 AndroidUpdater 更新界面提示。
 */
public class UpdateInstallReceiver extends BroadcastReceiver {

    static final String ACTION_INSTALL_RESULT = "dev.xisland.companion.ACTION_INSTALL_RESULT";

    @Override
    public void onReceive(Context context, Intent intent) {
        if (intent == null || !ACTION_INSTALL_RESULT.equals(intent.getAction())) return;
        int status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
        String msg = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE);

        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            @SuppressWarnings("deprecation")
            Intent confirm = intent.getParcelableExtra(Intent.EXTRA_INTENT);
            if (confirm != null) {
                confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                try {
                    context.startActivity(confirm);
                } catch (Exception e) {
                    AndroidUpdater.onInstallCallback(PackageInstaller.STATUS_FAILURE, "无法打开系统安装确认界面");
                    return;
                }
            }
            AndroidUpdater.onInstallCallback(status, "请在系统弹窗确认更新");
            return;
        }
        AndroidUpdater.onInstallCallback(status, msg == null ? "" : msg);
    }
}
