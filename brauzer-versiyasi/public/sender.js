// Mac tərəfi: ekranı götürür və hər planşet üçün ayrıca WebRTC bağlantısı açır.
const $ = (id) => document.getElementById(id);
const peers = new Map();     // planşetin id-si -> RTCPeerConnection
const waiting = new Set();   // qoşulub ekranı gözləyən planşetlər
let stream = null;

// hint 'motion' axıcılığı, 'detail' yazının aydınlığını üstün tutur.
const MODES = {
  fast: { width: 1280, height: 800, bitrate: 4_000_000, hint: 'motion', keep: 'maintain-framerate' },
  balanced: { width: 1920, height: 1200, bitrate: 8_000_000, hint: 'motion', keep: 'maintain-framerate' },
  sharp: { width: 2560, height: 1600, bitrate: 12_000_000, hint: 'detail', keep: 'maintain-resolution' },
};
const mode = () => MODES[$('mode').value];
const limits = () => ({ frameRate: { ideal: 30, max: 30 }, width: { max: mode().width }, height: { max: mode().height } });

// H.264-ü cihazların çoxu ayrıca çiplə açır, ona görə onu siyahıda önə keçiririk.
function preferH264(pc) {
  const codecs = RTCRtpReceiver.getCapabilities('video')?.codecs ?? [];
  const isH264 = (c) => c.mimeType.toLowerCase() === 'video/h264';
  if (codecs.some(isH264)) {
    pc.getTransceivers()[0].setCodecPreferences([...codecs.filter(isH264), ...codecs.filter((c) => !isH264(c))]);
  }
}

const info = await (await fetch('/api/info')).json();
$('pin').textContent = info.pin;
$('urls').textContent = info.ips.map((ip) => `http://${ip}:${info.port}`).join('\n') || 'Wi-Fi tapılmadı';
$('urls').style.whiteSpace = 'pre-line';

// Siqnallar növbə ilə gedir: təklif həmişə ünvanlardan (candidate) əvvəl çatmalıdır.
let queue = Promise.resolve();
const signal = (to, data) => (queue = queue.then(() => fetch('/api/signal', {
  method: 'POST',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify({ to, data }),
})).catch(console.error));

function showState() {
  const on = [...peers.values()].filter((p) => p.pc.connectionState === 'connected').length;
  $('state').textContent = stream
    ? `Ekran paylaşılır. Qoşulan planşet: ${on}`
    : `Paylaşma dayanıb. Gözləyən planşet: ${waiting.size}`;
  $('toggle').textContent = stream ? 'Dayandır' : 'Ekranı paylaş';
  $('toggle').classList.toggle('stop', !!stream);
}

function drop(id) {
  peers.get(id)?.pc.close();
  peers.delete(id);
}

async function connect(id) {
  drop(id);
  const pc = new RTCPeerConnection();   // STUN/TURN yoxdur: yalnız yerli şəbəkə
  const peer = { pc, pending: [] };     // pending: cavabdan tez gələn ünvanlar
  peers.set(id, peer);
  pc.onicecandidate = (e) => e.candidate && signal(id, { candidate: e.candidate });
  pc.onconnectionstatechange = () => {
    if (pc.connectionState === 'failed' && peers.get(id) === peer && stream) connect(id);
    showState();
  };
  const track = stream.getVideoTracks()[0];
  const tx = pc.addTrack(track, stream);
  const params = tx.getParameters();
  params.degradationPreference = mode().keep;
  if (params.encodings?.[0]) params.encodings[0].maxBitrate = mode().bitrate;
  await tx.setParameters(params).catch(() => {});
  preferH264(pc);
  await pc.setLocalDescription();
  await signal(id, { description: pc.localDescription });
}

async function onSignal(id, data) {
  const peer = peers.get(id);
  if (!peer || !data) return;
  if (data.description) {
    await peer.pc.setRemoteDescription(data.description);
    for (const c of peer.pending.splice(0)) await peer.pc.addIceCandidate(c);
  } else if (data.candidate) {
    if (peer.pc.remoteDescription) await peer.pc.addIceCandidate(data.candidate);
    else peer.pending.push(data.candidate);
  }
}

function stop() {
  stream?.getTracks().forEach((t) => t.stop());
  stream = null;
  for (const id of [...peers.keys()]) { signal(id, { stopped: true }); drop(id); }
  showState();
}

$('toggle').onclick = async () => {
  if (stream) return stop();
  $('error').textContent = '';
  try {
    stream = await navigator.mediaDevices.getDisplayMedia({
      video: limits(),
      audio: false,
    });
  } catch (e) {
    $('error').textContent = e.name === 'NotAllowedError'
      ? 'İcazə verilmədi. Lazımdırsa: System Settings → Privacy & Security → Screen Recording → Chrome.'
      : `Ekran götürülmədi: ${e.message}`;
    return;
  }
  const track = stream.getVideoTracks()[0];
  track.contentHint = mode().hint;
  track.onended = stop;                 // Chrome-un öz "Stop sharing" düyməsi
  showState();
  for (const id of waiting) connect(id).catch(console.error);
};

$('mode').onchange = async () => {
  if (!stream) return;
  const track = stream.getVideoTracks()[0];
  track.contentHint = mode().hint;
  await track.applyConstraints(limits()).catch(console.error);
  for (const id of waiting) connect(id).catch(console.error);
};

// Real sürət: problemin Mac-da, yoxsa Wi-Fi-da olduğunu göstərir.
setInterval(async () => {
  const lines = [];
  for (const { pc } of peers.values()) {
    if (pc.connectionState !== 'connected') continue;
    const all = [...(await pc.getStats()).values()];
    const out = all.find((r) => r.type === 'outbound-rtp');
    const remote = all.find((r) => r.type === 'remote-inbound-rtp');
    if (!out) continue;
    const codec = all.find((r) => r.id === out.codecId)?.mimeType?.replace('video/', '') ?? '?';
    const slow = { cpu: 'Mac yüklənib', bandwidth: 'Wi-Fi zəifdir' }[out.qualityLimitationReason] ?? 'yoxdur';
    lines.push(`${out.frameWidth ?? 0}×${out.frameHeight ?? 0}, ${Math.round(out.framesPerSecond ?? 0)} kadr/s, ${codec}, ` +
      `gecikmə ${Math.round((remote?.roundTripTime ?? 0) * 1000)} ms, itki ${Math.round((remote?.fractionLost ?? 0) * 100)}%, maneə: ${slow}`);
  }
  $('stats').textContent = lines.join(' | ');
}, 2000);

const events = new EventSource('/api/events?role=sender');
// Server hər qoşulmada bütün planşetləri yenidən sadalayır.
events.onopen = () => { waiting.clear(); for (const id of [...peers.keys()]) drop(id); $('error').textContent = ''; showState(); };
events.onerror = () => { $('error').textContent = 'Serverlə əlaqə kəsildi. Terminalda proqram işləyirmi?'; };
events.onmessage = (e) => {
  const m = JSON.parse(e.data);
  if (m.type === 'join') { waiting.add(m.id); if (stream) connect(m.id).catch(console.error); }
  if (m.type === 'leave') { waiting.delete(m.id); drop(m.id); }
  if (m.type === 'signal') onSignal(m.id, m.data).catch(console.error);
  if (m.type === 'replaced') {
    events.close(); stop();
    $('toggle').disabled = true;
    $('error').textContent = 'Bu səhifə başqa pəncərədə açılıb. Bunu bağla.';
  }
  showState();
};
