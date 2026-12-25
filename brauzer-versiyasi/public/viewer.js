// Planşet tərəfi: PIN ilə girir, Mac-ın təklifinə cavab verir, görüntünü göstərir.
const $ = (id) => document.getElementById(id);
let id = null, pc = null, events = null, pending = [];

const post = (path, body) => fetch(path, {
  method: 'POST',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify(body),
});
const status = (text) => { $('status').textContent = text; $('status').hidden = !text; };

function closePeer() {
  pc?.close();
  pc = null;
  pending = [];
  $('video').srcObject = null;
}

async function onSignal(data) {
  if (!data) return;
  if (data.stopped) { closePeer(); return status('Mac paylaşmanı dayandırdı. Gözləyirəm…'); }
  if (data.description) {
    closePeer();
    const me = pc = new RTCPeerConnection();
    me.onicecandidate = (e) => e.candidate && post('/api/signal', { to: 'sender', id, data: { candidate: e.candidate } });
    me.ontrack = (e) => { $('video').srcObject = e.streams[0]; $('video').play().catch(() => {}); };
    me.onconnectionstatechange = () => {
      if (pc !== me) return;
      if (me.connectionState === 'connected') status('');
      if (me.connectionState === 'connecting') status('Qoşulur…');
      if (me.connectionState === 'disconnected') status('Əlaqə zəiflədi, gözləyirəm…');
      if (me.connectionState === 'failed') status('Qoşulmadı. Hər iki cihaz eyni Wi-Fi-dadır?');
    };
    await me.setRemoteDescription(data.description);
    await me.setLocalDescription();
    await post('/api/signal', { to: 'sender', id, data: { description: me.localDescription } });
    for (const c of pending.splice(0)) await me.addIceCandidate(c);
  } else if (data.candidate) {
    if (pc?.remoteDescription) await pc.addIceCandidate(data.candidate);
    else pending.push(data.candidate);
  }
}

function showLogin(message = '') {
  events?.close();
  closePeer();
  $('screen').hidden = true;
  $('login').hidden = false;
  $('error').textContent = message;
}

function start() {
  $('login').hidden = true;
  $('screen').hidden = false;
  status('Mac-da "Ekranı paylaş" düyməsini gözləyirəm…');
  events = new EventSource('/api/events?role=viewer');
  events.onmessage = (e) => {
    const m = JSON.parse(e.data);
    if (m.type === 'hello') { id = m.id; closePeer(); status('Mac-da "Ekranı paylaş" düyməsini gözləyirəm…'); }
    if (m.type === 'stopped') { closePeer(); status('Mac səhifəsi bağlandı. Gözləyirəm…'); }
    if (m.type === 'signal') onSignal(m.data).catch(console.error);
  };
  events.onerror = () => {
    // CLOSED: server girişi rədd edib (məsələn, yenidən başlayıb və PIN dəyişib).
    if (events.readyState === EventSource.CLOSED) showLogin('Yenidən PIN yaz.');
    else status('Mac ilə əlaqə kəsildi, yenidən cəhd edirəm…');
  };
}

$('form').onsubmit = async (e) => {
  e.preventDefault();
  $('error').textContent = '';
  // Tam ekran yalnız toxunuş anında açıla bilir, ona görə cavabı gözləmirik.
  document.documentElement.requestFullscreen?.().catch(() => {});
  let message;
  try {
    const res = await post('/api/login', { pin: $('pin').value });
    const body = await res.json();
    if (res.ok) { $('pin').value = ''; return start(); }
    message = body.error === 'wait' ? `Çox səhv cəhd. ${body.seconds} saniyə gözlə.`
      : body.error === 'closed' ? 'Giriş bağlandı. Mac-da proqramı yenidən başlat.'
      : 'PIN səhvdir.';
  } catch { message = 'Mac-a çatmaq olmadı. Wi-Fi-ı yoxla.'; }
  if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
  $('error').textContent = message;
};

// Görüntüyə toxunanda tam ekran açılır/bağlanır.
$('screen').onclick = () => {
  if (document.fullscreenElement) document.exitFullscreen();
  else document.documentElement.requestFullscreen?.().catch(() => {});
};
