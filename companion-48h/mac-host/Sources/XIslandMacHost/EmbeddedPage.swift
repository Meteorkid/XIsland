import Foundation

/// Minimal smoke-test page served at GET /. It is NOT the companion PWA
/// (that lives in ../pwa); it exists so the Mac side can be verified from
/// any browser with zero build steps: list windows, tap one, see frames,
/// send text. The token is read from the page URL (?token=...) and passed
/// to the WebSocket, mirroring how the PWA pairs.
enum EmbeddedPage {
    static let html = """
    <!doctype html>
    <html lang="zh"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>XIsland Mac Host — smoke test</title>
    <style>
      body{font-family:-apple-system,sans-serif;margin:16px;background:#111;color:#eee}
      button,input{font-size:16px;padding:8px;margin:4px 0}
      #windows button{display:block;width:100%;text-align:left}
      img{max-width:100%;background:#000}
      #status{color:#9c9;white-space:pre-wrap}
    </style></head><body>
    <h3>XIsland Mac Host smoke test</h3>
    <div id="status">connecting…</div>
    <button id="refresh">刷新窗口列表</button>
    <div id="windows"></div>
    <img id="frame" alt="">
    <div>
      <input id="text" placeholder="要注入 Mac 的文字" style="width:70%">
      <button id="send">发送</button>
      <label><input type="checkbox" id="submit"> 发送后回车</label>
    </div>
    <script>
    const token = new URLSearchParams(location.search).get('token') || '';
    const statusEl = document.getElementById('status');
    const img = document.getElementById('frame');
    let lastURL = null;
    const ws = new WebSocket(`ws://${location.host}/ws?token=${encodeURIComponent(token)}`);
    ws.binaryType = 'arraybuffer';
    ws.onopen = () => { statusEl.textContent = 'connected'; listWindows(); };
    ws.onclose = () => { statusEl.textContent = 'disconnected (check token / host log)'; };
    ws.onmessage = (ev) => {
      if (typeof ev.data === 'string') {
        const msg = JSON.parse(ev.data);
        if (msg.type === 'windows') renderWindows(msg.windows);
        else if (msg.type === 'error') statusEl.textContent = 'error: ' + msg.message;
        else if (msg.type === 'hello') statusEl.textContent =
          'connected · screenRecording=' + msg.permissions.screenRecording +
          ' accessibility=' + msg.permissions.accessibility;
        return;
      }
      const buf = new Uint8Array(ev.data);
      if (buf[0] !== 0x58 || buf[1] !== 0x49) return; // "XI"
      const headerLen = (buf[3] << 8) | buf[4];
      const header = JSON.parse(new TextDecoder().decode(buf.slice(5, 5 + headerLen)));
      const jpeg = buf.slice(5 + headerLen);
      const url = URL.createObjectURL(new Blob([jpeg], {type: 'image/jpeg'}));
      img.src = url;
      if (lastURL) URL.revokeObjectURL(lastURL);
      lastURL = url;
      ws.send(JSON.stringify({type: 'ack', seq: header.seq}));
    };
    function listWindows(){ ws.send(JSON.stringify({type: 'listWindows'})); }
    function renderWindows(windows){
      const box = document.getElementById('windows');
      box.innerHTML = '';
      windows.forEach(w => {
        const b = document.createElement('button');
        b.textContent = `${w.appName} — ${w.title || '(无标题)'} (${Math.round(w.width)}×${Math.round(w.height)})`;
        b.onclick = () => ws.send(JSON.stringify(
          {type: 'startCapture', windowID: w.id, maxWidth: 1280, fps: 15}));
        box.appendChild(b);
      });
      if (!windows.length) box.textContent = '没有可捕获窗口（检查 Mac 屏幕录制权限）';
    }
    document.getElementById('refresh').onclick = listWindows;
    document.getElementById('send').onclick = () => {
      ws.send(JSON.stringify({type: 'injectText',
        text: document.getElementById('text').value,
        submit: document.getElementById('submit').checked}));
    };
    </script></body></html>
    """
}
