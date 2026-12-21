/* ClearMic site — mobile nav, footer year, and the #hear audio studio.
   No dependencies, no network requests, no innerHTML. */
(() => {
  'use strict';

  const doc = document;
  const $ = (id) => doc.getElementById(id);

  /* ---------- footer year ---------- */
  const year = $('year');
  if (year) year.textContent = String(new Date().getFullYear());

  /* ---------- mobile navigation ---------- */
  const toggle = $('menu-toggle');
  const menu = $('site-menu');
  const header = $('site-header');
  if (toggle && menu && header) {
    const isOpen = () => toggle.getAttribute('aria-expanded') === 'true';
    const setOpen = (open, refocus) => {
      toggle.setAttribute('aria-expanded', String(open));
      menu.classList.toggle('is-open', open);
      if (refocus) toggle.focus();
    };
    toggle.addEventListener('click', () => setOpen(!isOpen()));
    menu.addEventListener('click', (e) => {
      if (e.target.closest && e.target.closest('a')) setOpen(false);
    });
    doc.addEventListener('keydown', (e) => {
      if (e.key === 'Escape' && isOpen()) setOpen(false, true);
    });
    doc.addEventListener('click', (e) => {
      if (isOpen() && !header.contains(e.target)) setOpen(false);
    });
    const wide = window.matchMedia('(min-width: 921px)');
    const onWide = () => { if (wide.matches && isOpen()) setOpen(false); };
    if (wide.addEventListener) wide.addEventListener('change', onWide);
    else if (wide.addListener) wide.addListener(onWide);
  }

  /* ---------- header hairline once the page moves ---------- */
  if (header) {
    const onScroll = () => header.classList.toggle('is-scrolled', (window.scrollY || 0) > 8);
    onScroll();
    window.addEventListener('scroll', onScroll, { passive: true });
  }

  /* ---------- one entrance, on first intersection ---------- */
  const reveals = Array.prototype.slice.call(doc.querySelectorAll('.reveal, .reveal--stagger, .signal-band'));
  // Lists cascade: the n-th child waits n * 45 ms (capped so long lists stay quick).
  reveals.forEach((el) => {
    if (!el.classList.contains('reveal--stagger')) return;
    Array.prototype.forEach.call(el.children, (child, i) => {
      child.style.setProperty('--i', String(Math.min(i, 5)));
    });
  });
  if (reveals.length) {
    const calm = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    if (calm || !('IntersectionObserver' in window)) {
      reveals.forEach((el) => el.classList.add('is-in'));
    } else {
      const io = new IntersectionObserver((entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            entry.target.classList.add('is-in');
            io.unobserve(entry.target);
          }
        });
      }, { rootMargin: '0px 0px -6% 0px', threshold: 0.04 });
      reveals.forEach((el) => io.observe(el));
    }
  }

  /* ---------- #hear audio studio ---------- */
  const studio = $('studio');
  if (!studio) return;

  const data = window.CLEARMIC_AUDIO;
  const note = $('studio-note');
  const body = $('studio-body');
  const audioA = $('audio-a');
  const audioB = $('audio-b');
  const canvases = {
    waveA: $('wave-a'), bandA: $('band-a'),
    waveB: $('wave-b'), bandB: $('band-b'),
  };
  const playBtn = $('play-btn');
  const playLabel = $('play-label');
  const playIcon = studio.querySelector('.transport__icon');
  const timeNow = $('time-now');
  const timeTotal = $('time-total');
  const seek = $('seek');
  const status = $('studio-status');
  const fixtureGroup = $('fixture-group');
  const profileGroup = $('profile-group');
  const sideGroup = $('side-group');
  const fixtureBlurb = $('fixture-blurb');
  const profileBlurb = $('profile-blurb');
  const panelProfile = $('panel-profile');

  const PROFILES = ['natural', 'balanced', 'maximum', 'teaching', 'low_power'];
  const PROFILE_NAMES = { natural: 'Natural', balanced: 'Balanced', maximum: 'Maximum', teaching: 'Teaching', low_power: 'Low Power' };
  const PROFILE_USES = {
    natural: 'Light touch; keeps some room tone.',
    balanced: 'Everyday calls.',
    maximum: 'Strongest noise removal.',
    teaching: 'Live classes; typing while speaking.',
    low_power: 'Battery first; skips denoise on quiet frames.',
  };
  const NO_PLAYBACK = 'This browser cannot decode the M4A (AAC) clips, so playback is off here. The waveforms above are still drawn from the real engine output; Safari and Chrome on macOS play the files in assets/audio/.';

  const setNote = (message) => {
    if (!note) return;
    if (message) {
      note.textContent = message;
      note.hidden = false;
    } else {
      note.hidden = true;
    }
  };

  const usable = !!data && Array.isArray(data.sources) && data.sources.length > 0 &&
    !!audioA && !!audioB && !!body && 'Audio' in window;
  if (!usable) {
    setNote('The audio preview could not load its data (assets/audio/tracks.js is missing or blocked). The clips themselves are in assets/audio/.');
    return;
  }

  const state = { source: data.sources[0].id, profile: 'balanced', side: 'b', duration: 14.962, noPlayback: false };
  let raf = 0;
  let loadToken = 0;
  let profileToken = 0;
  let demoMuted = false;
  let demoSync = null;
  let demoTick = null;

  const source = () => data.sources.find((s) => s.id === state.source) || data.sources[0];
  const trackOf = (src, key) => {
    const tracks = (src && src.tracks) || {};
    return tracks[key] || tracks.balanced || tracks.original || null;
  };
  const fmt = (seconds) => {
    const s = Math.max(0, Math.floor((Number(seconds) || 0) + 0.0001));
    return Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0');
  };
  const announce = (text) => { if (status) status.textContent = text; };

  /* ---------- canvases ---------- */
  const palette = { muted: '', accent: '', line: '', ink: '' };
  const readPalette = () => {
    const cs = getComputedStyle(doc.documentElement);
    palette.muted = cs.getPropertyValue('--muted').trim();
    palette.accent = cs.getPropertyValue('--accent').trim();
    palette.line = cs.getPropertyValue('--line').trim();
    palette.ink = cs.getPropertyValue('--ink').trim();
  };

  const prepare = (canvas) => {
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    const rect = canvas.getBoundingClientRect();
    const w = Math.max(1, Math.round(rect.width * dpr));
    const h = Math.max(1, Math.round(rect.height * dpr));
    if (canvas.width !== w || canvas.height !== h) {
      canvas.width = w;
      canvas.height = h;
    }
    const ctx = canvas.getContext('2d');
    if (ctx) ctx.clearRect(0, 0, w, h);
    return { ctx, w, h };
  };

  const drawWave = (canvas, track, color) => {
    if (!canvas) return;
    const { ctx, w, h } = prepare(canvas);
    if (!ctx) return;
    const peaks = (track && track.peaks) || [];
    if (!peaks.length) return;
    const step = w / peaks.length;
    const bw = Math.max(1, step * 0.66);
    ctx.fillStyle = color;
    for (let i = 0; i < peaks.length; i++) {
      const v = Math.max(0, Math.min(99, Number(peaks[i]) || 0)) / 99;
      if (v <= 0) continue;
      const bh = Math.max(1, Math.round(v * (h - 2)));
      ctx.fillRect(i * step, (h - bh) / 2, bw, bh);
    }
  };

  const drawBand = (canvas, track, color) => {
    if (!canvas) return;
    const { ctx, w, h } = prepare(canvas);
    if (!ctx) return;
    const band = (track && track.band) || [];
    if (band.length < 2) return;
    const floor = -110;
    const ceil = -25;
    const top = 2;
    const bottom = h - 1;
    const n = band.length;
    const xy = (i) => {
      const v = Math.max(0, Math.min(1, ((Number(band[i]) || floor) - floor) / (ceil - floor)));
      return [(i / (n - 1)) * w, bottom - v * (bottom - top)];
    };
    ctx.beginPath();
    for (let i = 0; i < n; i++) {
      const [x, y] = xy(i);
      if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y);
    }
    ctx.lineTo(w, bottom);
    ctx.lineTo(0, bottom);
    ctx.closePath();
    ctx.globalAlpha = 0.22;
    ctx.fillStyle = color;
    ctx.fill();
    ctx.globalAlpha = 1;
    ctx.beginPath();
    for (let i = 0; i < n; i++) {
      const [x, y] = xy(i);
      if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y);
    }
    ctx.strokeStyle = color;
    ctx.lineWidth = Math.min(2, Math.max(1, window.devicePixelRatio || 1));
    ctx.lineJoin = 'round';
    ctx.stroke();
    ctx.fillStyle = palette.line;
    ctx.fillRect(0, h - 1, w, 1);
  };

  const drawAll = () => {
    const src = source();
    const orig = trackOf(src, 'original');
    const enh = trackOf(src, state.profile);
    if (!orig || !enh) return;
    readPalette();
    drawWave(canvases.waveA, orig, palette.muted);
    drawBand(canvases.bandA, orig, palette.muted);
    drawWave(canvases.waveB, enh, palette.accent);
    drawBand(canvases.bandB, enh, palette.accent);
    const name = PROFILE_NAMES[state.profile] || state.profile;
    if (canvases.waveA) canvases.waveA.setAttribute('aria-label', 'Peak waveform — original, “' + src.label + '” fixture');
    if (canvases.bandA) canvases.bandA.setAttribute('aria-label', '2.5–9 kHz band energy over time, −110 to −25 dBFS — original, “' + src.label + '” fixture');
    if (canvases.waveB) canvases.waveB.setAttribute('aria-label', 'Peak waveform — ClearMic with the ' + name + ' profile, “' + src.label + '” fixture');
    if (canvases.bandB) canvases.bandB.setAttribute('aria-label', '2.5–9 kHz band energy over time, −110 to −25 dBFS — ClearMic with the ' + name + ' profile, “' + src.label + '” fixture');
    if (demo.ready) drawDemoScope();
  };

  /* ---------- buttons and labels ---------- */
  const setPressed = (group, attr, value) => {
    if (!group) return;
    const buttons = group.querySelectorAll('button[' + attr + ']');
    for (let i = 0; i < buttons.length; i++) {
      buttons[i].setAttribute('aria-pressed', String(buttons[i].getAttribute(attr) === value));
    }
  };

  const syncUI = () => {
    const src = source();
    const name = PROFILE_NAMES[state.profile] || state.profile;
    setPressed(fixtureGroup, 'data-source', src.id);
    setPressed(profileGroup, 'data-profile', state.profile);
    setPressed(sideGroup, 'data-side', state.side);
    if (fixtureBlurb) fixtureBlurb.textContent = src.blurb || '';
    if (profileBlurb) profileBlurb.textContent = name + ' — ' + (PROFILE_USES[state.profile] || '');
    if (panelProfile) panelProfile.textContent = name.toUpperCase();
    studio.dataset.source = src.id;
    studio.dataset.profile = state.profile;
    studio.dataset.side = state.side;
    if (demoSync) demoSync();
  };

  /* ---------- playback ---------- */
  const isPlaying = () => !audioA.paused && !audioA.ended;
  const updatePlayUI = () => {
    const playing = isPlaying();
    if (playLabel) playLabel.textContent = playing ? 'Pause' : 'Play';
    if (playIcon) playIcon.textContent = playing ? '❚❚' : '▶';
    studio.dataset.playing = playing ? 'true' : 'false';
    if (demoSync) demoSync();
  };
  const applyMutes = () => {
    audioA.muted = demoMuted || state.side !== 'a';
    audioB.muted = demoMuted || state.side !== 'b';
  };

  const stopClock = () => {
    if (raf) {
      cancelAnimationFrame(raf);
      raf = 0;
    }
  };

  const tick = () => {
    raf = 0;
    if (audioA.paused) return;
    const dur = state.duration || 0;
    const t = Math.min(audioA.currentTime || 0, dur);
    if (seek && !seek.disabled) seek.value = String(t);
    if (seek) seek.setAttribute('aria-valuetext', fmt(t) + ' of ' + fmt(dur));
    if (timeNow) timeNow.textContent = fmt(t);
    if (demoTick) demoTick(t);
    if (!audioB.paused && Math.abs((audioB.currentTime || 0) - t) > 0.15) {
      try { audioB.currentTime = t; } catch (err) { /* not seekable yet */ }
    }
    raf = requestAnimationFrame(tick);
  };
  const startClock = () => {
    if (!raf) raf = requestAnimationFrame(tick);
  };

  const handlePlayFailure = (err) => {
    if (!err || state.noPlayback) return;
    if (err.name === 'AbortError' || err.name === 'NotAllowedError') return;
    state.noPlayback = true;
    if (playBtn) playBtn.disabled = true;
    if (seek) seek.disabled = true;
    setNote(NO_PLAYBACK);
    updatePlayUI();
    announce('Playback is not available in this browser.');
  };

  const handleMediaError = (el) => {
    if (!el.error || state.noPlayback) return;
    if (el.error.code === 3 || el.error.code === 4) {
      state.noPlayback = true;
      audioA.pause();
      audioB.pause();
      if (playBtn) playBtn.disabled = true;
      if (seek) seek.disabled = true;
      setNote(NO_PLAYBACK);
      updatePlayUI();
      announce('Playback is not available in this browser.');
    }
  };

  const playBoth = () => {
    if (state.noPlayback) return;
    applyMutes();
    const start = audioA.currentTime || 0;
    if (audioB.readyState >= 1 && Math.abs((audioB.currentTime || 0) - start) > 0.05) {
      try { audioB.currentTime = start; } catch (err) { /* ignore */ }
    }
    const a = audioA.play();
    const b = audioB.play();
    if (a && a.catch) a.catch(handlePlayFailure);
    if (b && b.catch) b.catch(handlePlayFailure);
  };
  const pauseBoth = () => {
    audioA.pause();
    audioB.pause();
  };

  audioA.addEventListener('play', () => { updatePlayUI(); startClock(); });
  audioA.addEventListener('pause', () => { updatePlayUI(); });
  audioA.addEventListener('ended', () => {
    audioB.pause();
    if (timeNow) timeNow.textContent = fmt(state.duration);
    if (seek) seek.value = String(state.duration);
    updatePlayUI();
    announce('Finished.');
  });
  audioA.addEventListener('error', () => handleMediaError(audioA));
  audioB.addEventListener('error', () => handleMediaError(audioB));

  if (playBtn) {
    playBtn.addEventListener('click', () => {
      if (state.noPlayback) return;
      if (audioA.paused || audioA.ended) {
        if (audioA.ended) {
          try { audioA.currentTime = 0; audioB.currentTime = 0; } catch (err) { /* ignore */ }
        }
        playBoth();
        const what = state.side === 'a' ? 'the original' : 'ClearMic with the ' + (PROFILE_NAMES[state.profile] || state.profile) + ' profile';
        announce('Playing ' + what + '.');
      } else {
        pauseBoth();
        announce('Paused.');
      }
    });
  }

  if (seek) {
    seek.addEventListener('input', () => {
      const dur = state.duration || 0;
      const t = Math.max(0, Math.min(dur, Number(seek.value) || 0));
      if (audioA.readyState >= 1) { try { audioA.currentTime = t; } catch (err) { /* ignore */ } }
      if (audioB.readyState >= 1) { try { audioB.currentTime = t; } catch (err) { /* ignore */ } }
      if (timeNow) timeNow.textContent = fmt(t);
      seek.setAttribute('aria-valuetext', fmt(t) + ' of ' + fmt(dur));
    });
  }

  const applySide = (next) => {
    if ((next !== 'a' && next !== 'b') || next === state.side) return false;
    state.side = next;
    applyMutes();
    const active = next === 'a' ? audioA : audioB;
    const other = next === 'a' ? audioB : audioA;
    if (isPlaying() && active.paused && !state.noPlayback) {
      try { active.currentTime = other.currentTime || 0; } catch (err) { /* ignore */ }
      const p = active.play();
      if (p && p.catch) p.catch(handlePlayFailure);
    }
    syncUI();
    return true;
  };

  if (sideGroup) {
    sideGroup.addEventListener('click', (e) => {
      const btn = e.target.closest ? e.target.closest('button[data-side]') : null;
      if (!btn) return;
      const next = btn.getAttribute('data-side');
      if (!applySide(next)) return;
      announce(next === 'a' ? 'Listening to the original.' : 'Listening to ClearMic with the ' + (PROFILE_NAMES[state.profile] || state.profile) + ' profile.');
    });
  }

  const setProfile = (next) => {
    const track = trackOf(source(), next);
    if (!track || !track.src) return;
    state.profile = next;
    const token = ++profileToken;
    const playing = isPlaying();
    audioB.src = track.src;
    audioB.addEventListener('loadedmetadata', () => {
      if (token !== profileToken) return;
      try { audioB.currentTime = audioA.currentTime || 0; } catch (err) { /* ignore */ }
      if (playing && !state.noPlayback) {
        // Hosts without HTTP Range cannot seek (currentTime stays 0): restart the original too so the sides stay together.
        if (Math.abs((audioB.currentTime || 0) - (audioA.currentTime || 0)) > 0.5) {
          try { audioA.currentTime = audioB.currentTime || 0; } catch (err) { /* ignore */ }
        }
        applyMutes();
        const p = audioB.play();
        if (p && p.catch) p.catch(handlePlayFailure);
      }
    }, { once: true });
    audioB.load();
    syncUI();
    drawAll();
    announce('Profile: ' + (PROFILE_NAMES[next] || next) + '.');
  };

  if (profileGroup) {
    profileGroup.addEventListener('click', (e) => {
      const btn = e.target.closest ? e.target.closest('button[data-profile]') : null;
      if (!btn) return;
      const next = btn.getAttribute('data-profile');
      if (PROFILES.indexOf(next) === -1 || next === state.profile) return;
      setProfile(next);
    });
  }

  const setSource = (next) => {
    const src = data.sources.find((s) => s.id === next);
    if (!src || next === state.source) return;
    const orig = trackOf(src, 'original');
    const enh = trackOf(src, state.profile);
    if (!orig || !enh || !orig.src || !enh.src) return;
    const playing = isPlaying();
    state.source = next;
    if (typeof src.duration === 'number' && src.duration > 0) state.duration = src.duration;
    profileToken++;
    const token = ++loadToken;
    stopClock();
    audioA.pause();
    audioB.pause();
    audioA.src = orig.src;
    audioB.src = enh.src;
    applyMutes();
    audioA.load();
    audioB.load();
    if (seek) {
      seek.max = String(state.duration);
      seek.value = '0';
      seek.disabled = state.noPlayback;
      seek.setAttribute('aria-valuetext', '0:00 of ' + fmt(state.duration));
    }
    if (timeNow) timeNow.textContent = '0:00';
    if (timeTotal) timeTotal.textContent = fmt(state.duration);
    syncUI();
    drawAll();
    updatePlayUI();
    if (playing && !state.noPlayback) {
      let ready = 0;
      const go = () => {
        ready++;
        if (ready < 2 || token !== loadToken) return;
        try { audioA.currentTime = 0; audioB.currentTime = 0; } catch (err) { /* ignore */ }
        playBoth();
      };
      audioA.addEventListener('loadedmetadata', go, { once: true });
      audioB.addEventListener('loadedmetadata', go, { once: true });
    }
    announce('Fixture: ' + (src.label || next) + '.');
  };

  if (fixtureGroup) {
    fixtureGroup.addEventListener('click', (e) => {
      const btn = e.target.closest ? e.target.closest('button[data-source]') : null;
      if (!btn) return;
      setSource(btn.getAttribute('data-source'));
    });
  }

  /* ---------- interactive dashboard demo (hero) ----------
     A picture of the app's dashboard wired to the same two audio elements as the studio
     above. Profile tabs, Start/Stop, Mute and Bypass really change what plays; isolation,
     output gain and the tuning checkboxes only change this picture. */
  const demoEl = $('app-demo');
  const demoFine = $('demo-fine');
  const demoFallback = $('demo-fallback');
  const demoModes = $('demo-modes');
  const demoRun = $('demo-run');
  const demoRunLabel = $('demo-run-label');
  const demoRunGlyph = $('demo-run-glyph');
  const demoMute = $('demo-mute');
  const demoPill = $('demo-pill');
  const demoProfiles = $('demo-profiles');
  const demoHint = $('demo-profile-hint');
  const demoCustom = $('demo-customised');
  const demoIso = $('demo-iso');
  const demoIsoOut = $('demo-iso-out');
  const demoReset = $('demo-reset');
  const demoBypass = $('demo-bypass');
  const demoTransient = $('demo-transient');
  const demoLeveler = $('demo-leveler');
  const demoLowPower = $('demo-lowpower');
  const demoGain = $('demo-gain');
  const demoGainOut = $('demo-gain-out');
  const demoDbfs = $('demo-dbfs');
  const demoInBar = $('demo-in-bar');
  const demoOutBar = $('demo-out-bar');
  const demoScope = $('demo-scope');

  // Same preset table as the app (Sources/CDSP/src/engine.c, kPresets).
  const PRESETS = {
    natural: { isolation: 60, leveler: false, lowPower: false, transient: true },
    balanced: { isolation: 85, leveler: true, lowPower: false, transient: true },
    maximum: { isolation: 100, leveler: true, lowPower: false, transient: true },
    teaching: { isolation: 95, leveler: true, lowPower: false, transient: true },
    low_power: { isolation: 75, leveler: false, lowPower: true, transient: true },
  };
  const PRESET_NAMES = {
    natural: 'Natural', balanced: 'Balanced', maximum: 'Maximum', teaching: 'Teaching', low_power: 'Low Power',
  };
  const DETAILS = {
    natural: 'Light touch. Preserves room tone and quiet detail.',
    balanced: 'Everyday calls. Solid noise and keyboard reduction.',
    maximum: 'Strongest noise removal. May soften quiet speech.',
    teaching: 'Priority on typing while speaking. Strongest click suppression.',
    low_power: 'Skips neural inference on silence. Saves battery.',
  };
  const ACTION_NOTES = {
    test: 'Test… is in the app: it records a few seconds and compares before and after in memory. This browser demo has no microphone, so nothing is recorded.',
    calibrate: 'Calibrate… is in the app: it plays a short sweep through your speakers and microphone. It is not available in this browser demo.',
    diagnostics: 'Diagnostics… is in the app: it checks the driver, devices and permissions. It is not available in this browser demo.',
    settings: 'Settings… is in the app: microphone, launch at login, mute hotkey and the Simple interface switch. It is not available in this browser demo.',
    quit: 'Quit stops the app’s audio engine. Here, use Stop to silence the demo.',
  };

  const demo = { ready: false, profile: 'balanced', mode: 'simple', isolation: 85, transient: true, leveler: true, lowPower: false, gainDb: 0 };
  let demoTimer = 0;

  const applyDemoPreset = (profile) => {
    const p = PRESETS[profile] || PRESETS.balanced;
    demo.isolation = p.isolation;
    demo.transient = p.transient;
    demo.leveler = p.leveler;
    demo.lowPower = p.lowPower;
    demo.gainDb = 0;
  };

  const showDemoToast = (text) => {
    const toast = $('demo-toast');
    if (!toast) return;
    toast.textContent = text;
    toast.hidden = false;
    if (demoTimer) clearTimeout(demoTimer);
    demoTimer = setTimeout(() => { toast.hidden = true; }, 9000);
  };

  const drawDemoScope = () => {
    if (!demoScope || !demo.ready) return;
    const { ctx, w, h } = prepare(demoScope);
    if (!ctx) return;
    const src = source();
    const orig = trackOf(src, 'original');
    const enh = trackOf(src, state.profile);
    readPalette();
    const trace = (peaks, color, alpha) => {
      if (!peaks.length) return;
      ctx.globalAlpha = alpha;
      ctx.strokeStyle = color;
      ctx.lineWidth = Math.max(1, window.devicePixelRatio || 1);
      ctx.beginPath();
      for (let i = 0; i < peaks.length; i++) {
        const x = (i / (peaks.length - 1)) * w;
        const v = Math.max(0, Math.min(99, Number(peaks[i]) || 0)) / 99;
        const y = h - 1 - v * (h - 4);
        if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y);
      }
      ctx.stroke();
      ctx.globalAlpha = 1;
    };
    trace((orig && orig.peaks) || [], palette.muted, 0.55);
    trace((enh && enh.peaks) || [], palette.accent, 0.95);
    if (isPlaying() && palette.ink) {
      const x = Math.min(1, (audioA.currentTime || 0) / (state.duration || 1)) * w;
      ctx.globalAlpha = 0.35;
      ctx.fillStyle = palette.ink;
      ctx.fillRect(x, 0, 1, h);
      ctx.globalAlpha = 1;
    }
  };

  const fmtDb = (v) => (typeof v === 'number' && isFinite(v) ? (v < 0 ? '−' : '+') + Math.abs(v).toFixed(1) : '—');

  const tickDemo = (t) => {
    if (!demo.ready) return;
    const src = source();
    const orig = trackOf(src, 'original');
    const enh = trackOf(src, state.profile);
    const playing = isPlaying();
    const count = (data && data.buckets) || 480;
    const dur = state.duration || 1;
    const idx = playing ? Math.max(0, Math.min(count - 1, Math.floor((t / dur) * count))) : -1;
    const level = (track) => {
      const peaks = (track && track.peaks) || [];
      if (idx < 0 || !peaks.length) return 0;
      let v = 0;
      for (let i = Math.max(0, idx - 2); i <= Math.min(peaks.length - 1, idx); i++) v = Math.max(v, Number(peaks[i]) || 0);
      return v;
    };
    const setBar = (el, track) => {
      if (!el) return;
      el.style.width = playing ? Math.max(2, (level(track) / 99) * 100).toFixed(1) + '%' : '2px';
    };
    setBar(demoInBar, orig);
    setBar(demoOutBar, enh);
    if (demoDbfs) {
      if (playing) {
        const outRms = state.side === 'a' ? (orig && orig.rms) : (enh && enh.rms);
        demoDbfs.textContent = 'In ' + fmtDb(orig && orig.rms) + ' dBFS · Out ' + fmtDb(outRms) + ' dBFS';
      } else {
        demoDbfs.textContent = 'In — dBFS · Out — dBFS';
      }
    }
    if (playing && demo.mode === 'more') drawDemoScope();
  };

  const syncDemo = () => {
    if (!demo.ready) return;
    if (demo.profile !== state.profile) {
      demo.profile = state.profile;
      applyDemoPreset(state.profile);
    }
    const playing = isPlaying();
    const preset = PRESETS[state.profile] || PRESETS.balanced;
    const showMore = demo.mode === 'more';

    if (demoModes) {
      const btns = demoModes.querySelectorAll('button[data-demo-mode]');
      for (let i = 0; i < btns.length; i++) {
        btns[i].setAttribute('aria-pressed', String(btns[i].getAttribute('data-demo-mode') === demo.mode));
      }
    }
    const more = demoEl.querySelectorAll('[data-more]');
    for (let i = 0; i < more.length; i++) more[i].hidden = !showMore;
    const simple = demoEl.querySelectorAll('[data-simple]');
    for (let i = 0; i < simple.length; i++) simple[i].hidden = showMore;

    if (demoProfiles) {
      const tabs = demoProfiles.querySelectorAll('button[data-profile]');
      for (let i = 0; i < tabs.length; i++) {
        tabs[i].setAttribute('aria-pressed', String(tabs[i].getAttribute('data-profile') === state.profile));
      }
    }
    if (demoHint) demoHint.textContent = DETAILS[state.profile] || '';

    const customised = Math.abs(demo.isolation - preset.isolation) > 0.5;
    if (demoCustom) demoCustom.hidden = !customised;
    if (demoReset) demoReset.disabled = !(customised || demo.gainDb !== 0);

    if (demoIso) {
      if (Number(demoIso.value) !== demo.isolation) demoIso.value = String(demo.isolation);
      demoIso.setAttribute('aria-valuetext', demo.isolation + ' %');
    }
    if (demoIsoOut) demoIsoOut.textContent = demo.isolation + ' %';
    if (demoGain && Number(demoGain.value) !== demo.gainDb) demoGain.value = String(demo.gainDb);
    if (demoGainOut) demoGainOut.textContent = (demo.gainDb < 0 ? '−' : '+') + Math.abs(demo.gainDb).toFixed(1) + ' dB';
    if (demoTransient) demoTransient.checked = demo.transient;
    if (demoLeveler) demoLeveler.checked = demo.leveler;
    if (demoLowPower) demoLowPower.checked = demo.lowPower;
    if (demoBypass) demoBypass.checked = state.side === 'a';

    if (demoRunLabel) demoRunLabel.textContent = playing ? 'Stop' : 'Start';
    if (demoRunGlyph) demoRunGlyph.textContent = playing ? '■' : '▶';
    if (demoRun) demoRun.disabled = state.noPlayback;
    if (demoMute) demoMute.setAttribute('aria-pressed', String(demoMuted));

    let label = 'Stopped';
    let tone = 'idle';
    if (playing && demoMuted) { label = 'Muted'; tone = 'warn'; }
    else if (playing) { label = 'Enhancing'; tone = 'on'; }
    if (demoPill) { demoPill.textContent = label; demoPill.dataset.tone = tone; }

    demoEl.dataset.mode = demo.mode;
    demoEl.dataset.running = playing ? 'true' : 'false';
    demoEl.dataset.profile = state.profile;
    demoEl.dataset.source = state.source;
    demoEl.dataset.original = String(state.side === 'a');
    demoEl.dataset.muted = String(demoMuted);

    tickDemo(audioA.currentTime || 0);
    if (showMore) drawDemoScope();
  };

  const wireDemo = () => {
    if (demoModes) {
      demoModes.addEventListener('click', (e) => {
        const btn = e.target.closest ? e.target.closest('button[data-demo-mode]') : null;
        if (!btn) return;
        const next = btn.getAttribute('data-demo-mode');
        if (next !== 'simple' && next !== 'more') return;
        demo.mode = next;
        syncDemo();
        if (next === 'more') drawDemoScope();
      });
    }

    if (demoRun) {
      demoRun.addEventListener('click', () => {
        if (state.noPlayback) return;
        if (audioA.paused || audioA.ended) {
          if (audioA.ended) {
            try { audioA.currentTime = 0; audioB.currentTime = 0; } catch (err) { /* ignore */ }
          }
          playBoth();
        } else {
          pauseBoth();
        }
      });
    }

    if (demoMute) {
      demoMute.addEventListener('click', () => {
        demoMuted = !demoMuted;
        applyMutes();
        syncDemo();
      });
    }

    if (demoProfiles) {
      demoProfiles.addEventListener('click', (e) => {
        const btn = e.target.closest ? e.target.closest('button[data-profile]') : null;
        if (!btn) return;
        const next = btn.getAttribute('data-profile');
        if (PROFILES.indexOf(next) === -1 || next === state.profile) return;
        setProfile(next);
      });
    }

    if (demoIso) {
      demoIso.addEventListener('input', () => {
        demo.isolation = Math.max(0, Math.min(100, Math.round(Number(demoIso.value) || 0)));
        syncDemo();
      });
    }

    if (demoReset) {
      demoReset.addEventListener('click', () => {
        applyDemoPreset(state.profile);
        syncDemo();
      });
    }

    if (demoBypass) {
      demoBypass.addEventListener('change', () => {
        applySide(demoBypass.checked ? 'a' : 'b');
        syncDemo();
      });
    }

    [[demoTransient, 'transient'], [demoLeveler, 'leveler'], [demoLowPower, 'lowPower']].forEach(([el, key]) => {
      if (!el) return;
      el.addEventListener('change', () => {
        demo[key] = !!el.checked;
        syncDemo();
      });
    });

    if (demoGain) {
      demoGain.addEventListener('input', () => {
        demo.gainDb = Math.max(-12, Math.min(12, Number(demoGain.value) || 0));
        syncDemo();
      });
    }

    demoEl.addEventListener('click', (e) => {
      const btn = e.target.closest ? e.target.closest('button[data-demo-action]') : null;
      if (!btn) return;
      const note = ACTION_NOTES[btn.getAttribute('data-demo-action')];
      if (note) showDemoToast(note);
    });

    const moreControls = $('demo-more-controls');
    if (moreControls) {
      moreControls.addEventListener('click', () => {
        demo.mode = 'more';
        syncDemo();
        drawDemoScope();
      });
    }
  };

  const initDemo = () => {
    if (!demoEl || demo.ready) return;
    demo.ready = true;
    demo.profile = state.profile;
    demo.mode = demoEl.dataset.mode === 'more' ? 'more' : 'simple';
    applyDemoPreset(state.profile);
    demoEl.hidden = false;
    if (demoFallback) demoFallback.hidden = true;
    if (demoFine) demoFine.hidden = false;
    demoSync = syncDemo;
    demoTick = tickDemo;
    wireDemo();
    syncDemo();
    const demoBody = demoEl.querySelector('.demo__body');
    if (demoBody) {
      if ('ResizeObserver' in window) new ResizeObserver(() => drawDemoScope()).observe(demoBody);
      else window.addEventListener('resize', drawDemoScope);
    }
  };

  /* ---------- init ---------- */
  const init = () => {
    const src = source();
    const orig = trackOf(src, 'original');
    const enh = trackOf(src, state.profile);
    if (!orig || !enh || !orig.src || !enh.src) {
      setNote('The audio preview could not load its data (assets/audio/tracks.js is incomplete).');
      return;
    }
    if (typeof src.duration === 'number' && src.duration > 0) state.duration = src.duration;
    body.hidden = false;
    setNote(null);
    studio.dataset.state = 'ready';
    audioA.src = orig.src;
    audioB.src = enh.src;
    applyMutes();
    audioA.load();
    audioB.load();
    if (seek) {
      seek.min = '0';
      seek.max = String(state.duration);
      seek.step = '0.01';
      seek.value = '0';
      seek.disabled = true;
      seek.setAttribute('aria-valuetext', '0:00 of ' + fmt(state.duration));
    }
    if (timeNow) timeNow.textContent = '0:00';
    if (timeTotal) timeTotal.textContent = fmt(state.duration);
    audioA.addEventListener('loadedmetadata', () => {
      const d = audioA.duration;
      if (typeof d === 'number' && isFinite(d) && d > 0 && Math.abs(d - state.duration) > 0.05) {
        state.duration = d;
        if (seek) seek.max = String(d);
        if (timeTotal) timeTotal.textContent = fmt(d);
      }
      if (seek && !state.noPlayback) seek.disabled = false;
    }, { once: true });
    syncUI();
    readPalette();
    drawAll();
    updatePlayUI();
    if ('ResizeObserver' in window) {
      new ResizeObserver(() => drawAll()).observe(body);
    } else {
      window.addEventListener('resize', drawAll);
    }
    if (window.matchMedia) {
      const dark = window.matchMedia('(prefers-color-scheme: dark)');
      const redraw = () => drawAll();
      if (dark.addEventListener) dark.addEventListener('change', redraw);
      else if (dark.addListener) dark.addListener(redraw);
    }
    initDemo();
  };
  init();
})();
