(function () {
  function init() {
    var brand = document.querySelector('.brand');
    var resetTimer = null;

    function setMode(mode) {
      brand.setAttribute('data-logo-mode', mode);
    }

    function lookAtViewer() {
      clearTimeout(resetTimer);
      resetTimer = null;
      setMode('dictation');
    }

    function lookAwayThenSpeak() {
      clearTimeout(resetTimer);
      setMode('verbatim');
      resetTimer = setTimeout(function () {
        setMode('command');
        resetTimer = null;
      }, 200);
    }

    brand.addEventListener('pointerenter', lookAtViewer);
    brand.addEventListener('pointerleave', lookAwayThenSpeak);
    brand.addEventListener('focus', lookAtViewer);
    brand.addEventListener('blur', lookAwayThenSpeak);
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();
