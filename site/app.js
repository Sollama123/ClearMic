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

  const PROFILES = ['natural', 'balanced', 'maximum', 'teaching'];
  const PROFILE_NAMES = { natural: 'Light', balanced: 'Balanced', maximum: 'Strong', teaching: 'Typing' };
  // Same detail lines the app shows under the noise-removal picker (ProcessingConfig.detail).
  const PROFILE_USES = {
    natural: "Gentle. Keeps some of the room's sound.",
    balanced: 'Good for most calls.',
    maximum: 'Removes the most noise. Can soften a quiet voice.',
    teaching: 'For typing while you talk.',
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
    if (canvases.waveB) canvases.waveB.setAttribute('aria-label', 'Peak waveform — ClearMic with the ' + name + ' strength, “' + src.label + '” fixture');
    if (canvases.bandB) canvases.bandB.setAttribute('aria-label', '2.5–9 kHz band energy over time, −110 to −25 dBFS — ClearMic with the ' + name + ' strength, “' + src.label + '” fixture');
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
    if (demoReady) syncDemo();
  };

  /* ---------- playback ---------- */
  const isPlaying = () => !audioA.paused && !audioA.ended;
  const updatePlayUI = () => {
    const playing = isPlaying();
    if (playLabel) playLabel.textContent = playing ? 'Pause' : 'Play';
    if (playIcon) playIcon.textContent = playing ? '❚❚' : '▶';
    studio.dataset.playing = playing ? 'true' : 'false';
    if (demoReady) syncDemo();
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
    if (demoReady) demoTick(t);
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
        const what = state.side === 'a' ? 'the original' : 'ClearMic with the ' + (PROFILE_NAMES[state.profile] || state.profile) + ' strength';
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
      announce(next === 'a' ? 'Listening to the original.' : 'Listening to ClearMic with the ' + (PROFILE_NAMES[state.profile] || state.profile) + ' strength.');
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
    announce('Strength: ' + (PROFILE_NAMES[next] || next) + '.');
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

  /* ---------- hero app reproduction (#app-demo) ----------
     A picture of the ClearMic window wired to the same two audio elements as the studio.
     The switch plays/pauses, the noise-removal tabs switch the real render, Mute silences
     it, and the two bars are drawn from each clip's peak envelope. Controls that only exist
     in the app explain themselves in a note instead of pretending. */
  const appEl = $('app-demo');
  const appFallback = $('app-fallback');
  const appCapStatic = $('app-cap-static');
  const appCapDemo = $('app-cap-demo');
  const appHeadline = $('app-headline');
  const appSub = $('app-sub');
  const appPower = $('app-power');
  const appStrength = $('app-strength');
  const appHint = $('app-hint');
  const appMicBar = $('app-mic-bar');
  const appCallBar = $('app-call-bar');
  const appMute = $('app-mute');
  const appMuteLabel = $('app-mute-label');
  const appTest = $('app-test');
  const appSettings = $('app-settings');
  const appHow = $('app-how');
  const appToast = $('app-toast');
  const APP_NOTES = {
    how: 'Show Me How… is in the app: it shows where to pick ClearMic Virtual Mic in Zoom, Meet or Teams. This is the browser reproduction, so it can only show this note.',
    test: 'Test My Voice… is in the app: it records a few seconds and plays the original against the enhanced take, in memory. The browser reproduction has no microphone, so it cannot record.',
    settings: 'Settings is in the app: microphone, launch at login, mute hotkey, and installing or removing the virtual microphone. This is the browser reproduction.',
  };
  let demoReady = false;
  let demoToastTimer = 0;

  const showAppNote = (key) => {
    if (!appToast) return;
    const text = APP_NOTES[key];
    if (!text) return;
    appToast.textContent = text;
    appToast.hidden = false;
    if (demoToastTimer) clearTimeout(demoToastTimer);
    demoToastTimer = setTimeout(() => { appToast.hidden = true; }, 9000);
  };

  const appLevel = (track, t) => {
    const peaks = (track && track.peaks) || [];
    if (!isPlaying() || !peaks.length) return 0;
    const dur = state.duration || 1;
    const idx = Math.max(0, Math.min(peaks.length - 1, Math.floor((t / dur) * peaks.length)));
    let v = 0;
    for (let i = Math.max(0, idx - 2); i <= Math.min(peaks.length - 1, idx + 2); i++) {
      v = Math.max(v, Number(peaks[i]) || 0);
    }
    return Math.max(0, Math.min(1, v / 99));
  };

  const demoTick = (t) => {
    if (!demoReady) return;
    const src = source();
    const orig = trackOf(src, 'original');
    const enh = trackOf(src, state.profile);
    const audible = state.side === 'a' ? orig : enh;
    if (appMicBar) appMicBar.style.width = (appLevel(orig, t) * 100).toFixed(1) + '%';
    if (appCallBar) appCallBar.style.width = (demoMuted ? 0 : appLevel(audible, t) * 100).toFixed(1) + '%';
  };

  const syncDemo = () => {
    if (!demoReady) return;
    const playing = isPlaying();
    const muted = demoMuted;
    appEl.dataset.on = playing ? 'true' : 'false';
    appEl.dataset.muted = String(muted);
    appEl.dataset.profile = state.profile;
    if (appPower) {
      appPower.setAttribute('aria-checked', String(playing));
      appPower.disabled = state.noPlayback;
    }
    if (appHeadline) appHeadline.textContent = playing ? (muted ? 'Muted' : 'ClearMic is on') : 'ClearMic is off';
    if (appSub) {
      appSub.textContent = playing
        ? (muted ? 'Callers hear nothing until you unmute.' : 'Callers hear your voice with the noise turned down.')
        : 'Noise is not being removed.';
    }
    if (appStrength) {
      const btns = appStrength.querySelectorAll('button[data-profile]');
      for (let i = 0; i < btns.length; i++) {
        btns[i].setAttribute('aria-pressed', String(btns[i].getAttribute('data-profile') === state.profile));
      }
    }
    if (appHint) appHint.textContent = PROFILE_USES[state.profile] || '';
    if (appMute) appMute.setAttribute('aria-pressed', String(muted));
    if (appMuteLabel) appMuteLabel.textContent = muted ? 'Unmute' : 'Mute';
    if (appTest) appTest.disabled = !playing;
    demoTick(audioA.currentTime || 0);
  };

  const initDemo = () => {
    if (!appEl || demoReady) return;
    demoReady = true;
    if (appFallback) appFallback.hidden = true;
    if (appCapStatic) appCapStatic.hidden = true;
    if (appCapDemo) appCapDemo.hidden = false;
    appEl.hidden = false;

    if (appPower) {
      appPower.addEventListener('click', () => {
        if (state.noPlayback) return;
        if (audioA.paused || audioA.ended) {
          if (audioA.ended) {
            try { audioA.currentTime = 0; audioB.currentTime = 0; } catch (err) { /* ignore */ }
          }
          // Switching ClearMic on in the window means hearing the enhanced voice.
          if (state.side !== 'b') {
            state.side = 'b';
            applyMutes();
            syncUI();
          }
          playBoth();
        } else {
          pauseBoth();
        }
        syncDemo();
      });
    }

    if (appStrength) {
      appStrength.addEventListener('click', (e) => {
        const btn = e.target.closest ? e.target.closest('button[data-profile]') : null;
        if (!btn) return;
        const next = btn.getAttribute('data-profile');
        if (PROFILES.indexOf(next) === -1 || next === state.profile) return;
        setProfile(next);
      });
    }

    if (appMute) {
      appMute.addEventListener('click', () => {
        demoMuted = !demoMuted;
        applyMutes();
        syncDemo();
      });
    }

    if (appHow) appHow.addEventListener('click', () => showAppNote('how'));
    if (appTest) appTest.addEventListener('click', () => showAppNote('test'));
    if (appSettings) appSettings.addEventListener('click', () => showAppNote('settings'));

    syncDemo();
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
