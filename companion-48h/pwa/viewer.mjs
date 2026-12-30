/* 全屏只移动现有节点。草稿、审批状态和视频流始终各有一份。 */
export function initViewer({ stage, input, pad, approvals, toast, capabilities, onClosePanel }) {
  const byId = id => document.getElementById(id);
  const dialog = byId('stageViewer');
  const bar = byId('viewerTools');
  const panel = byId('viewerPanel');
  const openButton = byId('btnFullscreen');
  const exitButton = byId('btnExitViewer');
  const home = stage.parentNode;
  const tabs = [[byId('viewerInput'), input], [byId('viewerPad'), pad], [byId('viewerApprovals'), approvals]];
  const expanded = () => dialog.open || document.fullscreenElement === stage;
  let current = null;
  let generation = 0;
  // 窄屏或系统大字会让工具条折行。面板从实际工具条下沿开始，避免盖住退出按钮。
  const measure = () => stage.style.setProperty('--viewer-head', (bar.offsetHeight + 12) + 'px');
  const observer = typeof ResizeObserver === 'function' ? new ResizeObserver(measure) : null;

  function hidePanel() {
    if (!current) return false;
    const { marker, content, button } = current;
    current = null;
    marker.replaceWith(content);
    button.setAttribute('aria-expanded', 'false');
    panel.hidden = true;
    stage.classList.remove('has-panel');
    onClosePanel();
    if (expanded()) button.focus({ preventScroll: true });
    return true;
  }
  function showPanel(button, content) {
    if (!expanded() || button.hidden || current?.button === button) return;
    hidePanel();
    const marker = document.createComment('viewer');
    content.replaceWith(marker);
    panel.append(content);
    panel.hidden = false;
    panel.scrollTop = 0;
    stage.classList.add('has-panel');
    current = { marker, content, button };
    button.setAttribute('aria-expanded', 'true');
    panel.focus({ preventScroll: true });
  }
  function refresh() {
    const { canType, enablePad, count } = capabilities();
    byId('viewerInput').hidden = !canType;
    byId('viewerPad').hidden = !canType || !enablePad;
    byId('viewerApprovals').hidden = !count;
    byId('viewerApprovals').textContent = '审批 ' + count;
    if (current?.button.hidden) hidePanel();
  }
  function sync() {
    const active = expanded();
    bar.hidden = !active;
    document.documentElement.classList.toggle('viewing', active);
    if (active) {
      refresh();
      measure();
      observer?.observe(bar);
      stage.append(toast);
      exitButton.focus({ preventScroll: true });
    } else {
      observer?.disconnect();
      stage.style.removeProperty('--viewer-head');
      hidePanel();
      if (toast.parentNode === stage) document.body.append(toast);
      if (stage.parentNode === dialog) home.prepend(stage);
      if (openButton.offsetWidth) openButton.focus({ preventScroll: true });
    }
  }
  function close() {
    generation++;
    if (document.fullscreenElement === stage) document.exitFullscreen().catch(() => {});
    if (dialog.open) dialog.close();
    if (bar.hidden && stage.parentNode !== dialog) return;
    sync();
  }
  function back() {
    if (!expanded()) return false;
    if (!hidePanel()) close();
    return true;
  }
  openButton.addEventListener('click', async () => {
    if (expanded() || !byId('stageEmpty').hidden) return;
    const request = ++generation;
    if (stage.requestFullscreen && document.fullscreenEnabled) {
      try {
        await stage.requestFullscreen();
        if (request !== generation) close();
        return;
      } catch { /* WKWebView 等环境使用应用内全屏。 */ }
    }
    if (request !== generation || !byId('stageEmpty').hidden || dialog.open) return;
    dialog.showModal();
    dialog.append(stage);
    sync();
  });
  for (const [button, content] of tabs) {
    button.addEventListener('click', () => {
      if (current?.button === button) hidePanel();
      else showPanel(button, content);
    });
  }
  exitButton.addEventListener('click', close);
  dialog.addEventListener('cancel', ev => { ev.preventDefault(); back(); });
  document.addEventListener('fullscreenchange', sync);
  return { back, close, refresh, revealApproval: () => showPanel(byId('viewerApprovals'), approvals) };
}
