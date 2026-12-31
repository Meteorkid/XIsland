package dev.xisland.companion;

import android.Manifest;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.speech.RecognizerIntent;
import android.util.Log;
import android.view.Gravity;
import android.view.WindowManager;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.ConsoleMessage;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;

import androidx.activity.ComponentActivity;
import androidx.core.graphics.Insets;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;
import androidx.activity.result.ActivityResultLauncher;
import androidx.core.content.ContextCompat;
import androidx.core.util.Consumer;
import androidx.webkit.WebViewAssetLoader;
import androidx.webkit.WebViewClientCompat;
import androidx.window.java.layout.WindowInfoTrackerCallbackAdapter;
import androidx.window.layout.DisplayFeature;
import androidx.window.layout.FoldingFeature;
import androidx.window.layout.WindowInfoTracker;
import androidx.window.layout.WindowLayoutInfo;

import com.journeyapps.barcodescanner.ScanContract;
import com.journeyapps.barcodescanner.ScanOptions;

import org.json.JSONObject;

import java.util.ArrayList;

/**
 * 安卓壳：WebView 装本地 PWA（同一份 ../pwa 代码），外壳只补原生能力。
 *
 * 设计取舍：
 * - 资产走 WebViewAssetLoader 的 https://appassets.androidplatform.net，
 *   这样是安全上下文，WebCrypto 与 Service Worker 都能用，不用 file:// 的兼容性坑。
 * - 不做沉浸式（edge-to-edge），WebView 落在系统安全区内，
 *   刘海与手势条由系统让位，页面里的 env(safe-area-inset-*) 为 0 也不会顶到状态栏。
 * - 局域网信令是 ws:// 明文，manifest 里开了 cleartext，仅此一项放宽。
 */
public class MainActivity extends ComponentActivity {

    static final int REQ_FILE = 4101;
    static final int REQ_MIC_PERM = 4103;
    static final int REQ_CAM_PERM = 4105;
    private static final String TAG = "XIslandShell";
    static final String ASSET_ORIGIN = "appassets.androidplatform.net";

    private WebView web;
    private FrameLayout root;
    private View splash;
    private NativeBridge bridge;
    private AndroidUpdater updater;
    private ValueCallback<Uri[]> fileCallback;
    private boolean pendingSpeech = false;
    private String speechID;
    private int speechRequest = 5000;
    private boolean pendingScan = false;
    private boolean pageReady = false;
    private JSONObject pendingNotifyTap = null;
    private JSONObject lastInsetsPayload = null;
    private String lastInsetsKey = "";
    private JSONObject lastFoldPayload = null;
    private String lastFoldKey = "";
    private WindowInfoTrackerCallbackAdapter windowTracker;
    private final Consumer<WindowLayoutInfo> foldListener = this::onWindowLayoutInfo;
    private ActivityResultLauncher<ScanOptions> scanLauncher;

    /** 前台判定：壳自己决定要不要弹系统通知，页面只报事件。 */
    static volatile boolean foreground = false;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        web = new WebView(this);
        // 冷启动到首帧之间 WebView 默认刷白，垫一层纸色，避免闪白
        web.setBackgroundColor(getResources().getColor(R.color.paper, getTheme()));
        // 容器里先放 WebView，再压一层同色启动遮罩；页面 ready 后摘掉，避免几秒白屏
        root = new FrameLayout(this);
        root.setBackgroundColor(getResources().getColor(R.color.paper, getTheme()));
        root.addView(web, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        splash = buildSplash();
        root.addView(splash, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        setContentView(root);

        // Android 15 (targetSdk 35) 默认强制 edge-to-edge，低版本也要兼容：
        // 用 WindowInsets 给 root 显式加纸色安全区 padding，确保竖屏/横屏/刘海/手势条都不重叠；
        // 同时把原始 dp 高度下发给页面供自检面板展示，appliedByNative=true 时页面侧 CSS 补 0 避免双倍留白。
        ViewCompat.setOnApplyWindowInsetsListener(root, (v, windowInsets) -> {
            Insets bars = windowInsets.getInsets(
                    WindowInsetsCompat.Type.systemBars() | WindowInsetsCompat.Type.displayCutout());
            // 消费系统边距时也要让出键盘空间，避免全面屏机型把输入框盖住。
            int bottom = Math.max(bars.bottom, windowInsets.getInsets(WindowInsetsCompat.Type.ime()).bottom);
            v.setPadding(bars.left, bars.top, bars.right, bottom);
            sendInsets(bars, windowInsets.isVisible(WindowInsetsCompat.Type.ime()));
            return WindowInsetsCompat.CONSUMED;
        });
        ViewCompat.requestApplyInsets(root);

        // 启动阶段按系统深浅色同步状态栏与手势条图标，首帧后再由页面 setTheme 精确接管配色。
        boolean initialDark = (getResources().getConfiguration().uiMode
                & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
        applySystemBars(initialDark, getResources().getColor(R.color.paper, getTheme()));

        WebSettings settings = web.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setMediaPlaybackRequiresUserGesture(false);
        settings.setAllowFileAccess(false);
        settings.setAllowContentAccess(false);
        settings.setMixedContentMode(WebSettings.MIXED_CONTENT_ALWAYS_ALLOW);
        settings.setUserAgentString(settings.getUserAgentString() + " XIslandCompanion/1.0");
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.KITKAT) {
            WebView.setWebContentsDebuggingEnabled(BuildConfig.DEBUG);
        }

        final WebViewAssetLoader loader = new WebViewAssetLoader.Builder()
                .addPathHandler("/", new WebViewAssetLoader.AssetsPathHandler(this))
                .build();

        web.setWebViewClient(new WebViewClientCompat() {
            @Override
            public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                return loader.shouldInterceptRequest(request.getUrl());
            }

            @Override
            public void onPageFinished(WebView view, String url) {
                super.onPageFinished(view, url);
                hideSplash();
            }

            @Override
            public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                return openExternally(request.getUrl());
            }

            /* 调试期把加载失败原样打到 logcat，避免「白屏无线索」；
               WebViewClientCompat 把 onReceivedError 标成 final，这里只用 HTTP 错误钩子 */
            @Override
            public void onReceivedHttpError(WebView view, WebResourceRequest request,
                                            WebResourceResponse response) {
                Log.w(TAG, "http error " + response.getStatusCode());
            }
        });

        bridge = new NativeBridge(this, web);
        updater = new AndroidUpdater(this, new AndroidUpdater.Listener() {
            @Override
            public void onStateChanged(JSONObject state) {
                if (pageReady) callJs("updateState", state);
            }

            @Override
            public void onReadyNotification(String versionName) {
                if (bridge != null) bridge.notifyUpdateReady(versionName);
            }
        });
        web.addJavascriptInterface(bridge, "XIslandNative");

        web.setWebChromeClient(new WebChromeClient() {
            @Override
            public boolean onConsoleMessage(ConsoleMessage msg) {
                if (BuildConfig.DEBUG) Log.i(TAG, "console " + msg.messageLevel() + " at line " + msg.lineNumber());
                return true;
            }

            @Override
            public boolean onShowFileChooser(WebView view, ValueCallback<Uri[]> callback,
                                             FileChooserParams params) {
                if (fileCallback != null) fileCallback.onReceiveValue(null);
                fileCallback = callback;
                Intent pick = new Intent(Intent.ACTION_GET_CONTENT);
                pick.addCategory(Intent.CATEGORY_OPENABLE);
                pick.setType("*/*");
                if (params != null && params.getMode() == FileChooserParams.MODE_OPEN_MULTIPLE) {
                    pick.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
                }
                try {
                    startActivityForResult(Intent.createChooser(pick, "选择要发给 Mac 的文件"), REQ_FILE);
                    return true;
                } catch (ActivityNotFoundException e) {
                    fileCallback = null;
                    callback.onReceiveValue(null);
                    return false;
                }
            }
        });

        // 原生扫码：zxing 自带的相机界面，回来只把原始串交给页面解析
        scanLauncher = registerForActivityResult(new ScanContract(), result -> {
            String text = result == null ? null : result.getContents();
            sendScanResult(text);
        });

        web.loadUrl("https://" + ASSET_ORIGIN + "/index.html");
        windowTracker = new WindowInfoTrackerCallbackAdapter(WindowInfoTracker.getOrCreate(this));
        handleNotifyIntent(getIntent());
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        handleNotifyIntent(intent);
    }

    private void handleNotifyIntent(Intent intent) {
        if (intent == null) return;
        String category = intent.getStringExtra(NativeBridge.EXTRA_NOTIFY_CATEGORY);
        String requestId = intent.getStringExtra(NativeBridge.EXTRA_NOTIFY_REQUEST_ID);
        String sessionId = intent.getStringExtra(NativeBridge.EXTRA_NOTIFY_SESSION_ID);
        String title = intent.getStringExtra(NativeBridge.EXTRA_NOTIFY_TITLE);
        String body = intent.getStringExtra(NativeBridge.EXTRA_NOTIFY_BODY);
        if (category == null && requestId == null && title == null && body == null) return;
        JSONObject payload = new JSONObject();
        try {
            payload.put("category", category == null ? "system" : category);
            payload.put("requestId", requestId == null ? "" : requestId);
            payload.put("sessionId", sessionId == null ? "" : sessionId);
            payload.put("title", title == null ? "" : title);
            payload.put("body", body == null ? "" : body);
        } catch (Exception ignored) { }
        // 消费掉 extra，避免旋转屏幕或后台重开重复触发
        intent.removeExtra(NativeBridge.EXTRA_NOTIFY_CATEGORY);
        intent.removeExtra(NativeBridge.EXTRA_NOTIFY_REQUEST_ID);
        intent.removeExtra(NativeBridge.EXTRA_NOTIFY_SESSION_ID);
        intent.removeExtra(NativeBridge.EXTRA_NOTIFY_TITLE);
        intent.removeExtra(NativeBridge.EXTRA_NOTIFY_BODY);
        if (BuildConfig.DEBUG) Log.i(TAG, "notifyTap ready=" + pageReady);
        if (pageReady) callJs("notifyTap", payload);
        else pendingNotifyTap = payload;
    }

    void markPageReady() {
        pageReady = true;
        if (lastInsetsPayload != null) {
            callJs("insets", lastInsetsPayload);
        }
        if (lastFoldPayload != null) {
            callJs("fold", lastFoldPayload);
        }
        if (pendingNotifyTap != null) {
            JSONObject payload = pendingNotifyTap;
            pendingNotifyTap = null;
            callJs("notifyTap", payload);
        }
        if (updater != null) {
            updater.emit();
            updater.maybeAutoCheck();
        }
    }

    private void onWindowLayoutInfo(WindowLayoutInfo info) {
        FoldingFeature feature = null;
        for (DisplayFeature df : info.getDisplayFeatures()) {
            if (df instanceof FoldingFeature) {
                feature = (FoldingFeature) df;
                break;
            }
        }
        float density = getResources().getDisplayMetrics().density;
        if (density <= 0f) density = 1f;
        String posture = "flat";
        String orientation = "none";
        int hLeft = 0, hTop = 0, hRight = 0, hBottom = 0, hWidth = 0, hHeight = 0;
        if (feature != null) {
            posture = feature.getState() == FoldingFeature.State.HALF_OPENED ? "half-opened" : "flat";
            orientation = feature.getOrientation() == FoldingFeature.Orientation.VERTICAL ? "vertical" : "horizontal";
            android.graphics.Rect b = feature.getBounds();
            hLeft = Math.round(b.left / density);
            hTop = Math.round(b.top / density);
            hRight = Math.round(b.right / density);
            hBottom = Math.round(b.bottom / density);
            hWidth = Math.round(b.width() / density);
            hHeight = Math.round(b.height() / density);
        }
        boolean separating = feature != null && feature.isSeparating();
        String key = posture + "|" + separating + "|" + orientation + "|" + hLeft + "," + hTop + "," + hWidth + "," + hHeight;
        if (key.equals(lastFoldKey)) return;
        lastFoldKey = key;
        JSONObject payload = new JSONObject();
        try {
            payload.put("posture", posture);
            payload.put("orientation", orientation);
            payload.put("separating", separating);
            JSONObject hinge = new JSONObject();
            hinge.put("left", hLeft);
            hinge.put("top", hTop);
            hinge.put("right", hRight);
            hinge.put("bottom", hBottom);
            hinge.put("width", hWidth);
            hinge.put("height", hHeight);
            payload.put("hinge", hinge);
        } catch (Exception ignored) { }
        lastFoldPayload = payload;
        if (pageReady) callJs("fold", payload);
    }

    @Override
    public void onConfigurationChanged(Configuration config) {
        super.onConfigurationChanged(config);
        // 字体或外接键盘改变时复用 WebView，避免中断配对和丢弃尚未发送的草稿。
        int zoom = Math.round(config.fontScale * 100);
        if (web != null && zoom > 0 && web.getSettings().getTextZoom() != zoom) {
            web.getSettings().setTextZoom(zoom);
        }
        ViewCompat.requestApplyInsets(root);
    }

    private void sendInsets(Insets bars, boolean imeVisible) {
        float density = getResources().getDisplayMetrics().density;
        if (density <= 0f) density = 1f;
        int rawTop = Math.round(bars.top / density);
        int rawRight = Math.round(bars.right / density);
        int rawBottom = Math.round(bars.bottom / density);
        int rawLeft = Math.round(bars.left / density);
        int textZoom = web.getSettings().getTextZoom();
        String key = rawTop + "," + rawRight + "," + rawBottom + "," + rawLeft + ":" + textZoom + ":" + imeVisible;
        if (key.equals(lastInsetsKey)) return; // 避免重复 layout 刷屏占满诊断日志环缓冲
        lastInsetsKey = key;
        JSONObject payload = new JSONObject();
        try {
            // 原生 root 已应用安全区 padding，因此下发给 CSS 的补偿为 0（避免双倍留白），
            // raw* 保存真实系统栏 dp 值供自检面板查看与排查。
            payload.put("top", 0);
            payload.put("right", 0);
            payload.put("bottom", 0);
            payload.put("left", 0);
            payload.put("rawTop", rawTop);
            payload.put("rawRight", rawRight);
            payload.put("rawBottom", rawBottom);
            payload.put("rawLeft", rawLeft);
            payload.put("appliedByNative", true);
            payload.put("textZoom", textZoom);
            payload.put("imeVisible", imeVisible);
        } catch (Exception ignored) { }
        lastInsetsPayload = payload;
        if (pageReady) callJs("insets", payload);
    }

    /* ---------- 启动遮罩 ---------- */

    private View buildSplash() {
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setGravity(Gravity.CENTER);
        box.setBackgroundColor(getResources().getColor(R.color.paper, getTheme()));

        ImageView icon = new ImageView(this);
        icon.setImageResource(R.mipmap.ic_launcher);
        box.addView(icon, new LinearLayout.LayoutParams(dp(88), dp(88)));

        TextView label = new TextView(this);
        label.setText(getString(R.string.app_name));
        label.setTextSize(20f);
        label.setTextColor(getResources().getColor(R.color.ink, getTheme()));
        label.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lp.topMargin = dp(14);
        box.addView(label, lp);
        return box;
    }

    private int dp(int v) {
        return Math.round(v * getResources().getDisplayMetrics().density);
    }

    /* 页面深浅外观或底色切换时同步系统栏与容器背景，保持边缘一体化液态玻璃观感 */
    void applyTheme(boolean dark, String hexBg) {
        int color = getResources().getColor(R.color.paper, getTheme());
        if (hexBg != null && hexBg.matches("^#[0-9a-fA-F]{6}$")) {
            try { color = android.graphics.Color.parseColor(hexBg); } catch (IllegalArgumentException ignored) { }
        }
        final int finalColor = color;
        runOnUiThread(() -> {
            if (root != null) root.setBackgroundColor(finalColor);
            if (web != null) web.setBackgroundColor(finalColor);
            applySystemBars(dark, finalColor);
        });
    }

    @SuppressWarnings("deprecation")
    private void applySystemBars(boolean dark, int barColor) {
        WindowInsetsControllerCompat controller =
                WindowCompat.getInsetsController(getWindow(), getWindow().getDecorView());
        controller.setAppearanceLightStatusBars(!dark);
        controller.setAppearanceLightNavigationBars(!dark);
        if (Build.VERSION.SDK_INT < 35) {
            getWindow().setStatusBarColor(barColor);
            getWindow().setNavigationBarColor(barColor);
        }
    }

    /* 连接期间保持常亮；断开后恢复系统息屏策略 */
    void setAwake(boolean on) {
        runOnUiThread(() -> {
            if (on) getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
            else getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        });
    }

    void hideSplash() {
        runOnUiThread(() -> {
            if (splash != null && root != null) {
                root.removeView(splash);
                splash = null;
            }
        });
    }

    /* ---------- 生命周期 ---------- */

    @Override
    protected void onStart() {
        super.onStart();
        if (windowTracker != null) {
            windowTracker.addWindowLayoutInfoListener(this, ContextCompat.getMainExecutor(this), foldListener);
        }
    }

    @Override
    protected void onStop() {
        if (windowTracker != null) {
            windowTracker.removeWindowLayoutInfoListener(foldListener);
        }
        super.onStop();
    }

    @Override
    protected void onResume() {
        super.onResume();
        foreground = true;
        // 用户可能刚从系统设置开关通知/相机权限回来，刷新一次上报状态
        if (pageReady && bridge != null) bridge.refreshInfo();
        if (updater != null) updater.onResume();
    }

    void emitUpdateState() {
        if (updater != null) updater.emit();
    }

    void checkAppUpdates() {
        if (updater != null) updater.checkForUpdates(false);
    }

    void downloadAppUpdate() {
        if (updater != null) updater.downloadUpdate(false);
    }

    void installAppUpdate() {
        if (updater != null) updater.installVerifiedUpdate(false);
    }

    void setAppUpdatePrefs(JSONObject args) {
        if (updater != null) updater.setPrefs(args);
    }

    @Override
    protected void onPause() {
        foreground = false;
        super.onPause();
    }

    @Override
    protected void onDestroy() {
        bridge.onActivityDestroyed();
        if (web != null) {
            web.removeJavascriptInterface("XIslandNative");
            web.destroy();
            web = null;
        }
        super.onDestroy();
    }

    /* ---------- 返回键：先让页面处理，页面不要就退到后台 ---------- */

    @Override
    @SuppressWarnings("deprecation")
    public void onBackPressed() {
        if (web == null) {
            super.onBackPressed();
            return;
        }
        web.evaluateJavascript(
                "(window.XIslandShellNative && window.XIslandShellNative.back) ? (XIslandShellNative.back() === true) : false",
                value -> {
                    if (!"true".equals(value)) moveTaskToBack(true);
                });
    }

    /* ---------- 供 NativeBridge 调的原生能力 ---------- */

    boolean openExternally(Uri uri) {
        if (uri == null) return false;
        String host = uri.getHost();
        boolean internal = host != null && host.equalsIgnoreCase(ASSET_ORIGIN);
        if (internal) return false; // 本地资产继续在 WebView 里跑
        String scheme = uri.getScheme();
        if (!"http".equalsIgnoreCase(scheme) && !"https".equalsIgnoreCase(scheme)) return true;
        try {
            startActivity(new Intent(Intent.ACTION_VIEW, uri));
        } catch (ActivityNotFoundException ignored) {
            Toast.makeText(this, "没有能打开这个链接的应用", Toast.LENGTH_SHORT).show();
        }
        return true;
    }

    void cancelSpeech() {
        if (speechID != null && !pendingSpeech) finishActivity(speechRequest);
        pendingSpeech = false;
        speechID = null;
    }

    void startSpeech(String id) {
        speechID = id;
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            pendingSpeech = true;
            requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO}, REQ_MIC_PERM);
            return;
        }
        Intent intent = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM);
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN");
        intent.putExtra(RecognizerIntent.EXTRA_PROMPT, "说出要发给 Mac 的话");
        try {
            // 区分上轮已取消但迟到的识别回调。
            speechRequest = speechRequest >= 60000 ? 5000 : speechRequest + 1;
            startActivityForResult(intent, speechRequest);
        } catch (ActivityNotFoundException e) {
            sendSpeechResult(false, "这台设备没有语音识别服务");
        }
    }

    void startScan() {
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            pendingScan = true;
            requestPermissions(new String[]{Manifest.permission.CAMERA}, REQ_CAM_PERM);
            return;
        }
        ScanOptions options = new ScanOptions();
        options.setDesiredBarcodeFormats(ScanOptions.QR_CODE);
        options.setPrompt("对准 Mac 屏幕上的配对二维码");
        options.setBeepEnabled(false);
        options.setOrientationLocked(false);
        options.setBarcodeImageEnabled(false);
        try {
            scanLauncher.launch(options);
        } catch (ActivityNotFoundException e) {
            sendScanResult(null);
        }
    }

    private void sendScanResult(String text) {
        JSONObject payload = new JSONObject();
        try {
            payload.put("text", text == null ? "" : text);
        } catch (Exception ignored) { }
        callJs("scanResult", payload);
    }

    /** 壳 → 页面回调（统一入口，避免各处拼 JS 字符串）。 */
    void callJs(String fn, JSONObject payload) {
        if (web == null) return;
        final String script = "window.XIslandShellNative && window.XIslandShellNative." + fn
                + "(" + JSONObject.quote(payload == null ? "{}" : payload.toString()) + ");";
        web.post(() -> web.evaluateJavascript(script, null));
    }

    void sendSpeechResult(boolean ok, String text) {
        if (speechID == null) return;
        String request = speechID;
        speechID = null;
        JSONObject payload = new JSONObject();
        try {
            payload.put("id", request);
            payload.put("ok", ok);
            payload.put("text", text == null ? "" : text);
        } catch (Exception ignored) { }
        callJs("speechResult", payload);
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        if (requestCode == speechRequest) {
            if (resultCode != RESULT_OK || data == null) {
                sendSpeechResult(false, "");
                return;
            }
            ArrayList<String> results = data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS);
            String text = (results != null && !results.isEmpty()) ? results.get(0) : "";
            sendSpeechResult(text != null && !text.trim().isEmpty(), text);
            return;
        }
        if (requestCode == REQ_FILE) {
            if (fileCallback == null) return;
            Uri[] uris = null;
            if (resultCode == RESULT_OK && data != null) {
                if (data.getClipData() != null) {
                    int count = data.getClipData().getItemCount();
                    uris = new Uri[count];
                    for (int i = 0; i < count; i++) uris[i] = data.getClipData().getItemAt(i).getUri();
                } else if (data.getData() != null) {
                    uris = new Uri[]{data.getData()};
                }
            }
            fileCallback.onReceiveValue(uris);
            fileCallback = null;
            return;
        }
        super.onActivityResult(requestCode, resultCode, data);
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        if (requestCode == REQ_CAM_PERM) {
            boolean granted = grantResults.length > 0 && grantResults[0] == PackageManager.PERMISSION_GRANTED;
            if (granted && pendingScan) {
                pendingScan = false;
                startScan();
                return;
            }
            pendingScan = false;
            sendScanResult(null);
            return;
        }
        if (requestCode == REQ_MIC_PERM) {
            if (!pendingSpeech) return;
            boolean granted = grantResults.length > 0 && grantResults[0] == PackageManager.PERMISSION_GRANTED;
            if (granted && pendingSpeech) {
                pendingSpeech = false;
                startSpeech(speechID);
                return;
            }
            pendingSpeech = false;
            sendSpeechResult(false, "没有麦克风权限");
            return;
        }
        if (requestCode == NativeBridge.REQ_NOTIFY_PERM) {
            if (pageReady && bridge != null) bridge.refreshInfo();
            return;
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
    }

    WebView webView() { return web; }
}
