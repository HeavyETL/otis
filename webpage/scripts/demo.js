(function () {
  function init() {
    var key = document.getElementById('fn-key');
    var typed = document.getElementById('typed');
    var terminal = document.getElementById('demo-terminal');
    var heard = document.getElementById('demo-heard');
    var pill = document.getElementById('demo-pill');
    var waveBars = pill.querySelectorAll('.demo-wave i');
    var returnGlyph = document.getElementById('demo-return');
    var announce = document.getElementById('demo-announce');
    var copyFeedback = document.getElementById('copy-feedback');
    var state = 'idle';
    var activePointerId = null;
    var activeKey = null;
    var pressStartedAt = 0;
    var hearTimer = null;
    var revealTimer = null;
    var flushTimer = null;
    var runId = 0;
    var pillTimer = null;
    var heardWordCount = 0;
    var waveFrame = null;
    var waveTick = null;
    var waveLevels = [];
    var waveSeed = 0x4f746973;

    var reducedMotion = window.matchMedia(
      '(prefers-reduced-motion: reduce)'
    ).matches;

    var symbolMap = {
      'dot': '.', 'slash': '/', 'dash': '-',
      'dash-dash': '--', 'pipe': '|', 'at': '@',
      'underscore': '_', 'quote': '"'
    };
    var terminators = { 'send': true, 'enter': true, 'submit': true };

    var tapThreshold = 300;
    var toggleFlushDelay = 600;

    var spokenCommand = [
      'brew', 'install', 'dash', 'dash', 'cask', 'otis', 'enter'
    ];

    function processWords(words, mono) {
      if (!words.length) return { text: '', hasReturn: false };
      var last = words[words.length - 1];
      var hasReturn = terminators[last] === true;
      var raw = hasReturn ? words.slice(0, -1) : words.slice();
      var joined = '';
      var glueNext = false;
      for (var i = 0; i < raw.length; i++) {
        var w = raw[i];
        var sym = symbolMap[w];
        if (sym !== undefined) {
          if (mono) {
            // Command mode: consecutive dashes form an option prefix;
            // other symbols glue to both sides.
            if (sym === '-') {
              joined += joined && !glueNext ? ' ' : '';
              joined += sym;
            } else {
              joined += sym;
            }
            glueNext = true;
          } else {
            joined += sym;
            glueNext = false;
          }
        } else {
          if (!joined || glueNext) {
            joined += w;
          } else {
            joined += ' ' + w;
          }
          glueNext = false;
        }
      }
      if (!mono && joined.length > 0) {
        joined = joined.charAt(0).toUpperCase() + joined.slice(1);
        joined = joined.replace(/([.!?]) ?([a-z])/g, function (m, p, c) {
          return p + ' ' + c.toUpperCase();
        });
      }
      return { text: joined, hasReturn: hasReturn };
    }

    function nextPseudoLevel() {
      waveSeed = (waveSeed * 1664525 + 1013904223) >>> 0;
      var unit = waveSeed / 4294967296;
      var shaped = Math.sqrt(unit) * 0.78;
      return Math.min(1, 0.18 + shaped);
    }

    function paintWave(levels) {
      for (var i = 0; i < waveBars.length; i++) {
        waveBars[i].style.setProperty(
          '--level',
          Math.max(0.15, levels[i] || 0.15).toFixed(4)
        );
      }
    }

    function stopWave() {
      if (waveFrame !== null) cancelAnimationFrame(waveFrame);
      clearInterval(waveTick);
      waveFrame = null;
      waveTick = null;
    }

    function startRecordingWave() {
      stopWave();
      waveLevels = new Array(waveBars.length).fill(0);
      paintWave(waveLevels);
      if (reducedMotion) return;
      waveTick = setInterval(function () {
        waveLevels.shift();
        waveLevels.push(nextPseudoLevel());
        paintWave(waveLevels);
      }, 90);
    }

    function startProcessingWave() {
      stopWave();
      function frame(now) {
        var t = now / 1000;
        var levels = [];
        for (var i = 0; i < waveBars.length; i++) {
          levels.push(0.32 + 0.28 * Math.sin(t * 5.5 - i * 0.85));
        }
        paintWave(levels);
        waveFrame = requestAnimationFrame(frame);
      }
      if (reducedMotion) {
        paintWave(new Array(waveBars.length).fill(0.32));
        return;
      }
      waveFrame = requestAnimationFrame(frame);
    }

    function resetWave() {
      stopWave();
      waveLevels = new Array(waveBars.length).fill(0);
      paintWave(waveLevels);
    }


    function stopAll() {
      runId += 1;
      clearTimeout(hearTimer);
      clearTimeout(flushTimer);
      clearTimeout(revealTimer);
      clearTimeout(pillTimer);
      hearTimer = null;
      flushTimer = null;
      revealTimer = null;
      pillTimer = null;
      key.classList.remove('typing', 'held');
      stopWave();
    }

    function setPillState(next, toggleActive) {
      clearTimeout(pillTimer);
      pillTimer = null;
      pill.className = 'demo-pill' + (next ? ' ' + next : '') +
        (toggleActive ? ' toggle-active' : '');
      if (next === 'listening') {
        startRecordingWave();
      } else if (next === 'transcribing') {
        startProcessingWave();
      } else {
        resetWave();
      }
    }

    function setDartTarget() {
      var stageRect = pill.parentElement.getBoundingClientRect();
      var caret = document.querySelector('.demo-line .caret');
      var caretRect = caret.getBoundingClientRect();
      pill.style.setProperty(
        '--dart-x',
        (caretRect.left + caretRect.width / 2 -
          (stageRect.left + stageRect.width / 2)) + 'px'
      );
      pill.style.setProperty(
        '--dart-y',
        (caretRect.top + caretRect.height / 2 -
          (stageRect.top + 6)) + 'px'
      );
    }


    function flyPill(id, toggleActive, completion) {
      setDartTarget();
      setPillState('transcribing', toggleActive);
      pillTimer = setTimeout(function () {
        if (id !== runId) return;
        setPillState('condensed');
        pillTimer = setTimeout(function () {
          if (id !== runId) return;
          setPillState('darting');
          pillTimer = setTimeout(function () {
            if (id !== runId) return;
            setPillState('completing');
            completion();
            pillTimer = setTimeout(function () {
              setPillState('');
            }, reducedMotion ? 0 : 120);
          }, reducedMotion ? 0 : 280);
        }, reducedMotion ? 0 : 180);
      }, reducedMotion ? 0 : 150);
    }

    function clearDisplay() {
      typed.textContent = '';
      returnGlyph.textContent = '';
      typed.className = 'typed';
    }

    function showHeardWords() {
      heard.textContent = spokenCommand.slice(0, heardWordCount).join(' ');
      heard.parentElement.classList.toggle('has-content', heardWordCount > 0);
    }


    function beginListening(source, value) {
      var continuingLatched = state === 'latched';

      if (!continuingLatched) {
        stopAll();
        clearDisplay();
        announce.textContent = '';
        heardWordCount = 0;
        showHeardWords();
        state = 'held';
        key.classList.add('held');
        setPillState('listening');
      }

      activePointerId = source === 'pointer' ? value : null;
      activeKey = source === 'keyboard' ? value : null;
      pressStartedAt = Date.now();

      if (continuingLatched) return;

      var id = runId;

      if (reducedMotion) {
        heardWordCount = spokenCommand.length;
        showHeardWords();
        if (state === 'latched') scheduleToggleFlush(id);
        return;
      }

      function feedWord(i) {
        if (
          id !== runId ||
          (state !== 'held' && state !== 'latched')
        ) return;
        if (i >= spokenCommand.length) {
          if (state === 'latched') scheduleToggleFlush(id);
          return;
        }
        heardWordCount = i + 1;
        showHeardWords();
        hearTimer = setTimeout(function () {
          hearTimer = null;
          feedWord(i + 1);
        }, 250);
      }
      feedWord(0);
    }

    function finishReveal(id, text, hasReturn) {
      if (id !== runId) return;
      if (hasReturn) returnGlyph.textContent = '\u23CE';
      state = 'completed';
      key.classList.remove('typing');
      terminal.classList.remove('injecting');
      announce.textContent = text + (hasReturn ? ' (enter)' : '');
    }

    function revealResult(id, text, hasReturn, mono) {
      if (id !== runId) return;

      if (reducedMotion || text.length === 0) {
        typed.textContent = text;
        if (mono) typed.classList.add('typed-mono');
        finishReveal(id, text, hasReturn);
        return;
      }

      var charDelay = Math.min(4, 150 / Math.max(text.length, 1));
      var i = 0;
      if (mono) typed.classList.add('typed-mono');
      terminal.classList.add('injecting');

      function step() {
        if (id !== runId || state !== 'typing') return;
        i += 1;
        typed.textContent = text.slice(0, i);
        if (i >= text.length) {
          revealTimer = null;
          finishReveal(id, text, hasReturn);
          return;
        }
        revealTimer = setTimeout(step, charDelay);
      }
      step();
    }

    function completeListening(keepListening) {
      if (state !== 'held' && state !== 'latched') return;

      clearTimeout(flushTimer);
      flushTimer = null;
      var words = spokenCommand.slice(0, heardWordCount);
      showHeardWords();
      var result = processWords(words, true);

      state = 'typing';
      activePointerId = null;
      activeKey = null;
      key.classList.remove('held');
      key.classList.add('typing');
      setPillState('transcribing', keepListening);

      runId += 1;
      var id = runId;
      flyPill(id, keepListening, function () {
        revealResult(
          id,
          result.text,
          result.hasReturn,
          true
        );
      });
    }

    function scheduleToggleFlush(id) {
      if (id !== runId || state !== 'latched' || flushTimer !== null) return;
      flushTimer = setTimeout(function () {
        flushTimer = null;
        if (id !== runId || state !== 'latched') return;
        completeListening(true);
      }, toggleFlushDelay);
    }

    function releaseListening() {
      if (state !== 'held' && state !== 'latched') return;

      var wasLatched = state === 'latched';
      var wasTap = Date.now() - pressStartedAt < tapThreshold;
      activePointerId = null;
      activeKey = null;

      if (!wasLatched && wasTap) {
        state = 'latched';
        setPillState('listening', true);
        if (heardWordCount === spokenCommand.length) {
          scheduleToggleFlush(runId);
        }
        return;
      }

      if (wasLatched) {
        stopAll();
        state = 'completed';
        setPillState('canceling');
        pillTimer = setTimeout(function () {
          setPillState('');
        }, reducedMotion ? 0 : 300);
        return;
      }

      completeListening(false);
    }

    function cancelRun() {
      if (
        state !== 'held' &&
        state !== 'latched' &&
        state !== 'typing'
      ) return;
      stopAll();
      state = 'canceled';
      activePointerId = null;
      activeKey = null;
      clearDisplay();
      heardWordCount = 0;
      showHeardWords();
      announce.textContent = '';
      setPillState('canceling');
      pillTimer = setTimeout(function () {
        setPillState('');
      }, reducedMotion ? 0 : 300);
    }

    key.addEventListener('pointerdown', function (event) {
      if (
        event.button !== 0 ||
        state === 'held' ||
        activePointerId !== null ||
        activeKey !== null
      ) return;
      event.preventDefault();
      key.setPointerCapture(event.pointerId);
      beginListening('pointer', event.pointerId);
    });

    window.addEventListener('pointerup', function (event) {
      if (
        (state !== 'held' && state !== 'latched') ||
        event.pointerId !== activePointerId
      ) return;
      event.preventDefault();
      releaseListening();
    });

    window.addEventListener('pointercancel', function (event) {
      if (
        (state === 'held' || state === 'latched') &&
        event.pointerId === activePointerId
      ) cancelRun();
    });

    key.addEventListener('lostpointercapture', function (event) {
      if (
        (state === 'held' || state === 'latched') &&
        event.pointerId === activePointerId
      ) cancelRun();
    });

    key.addEventListener('keydown', function (event) {
      if (event.key !== 'Enter' && event.key !== ' ') return;
      event.preventDefault();
      if (
        event.repeat ||
        state === 'held' ||
        activeKey !== null ||
        activePointerId !== null
      ) return;
      beginListening('keyboard', event.key);
    });

    key.addEventListener('keyup', function (event) {
      if (event.key !== 'Enter' && event.key !== ' ') return;
      event.preventDefault();
      if (
        (state === 'held' || state === 'latched') &&
        event.key === activeKey
      ) releaseListening();
    });

    document.addEventListener('keydown', function (event) {
      if (event.key !== 'Escape') return;
      if (
        state === 'held' ||
        state === 'latched' ||
        state === 'typing'
      ) {
        event.preventDefault();
        cancelRun();
      }
    });

    var copyFeedbackTimer = null;

    function showCopyFeedback(message, succeeded) {
      clearTimeout(copyFeedbackTimer);
      copyFeedback.textContent = message;
      copyFeedback.classList.add('visible');
      terminal.classList.toggle('copied', succeeded);
      announce.textContent = message;
      copyFeedbackTimer = setTimeout(function () {
        copyFeedback.classList.remove('visible');
        terminal.classList.remove('copied');
        copyFeedback.textContent = '';
        copyFeedbackTimer = null;
      }, 1500);
    }

    function legacyCopy(text) {
      var field = document.createElement('textarea');
      field.value = text;
      field.setAttribute('readonly', '');
      field.style.position = 'fixed';
      field.style.opacity = '0';
      document.body.appendChild(field);
      field.select();
      var copied = document.execCommand('copy');
      document.body.removeChild(field);
      return copied
        ? Promise.resolve()
        : Promise.reject(new Error('Copy failed'));
    }

    function copyText(text) {
      if (
        navigator.clipboard &&
        typeof navigator.clipboard.writeText === 'function'
      ) {
        return navigator.clipboard.writeText(text).catch(function () {
          return legacyCopy(text);
        });
      }
      return legacyCopy(text);
    }

    terminal.addEventListener('click', function () {
      showCopyFeedback('Copying\u2026', false);
      copyText('brew install --cask heavyetl/tap/otis').then(
        function () {
          showCopyFeedback('Copied', true);
        },
        function () {
          showCopyFeedback('Copy failed', false);
        }
      );
    });


  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();
