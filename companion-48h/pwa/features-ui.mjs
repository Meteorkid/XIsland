/* XIsland PWA v2.2 功能 UI：语音口述草稿、截图附件、任务关注与
分类推送、设备管理。DOM 由本模块注入既有卡片（index.html 不加
结构），纯逻辑在 features-v22.mjs，协议见
../docs/bridge-protocol-v2.md §十。 */
import {
DictationDraft, appendDictationDraft, DICTATION_UNSUPPORTED_HINT,
validateAttachmentMeta, buildAttachmentMessages,
ATTACHMENT_MAX_BYTES,
makeFollow, pruneFollows, upsertFollow, evaluateFollowPush,
FOLLOW_CATEGORIES, FOLLOW_CATEGORY_LABELS,
normalizeDeviceList, DEVICE_STATUS_LABELS,
} from './features-v22.mjs';

const LS_FOLLOWS = 'xisland-pwa-follows-v2';
const LS_FOLLOW_PREFS = 'xisland-pwa-follow-prefs-v1';
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function el(tag, className, text) {
const node = document.createElement(tag);
if (className) node.className = className;
if (text!== undefined) node.textContent = text;
return node;
}
function button(label, className = 'btn btn-ghost btn-small') {
const b = el('button', className, label);
b.type = 'button';
return b;
}
function loadJson(key, fallback) {
try {
const raw = localStorage.getItem(key);
return raw? JSON.parse(raw): fallback;
} catch { return fallback;}
}
function saveJson(key, value) {
try { localStorage.setItem(key, JSON.stringify(value));} catch { /* 私密模式 */}
}

/**
* ctx: { S, els, toast, addMessage, uid, sendControl, sendControlLarge,
* hasScope, describeScopes, upsertStatus, renderStatuses}
* sendControlLarge 绕过状态通道 8KB 上限直发 control 信封（附件分片）。
*/
export function initCompanionFeatures(ctx) {
const { S, els, toast, addMessage} = ctx;
// 旧版关注记录没有设备归属，不能自动发给任意下一台 Mac。
let follows = [];
let followScope = '';
let prefs = loadJson(LS_FOLLOW_PREFS, { muted: false, mutedCategories: []});
if (!prefs || typeof prefs!== 'object') prefs = { muted: false, mutedCategories: []};
let devices = [];
let pendingAttachment = null; // {name,mime,bytes,previewUrl}
let sendingAttachment = false;
let cancelAttachment = false;
let lastDeviceFetchAt = 0;
let revokeArm = '';

/* ---------- DOM 注入：口述 + 附件工具行 ---------- */
const tools = el('div', 'composer-tools');
const btnDictate = button('语音口述');
btnDictate.id = 'btnDictate';
btnDictate.setAttribute('aria-pressed', 'false');
const btnPick = button('选图');
const btnPhoto = button('拍照');
const fileInput = document.createElement('input');
fileInput.type = 'file';
fileInput.accept = 'image/png,image/jpeg,image/webp,image/gif,image/heic,image/heif';
fileInput.hidden = true;
tools.append(btnDictate, btnPick, btnPhoto, fileInput);
const dictationHint = el('p', 'fine-print');
dictationHint.id = 'dictationHint';
dictationHint.setAttribute('role', 'status');

const attachBox = el('div', 'attachment-box');
attachBox.hidden = true;
const attachPreview = document.createElement('img');
attachPreview.alt = '待发送图片预览';
const attachMeta = el('div', 'attachment-meta');
const attachName = el('strong');
const attachSize = el('span', 'device-scopes');
const deliveryLabel = el('label', 'field');
deliveryLabel.appendChild(el('span', '', '投递到 Mac 会话'));
const deliverySelect = document.createElement('select');
for (const [value, label] of [['paste', '粘贴图片'], ['path', '注入文件路径']]) {
const opt = document.createElement('option');
opt.value = value; opt.textContent = label;
deliverySelect.appendChild(opt);
}
deliveryLabel.appendChild(deliverySelect);
const attachActions = el('div', 'pair-actions');
const btnSendAttach = button('发送图片', 'btn btn-primary btn-small');
const btnCancelAttach = button('取消');
attachActions.append(btnSendAttach, btnCancelAttach);
const attachProgress = el('p', 'fine-print');
attachProgress.setAttribute('role', 'status');
attachMeta.append(attachName, attachSize, deliveryLabel, attachActions, attachProgress);
attachBox.append(attachPreview, attachMeta);
els.composer.insertAdjacentElement('afterend', attachBox);
els.composer.insertAdjacentElement('afterend', dictationHint);
els.composer.insertAdjacentElement('afterend', tools);

/* ---------- DOM 注入：关注推送设置 ---------- */
const followBox = el('div', 'follow-prefs');
const muteRow = el('label', 'check-row');
const muteCheck = document.createElement('input');
muteCheck.type = 'checkbox';
muteCheck.checked = Boolean(prefs.muted);
muteRow.append(muteCheck, el('span', '', '推送静音（只更新列表，不震动不弹）'));
const catsRow = el('div', 'follow-cats');
const catChecks = {};
for (const category of FOLLOW_CATEGORIES) {
const row = el('label', 'check-row');
const check = document.createElement('input');
check.type = 'checkbox';
check.checked =!(prefs.mutedCategories || []).includes(category);
catChecks[category] = check;
row.append(check, el('span', '', FOLLOW_CATEGORY_LABELS[category]));
catsRow.appendChild(row);
}
const followHint = el('p', 'fine-print',
'点状态项旁的「关注」，该窗口/会话的补充、审批、完成事件才会推送；关注 24 小时后过期。');
followBox.append(muteRow, catsRow, followHint);
els.statusList.insertAdjacentElement('afterend', followBox);

/* ---------- DOM 注入：设备管理卡（归属设置页） ---------- */
const deviceCard = el('section', 'glass card');
deviceCard.id = 'deviceCard';
deviceCard.dataset.page = 'settings';
deviceCard.setAttribute('aria-label', '设备管理');
const deviceHead = el('div', 'card-head');
deviceHead.appendChild(el('h2', '', '已配对设备'));
const btnRefreshDevices = button('刷新');
deviceHead.appendChild(btnRefreshDevices);
const deviceList = el('ul', 'status-list');
deviceList.appendChild(el('li', 'empty-note',
'连接后点刷新，查看这台 Mac 配对过的设备与权限。'));
const deviceNote = el('p', 'fine-print',
'列表只显示名称、指纹短码与权限，不含令牌。手机只能撤销本机；撤销其它设备请在 Mac 上操作。');
deviceCard.append(deviceHead, deviceList, deviceNote);
const pairCard = document.getElementById('pairCard');
const composerCard = els.composer.closest('section') || els.composer.parentElement;
(pairCard || composerCard).insertAdjacentElement('afterend', deviceCard);

/* ---------- 语音口述：只进草稿，审后发送 ---------- */
const dictation = new DictationDraft({
onDraft: (text) => {
els.textInput.value = appendDictationDraft(els.textInput.value, text);
els.textInput.focus();
},
onInterim: (text) => {
if (text) dictationHint.textContent = '正在听：' + text;
},
onState: (state, hint) => {
btnDictate.setAttribute('aria-pressed', String(state === 'listening'));
btnDictate.textContent = state === 'listening'? '停止口述': '语音口述';
dictationHint.textContent = hint || '';
if (state === 'error' || state === 'unsupported') toast(hint, 4500);
},
});
if (!dictation.supported) {
btnDictate.disabled = true;
btnDictate.textContent = '语音口述（不支持）';
dictationHint.textContent = DICTATION_UNSUPPORTED_HINT;
}
btnDictate.addEventListener('click', () => {
if (dictation.listening) dictation.stop();
else dictation.start();
});

/* ---------- 截图附件 ---------- */
function clearAttachment() {
if (pendingAttachment && pendingAttachment.previewUrl) {
URL.revokeObjectURL(pendingAttachment.previewUrl);
}
pendingAttachment = null;
attachBox.hidden = true;
attachProgress.textContent = '';
fileInput.value = '';
}
async function prepareImage(file) {
let blob = file;
let mime = (file.type || '').toLowerCase();
// 大图先在手机端缩到 2560px JPEG，省流量也避开 8MB 上限；
// 截图小图保持原格式原字节，文字更清楚。
try {
if (typeof createImageBitmap === 'function') {
const bitmap = await createImageBitmap(file);
const maxDim = Math.max(bitmap.width, bitmap.height);
if (maxDim > 2560 || file.size > ATTACHMENT_MAX_BYTES) {
const scale = Math.min(1, 2560 / maxDim);
const canvas = document.createElement('canvas');
canvas.width = Math.round(bitmap.width * scale);
canvas.height = Math.round(bitmap.height * scale);
canvas.getContext('2d').drawImage(bitmap, 0, 0, canvas.width, canvas.height);
blob = await new Promise((resolve) => canvas.toBlob(resolve, 'image/jpeg', 0.85));
if (blob) mime = 'image/jpeg';
else blob = file;
}
if (bitmap.close) bitmap.close();
}
} catch { /* HEIC 等解不了的格式：原图直发，Mac 侧再判 */}
const bytes = new Uint8Array(await blob.arrayBuffer());
return { name: file.name || 'screenshot', mime, bytes};
}
async function onFileChosen() {
const file = fileInput.files && fileInput.files[0];
if (!file) return;
if (!ctx.hasScope('inject')) {
toast('这次配对没有「注入」权限（当前：' + ctx.describeScopes()
+ '），图片发不出去', 4500);
fileInput.value = '';
return;
}
try {
const connection = S.connection;
const prepared = await prepareImage(file);
if (connection !== S.connection) return;
const verdict = validateAttachmentMeta({
name: prepared.name, mime: prepared.mime, totalBytes: prepared.bytes.length,
});
if (!verdict.ok) { toast(verdict.message, 4500); fileInput.value = ''; return;}
clearAttachment();
pendingAttachment = {
...prepared,
previewUrl: URL.createObjectURL(new Blob([prepared.bytes], { type: prepared.mime})),
};
attachPreview.src = pendingAttachment.previewUrl;
attachName.textContent = prepared.name;
attachSize.textContent = Math.max(1, Math.round(prepared.bytes.length / 1024))
+ ' KB · ' + verdict.count + ' 片';
attachBox.hidden = false;
attachProgress.textContent = '确认后点「发送图片」；输入框里的文字会作说明一起发。';
} catch {
toast('图片读不出来，换一张试试', 4000);
}
}
btnPick.addEventListener('click', () => {
fileInput.removeAttribute('capture');
fileInput.click();
});
btnPhoto.addEventListener('click', () => {
fileInput.setAttribute('capture', 'environment');
fileInput.click();
});
fileInput.addEventListener('change', onFileChosen);
btnCancelAttach.addEventListener('click', () => {
if (sendingAttachment) { cancelAttachment = true; return;}
clearAttachment();
});
btnSendAttach.addEventListener('click', async () => {
if (!pendingAttachment || sendingAttachment) return;
if (S.mode === 'demo') {
toast('演示模式：图片不会发到任何地方', 4000);
return;
}
if (!ctx.hasScope('inject')) {
toast('这次配对没有「注入」权限，图片发不出去', 4500);
return;
}
const caption = els.textInput.value.trim();
const attachmentId = ctx.uid('att');
let messages;
try {
messages = buildAttachmentMessages({
attachmentId,
name: pendingAttachment.name,
mime: pendingAttachment.mime,
bytes: pendingAttachment.bytes,
delivery: deliverySelect.value,
caption: caption || undefined,
sessionId: S.activeSessionId || undefined,
});
} catch (err) {
toast(err.message || '图片不合规', 4500);
return;
}
const connection = S.connection;
sendingAttachment = true;
cancelAttachment = false;
btnSendAttach.disabled = true;
try {
if (!ctx.sendControlLarge('attachment-begin', messages.begin)) {
throw new Error('还没连上，先配对连接');
}
for (let i = 0; i < messages.chunks.length; i += 1) {
if (cancelAttachment) {
ctx.sendControlLarge('attachment-cancel', { attachmentId});
attachProgress.textContent = '已取消发送。';
return;
}
if (!ctx.sendControlLarge('attachment-chunk', messages.chunks[i])) {
throw new Error('发送中断：连接断了');
}
attachProgress.textContent = '发送中 ' + (i + 1) + '/' + messages.chunks.length + ' 片…';
// 轻微让步，避免一口气灌满信令房间的速率桶
if (i % 8 === 7) {
  await sleep(30);
  if (connection !== S.connection) return;
}
}
if (!ctx.sendControlLarge('attachment-complete', messages.complete)) {
throw new Error('发送中断：连接断了');
}
attachProgress.textContent = '已发完，等 Mac 确认落盘…';
addMessage('me', '（图片）' + pendingAttachment.name
+ (caption? '：' + caption: ''));
if (caption) els.textInput.value = '';
} catch (err) {
toast(err.message || '图片没发出去', 4500);
attachProgress.textContent = '发送失败，可重试。';
} finally {
sendingAttachment = false;
refreshGates();
}
});

/* ---------- 任务关注 ---------- */
function saveFollows() {
  follows = pruneFollows(follows);
  if (followScope && els.inRemember.checked) saveJson(LS_FOLLOWS, { scope: followScope, items: follows });
}
function restoreFollows() {
  if (!S.pairingId || !S.server) return;
  const scope = JSON.stringify([new URL(S.server).origin, S.pairingId]);
  if (followScope === scope) return;
  const saved = els.inRemember.checked ? loadJson(LS_FOLLOWS, null) : null;
  followScope = scope;
  follows = saved?.scope === scope ? pruneFollows(saved.items) : [];
}
function sendFollow(follow) {
  // 直接发标准 control，重连时即使还没有活跃会话也保留被关注的目标。
  ctx.sendControlLarge('follow-task', {
    ...(follow.windowID != null ? { windowID: follow.windowID } : {}),
    ...(follow.sessionId ? { sessionId: follow.sessionId } : {}),
    title: follow.title, categories: follow.categories,
  });
}
function selectedCategories() {
return FOLLOW_CATEGORIES.filter((c) => catChecks[c].checked);
}
function syncPrefs(send = true) {
prefs = {
muted: muteCheck.checked,
mutedCategories: FOLLOW_CATEGORIES.filter((c) =>!catChecks[c].checked),
};
saveJson(LS_FOLLOW_PREFS, prefs);
if (send && S.mode!== 'demo' && ctx.hasScope('view')) {
ctx.sendControl('set-follow-prefs', prefs);
}
}
muteCheck.addEventListener('change', () => syncPrefs());
for (const check of Object.values(catChecks)) {
check.addEventListener('change', () => syncPrefs());
}
function isFollowed(item) {
return pruneFollows(follows).some((f) =>
(item.windowID!= null && String(f.windowID) === String(item.windowID))
|| (item.sessionId && f.sessionId === item.sessionId));
}
function toggleFollow(item) {
if (isFollowed(item)) {
follows = follows.filter((f) =>!(
(item.windowID!= null && String(f.windowID) === String(item.windowID))
|| (item.sessionId && f.sessionId === item.sessionId)));
saveFollows();
if (S.mode!== 'demo') {
ctx.sendControlLarge('unfollow-task', {
...(item.windowID!= null? { windowID: item.windowID}: {}),
...(item.sessionId? { sessionId: item.sessionId}: {}),
});
}
toast('已取消关注「' + item.title + '」');
} else {
const follow = makeFollow({
windowID: item.windowID!= null? item.windowID: undefined,
sessionId: item.sessionId || undefined,
title: item.title,
categories: selectedCategories(),
});
follows = upsertFollow(follows, follow);
saveFollows();
if (S.mode!== 'demo') {
if (!ctx.hasScope('view')) {
toast('这次配对没有「查看」权限，关注推送发不出去', 4500);
} else {
sendFollow(follow);
}
}
toast('已关注「' + item.title + '」，24 小时内推送'
+ follow.categories.map((c) => FOLLOW_CATEGORY_LABELS[c]).join('/'));
}
ctx.renderStatuses();
}
function decorateStatuses(items) {
const rows = els.statusList.children;
items.forEach((item, index) => {
const li = rows[index];
if (!li || li.querySelector('.btn-follow')) return;
if (item.windowID == null &&!item.sessionId) return;
const followed = isFollowed(item);
const b = button(followed? '已关注': '关注',
'btn btn-ghost btn-small btn-follow');
b.setAttribute('aria-pressed', String(followed));
b.addEventListener('click', () => toggleFollow(item));
li.appendChild(b);
});
}
function resendFollowState() {
if (S.mode === 'demo' ||!ctx.hasScope('view')) return;
restoreFollows();
for (const follow of pruneFollows(follows)) sendFollow(follow);
ctx.sendControl('set-follow-prefs', prefs);
}

/* ---------- 设备管理 ---------- */
function scopeLabel(scopes) {
const labels = { view: '查看', approve: '审批', inject: '注入'};
return scopes.length? scopes.map((s) => labels[s] || s).join(' / '): '无权限';
}
function renderDevices() {
deviceList.innerHTML = '';
if (!devices.length) {
deviceList.appendChild(el('li', 'empty-note',
S.mode === 'demo'? '演示模式没有真实设备。': '还没有拿到设备列表，点刷新试试。'));
return;
}
for (const device of devices) {
const li = el('li', 'status-item');
const body = el('div', 'status-body');
body.appendChild(el('div', 'status-title',
device.name + (device.isCurrent? '（本机）': '')));
const detail = [
DEVICE_STATUS_LABELS[device.status] || device.status,
scopeLabel(device.guestScopes),
device.fingerprintShort? '指纹 ' + device.fingerprintShort + '…': '',
device.lastSeenAt? '最近在线 ' + String(device.lastSeenAt).slice(0, 16).replace('T', ' '): '',
].filter(Boolean).join(' · ');
body.appendChild(el('div', 'status-detail', detail));
li.appendChild(body);
if (device.isCurrent && device.status === 'redeemed') {
const armed = revokeArm === device.pairingId;
const b = button(armed? '再点一次撤销本机': '撤销本机',
'btn btn-danger-ghost btn-small');
b.disabled =!ctx.hasScope('inject');
b.title = b.disabled? '需要注入权限才能自助撤销': '';
b.addEventListener('click', () => {
if (!armed) {
revokeArm = device.pairingId;
renderDevices();
setTimeout(() => { revokeArm = ''; renderDevices();}, 5000);
return;
}
revokeArm = '';
if (ctx.sendControl('revokeDevice', { pairingId: device.pairingId})) {
toast('正在撤销本机配对…');
} else {
toast('还没连上，撤销没发出去', 4000);
}
});
li.appendChild(b);
}
deviceList.appendChild(li);
}
}
function refreshDevices(force = false) {
if (S.mode === 'demo') { devices = []; renderDevices(); return;}
const now = Date.now();
if (!force && now - lastDeviceFetchAt < 10000) return;
lastDeviceFetchAt = now;
if (!ctx.hasScope('view')) return;
ctx.sendControl('listDevices', {});
}
btnRefreshDevices.addEventListener('click', () => refreshDevices(true));

/* ---------- 消息路由 ---------- */
function handleMessage(msg) {
const kind = String((msg && (msg.kind || msg.type)) || '').toLowerCase();
if (kind === 'task-event') {
const category = msg.category;
const verdict = evaluateFollowPush(follows, prefs, {
category, windowID: msg.windowID, sessionId: msg.sessionId,
});
ctx.upsertStatus({
id: 'task-' + (msg.windowID!= null? msg.windowID: msg.sessionId || 'event'),
windowID: msg.windowID, sessionId: msg.sessionId,
requestId: msg.requestId, source: msg.source || msg.agent, project: msg.project || msg.projectName,
title: msg.title || '任务更新', detail: msg.detail || '',
state: msg.state || (category === 'completion'? 'completed'
: category === 'approval'? 'approval': 'running'),
});
ctx.renderStatuses();
if (verdict.deliver) {
const label = FOLLOW_CATEGORY_LABELS[category] || category;
toast('' + (msg.title || '任务更新')
+ (msg.detail? '：' + msg.detail: ''), 4500);
addMessage('host', '' + (msg.title || '')
+ (msg.detail? '：' + msg.detail: ''));
if (navigator.vibrate) navigator.vibrate(category === 'approval'? [80, 40, 80]: 60);
}
return true;
}
if (kind === 'follow-result') {
if (Array.isArray(msg.follows)) {
// host 侧关注为准（过期时间以它为准），本地同步一份
follows = pruneFollows(msg.follows.map((f) => ({
key: f.key, windowID: f.windowID, sessionId: f.sessionId,
title: f.title, categories: f.categories,
createdAt: f.createdAt, expiresAt: f.expiresAt,
})));
saveFollows();
ctx.renderStatuses();
}
return true;
}
if (kind === 'device-list') {
devices = normalizeDeviceList(msg);
renderDevices();
if (msg.revokedPairingId) {
toast('本机配对已撤销，连接即将断开；在 Mac 上重新生成配对码再扫', 5000);
}
return true;
}
if (kind === 'attachment-result') {
if (msg.ok && msg.phase === 'stored') {
attachProgress.textContent = 'Mac 已收到（'
+ (msg.delivery === 'path'? '路径已注入会话': '图片已粘贴到会话')
+ '，文件 ' + (msg.fileName || '') + '）。';
toast('图片已送到 Mac 会话');
clearAttachment();
} else if (!msg.ok) {
attachProgress.textContent = 'Mac 拒绝了这张图：'
+ (msg.message || msg.code || '未知原因');
toast('图片被 Mac 拒绝：' + (msg.message || msg.code || ''), 4500);
}
return true;
}
if (kind === 'error' && /^(device_|follow_)/.test(String(msg.code || ''))) {
toast('Mac 提示：' + (msg.message || msg.code), 4500);
return true;
}
return false;
}

function refreshGates() {
const canInject = ctx.hasScope('inject') || S.mode === 'demo';
btnPick.disabled =!canInject;
btnPhoto.disabled =!canInject;
btnSendAttach.disabled =!canInject || sendingAttachment;
renderDevices();
}

renderDevices();
return {
handleMessage,
decorateStatuses,
refreshGates,
onDisconnected() {
followScope = '';
follows = [];
dictation.cancel();
clearAttachment();
devices = [];
revokeArm = '';
lastDeviceFetchAt = 0;
renderDevices();
},
onConnected() {
resendFollowState();
refreshDevices();
refreshGates();
},
};
}
